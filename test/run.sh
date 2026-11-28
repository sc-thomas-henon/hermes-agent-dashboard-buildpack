#!/usr/bin/env bash
set -e
set -o pipefail

BP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/cache" "$TMP/env"
# Exercise the bundled default config and the application override.
source "$BP_DIR/lib/common.sh"
source "$BP_DIR/lib/python.sh"
CACHE_DIR="$TMP/cache"
ENV_DIR="$TMP/env"
BUILD_DIR="$TMP/default-build"
mkdir -p "$BUILD_DIR"
bp_write_hermes_config "$BUILD_DIR"
for expected in 'plugins:' '- hermes-live' 'default: gpt-6-luna' 'provider: openai-api' 'api_mode: codex_responses' 'voice: nova'; do
  grep -Fq -- "$expected" "$BUILD_DIR/.hermes/config.yaml"
done
BUILD_DIR="$TMP/custom-build"
mkdir -p "$BUILD_DIR"
cp "$BP_DIR/test/fixture-app/hermes-config.yaml.example" "$BUILD_DIR/hermes-config.yaml"
bp_write_hermes_config "$BUILD_DIR"
grep -q '^platforms:$' "$BUILD_DIR/.hermes/config.yaml"
if grep -q 'hermes-live' "$BUILD_DIR/.hermes/config.yaml"; then
  echo "FAIL: app config override was not used"
  exit 1
fi
# When a build venv is provided, verify the generated environment overlay merges
# without discarding unrelated config keys or producing duplicate YAML sections.
if [ -n "${VENV_DIR:-}" ] && [ -x "$VENV_DIR/bin/python" ]; then
  BUILD_DIR="$TMP/overlay-build"
  mkdir -p "$BUILD_DIR"
  printf 'openai' > "$ENV_DIR/HERMES_STT_PROVIDER"
  printf 'English' > "$ENV_DIR/HERMES_STT_LANGUAGE"
  bp_write_hermes_config "$BUILD_DIR"
  "$VENV_DIR/bin/python" -c 'import sys; from ruamel.yaml import YAML; d=YAML(typ="safe").load(open(sys.argv[1])); assert d["plugins"]["enabled"] == ["hermes-live"]; assert d["stt"]["provider"] == "openai" and d["stt"]["language"] == "English"; assert d["tts"]["openai"]["voice"] == "nova"' "$BUILD_DIR/.hermes/config.yaml"
  rm "$ENV_DIR/HERMES_STT_PROVIDER" "$ENV_DIR/HERMES_STT_LANGUAGE"
fi

for f in "$BP_DIR"/bin/detect "$BP_DIR"/bin/compile "$BP_DIR"/bin/release \
         "$BP_DIR"/lib/*.sh "$BP_DIR"/conf/*.sh "$BP_DIR"/test/run.sh; do
  bash -n "$f"
done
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
