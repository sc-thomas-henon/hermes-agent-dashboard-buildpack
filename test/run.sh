#!/usr/bin/env bash
set -e
set -o pipefail

BP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/cache" "$TMP/env"
# Exercise secret config materialization and confirm it overrides build-time config generation.
source "$BP_DIR/lib/common.sh"
source "$BP_DIR/lib/python.sh"
source "$BP_DIR/lib/config.sh"
CACHE_DIR="$TMP/cache"
ENV_DIR="$TMP/env"
secret_home="$TMP/secret-home"
secret_config=$'model:\n  default: secret-model\n  provider: openai-api\n'
HERMES_HOME="$secret_home" HERMES_CONFIG_YAML="$secret_config" bp_write_runtime_config >/dev/null
test "$(stat -c '%a' "$secret_home/config.yaml")" = 600
printf '%s\n' "$secret_config" > "$TMP/expected-config.yaml"
cmp -s "$TMP/expected-config.yaml" "$secret_home/config.yaml"
saved_secret_config="$secret_config"
unset secret_config
BUILD_DIR="$TMP/custom-build"
mkdir -p "$BUILD_DIR"
cp "$BP_DIR/test/fixture-app/hermes-config.yaml.example" "$BUILD_DIR/hermes-config.yaml"
bp_write_hermes_config "$BUILD_DIR"
grep -q '^platforms:$' "$BUILD_DIR/.hermes/config.yaml"
if grep -q 'hermes-live' "$BUILD_DIR/.hermes/config.yaml"; then
  echo "FAIL: app config override was not used"
  exit 1
fi
if [ -n "${VENV_DIR:-}" ] && [ -x "$VENV_DIR/bin/python" ]; then
  BUILD_DIR="$TMP/overlay-build"
  mkdir -p "$BUILD_DIR"
  printf 'openai' > "$ENV_DIR/HERMES_STT_PROVIDER"
  printf 'French' > "$ENV_DIR/HERMES_STT_LANGUAGE"
  HERMES_CONFIG_YAML="$saved_secret_config" bp_write_hermes_config "$BUILD_DIR"
  test ! -e "$BUILD_DIR/.hermes/config.yaml"
  test ! -e "$BUILD_DIR/.hermes/config.yaml.generated"
  unset HERMES_CONFIG_YAML
  cp "$BP_DIR/test/fixture-app/hermes-config.yaml.example" "$BUILD_DIR/hermes-config.yaml"
  bp_write_hermes_config "$BUILD_DIR"
  "$VENV_DIR/bin/python" -c 'import sys; from ruamel.yaml import YAML; d=YAML(typ="safe").load(open(sys.argv[1])); assert d["stt"]["provider"] == "openai" and d["stt"]["language"] == "French"' "$BUILD_DIR/.hermes/config.yaml"
fi

echo "== profile is no longer cloned at build time =="
PROFILE_BUILD="$TMP/profile-build"
PROFILE_REPO="$TMP/my-hermes"
PROFILE_ENV="$TMP/profile-env"
mkdir -p "$PROFILE_BUILD" "$PROFILE_REPO/skills/tech-digest" "$PROFILE_REPO/.hermes-state" "$PROFILE_ENV"
printf 'name: tech-digest\nversion: 0.1.0\n' > "$PROFILE_REPO/distribution.yaml"
printf 'model:\n  provider: openrouter\n' > "$PROFILE_REPO/config.yaml"
printf '# from remote profile repo\n' > "$PROFILE_REPO/SOUL.md"
printf 'skill: digest\n' > "$PROFILE_REPO/skills/tech-digest/SKILL.md"
printf 'hidden secret\n' > "$PROFILE_REPO/skills/tech-digest/.env"
printf 'hidden secret\n' > "$PROFILE_REPO/.env"
printf '{"token":"hidden"}\n' > "$PROFILE_REPO/auth.json"
git -C "$PROFILE_REPO" init -q -b main
git -C "$PROFILE_REPO" add -A
git -C "$PROFILE_REPO" -c user.name=BuildpackTest -c user.email=buildpack-test@example.invalid commit -qm 'fixture profile'
printf 'tech-digest\n' > "$PROFILE_ENV/HERMES_PROFILE_NAME"
printf '%s\n' "$PROFILE_REPO" > "$PROFILE_ENV/HERMES_PROFILE_REPO"
printf 'main\n' > "$PROFILE_ENV/HERMES_PROFILE_REF"
ENV_DIR="$PROFILE_ENV"
source "$BP_DIR/lib/profile.sh"
# The build only resolves the identity; nothing is cloned into the app.
BP_TEST_ALLOW_LOCAL_PROFILE_REPO=1 bp_resolve_profile_env "$PROFILE_BUILD"
test ! -e "$PROFILE_BUILD/.hermes/profiles/tech-digest"
test ! -e "$PROFILE_BUILD/.hermes-profile-source"
grep -qx 'export HERMES_PROFILE_NAME=tech-digest' "$PROFILE_BUILD/.profile.d/001_hermes_profile_env.sh"
grep -qx 'export HERMES_PROFILE_REF=main' "$PROFILE_BUILD/.profile.d/001_hermes_profile_env.sh"
bp_write_profile_selector "$PROFILE_BUILD"
test -f "$PROFILE_BUILD/.profile.d/000_hermes_profile.sh"

