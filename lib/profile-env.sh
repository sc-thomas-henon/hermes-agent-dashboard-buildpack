# Runtime profile selector, copied into .profile.d only when a profile is staged.
# The build-only GitHub credential must never reach the running agent process.
unset HERMES_PROFILE_GITHUB_TOKEN
if [ -n "${HERMES_PROFILE_NAME:-}" ]; then
  if [[ ! "$HERMES_PROFILE_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]]; then
    echo "Invalid HERMES_PROFILE_NAME: use letters, digits, hyphens, and underscores" >&2
    exit 1
  fi
  export HERMES_HOME="${HERMES_HOME:-/app/.hermes/profiles/${HERMES_PROFILE_NAME}}"
fi
