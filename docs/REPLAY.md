# Recording and verifying runs with the Gateri replay toolkit

Gemleap uses Gateri Replay, in `addons/gateri_replay/`. A scenario is a short text file that says which buttons are
held when. The toolkit plays it on the game and records a tape. Later it replays the tape in a fresh process and
checks every checkpoint.

## What is here

| Path | What it is |
|---|---|
| `addons/gateri_replay/` | the toolkit, copied in unchanged. Don't edit it ([VENDORED.md](VENDORED.md)) |
| `replay/GemleapHost.gd`, `GemleapHost.tscn` | the host: builds the level a scenario names, hands the toolkit its one actor, and says what a tape is bound to |
| `replay/GemleapAdapter.gd` | the actor: presses `move_left`, `move_right` and `jump` through the InputMap, and says what a checkpoint compares |
| `scenarios/builtin/*.scenario.json` | the eight scenarios |
| `replay/GemleapDivergenceMarker.gd` | the ring a rendered replay draws around the player from the first tick that differs from its tape |
| `tests/replay.sh`, `tests/replay_chain.gd` | the full check, from a clean checkout |
| `tests/live_take.sh`, `tests/live_take.gd` | checks that a take recorded in the workbench with key and stick events replays exactly, in the same process and in a fresh one, after the workbench sat open for 0, 5 and 30 seconds |
| `tests/replay_video.sh`, `tests/replay_video_decode.py`, `tests/replay_index_check.gd` | the replay-to-video check, described below |

The settings that point the toolkit at the host are in `project.godot`, under `[gateri_replay]`.

## The eight scenarios

| Scenario | Level | What it does | What the check expects |
|---|---|---|---|
| `idle_settle` | 1 | stands still | no gems, no jumps |
| `run_right_collect` | 1 | holds right along the first gem row | 4 gems |
| `run_reverse` | 1 | right, left, right again | 2 gems, the turn and the acceleration |
| `jump_full` | 1 | holds jump from the first tick | 1 jump |
| `jump_short_hop` | 1 | taps jump | 1 jump, cut short |
| `jump_run_collect` | 1 | runs, jumps onto the first step, hops for the raised gems | 6 gems, 2 jumps |
| `slime_death` | 2 | runs into the first slime | 1 death |
| `slime_stomp` | 2 | jumps onto the first slime | 1 slime squashed, 0 deaths |

We found the jump timings by trial. A level edit that moves a gem or a slime can break a scenario, and
`tests/replay.sh` says which one.

## Run it

```
tests/replay.sh
```

It takes about half a minute. In order, it:

1. Records each scenario in its own process (`run`) and checks the game's summary line against the table above.
2. Verifies each tape in a fresh child process (`verify <tape>`). Every checkpoint must be equal.
3. Replays all eight tapes in one process, forward and then backward (`tests/replay_chain.gd`). Each replay must match
   its fresh one, which shows that no run leaves state behind for the next.
4. Checks that a real change is caught, twice, on copies of the project under `tmp/replay/`:
   - Gravity is edited in `player_tuning.gd`. The tape is refused before any tick is compared, and the message names
     the rules that changed.
   - The copy's host changes gravity by one part in a thousand, in a way the rules hash can't see. The replay runs,
     and `verify` names the first tick and field that moved. This tape is recorded with a checkpoint every tick. The
     others use the default of one every half second.

The tapes land in `tmp/replay/<scenario>/tape.json`, next to a telemetry stream and a result file. They are not
committed. A tape only replays in the runtime domain that recorded it: the same engine build, platform and C maths
library. Anywhere else it is refused as `FOREIGN_DOMAIN`. Record tapes on the machine that will replay them.

Single commands, from the project folder (`--fixed-fps 60` matches the physics rate):

```
godot --headless --fixed-fps 60 --script res://addons/gateri_replay/cli/main.gd -- run --scenario=jump_full --output=tmp/jump
godot --headless --fixed-fps 60 --script res://addons/gateri_replay/cli/main.gd -- verify tmp/jump/tape.json
godot --headless --fixed-fps 60 --script res://addons/gateri_replay/cli/main.gd -- verify --scenario=jump_full
```

## Replay to video

```
tests/replay_video.sh [scenario]        # default jump_run_collect; needs ffmpeg and xvfb-run
godot --headless --fixed-fps 60 --script res://addons/gateri_replay/cli/main.gd -- replay tmp/jump/tape.json --video=tmp/jump/jump.avi
```

`replay <tape> --video=<out.avi>` replays the tape in a child engine that writes a video. It writes a telemetry stream
and a frame index beside it (`jump.index.json`, `jump.telemetry.json.zst`). The child needs a display and a renderer. A
virtual display and software Vulkan are enough. Pass engine flags through with `--engine-arg=<flag>`.

The video is the gameplay viewport at 320 by 180, with a small stamp in the top-left corner. The stamp shows the tick,
the first digits of its hash, and the tick again as black and white cells. `--stamp=off` removes it, and the host can
restyle it with `footage_stamp()`. The video starts before the first tick, so use the index to map frames to ticks.

`tests/replay_video.sh` records a scenario, renders it and checks five things:

- the video has as many frames as the index counts
- each tick's frame, decoded from the stamp's pixels, is the frame the index names
- every hash in the index matches the headless replay's hash for the same tick
- the toolkit's judge finds the two streams identical
- `--stamp=off` changes none of this

A replay that differs from its tape is stamped `DIVERGED`, and the host draws a ring around the player
(`GemleapHost.draw_divergence`). The video is for people to watch. Pass or fail comes from the replay comparison.

## Keys and a stick together

`PlayerIntent` reads `move_left` and `move_right` as two actions. Holding both, say a key one way and a pad stick the other,
means no movement. A take records this correctly. When both ends of the `move` axis are down, the toolkit keeps the strength of
each end, and a replay presses each end again. Your game gets this for free with the built-in adapter. If you write your own
adapter, it has to do the same. `tests/live_take.sh` tests this case with a stick pushed against a held key.

## How the toolkit and the game fit together

The adapter drives the game through the input map. `PlayerIntent` reads `Input` exactly as it does in normal play, and
nothing in `game/` knows a scenario is running. The level steps itself in `_physics_process`. The toolkit applies input
at the start of each physics frame and samples state at the end.

A tape is tied to the game's rules by a hash of the scripts and scenes under `game/` that decide how a run plays out.
The host lists the folders. Art, sound and menus are left out, so you can change a sound without invalidating a tape.

The toolkit's GdUnit4 bridge (`addons/gateri_replay_gdunit/`) isn't included here, because this project doesn't use
GdUnit4.
