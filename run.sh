#!/usr/bin/env bash
# Plays the game. Extra arguments go to Godot (for example --fullscreen).
set -euo pipefail
source "$(dirname "$0")/tools/godot.sh"
cd "$ROOT"
source "$ROOT/tools/import.sh"
exec "$GODOT" --path . "$@"
