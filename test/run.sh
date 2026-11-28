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
grep -q "web: hermes dashboard" "$TMP/release.yaml"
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
