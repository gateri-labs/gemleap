#!/usr/bin/env bash
# A take made through the workbench by hand-style input replays exactly after the workbench sat open for 0, 5 and 30 s
# (tests/live_take.gd, one process per idle time), including a stick pushed against a held key. Needs a display: it uses a
# virtual one when xvfb-run exists and none is set. Real time: about two minutes. IDLES="0 5" shortens the run.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
source "$ROOT/tools/import.sh"
mkdir -p tmp
status=0
for idle in ${IDLES:-0 5 30}; do
  run=("$GODOT" --path . --resolution 1280x720 --script res://tests/live_take.gd -- --idle="$idle")
  if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]] && command -v xvfb-run > /dev/null 2>&1; then
    run=(xvfb-run -a -s "-screen 0 1280x800x24" "${run[@]}")
  fi
  log="tmp/live-take-$idle.log"
  code=0
  timeout 300 "${run[@]}" > "$log" 2>&1 || code=$?
  grep -E '^LIVE_TAKE' "$log" || true
  if grep -qE 'SCRIPT ERROR|Parse Error' "$log"; then
    echo "live take: script errors, see $log" >&2
    grep -m 5 -E 'SCRIPT ERROR|Parse Error' "$log" >&2
    exit 1
  fi
  if [[ $code -ne 0 ]] || ! grep -q "^LIVE_TAKE ok idle=$idle " "$log"; then
    echo "live take: idle $idle s did not replay exactly, see $log" >&2
    status=1
  fi
done
exit $status
