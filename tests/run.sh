#!/usr/bin/env bash
# Runs the headless tests. Passes extra arguments through (for example --probe=2 to tune a level's route).
# Exits 0 only when the runner finished and every check passed; a script that fails to compile counts as a failure.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
"$GODOT" --headless --fixed-fps 60 --path . --import > tmp/test-import.log 2>&1
status=0
"$GODOT" --headless --fixed-fps 60 --path . --script res://tests/run.gd -- "$@" > tmp/tests.log 2>&1 || status=$?
grep -E '^(PASS|FAIL|      |tests:|probe:|tick .*died)' tmp/tests.log || true
if grep -qE 'SCRIPT ERROR|Parse Error' tmp/tests.log; then
  echo "tests: script errors, see tmp/tests.log" >&2
  grep -m 5 -E 'SCRIPT ERROR|Parse Error' tmp/tests.log >&2
  exit 1
fi
if grep -qE 'ObjectDB instances were leaked at exit|resources still in use at exit' tmp/tests.log; then
  echo "tests: objects or resources leaked at exit, see tmp/tests.log" >&2
  grep -m 5 -E 'leaked at exit|still in use at exit' tmp/tests.log >&2
  exit 1
fi
if [[ $status -eq 0 && "$*" != *--probe=* ]] && ! grep -qE '^tests: [0-9]+ check\(s\), 0 failure\(s\)$' tmp/tests.log; then
  echo "tests: the runner stopped before its summary" >&2
  exit 1
fi
# The window's close button must quit as cleanly as the title's Quit button. The control quits the engine directly and
# must leak, so a clean close request means something.
if [[ $status -eq 0 && "$*" != *--probe=* ]]; then
  "$GODOT" --headless --fixed-fps 60 --path . --script res://tests/close_request.gd > tmp/close-request.log 2>&1 || status=$?
  if [[ $status -ne 0 ]] || grep -qE 'SCRIPT ERROR|leaked at exit|still in use at exit|close request did not' tmp/close-request.log; then
    echo "tests: a window close request did not quit cleanly, see tmp/close-request.log" >&2
    exit 1
  fi
  "$GODOT" --headless --fixed-fps 60 --path . --script res://tests/close_request.gd -- --control > tmp/close-request-control.log 2>&1 || true
  if ! grep -qE 'leaked at exit|still in use at exit' tmp/close-request-control.log; then
    echo "tests: the close-request control no longer leaks; the leak check is blind, see tmp/close-request-control.log" >&2
    exit 1
  fi
  echo "PASS  a window close request quits without leaks (the plain-quit control leaks)"
fi
exit $status
