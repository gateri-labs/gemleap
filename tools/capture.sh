#!/usr/bin/env bash
# Screenshots of the title and of each level, rendered with OpenGL on an invisible virtual display (Xvfb), into
# tmp/captures/. Needs xvfb-run (Debian/Ubuntu package xvfb).
set -euo pipefail
source "$(dirname "$0")/godot.sh"
cd "$ROOT"
# stdin closed: xvfb-run probes the terminal and can stop a backgrounded job otherwise.
xvfb-run -a -s "-screen 0 1280x720x24" "$GODOT" --rendering-driver opengl3 --fixed-fps 60 --path . \
  --script res://tools/capture/capture.gd < /dev/null > tmp/capture.log 2>&1
grep -E '^capture:' tmp/capture.log
if grep -qE 'SCRIPT ERROR' tmp/capture.log; then
  grep -m 5 'SCRIPT ERROR' tmp/capture.log >&2
  exit 1
fi
