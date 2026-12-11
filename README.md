![Gemleap: Gateri tools for Godot 4](docs/media/banner.png)

# Gemleap

[itch.io](https://ITCH_USER.itch.io/gemleap) · [Docs](docs/) · [Issues](https://github.com/gateri-labs/gemleap/issues) · MIT code, CC0 art

**A short pixel-art platformer we made as the sample game for our Godot tools.**

Gemleap has three levels. You run, jump, collect gems, stomp slimes, dodge spikes and reach the portal. We made all of it: the art, the font, the sound effects and the music.

It's also deterministic. The same button presses give the same run, tick for tick, which makes it a decent project for trying replay tools, tests that compare two runs and determinism lints.

![Five seconds of Gemleap: the hooded player runs across Slime Hills, jumps a spike pit and hops over a pink slime, with the gem count, level name and timer along the top](docs/media/gemleap.gif)

*The scripted test route at normal speed, filmed with `tools/record.sh`.*

![Gemleap's second level, Slime Hills: a hooded player mid-jump over a grassy step, pink gems in the air, a spike pit to the right, mountains and pine hills behind, and the gem count, level name and timer along the top](docs/media/slime-hills.png)

*Slime Hills, captured from the game with `tools/capture.sh` (320x180, shown at 4x).*

## What's in it

The levels are Meadow Path, Slime Hills and Spike Ridge. They have gems, spikes, slimes, checkpoints and a goal. There's a title screen, a pause menu and an end card with your time and gems.

The jump has coyote time, a jump buffer and variable height. You can still jump for six ticks after running off a ledge, a press just before landing counts, and letting go early gives a short hop. It's all tuned in one `PlayerTuning` resource you can edit in the inspector. The player squashes and stretches, landing kicks up dust, gems sparkle and stomping a slime shakes the camera.

Music and sound effects are on separate audio buses. The pause menu has a volume button for each, and your setting is saved.

So is your best run of each level, with time, gems, deaths and jumps, using our `gateri-godot-stats` addon. See [docs/STATS.md](docs/STATS.md). The palette and sprite sheets are in [docs/ART.md](docs/ART.md) and the sound is in [docs/SOUND.md](docs/SOUND.md).

![The pause menu over Meadow Path, with Resume highlighted and Music 75% and Sound 75% buttons](docs/media/pause-menu.png)
![The level-complete card for Slime Hills: time 0:17.41, gems 4 of 17, 0 deaths, 12 jumps, and a new-best marker](docs/media/level-complete.png)

## How it's built

We wanted it to look like a normal Godot project. Bodies are `CharacterBody2D`, the ground is a `TileMapLayer` with terrains, the background is `Parallax2D`, animation uses `AnimatedSprite2D` and `AnimationPlayer`, gems and hazards are `Area2D`, and the UI uses a `Theme`. Tuning lives in resources, and every level is its own scene.

Two things were needed to make it deterministic. All input goes through one node, so a recording is three bits per tick. The ground's collision is one concave shape.

We tried the tile layer's own collision first. When a body touches two collision pieces, the physics engine resolves them in an order that depends on its internal history, and restored runs drifted by a ten-thousandth of a pixel.

[docs/DETERMINISM.md](docs/DETERMINISM.md) has the rules and [docs/ENGINE_NOTES.md](docs/ENGINE_NOTES.md) points to where each problem comes from in the Godot source.

## Tests

`tests/run.sh` runs the headless checks in about 30 seconds and ends with `tests: N check(s), 0 failure(s)`. It plays every level to the goal on a scripted route, replays the recorded input and compares the state hash on every tick. It also restores snapshots from the middle of each run and checks that the rest of the run still matches. [docs/DETERMINISM.md](docs/DETERMINISM.md) lists everything it covers.

`tests/replay.sh` checks the game a second way, with Gateri Replay. It's described in the next section.

`tools/lint.sh` runs Gateri Lint over the code. It needs `gateri-godot-lint` checked out beside this repository. The code has 0 findings, every script is typed and none is over 600 lines.

## Try Gateri Replay here

Gemleap is the sample game for [Gateri Replay](https://github.com/gateri-labs/gateri-godot-replay), our free tool for recording and replaying runs. It records a run, replays it in a fresh process and names the first tick and field that differ. It's already set up in this project. You need Godot 4.7.2 on your `PATH`, or `GODOT` set to its path.
<!-- PILOT: Gateri Replay repo link, public once the pilot flips it. -->

1. Run `tests/replay.sh`. It records eight scenarios and verifies each tape in a fresh process. Then it edits the
   gravity in a copy of the game, and shows the tool catching the change and naming the first field that moved. It
   ends with a line that starts `replay: 8 scenarios recorded, verified in a fresh process`.
2. Open the workbench. It is a window where you pick a scenario, record a run of your own, play it back and verify
   it. On a fresh clone, import the project first with `godot --headless --path . --import`.

   ```
   godot --path . --script res://addons/gateri_replay/cli/main.gd -- workbench --scenario=run_right_collect
   ```

   Press F4 to record. After a three-second countdown, play with the arrow keys and Space, then press F4 or Esc to
   stop. Play (Space) plays the take back in the same window, with its inputs on the timeline. Verify checks it in a
   fresh process, which takes about two seconds for a short run. A live take can be up to 60 seconds long in the free edition.
3. To do the same in your own game, read [docs/REPLAY.md](docs/REPLAY.md). It explains the scenarios, the host and
   the adapter.

`tests/replay.sh` records its tapes on your machine and ships none. A tape only replays exactly in the runtime domain that recorded it. A runtime domain is the same engine build, operating system and C maths library.

## What it can't do

The music is one eight-bar loop. It's keyboard and gamepad only, with no touch controls and no phone build. The levels are short, and the test routes finish them in 14 to 19 seconds. We've tested determinism on one machine and one Godot version, 4.7.2, and haven't compared runs across operating systems or CPUs.

## Play it

1. Install [Godot 4.7.2](https://godotengine.org/download). Then download the zip from itch.io, or clone this
   repository.
   <!-- PILOT: itch link, once the page is published. -->
2. Run `./run.sh`, or open the project in the Godot editor and press F5. `run.sh` needs Godot 4.7. It uses `$GODOT`,
   or the path in a `godot.local` file, or `godot` on your `PATH`.
3. Arrows or WASD move. Space, Z or Up jumps. P or the pad's Start button pauses.

To change the art or a sound, edit the sheets in `art/` and the WAVs in `audio/`. Edit the `SpriteFrames` and the tile
set in the Godot editor. `tools/build.sh` doesn't overwrite any of them. You paint levels in the Godot editor too, as
[docs/EDITOR.md](docs/EDITOR.md) explains. `tools/record.sh` films the test route to `docs/media/gemleap.gif`, and
needs `xvfb-run` and `ffmpeg`.

## Status

Version 1.2.3, tested on Godot 4.7.2 on Linux. We haven't tested on Windows yet. If you try it, tell us how it went.

Code is MIT, in `LICENSE`. The art, sound, music and levels are CC0, in `LICENSE-ASSETS`. The bundled addons keep their
own licences, listed in [docs/VENDORED.md](docs/VENDORED.md).

Made by Gateri.
