# bp_resolve_profile_env BUILD_DIR — resolve the profile identity (name, repo,
# ref) so it can be exported at runtime. Validation happens here, at build time,
# so a malformed name still fails the build instead of the boot.
bp_resolve_profile_env() {
  local build_dir="${1:?usage: bp_resolve_profile_env <build_dir>}"
  local profile_name repo_url profile_ref

  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0
  if [[ ! "$profile_name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    error "HERMES_PROFILE_NAME must contain only letters, digits, hyphens, and underscores"
  fi
  repo_url="$(bp_env HERMES_PROFILE_REPO "")"
  [ -n "$repo_url" ] || error "HERMES_PROFILE_NAME is set but HERMES_PROFILE_REPO is missing"
  profile_ref="$(bp_env HERMES_PROFILE_REF "main")"
  [[ "$profile_ref" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || error "HERMES_PROFILE_REF contains unsupported characters"
  case "$repo_url" in
    https://github.com/*) ;;
    *)
      if [ -z "${BP_TEST_ALLOW_LOCAL_PROFILE_REPO:-}" ]; then
        error "HERMES_PROFILE_REPO must be an https://github.com URL when the profile is fetched at runtime"
      fi
      ;;
  esac
  if [ -n "$(bp_env HERMES_PROFILE_GITHUB_TOKEN "")" ] && [[ ! "$repo_url" =~ ^https://github\.com/ ]]; then
    error "HERMES_PROFILE_GITHUB_TOKEN is supported only for github.com repositories"
  fi

  mkdir -p "${build_dir}/.profile.d"
  {
    printf 'export HERMES_PROFILE_NAME=%q\n' "$profile_name"
    printf 'export HERMES_PROFILE_REPO=%q\n' "$repo_url"
    printf 'export HERMES_PROFILE_REF=%q\n' "$profile_ref"
  } > "${build_dir}/.profile.d/001_hermes_profile_env.sh"
  status "Profile '${profile_name}' will be fetched at runtime from ${repo_url}@${profile_ref}"
}

# bp_write_profile_selector BUILD_DIR — select and fetch the profile at runtime.
bp_write_profile_selector() {
  local build_dir="${1:?usage: bp_write_profile_selector <build_dir>}"
  local profile_name
  profile_name="$(bp_env HERMES_PROFILE_NAME "")"
  [ -n "$profile_name" ] || return 0

  mkdir -p "${build_dir}/.profile.d"
  cp "$BP_DIR/lib/profile-env.sh" "${build_dir}/.profile.d/000_hermes_profile.sh"
  chmod +x "${build_dir}/.profile.d/000_hermes_profile.sh"
}
