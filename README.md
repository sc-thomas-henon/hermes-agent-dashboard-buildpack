# Hermes Agent Dashboard Buildpack for Scalingo

Buildpack for the `hermes-agent-dashboard` Scalingo application. It runs
the **Hermes web dashboard** (`hermes dashboard`). For the `hermes-agent`
agent/gateway application, use
[hermes-agent-buildpack](https://github.com/sc-thomas-henon/hermes-agent-buildpack).

Note: this repository must be **public** — the Scalingo builder clones
`BUILDPACK_URL` over HTTPS without credentials.

Custom [Scalingo](https://scalingo.com) buildpack that deploys
[Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research)
as a web application. Target stack: **scalingo-26** (Ubuntu 26.04 LTS), the
current default stack.

The buildpack follows the classic Scalingo/Heroku buildpack contract described
in [Use a Custom Buildpack](https://doc.scalingo.com/platform/deployment/buildpacks/custom):
`bin/detect`, `bin/compile`, `bin/release`, plus a `.profile.d` script written
into the app at build time.

## Usage

Set `BUILDPACK_URL` on the `hermes-agent-dashboard` Scalingo application:

```
scalingo --app hermes-agent-dashboard env-set BUILDPACK_URL=https://github.com/sc-thomas-henon/hermes-agent-dashboard-buildpack
```

To test a branch instead of the default branch, append `#branch-name` to the
URL. Then push your application as usual.

## Detection

The buildpack applies when the application root contains:

- a `requirements.txt` or `pyproject.toml` mentioning `hermes-agent`
  (e.g. `hermes-agent @ git+https://github.com/NousResearch/hermes-agent.git@v0.23.4`), or
- a `Hermesfile` marker file.

## What the build does

`bin/compile`:

1. Fetches system packages (`ripgrep`, `ffmpeg`) the Scalingo way:
   `bin/compile` runs as a non-root user, so instead of `apt-get install` it
   downloads the .debs with `apt-get -d` (apt state/cache redirected into the
   build cache) and extracts them with `dpkg -x` into `/app/.apt`, exposed at
   runtime via `.profile.d/000_apt.sh`. Extra packages can be listed in an
   `Aptfile` at the app root (path overridable with `APT_FILE_MANIFEST`).
   `python3.14` itself comes from the scalingo-26 base image.
2. Creates a virtualenv in `/app/.venv` using the stack's Python 3.14
   (on stacks without it, a uv-managed Python 3.14 is installed into the
   build cache as a fallback).
3. Installs `hermes-agent` from a **pinned git tag** (`HERMES_AGENT_VERSION`).
   Upstream only supports source-checkout installs (its `setup.py` refuses to
   build wheels, and PyPI is stale), so the buildpack clones the tag, ships the
   checkout as `/app/hermes-src`, and installs it editable into the venv with
   `uv sync --frozen` against upstream's `uv.lock` (their `[tool.uv]`
   override-dependencies, e.g. Pillow, only apply in that mode). The clone is
   cached in the build cache and only re-fetched when the tag changes.
4. Installs the app's `requirements.txt` if present (`hermes-agent` lines are
   filtered out — the buildpack pins that version).
5. Builds the web dashboard SPA (`hermes_cli/web_dist`) from the source checkout
   with the pinned pnpm + `node scripts/build/web.mjs`, using a standalone Node.js
   >= 26 (`NODE_VERSION`, official nodejs.org tarball cached in the build cache —
   the apt `nodejs` deb is unusable from `.apt` because Debian externalizes
   builtins to `/usr/share/nodejs`; Node >= 25 also links `libatomic.so.1`,
   provided by `libatomic1` in `.apt`), since the assets are not in the git
   checkout. Node deps are cached via the pnpm store in the build cache.
6. When `HERMES_PROFILE_NAME` is set, resolves and validates the profile identity
   (`HERMES_PROFILE_REPO`, `HERMES_PROFILE_REF`) and exports it at runtime via
   `.profile.d/001_hermes_profile_env.sh`. **The profile repository is not cloned
   during the build**: it is fetched at container startup into
   `/app/.hermes/profiles/<name>`, which becomes the runtime `HERMES_HOME`.
   Editing the profile (config, `SOUL.md`, skills, plugins) therefore does not
   change the build inputs, so Scalingo keeps reusing its build cache and
   rebuilds stay fast. Credentials and runtime state are never copied.
7. Writes `.profile.d/hermes.sh` which exports:
   - `PATH` with `/app/.venv/bin` first,
   - `HERMES_HOME` (default `/app/.hermes`),
   - `API_SERVER_HOST=0.0.0.0` and `API_SERVER_PORT=$PORT` so the gateway API listens on Scalingo's port.

`HERMES_CONFIG_YAML` is written at runtime, not baked into the image. Set the full YAML as an app secret variable; startup writes it to `$HERMES_HOME/config.yaml` with mode 0600. This takes precedence over build-time config generated from individual `HERMES_STT_*`, `HERMES_TTS_*`, and `HERMES_VOICE_*` vars. Keep API keys in separate secret vars.


`bin/release` declares the default process type:

```
web: hermes dashboard --isolated --host 0.0.0.0 --port $PORT
```

`--isolated` scopes the server to the staged profile (`HERMES_PROFILE_NAME`).
Without it, Hermes routes a named-profile launch to the single machine-level
dashboard by re-execing `-p default dashboard --open-profile <profile>` and
pinning `HERMES_HOME` to the machine root (`/app/.hermes`). That root
`config.yaml` carries no `tts`/`stt` block, so server-side voice — the
dashboard's speak/transcribe endpoints — ignores the profile's config (e.g.
`tts.provider: openrouter`) and falls back to the `edge` default, failing with
"No TTS provider available" unless `edge-tts` happens to be installed.
`--isolated` keeps the server in the staged profile, so it reads
`profiles/<name>/config.yaml`. It is a no-op when no profile is staged.

`.profile.d/hermes.sh` also exports `HERMES_WEB_DIST=/app/hermes-src/hermes_cli/web_dist`:
with it set, `hermes dashboard` serves the prebuilt dist instead of rebuilding at
boot (a runtime rebuild cannot replace the dist directory on the read-only image
layer — EXDEV — and would need Node at runtime). The web build runs with the same
Node version PM pins in `pm/lock.json`, so the build receipt stays valid.

The dashboard is fail-closed: set `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`,
`HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` and `HERMES_DASHBOARD_BASIC_AUTH_SECRET`
as app env vars or it refuses to start. Do NOT set `API_SERVER_KEY` on this app
(it would enable the api_server platform on the same `$PORT`).

Provider API keys set as app config vars (any `*_API_KEY`, e.g.
`OPENROUTER_API_KEY`) are bridged at container boot into `$HERMES_HOME/.env`
(mode 0600) by `.profile.d/hermes.sh`, because the dashboard backend resolves
provider credentials through the profile secret scope (`<home>/.env`) and, under
multiplexing, a scope miss never falls back to `os.environ`.

Provide your own `Procfile` in the app to override it.

## Local patches

Fixes that are not yet in the pinned upstream tag are carried as patch files
under `patches/`. `bp_install_hermes` applies every `patches/*.patch` to the
freshly cloned checkout with `git apply -p1` on each build (see
`bp_apply_patches` in `lib/python.sh`). Because they are re-applied on every
build, bumping `HERMES_AGENT_VERSION` past one of these fixes makes the build
fail loudly instead of silently shipping an unpatched tree — delete the
corresponding patch when that happens.

Currently carried:

- `0001-pm-extra-provisions-tool-closure.patch` — `hermes pm install --extra X`
  publishes the managed tool closure (`ffmpeg`, `pnpm`, `ripgrep`, …) when it is
  missing, instead of aborting with `tools not on PATH before venv sync` on a
  partially bootstrapped tree, which left the extra uninstalled.

## Configuration variables

| Variable | Default | Description |
| --- | --- | --- |
| `HERMES_AGENT_VERSION` | `v0.23.4` (see `conf/versions.sh`) | Git tag of NousResearch/hermes-agent to install |
| `HERMES_PROFILE_NAME` | unset | Profile name; when set, the buildpack fetches the named distribution and activates its profile home |
| `HERMES_PROFILE_REPO` | unset | GitHub HTTPS URL or local Git path containing the profile distribution; required with `HERMES_PROFILE_NAME` |
| `HERMES_PROFILE_REF` | `main` | Branch or tag to fetch from `HERMES_PROFILE_REPO` |
| `HERMES_PROFILE_GITHUB_TOKEN` | unset | Read-only GitHub token for private profile repos; set as a secret app variable, used only during build, then unset before the app starts |
| `APT_FILE_MANIFEST` | `<app>/Aptfile` | Extra apt packages file |
| `BUILDPACK_DEBUG` | unset | Set to any value for `set -x` in compile |
| `HERMES_UV_EXTRAS` | unset | uv extras from upstream's `uv.lock` at compile time (e.g. `messaging edge-tts` for bots + voice) |
| `HERMES_STT_PROVIDER` / `HERMES_STT_LANGUAGE` | unset | Build-time `stt.provider` / `stt.language` settings |
| `HERMES_TTS_PROVIDER` / `HERMES_TTS_VOICE` | unset | Build-time `tts.provider` / `tts.edge.voice` settings |
| `HERMES_VOICE_AUTO_TTS` / `HERMES_VOICE_AUTO_TTS_MODE` | unset | Build-time `voice.auto_tts` / `voice.auto_tts_mode` settings |
| `HERMES_CONFIG_YAML` | unset | Full secret YAML, written at startup to `$HERMES_HOME/config.yaml` with mode 0600; overrides generated config |

When `HERMES_PROFILE_NAME` is set, the build validates the profile identity and
writes it to `.profile.d/001_hermes_profile_env.sh`; the clone itself happens at
container startup, in `.profile.d/000_hermes_profile.sh`, which fetches
`HERMES_PROFILE_REPO` at `HERMES_PROFILE_REF` and requires the manifest's `name`
to match. It materializes `distribution.yaml`, `config.yaml`, `SOUL.md`,
`mcp.json`, `skills/`, and `plugins/` into the profile home. Cron jobs are not
staged. Credential stores (`.env`, `auth.json`, cloud configs) are excluded.

The runtime fetcher only accepts `https://github.com/` repositories, so a private
profile repository cannot be fetched without credentials. Fetching at runtime
means the pod needs network access to GitHub on every boot, and a failed fetch
stops the container from starting instead of producing a broken image. Public
repositories need no token; there is no build credential any more, because no
clone happens during the build.

`HERMES_CONFIG_YAML` is written at runtime, not baked into the image. Set the full YAML as an app secret variable; startup writes it to `$HERMES_HOME/config.yaml` with mode 0600. This takes precedence over build-time config generated from individual `HERMES_STT_*`, `HERMES_TTS_*`, and `HERMES_VOICE_*` vars. Keep API keys in separate secret vars.

Note: the Hermes source checkout (~330 MB) is shipped inside the app
(`/app/hermes-src`) because upstream does not publish installable wheels.

## Gateway HTTP API

Enable the gateway HTTP API on `hermes-agent` using the
[agent/gateway buildpack](https://github.com/sc-thomas-henon/hermes-agent-buildpack#enabling-the-http-api-on-scalingo-via-environment-variables).
Do not set `API_SERVER_KEY` on `hermes-agent-dashboard`.

## Deploying an app with this buildpack

- Set `BUILDPACK_URL` on the Scalingo app (optionally `#branch` to pin a
  branch). With the Scalingo API, archive deploys (`POST /v1/sources`, PUT the
  tar.gz, then `POST /v1/apps/:app/deployments` with `source_url`) require the
  tar to contain a **single top-level folder** with the app files inside.

## Local testing

Run the buildpack scripts in the same image Scalingo uses:

```
docker run --pull always --rm -it --env STACK=scalingo-26 \
  --volume /path/to/hermes-agent-dashboard-buildpack:/buildpack \
  --volume /path/to/application:/build \
  scalingo/scalingo-26:latest bash

mkdir -p /tmp/cache /tmp/env
/buildpack/bin/detect /build
/buildpack/bin/compile /build /tmp/cache /tmp/env
/buildpack/bin/release /build
```

Or use the test harness (syntax + detect + release; `--compile` adds the full
build, needs root and network):

```
./test/run.sh           # fast checks
./test/run.sh --compile # full compile against test/fixture-app
```
