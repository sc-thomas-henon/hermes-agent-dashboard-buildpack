# bp_stage_hermes_profile BUILD_DIR — fetch and stage a remote profile distribution.
bp_stage_hermes_profile() {
  local build_dir="${1:?usage: bp_stage_hermes_profile <build_dir>}"
  local profile_name repo_url profile_ref profile_token source_dir manifest manifest_name
  local profile_home file dir askpass clone_status restore_xtrace

  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0
  if [[ ! "$profile_name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    error "HERMES_PROFILE_NAME must contain only letters, digits, hyphens, and underscores"
  fi

  repo_url="$(bp_env HERMES_PROFILE_REPO "")"
  [ -n "$repo_url" ] || error "HERMES_PROFILE_NAME is set but HERMES_PROFILE_REPO is missing"
  profile_ref="$(bp_env HERMES_PROFILE_REF "main")"
  [[ "$profile_ref" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || error "HERMES_PROFILE_REF contains unsupported characters"
  profile_token="$(bp_env HERMES_PROFILE_GITHUB_TOKEN "")"
  case "$repo_url" in
    https://github.com/*) ;;
    /*|./*|../*)
      [ -z "$profile_token" ] || error "Do not supply a GitHub token for a local profile repository"
      ;;
    *) error "HERMES_PROFILE_REPO must be an https://github.com URL or a local path" ;;
  esac

  source_dir="${build_dir}/.hermes-profile-source"
  rm -rf "$source_dir"
  if [ -n "$profile_token" ]; then
    case "$repo_url" in
      https://github.com/*) ;;
      *) error "HERMES_PROFILE_GITHUB_TOKEN is supported only for github.com repositories" ;;
    esac
    askpass="${build_dir}/.hermes-profile-askpass"
    cat > "$askpass" <<'ASKPASS_EOF'
#!/usr/bin/env sh
case "$1" in
  *Username*) printf '%s\n' 'x-access-token' ;;
  *Password*) printf '%s\n' "${HERMES_PROFILE_GITHUB_TOKEN:?}" ;;
  *) exit 1 ;;
esac
ASKPASS_EOF
    chmod 700 "$askpass"
    restore_xtrace=0
    case "$-" in *x*) restore_xtrace=1; set +x ;; esac
    if HERMES_PROFILE_GITHUB_TOKEN="$profile_token" GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0 \
      git clone --quiet --depth 1 --branch "$profile_ref" "$repo_url" "$source_dir" >/dev/null 2>&1; then
      clone_status=0
    else
      clone_status=$?
    fi
    rm -f "$askpass"
    if [ "$restore_xtrace" -eq 1 ]; then set -x; fi
    unset profile_token
  else
    clone_status=0
    if ! GIT_TERMINAL_PROMPT=0 git clone --quiet --depth 1 --branch "$profile_ref" "$repo_url" "$source_dir" >/dev/null 2>&1; then
      clone_status=1
    fi
  fi
  [ "$clone_status" = "0" ] || error "Could not fetch Hermes profile repository; check HERMES_PROFILE_REPO, HERMES_PROFILE_REF, and the read-only GitHub token"

  manifest="${source_dir}/distribution.yaml"
  [ -f "$manifest" ] || error "Profile repository is missing distribution.yaml"
  manifest_name="$(sed -n 's/^name:[[:space:]]*//p' "$manifest" | sed -n '1p' | tr -d "\"'" | tr -d '[:space:]')"
  [ "$manifest_name" = "$profile_name" ] || error "HERMES_PROFILE_NAME '${profile_name}' does not match distribution name '${manifest_name}'"

  profile_home="${build_dir}/.hermes/profiles/${profile_name}"
  rm -rf "$profile_home"
  mkdir -p "$profile_home"
  for file in distribution.yaml config.yaml SOUL.md mcp.json; do
    [ -f "${source_dir}/${file}" ] && cp -f "${source_dir}/${file}" "${profile_home}/${file}"
  done

  # Copy only distribution-owned directories. Exclude credential stores and
  # runtime state even if an author accidentally committed them inside a skill.
  local excludes=(
    --exclude=.env --exclude='*/.env' --exclude='**/.env'
    --exclude=.envrc --exclude='*/.envrc' --exclude='**/.envrc'
    --exclude=auth.json --exclude='*/auth.json' --exclude='**/auth.json'
    --exclude='auth.json.*' --exclude='*/auth.json.*' --exclude='**/auth.json.*'
    --exclude='*.env.bak*' --exclude='*/.ssh' --exclude='**/.ssh'
    --exclude='*/.aws' --exclude='**/.aws' --exclude='*/.gnupg' --exclude='**/.gnupg'
    --exclude='*/.kube' --exclude='**/.kube' --exclude='*/.docker' --exclude='**/.docker'
    --exclude='*/.azure' --exclude='**/.azure' --exclude='*/.config/gh' --exclude='**/.config/gh'
    --exclude='*/.config/gcloud' --exclude='**/.config/gcloud'
    --exclude='*/mcp-tokens' --exclude='**/mcp-tokens' --exclude='*/vault' --exclude='**/vault'
    --exclude='*/proxy' --exclude='**/proxy' --exclude='*/chrome-debug' --exclude='**/chrome-debug'
    --exclude='*/honcho.json' --exclude='**/honcho.json' --exclude='*/mem0.json' --exclude='**/mem0.json'
    --exclude='*/teams_pipeline_store.json' --exclude='**/teams_pipeline_store.json'
    --exclude='*/sessions' --exclude='**/sessions' --exclude='*/memories' --exclude='**/memories'
    --exclude='*/logs' --exclude='**/logs' --exclude='*/workspace' --exclude='**/workspace'
    --exclude='*/state.db*' --exclude='**/state.db*' --exclude='*/plans' --exclude='**/plans'
    --exclude='*/home' --exclude='**/home'
  )
  for dir in skills plugins; do
    [ -d "${source_dir}/${dir}" ] || continue
    mkdir -p "${profile_home}/${dir}"
    local child name
    for child in "${source_dir}/${dir}"/*; do
      [ -e "$child" ] || continue
      name="${child##*/}"
      case "$name" in .* ) continue ;; esac
      [ -d "$child" ] || continue
      mkdir -p "${profile_home}/${dir}/${name}"
      tar -C "$child" "${excludes[@]}" -cf - . | tar -C "${profile_home}/${dir}/${name}" -xf -
    done
  done

  # Shipped cron jobs are intentionally not enabled by the buildpack feature.
  rm -rf "$source_dir"
  status "Staged Hermes profile '${profile_name}' from ${repo_url}@${profile_ref}"
}

# bp_write_profile_selector BUILD_DIR — select the staged profile at runtime.
bp_write_profile_selector() {
  local build_dir="${1:?usage: bp_write_profile_selector <build_dir>}"
  local profile_name
  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0

  local selector="${build_dir}/.hermes/profiles/${profile_name}/distribution.yaml"
  [ -f "$selector" ] || error "Hermes profile '${profile_name}' was not staged before runtime setup"
  mkdir -p "${build_dir}/.profile.d"
  cp "$BP_DIR/lib/profile-env.sh" "${build_dir}/.profile.d/000_hermes_profile.sh"
}
