# Legacy art generators

These text maps and scripts once generated the art, sound, SpriteFrames, TileSet and sound bank. They are no longer the
source: the files in `art/`, `audio/`, `game/**/*_frames.tres`, the tile set and the sound bank are authored, edited in the
Godot editor or an image editor, and `tools/build.sh` never writes them. Running a generator here overwrites those files, so
use it only to read how the first versions were made.
