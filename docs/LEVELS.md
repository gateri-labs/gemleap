# Levels

Each level is a text map in `tools/levels/`. `tools/build/build_levels.gd` turns `level_N.txt` into
`game/levels/level_N.tscn`: it copies the template `game/level/level.tscn`, paints the tiles through the tile set's
terrains (so edges and corners choose themselves), and places every gem, enemy and marker as a scene instance named in
the order the player meets them (`Gem01`, `Gem02`, ...). `game/levels/levels.tres` lists the levels in play order.

A map file starts with `title` and `seed` lines (the seed drives the game's random generator and the scattered grass),
then `map` and the rows. One character is one 16x16 tile.

| Char | Means |
|---|---|
| `#` | Ground |
| `=` | One-way platform (stand on it, jump up through it) |
| `P` | Where the player starts |
| `*` | Gem |
| `^` | Spikes |
| `s` | Slime (walks left first) |
| `C` | Checkpoint |
| `G` | Goal |
| `,` `f` `r` `b` `m` | Decoration: tuft, flower, rock, bush, mushroom |

The builder refuses a platform that touches the ground. `game/level/terrain_body.gd` explains why.

The three levels teach first and test after. Meadow Path is running, jumping, a short pit, a step and one patch of
spikes. Slime Hills adds slimes to stomp and spike pits. Spike Ridge is platform hopping over a floor of spikes, with
slimes on the ledges.

After moving a jump, run `tests/run.sh --probe=N` to see whether the test route for that level still reaches the goal,
and adjust its cue in `tests/routes.gd`.
