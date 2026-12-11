#!/usr/bin/env bash
# Replay to video with the Gateri replay toolkit: records one scenario, renders its tape to a movie in a child engine on a
# software renderer under a virtual display, and checks that the movie is the headless replay.
#   1. the movie holds the frames its frame index counts, and each tick's frame, read from the stamp in the pixels, is the
#      frame the index names (tests/replay_video_decode.py);
#   2. every hash the index holds is the headless replay's, tick for tick (tests/replay_index_check.gd), and the toolkit's
#      judge finds the two telemetry streams the same;
#   3. with the stamp off (`--stamp=off`) the index is the same, and so are the hashes.
# Needs ffmpeg and xvfb-run. Scratch output goes to tmp/replay-video/. Exit 0 only when all of it holds.
set -euo pipefail
source "$(dirname "$0")/../tools/godot.sh"
cd "$ROOT"
for tool in ffmpeg xvfb-run python3; do command -v "$tool" > /dev/null || { echo "replay_video: $tool is missing" >&2; exit 2; }; done
OUT="$ROOT/tmp/replay-video"
rm -rf "$OUT" && mkdir -p "$OUT"
SLUG="${1:-jump_run_collect}"
ENGINE=("$GODOT" --headless --fixed-fps 60 --path .)
CLI=res://addons/gateri_replay/cli/main.gd
fail() { echo "replay_video: $1" >&2; exit 1; }
render() { xvfb-run -a "${ENGINE[@]}" --script "$CLI" -- replay "$OUT/$SLUG/tape.json" "$@" \
  --engine-arg=--display-driver --engine-arg=x11 --engine-arg=--audio-driver --engine-arg=Dummy; }

"${ENGINE[@]}" --import > "$OUT/import-first.log" 2>&1 || true
"${ENGINE[@]}" --import > "$OUT/import.log" 2>&1 || true
"${ENGINE[@]}" --script "$CLI" -- run --scenario="$SLUG" --output="$OUT/$SLUG" > "$OUT/record.log" 2>&1 || fail "recording $SLUG failed"
"${ENGINE[@]}" --script "$CLI" -- replay --replay-tape="$OUT/$SLUG/tape.json" --scenario="$SLUG" --telemetry="$OUT/headless.json.zst" \
  > "$OUT/headless.log" 2>&1 || fail "the headless replay of $SLUG failed"

render --video="$OUT/on.avi" > "$OUT/on.log" 2>&1 || fail "replay --video failed: $(tail -n 3 "$OUT/on.log" | tr '\n' ' ')"
grep -q '^SCENARIO_VIDEO completed' "$OUT/on.log" || fail "no completed line from the video verb"
python3 tests/replay_video_decode.py "$OUT/on.avi" "$OUT/on.index.json" || fail "the movie does not match its index"
"${ENGINE[@]}" --script res://tests/replay_index_check.gd -- "$OUT/on.index.json" "$OUT/headless.json.zst" > "$OUT/column.log" 2>&1 \
  || fail "the index disagrees with the headless replay: $(tail -n 2 "$OUT/column.log" | tr '\n' ' ')"
"${ENGINE[@]}" --script "$CLI" -- judge "$OUT/headless.json.zst" "$OUT/on.telemetry.json.zst" > "$OUT/judge.log" 2>&1 \
  || fail "the judge finds the rendered replay different from the headless one"
grep '^INDEX_COLUMN_CHECK' "$OUT/column.log"

render --video="$OUT/off.avi" --stamp=off > "$OUT/off.log" 2>&1 || fail "replay --video --stamp=off failed"
"${ENGINE[@]}" --script res://tests/replay_index_check.gd -- "$OUT/off.index.json" "$OUT/headless.json.zst" > "$OUT/column-off.log" 2>&1 \
  || fail "with the stamp off the index disagrees with the headless replay"
python3 - "$OUT" <<'PY' || fail "the stamp changed the index"
import json, sys
rows = [json.load(open(f"{sys.argv[1]}/{name}.index.json"))["rows"] for name in ("on", "off")]
assert rows[0] == rows[1], "index rows differ"
PY
echo "replay_video: $SLUG rendered, $(grep -o 'ticks=[0-9]*' "$OUT/on.log" | tail -n 1), frames equal the index, hashes equal the headless replay, stamp off leaves them"
