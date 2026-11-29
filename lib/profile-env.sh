# Runtime profile fetcher, copied into .profile.d only when a profile is
# configured. The profile repository is cloned HERE, at container startup,
# instead of during the build: editing the profile (config.yaml, SOUL.md,
# skills/, plugins/) no longer changes the buildpack or the app source, so
# Scalingo keeps reusing its build cache and rebuilds stay fast.
#
# Trade-offs, on purpose:
#   - startup performs one shallow git clone (a few hundred ms from GitHub);
#   - the container filesystem is ephemeral on Scalingo, so the clone is redone
#     on every boot — nothing is persisted between boots;
#   - a bad ref or an unreachable GitHub fails the boot, not the build.
#
# Variables (exported by .profile.d/001_hermes_profile_env.sh, or already set in
# the environment): HERMES_PROFILE_NAME, HERMES_PROFILE_REPO, HERMES_PROFILE_REF.
# The process refuses to start if the fetch fails, rather than booting an agent
# with no profile.

_unset_profile_build_credential() {
  # Build-only credential: never reaches the running process.
  unset HERMES_PROFILE_GITHUB_TOKEN
}

_hermes_profile_repo_network() {
  case "${HERMES_PROFILE_REPO:-}" in
    https://github.com/*) return 0 ;;
    *) return 1 ;;
  esac
}

# bp_fetch_profile_home — clone the distribution into $HERMES_HOME.
bp_fetch_profile_home() {
  local name="${HERMES_PROFILE_NAME:-}"
  local repo="${HERMES_PROFILE_REPO:-}"
  local ref="${HERMES_PROFILE_REF:-main}"
  local target="${HERMES_HOME:-/app/.hermes/profiles/${name}}"
  local stage manifest_name file dir child skill_name

  [ -n "$name" ] || return 0

  if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    echo "Invalid HERMES_PROFILE_NAME: use letters, digits, hyphens, and underscores" >&2
    return 1
  fi
  if [ -z "$repo" ]; then
    echo "HERMES_PROFILE_NAME is set but HERMES_PROFILE_REPO is missing" >&2
    return 1
  fi
  if ! _hermes_profile_repo_network; then
    echo "HERMES_PROFILE_REPO must be an https://github.com URL when the profile is fetched at runtime" >&2
    return 1
  fi

  stage="${target}.staging"
  rm -rf "$stage"
  mkdir -p "$stage"

  if ! GIT_TERMINAL_PROMPT=0 git clone --quiet --depth 1 --branch "$ref" \
      "$repo" "$stage" >/dev/null 2>&1; then
    echo "Could not fetch Hermes profile repository ${repo}@${ref}" >&2
    rm -rf "$stage"
    return 1
  fi

  if [ ! -f "${stage}/distribution.yaml" ]; then
    echo "Profile repository is missing distribution.yaml" >&2
    rm -rf "$stage"
    return 1
  fi
  manifest_name="$(sed -n 's/^name:[[:space:]]*//p' "${stage}/distribution.yaml" \
    | sed -n '1p' | tr -d "\"'" | tr -d '[:space:]')"
  if [ "$manifest_name" != "$name" ]; then
    echo "HERMES_PROFILE_NAME '${name}' does not match distribution name '${manifest_name}'" >&2
    rm -rf "$stage"
    return 1
  fi

  # Keep only distribution-owned files. Credential stores and runtime state are
  # excluded even when an author accidentally committed them inside a skill.
  rm -rf "$target"
  mkdir -p "$target"
  for file in distribution.yaml config.yaml SOUL.md mcp.json; do
    [ -f "${stage}/${file}" ] && cp -f "${stage}/${file}" "${target}/${file}"
  done
  for dir in skills plugins; do
    [ -d "${stage}/${dir}" ] || continue
    mkdir -p "${target}/${dir}"
    for child in "${stage}/${dir}"/*; do
      [ -e "$child" ] || continue
      skill_name="${child##*/}"
      case "$skill_name" in .* ) continue ;; esac
      [ -d "$child" ] || continue
      mkdir -p "${target}/${dir}/${skill_name}"
      tar -C "$child" \
        --exclude=.env --exclude='*/.env' --exclude='**/.env' \
        --exclude=.envrc --exclude='*/.envrc' --exclude='**/.envrc' \
        --exclude=auth.json --exclude='*/auth.json' --exclude='**/auth.json' \
        --exclude='auth.json.*' --exclude='*/auth.json.*' --exclude='**/auth.json.*' \
        --exclude='*.env.bak*' --exclude='*/.ssh' --exclude='**/.ssh' \
        --exclude='*/.aws' --exclude='**/.aws' --exclude='*/.gnupg' --exclude='**/.gnupg' \
        --exclude='*/.kube' --exclude='**/.kube' --exclude='*/.docker' --exclude='**/.docker' \
        --exclude='*/.azure' --exclude='**/.azure' --exclude='*/.config/gh' --exclude='**/.config/gh' \
        --exclude='*/.config/gcloud' --exclude='**/.config/gcloud' \
        --exclude='*/mcp-tokens' --exclude='**/mcp-tokens' --exclude='*/vault' --exclude='**/vault' \
        --exclude='*/proxy' --exclude='**/proxy' --exclude='*/chrome-debug' --exclude='**/chrome-debug' \
        --exclude='*/honcho.json' --exclude='**/honcho.json' --exclude='*/mem0.json' --exclude='**/mem0.json' \
        --exclude='*/teams_pipeline_store.json' --exclude='**/teams_pipeline_store.json' \
        --exclude='*/sessions' --exclude='**/sessions' --exclude='*/memories' --exclude='**/memories' \
        --exclude='*/logs' --exclude='**/logs' --exclude='*/workspace' --exclude='**/workspace' \
        --exclude='*/state.db*' --exclude='**/state.db*' --exclude='*/plans' --exclude='**/plans' \
        --exclude='*/home' --exclude='**/home' \
        -cf - . | tar -C "${target}/${dir}/${skill_name}" -xf -
    done
  done
  rm -rf "$stage"
  echo "-----> Fetched Hermes profile '${name}' from ${repo}@${ref}"
  return 0
}

_unset_profile_build_credential
if [ -n "${HERMES_PROFILE_NAME:-}" ]; then
  export HERMES_HOME="${HERMES_HOME:-/app/.hermes/profiles/${HERMES_PROFILE_NAME}}"
  bp_fetch_profile_home || exit 1
fi