echo "== runtime fetch materializes the profile home =="
# 1) A local path is refused: the runtime fetcher only accepts GitHub URLs.
if ( export HERMES_PROFILE_NAME=tech-digest HERMES_PROFILE_REPO="$PROFILE_REPO" \
          HERMES_PROFILE_REF=main; unset HERMES_HOME
     . "$PROFILE_BUILD/.profile.d/000_hermes_profile.sh" ) 2>/dev/null; then
  echo "FAIL: a non-GitHub profile repo must be refused at runtime"
  exit 1
fi

# 2) The build-only credential never survives the boot.
if ( export HERMES_PROFILE_NAME=tech-digest HERMES_PROFILE_REPO="$PROFILE_REPO" \
          HERMES_PROFILE_REF=main HERMES_PROFILE_GITHUB_TOKEN=test-only-secret
     unset HERMES_HOME
     . "$PROFILE_BUILD/.profile.d/000_hermes_profile.sh"
     test -n "${HERMES_PROFILE_GITHUB_TOKEN:-}" ) 2>/dev/null; then
  echo "FAIL: HERMES_PROFILE_GITHUB_TOKEN leaked into the runtime environment"
  exit 1
fi

# 3) The real clone path, against a local repository (github.com is unreachable
#    here): only the URL guard is bypassed, not the fetch itself.
(
  export HERMES_PROFILE_NAME=tech-digest HERMES_PROFILE_REPO="$PROFILE_REPO" \
         HERMES_PROFILE_REF=main
  export HERMES_HOME="$TMP/runtime-home/profiles/tech-digest"
  # Load only the function: the auto-run block at the end of profile-env.sh is
  # replaced by an explicit call after the URL guard is relaxed.
  set +u
  eval "$(sed '/^_unset_profile_build_credential$/,$d' "$BP_DIR/lib/profile-env.sh")"
  set -u
  _hermes_profile_repo_network() { return 0; }
  bp_fetch_profile_home
  test -f "$HERMES_HOME/distribution.yaml"
  grep -q 'from remote profile repo' "$HERMES_HOME/SOUL.md"
  test -f "$HERMES_HOME/skills/tech-digest/SKILL.md"
  test ! -e "$HERMES_HOME/.env"
  test ! -e "$HERMES_HOME/auth.json"
  test ! -e "${HERMES_HOME}.staging"
)
echo "OK"

echo "== profile runtime config and shell checks =="
for f in "$BP_DIR"/bin/detect "$BP_DIR"/bin/compile "$BP_DIR"/bin/release \
         "$BP_DIR"/lib/*.sh "$BP_DIR"/conf/*.sh "$BP_DIR"/test/run.sh; do
  bash -n "$f"
done
echo "OK"

echo "== detect on app archive fixture (expect match) =="
mkdir -p "$TMP/app-source/bin" "$TMP/app-source/conf" "$TMP/app-source/lib"
cp "$BP_DIR/bin/"* "$TMP/app-source/bin/"
cp "$BP_DIR/conf/versions.sh" "$TMP/app-source/conf/"
cp "$BP_DIR/lib/python.sh" "$TMP/app-source/lib/"
cp "$BP_DIR/test/fixture-app/requirements.txt" "$TMP/app-source/requirements.txt"
"$BP_DIR/bin/detect" "$TMP/app-source" | grep -qx 'Hermes Agent (Python)'
echo "OK"

echo "== detect on fixture app (expect match) =="
"$BP_DIR/bin/detect" "$BP_DIR/test/fixture-app"
echo "OK"

echo "== detect on empty app (expect exit 1) =="
mkdir -p "$TMP/empty-app"
if "$BP_DIR/bin/detect" "$TMP/empty-app"; then
  echo "FAIL: detect should have exited 1"
  exit 1
fi
echo "OK"

echo "== release YAML =="
cp -r "$BP_DIR/test/fixture-app" "$TMP/build"
"$BP_DIR/bin/release" "$TMP/build" | tee "$TMP/release.yaml"
grep -q "^default_process_types:" "$TMP/release.yaml"
grep -q "web: hermes dashboard --isolated" "$TMP/release.yaml"
echo "OK"

if [ "${1:-}" = "--compile" ]; then
  echo "== compile fixture app (needs root + network) =="
  "$BP_DIR/bin/compile" "$TMP/build" "$TMP/cache" "$TMP/env"
  "$TMP/build/.venv/bin/hermes" --version
  test -d "$TMP/build/hermes-src"
  test -f "$TMP/build/.profile.d/hermes.sh"
  echo "OK"
else
  echo "== compile skipped (pass --compile to run it, e.g. inside scalingo/scalingo-26) =="
fi

echo "ALL TESTS PASSED"
