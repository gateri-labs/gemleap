#!/usr/bin/env bash
# Start-menu smoke (tests/title_smoke.gd): title scene -> press PLAY -> first level runs. Uses a virtual display when
# xvfb-run exists and no DISPLAY is set. Any SCRIPT ERROR or Parse Error in the log fails it.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
# Same import step a player gets from run.sh, so a missing or partial cache fails this smoke the way it fails a player.
source "$ROOT/tools/import.sh"
run=("$GODOT" --path . --script res://tests/title_smoke.gd)
if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]] && command -v xvfb-run > /dev/null 2>&1; then
  run=(xvfb-run -a -s "-screen 0 1280x720x24" "${run[@]}")
fi
status=0
"${run[@]}" > tmp/title-smoke.log 2>&1 || status=$?
grep -E '^title_smoke:' tmp/title-smoke.log || true
if grep -qE 'SCRIPT ERROR|Parse Error' tmp/title-smoke.log; then
  echo "title smoke: script errors, see tmp/title-smoke.log" >&2
  grep -m 5 -E 'SCRIPT ERROR|Parse Error' tmp/title-smoke.log >&2
  exit 1
fi
if [[ $status -eq 0 ]] && ! grep -q '^title_smoke: ok$' tmp/title-smoke.log; then
  echo "title smoke: the script stopped before its verdict" >&2
  exit 1
fi
exit $status
