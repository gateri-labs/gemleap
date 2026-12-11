#!/usr/bin/env bash
# Films a few seconds of the scripted route with OpenGL on a virtual display and writes docs/media/gemleap.gif.
# Needs xvfb-run and ffmpeg. The raw film and the palette stay in tmp/record/.
set -euo pipefail
source "$(dirname "$0")/godot.sh"
cd "$ROOT"
mkdir -p tmp/record
xvfb-run -a -s "-screen 0 1280x720x24" "$GODOT" --rendering-driver opengl3 --fixed-fps 60 --resolution 640x360 \
  --write-movie tmp/record/play.avi --path . --script res://tools/capture/record.gd < /dev/null > tmp/record/record.log 2>&1
if grep -qE 'SCRIPT ERROR' tmp/record/record.log; then
  grep -m 5 'SCRIPT ERROR' tmp/record/record.log >&2
  exit 1
fi
# Thirty pictures a second at the game's own speed, with one palette for the whole film.
ffmpeg -y -loglevel error -i tmp/record/play.avi -vf "fps=30,scale=320:-1:flags=neighbor,palettegen=stats_mode=full" tmp/record/palette.png
ffmpeg -y -loglevel error -i tmp/record/play.avi -i tmp/record/palette.png \
  -lavfi "fps=30,scale=320:-1:flags=neighbor [x]; [x][1:v] paletteuse=dither=none:diff_mode=rectangle" -loop 0 docs/media/gemleap.gif
ls -l docs/media/gemleap.gif
