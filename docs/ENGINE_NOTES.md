# Engine notes

Engine behaviour that decided something in this project, with where it was found. Checked against Godot 4.7.2-stable
(commit ed1daf0bf). Line numbers refer to that source.

## CharacterBody2D keeps its floor contact between calls

`move_and_slide()` copies `on_floor` into `was_on_floor` before it moves (scene/2d/physics/character_body_2d.cpp:77)
and uses it for floor snapping (`_snap_on_floor`, line 378) and for `floor_block_on_wall` (line 189). Nothing sets
`on_floor` from a script. A body restored from a snapshot would carry the floor contact of wherever it was before.

What we do: `game/level/body_restore.gd` runs one `move_and_slide()` in floating mode (which never sets `on_floor`) to
clear it, then `apply_floor_snap()` to set it again when the snapshot says the body was grounded, and puts the position
back after each step.

## Contacts are resolved in broadphase order, and that order has a history

`GodotSpace2D::test_body_motion` pushes a body out of the shapes it overlaps one contact at a time, and each contact's
depth is measured after the previous ones moved the body (modules/godot_physics_2d/godot_space_2d.cpp:705-718). The
contacts come in the order the broadphase finds the shapes. The broadphase is a BVH that reinserts one item every
physics step (core/math/bvh_public.inc:371, `incremental_optimize`), so its order depends on how many steps have run
and what moved, not on the game state.

How we found it: rewinding a finished level to tick 300 and replaying the same inputs drifted a slime by 0.0003 px at
tick 388, where it crossed the seam between two of the tile layer's collision pieces (the tile layer merges collision
per physics quadrant and cuts it into convex pieces, scene/2d/tile_map_layer.cpp:850-940).

What we do: the tile layer's collision is off, and `game/level/terrain_body.gd` builds the ground as one
`ConcavePolygonShape2D`. Contacts inside one concave shape come from that shape's own lookup, which is fixed when the
shape is built. Each one-way platform run is one shape, and the level builder refuses a platform that touches the
ground, so a body never rests on two shapes at once.

## Inherited scenes cannot be made from a script

The editor marks a new scene as inheriting another with `Node.set_scene_inherited_state`, which is not exposed to
scripts (editor/editor_node.cpp:4926). Instancing with `GEN_EDIT_STATE_MAIN_INHERITED` alone does not do it. So
`build_levels.gd` copies the template `game/level/level.tscn` for each level instead of inheriting it.

## Image fonts

The image font importer cuts the PNG into `columns` x `rows` cells and gives the characters of `character_ranges` to
the cells in order (editor/import/resource_importer_imagefont.cpp:87-130). With no character margin a glyph is the
whole cell, so our 6x8 cells hold a 5x7 letter plus its pixel of spacing, and lowercase reuses the capitals' cells
because each range needs cells of its own.

## Viewport stretch scales with a nearest filter

With `window/stretch/mode="viewport"` the root viewport is rendered at 320x180 and blitted once to the window rectangle
(scene/main/window.cpp:1414-1425 sets the 320x180 size and the scale to the window). On the Compatibility renderer the
blit sets `GL_TEXTURE_MIN_FILTER` and `GL_TEXTURE_MAG_FILTER` to `GL_NEAREST` (drivers/gles3/rasterizer_gles3.cpp:438-440),
and no project setting changes it. So the upscale never blends pixels. A screen recording once looked soft, but only
because the video codec was lossy. A lossless recording holds about 120 colours. At a fractional scale each game pixel
covers 3 or 4 screen pixels, so an edge can step by one screen pixel as the camera scrolls. `scale_mode="integer"` removes
that and adds black bars.
