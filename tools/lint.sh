#!/usr/bin/env bash
# Lints this project with Gateri Lint (gateri-godot-lint). The lint runs from its own
# checkout, set by GATERI_LINT (default: a gateri-godot-lint folder beside this repository), and reads this project
# as text. The config lives in tools/lint/, which Godot ignores (.gdignore) because its script is the lint's, not ours.
# Extra arguments go to the lint, for example --refresh to rewrite the ratchet baseline.
set -euo pipefail
source "$(dirname "$0")/godot.sh"
LINT="${GATERI_LINT:-$ROOT/../gateri-godot-lint}"
if [[ ! -f "$LINT/addons/gateri_lint/cli.gd" ]]; then
  echo "Gateri Lint not found at $LINT; set GATERI_LINT to its checkout" >&2
  exit 2
fi
# The lint's own project needs its class cache before its scripts resolve.
"$GODOT" --headless --fixed-fps 60 --path "$LINT" --import > "$ROOT/tmp/lint-import.log" 2>&1
exec "$GODOT" --headless --fixed-fps 60 --path "$LINT" --script res://addons/gateri_lint/cli.gd -- \
  --config="$ROOT/tools/lint/lint.tres" --root="$ROOT" "$@"
