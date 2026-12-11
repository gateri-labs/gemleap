# Editing Gemleap in the Godot editor

Open the folder in Godot 4.7.2 (`godot --path . --editor`, or the project manager). The first open imports the art and
builds the class cache. The Output panel and Debugger > Errors stay empty, every scene opens in its own tab, and the
Scenarios dock from the replay plugin sits in the bottom panel.

## What you edit where

| To change | Open | Edit |
|---|---|---|
| A level's layout | `game/levels/level_N.tscn` | Paint the `Terrain` layer (Ground and Platform terrains) and the `Decor` layer. Move the `Gem`, `Slime`, `Spikes`, `Checkpoint` and `Goal` instances under `Entities`. Move `Player` to set the start |
| The level's title and random seed | the level's root node | `Title` and `Rng Seed` in the Inspector |
| A slime | a `Slime` instance in a level, or `game/enemy/slime.tscn` | `Speed`, `Rest Ticks Min` and `Max`, `Corpse Ticks`, `Start Direction` |
| How the player moves | `game/player/player_tuning.tres` | Every number, grouped Running, Jumping, Stomp and death |
| The order of the levels | `game/levels/levels.tres` | The `Levels` array |
| The look of the UI | `game/ui/*.tscn` and `game/ui/theme.tres` | Containers and the theme |
| Sounds | `game/audio/sounds.tres` | The sound bank |

The ground's collision is built from the `Terrain` tiles when the level loads. You only need to paint tiles. The
`Ground` shape under `TerrainBody` is a placeholder. Don't let a one-way platform touch the ground.
`game/level/terrain_body.gd` explains why.

## Generated files and the text sources

The art sheets in `art/`, the sounds in `audio/`, the `SpriteFrames` (`game/**/*_frames.tres`), the tile set and the sound
bank are authored files. Edit the sheets in an image editor and the resources in the Godot editor. `tools/build.sh` never
writes them. The old text generators are kept in `tools/art/legacy/` for reference and are no longer the source.

Levels are scenes too. `tools/build.sh` keeps a level scene that
differs from its map (`tools/levels/level_N.txt`), and `tools/build.sh --force-levels` rebuilds the levels from the maps,
which discards editor changes.

## What a first save changes

The editor writes a `uid` into a scene's first line and into each reference when it first saves it. Expect that once per
scene in the diff, with your change next to it. `tests/resave.sh` checks that nothing else moves. It loads and saves
every scene and Resource and compares the text, ignoring those uids. `tests/replay.sh` still passes after any edit that
doesn't change the rules. Moving a platform or a gem changes the level's content hash, and the tapes need re-recording.

## The editor MCP (a dev aid, development repository only)

The studio's development repository carries an editor MCP addon that lets an AI client drive a live editor. It is never
enabled in `project.godot`, both export presets exclude it, and it is left out of the released project and its download.
