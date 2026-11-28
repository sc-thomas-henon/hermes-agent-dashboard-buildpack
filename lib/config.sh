# `HERMES_CONFIG_YAML` is a secret app config var containing the full config.
# Materialize it only at container startup with restrictive permissions.
bp_write_runtime_config() {
  if [ -n "${HERMES_CONFIG_YAML:-}" ]; then
    local hermes_home="${HERMES_HOME:-/app/.hermes}"
    local old_umask
    old_umask="$(umask)"
    umask 077
    mkdir -p "$hermes_home"
    printf '%s\n' "$HERMES_CONFIG_YAML" > "$hermes_home/config.yaml"
    chmod 600 "$hermes_home/config.yaml"
    umask "$old_umask"
  fi
}
