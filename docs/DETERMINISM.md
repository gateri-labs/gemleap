# Why a run repeats exactly

Gemleap is deterministic. The same inputs always give the same game, tick for tick. That is why a recorded run can be
replayed, a test can compare two runs, and Gateri Replay can check a run against its tape.

## The rules the code follows

- **One clock.** All gameplay happens in `_physics_process`, 60 times a second. `Level.step_tick()` runs it in a
  fixed order: read the intent, move the player, move each slime (in name order), resolve contacts, check for a fall,
  respawn. Nothing in gameplay reads the wall clock.
- **One door for input.** Input reaches gameplay only through `PlayerIntent` (`game/input/player_intent.gd`). In play
  it reads the input map. A replay or a test turns `live` off and feeds it three bits per tick: left, right and jump. A
  tape is that list of numbers.
- **One random generator.** The level owns a `RandomNumberGenerator` seeded from the level file. The slimes draw their
  rest times from it, and its state is in the snapshot. The camera shake has its own generator and never touches it.
- **Order by text.** Entities are kept sorted by node name as text, and contacts are handled in that order.
- **Snapshots.** `Level.snapshot()` returns a Dictionary with the tick, the generator's state, the counters, the
  intent's last bits, the player and every gem, slime and checkpoint. `Level.restore()` puts it all back.
  `Level.state_hash()` is the SHA-256 of the snapshot's `var_to_bytes`.

## Two engine details that needed care

Both are written up with their source locations in [ENGINE_NOTES.md](ENGINE_NOTES.md).

- `CharacterBody2D` remembers whether it stood on the floor, and `move_and_slide()` uses that next tick. There is no
  setter, so `BodyRestore` clears and resets it when a body is restored.
- The tile layer's own collision splits the ground into many convex pieces, and the physics engine resolves a body
  touching two pieces in an order that depends on its internal history. Restored runs drifted by a ten-thousandth of
  a pixel. The fix was to make the ground's collision one concave shape, which `TerrainBody` builds from the tile layer.

## How it is tested

`tests/run.sh` plays each level with a scripted route, records the input as a tape and the state hash of every tick,
then checks that:

- replaying the tape in a fresh level gives the same hash on every tick
- restoring the snapshot from tick 150, 300, 450 and so on into a fresh level, then replaying the rest of the tape,
  gives the same hashes as the straight run
- rewinding the finished level in place to each of those ticks does too
- a snapshot nudged by a hundredth of a pixel gives different hashes, which shows the comparison can fail

When a comparison fails, the runner prints the first tick that differs and the values that differ.

Sound and the run record are attached in every one of those runs. `tests/run.gd` gives each level a `SoundBoard` and a
`RunRecord`. One check also plays level 1 with and without them and compares every tick's hash.

This works because sound and stats only listen. They connect to the level's signals, such as `jumped`, `stomped`,
`gem_collected` and `finished`. Those fire on the tick something happens and never when a snapshot is restored. Nothing
in gameplay reads sound or stats back. The level's `jumps` counter is part of its state and its snapshot.
