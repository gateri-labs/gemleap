# The art and how it is made

We drew all the art ourselves. No outside assets are used.

The PNGs in `art/` are the source files. Edit them in any image editor. They were first drawn by a Godot script from
text maps. We kept that script in `tools/art/legacy/` for reference. It isn't part of the build, and running it
overwrites `art/`. The format notes below describe those text maps and the palette.

It is a plain Godot `--script` using `Image`, because a pixel-art pipeline that needs Pillow or Aseprite is one more
thing to install, and Godot is already here.

## The palette

Sixteen colours. Each has the one character the maps use for it.

| Char | Hex | Name | Used for |
|---|---|---|---|
| `k` | `#1b1a26` | ink | outlines, text shadow |
| `v` | `#3d2c45` | plum | shadows, panel fill |
| `r` | `#a8344a` | berry | scarf, flag, mushroom |
| `o` | `#e0703c` | ember | scarf highlight, flag |
| `y` | `#f5c45e` | sun | plank tops, goal core, menu highlight |
| `c` | `#fbf2d6` | cream | face, clouds, sparkles, text |
| `e` | `#6e4430` | earth | soil |
| `u` | `#b07a4a` | clay | soil specks, planks |
| `g` | `#3f8f4a` | leaf | grass, bushes |
| `l` | `#8fcf5a` | lime | grass tips |
| `t` | `#2a5a5c` | pine | near hills and trees |
| `b` | `#3a6fb0` | river | the player's hood |
| `s` | `#7cc4e8` | sky | upper sky, hood highlight |
| `a` | `#c9eaf2` | mist | lower sky, spike shine |
| `m` | `#6b6f8a` | slate | far mountains, stone, poles |
| `p` | `#c55fa8` | orchid | gems, slimes |

`.` is transparent and `#` is font ink (white, tinted by the UI theme).

## The source format

The generator read the files in `tools/art/legacy/src/` in name order. The text maps and `palette.txt` are no longer in the tree. To see them, check out the commit before `5ce8e29`. A line starting with `//` is a comment.

| Command | What it does |
|---|---|
| `map NAME` then rows | A pixel map, one character per pixel, ended by a blank line |
| `frame NAME SRC ops...` | A new map from `SRC` (a map, or `canvas:WxH` for an empty one). Ops: `+PART@X,Y` draws a map on top, `swap:AB,CD` recolours A to B and C to D, `flip` mirrors, `shift:DX,DY` moves |
| `terrain16 PREFIX FILL TOP LEFT RIGHT BOTTOM` | Sixteen ground tiles, one per set of neighbours, drawing an edge wherever a neighbour is missing |
| `sky NAME W H C:ROWS,...` | Colour bands blended with ordered dither over 36 rows, a gradual step and not a stripe |
| `ridge NAME W H SEED BASE AMP BODY CAP [PART COUNT]` | A hill line that tiles across its width, with optional trees on top |
| `glyphs W H` ... `end` | Font glyphs, each a `[C]` header and H rows |
| `sheet PATH CELL_W CELL_H COLUMNS NAMES...` | Writes a PNG grid of maps |
| `fontsheet PATH CELL_W CELL_H COLUMNS RANGES...` | Writes the font sheet. `97-122>65` draws lowercase with the capitals |

Two small ideas keep the maps short. The player's body and legs are separate maps, so the run cycle only redraws the
legs. Animations that change colour (the goal portal's turning rings) are `swap` frames of one map.

## From PNGs to the game

`tools/art/legacy/build_resources.gd` first cut the sheets into `SpriteFrames` (player, slime, gem, checkpoint, goal) and builds
`game/level/tileset.tres`: one atlas with a terrain set (Ground and Platform, matching sides) so the tile layer picks
edge tiles by itself, plus five decoration tiles. The font is imported by Godot's own image font importer
(`art/font.png.import`), and `game/ui/theme.tres` uses it with nine-patch boxes from `art/ui_*.png`.
