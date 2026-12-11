#!/usr/bin/env bash
# Builds the levels from tools/levels and reimports. The art, the sound, the SpriteFrames, the TileSet and the sound bank
# are authored files now (edit them in the editor or an image editor); this script never writes them. The old text
# generators live in tools/art/legacy/ and are no longer the source. Stops at the first step that reports an error.
# A level scene edited in the Godot editor is kept; `tools/build.sh --force-levels` rebuilds the levels from their maps.
set -euo pipefail
source "$(dirname "$0")/godot.sh"
cd "$ROOT"
step() {
  local name="$1"; shift
  if ! "$GODOT" --headless --fixed-fps 60 --path . "$@" > "tmp/build-$name.log" 2>&1 \
      || grep -qE 'SCRIPT ERROR|^ERROR' "tmp/build-$name.log"; then
    echo "build: $name failed, see tmp/build-$name.log" >&2
    grep -m 5 -E 'SCRIPT ERROR|ERROR' "tmp/build-$name.log" >&2 || true
    exit 1
  fi
  grep -E '^(build_levels):' "tmp/build-$name.log" || true
}
level_args=()
[[ "${1:-}" == "--force-levels" ]] && level_args=(-- --force)
step levels --script res://tools/build/build_levels.gd "${level_args[@]}"
step import --import
echo "build: done"
