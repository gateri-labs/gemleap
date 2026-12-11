#!/usr/bin/env bash
# The canonical-resave gate: every tracked .tscn and .tres outside addons/ loads and saves back as the same text.
# `tests/resave.sh --write` resaves in place instead (commit that alone as "editor resave, no content change").
# Needs the project imported once. Exit 0 only when every file is already what the engine would write.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
rm -rf tmp/resave
mapfile -t files < <(git ls-files '*.tscn' '*.tres' | grep -v '^addons/' | grep -v '^tools/lint/' | sed 's#^#res://#')
"$GODOT" --headless --fixed-fps 60 --path . --script res://tests/canonical_resave.gd -- "${files[@]}" "$@"
