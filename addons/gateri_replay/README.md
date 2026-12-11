# Gateri Replay

Records a run of a fixed-tick Godot game as a tape, replays it, and names the first tick and field that differ.

This page is the reference for the addon folder. To set up a game, follow `docs/START_GUIDE.md`. The file formats
are in `docs/FORMATS.md`.

## Commands

Every command goes through one entry:

```
godot --headless --fixed-fps <rate> --path <project> --script res://addons/gateri_replay/cli/main.gd -- <command> <arguments>
```

Pass `--fixed-fps <rate>` yourself for `run` and `replay`. A script can't read that flag, so the addon can't check it
for you. `verify` starts its own child engine at the tape's tick rate and doesn't need it.

| Command | Usage | What it does |
| --- | --- | --- |
| `run` | `run --scenario=<id> [--verify-exact] [--output=<dir>] [--speed=<x>] [--profile=<name>] [--channel=<name>] [--digest-telemetry \| --motion-review-telemetry]` | Records a scenario on your host. Writes `result.json`, the tape and the telemetry stream. `--verify-exact` also replays the new tape in the same process |
| `replay` | `replay --replay-tape=<tape.json> --scenario=<id> [--expect-ticks=<n>] [--expect-hash=<hash>]` | Replays a saved tape in a fresh process and compares it at its checkpoints. `--telemetry=<path>` also writes its telemetry stream |
| `replay` to video | `replay <tape.json> --video=<out.avi> [--camera=<id>] [--stamp=off]` | Runs the same replay in a child engine that writes a video, its telemetry stream and a frame index. It needs a display. Software Vulkan is enough. A video rate different from the tape's tick rate is refused |
| `verify` | `verify <tape.json> [--scenario=<id>]`, or `verify --scenario=<id> [--output=<dir>]` to record first | Checks a tape in a fresh child engine. Exit 0 when every checkpoint is equal. Exit 1 when the replay differs or the child failed, and the output names the first tick and field. Exit 2 when the arguments or the tape are refused |
| `judge` | `judge <run> [<run>] [options]` | Names the first tick and field where two runs differ. Exit 0 for no divergence, 1 for a divergence, 2 for refused or unreadable input. Below the `full` capture profile it answers `SAME_HASH` or `HASH_MOVED` from the hash columns alone |
| `workbench` | `workbench [--scenario=<id>]` | Opens the workbench window. See `docs/WORKBENCH.md` |

`run` and `replay` exit 0 on a pass and non-zero on a failure or a refusal. `docs/EXIT_CODES.md` has the full table.

A video replay puts a stamp on the picture. Turn it off with `--stamp=off`, or restyle it in your host with
`GateriScenarioHost.footage_stamp()`. `GateriScenarioHost.draw_divergence()` lets your host mark the first divergent
tick in the world. `--footage-note=<script>` takes a `GateriScenarioFootageNote`, which can add stamp lines and end the
replay early. The exit code of a video replay is the replay's own result.

## Folders

| Folder | Holds |
| --- | --- |
| `core/` | Scenario documents, the compiler, the runner, the recorder, the store, tapes, the replay contract, the judge and the telemetry stream. No game classes and no editor classes |
| `cli/` | The command line |
| `proof/` | The headless scene that `run` and `replay` use (`GateriScenarioProof.tscn`), its argument parsing and its exit handling. Its child is the gameplay `SubViewport`, sized from your host's `viewport_size()` |
| `host/` | What your game implements or uses: `GateriScenarioHost`, `GateriScenarioClock`, `GateriScenarioActorAdapter` and `GateriWorldStage`, plus two ready-made adapters described below |
| `workbench/` | The workbench window (`GateriWorkbench.tscn`) and its parts |
| `editor/` | The Scenarios dock, the Record toolbar button, the FileSystem context menu and the inspector row for UI targets |
| `profiles/` | The capture profiles `full`, `standard` and `quick` |
| `plugin.gd` | Registers the project settings below and adds the editor parts. It adds no autoload |

`cli/`, `proof/`, `editor/` and `workbench/` never need to ship in a game. Exclude them in your release export
presets. Step B-16 of `docs/START_GUIDE.md` has the filter lines.

## Ready-made adapters

- `GateriInputMapActorAdapter` is for a game that reads Godot's `InputMap`. It maps each recorded channel onto named
  input actions, so your game receives input the same way it does from a keyboard. Your host only adds `observe()` and
  `checkpoint_state()`.
- `GateriPointerActorAdapter` does the same for a mouse. It replays one `POINTER` channel as real mouse events pushed
  into the game viewport. See "Pointer channel" in `docs/FORMATS.md`.

## Project settings

The plugin registers these with the defaults shown. Override them in your `project.godot`.

| Setting | Default | Read by |
| --- | --- | --- |
| `gateri_replay/store/builtin_root` | `res://scenarios/builtin` | `GateriScenarioStore` |
| `gateri_replay/store/project_root` | `res://scenarios` | `GateriScenarioStore` |
| `gateri_replay/store/personal_root` | `user://gateri_replay/scenarios` | `GateriScenarioStore` |
| `gateri_replay/store/scratch_root` | `user://gateri_replay/scratch` | `GateriScenarioStore` |
| `gateri_replay/host_scene` | none | `GateriScenarioProof` (the game's host scene, whose root extends `GateriScenarioHost`) |
| `gateri_replay/proof/artifact_root` | `res://tmp/artifacts/gateri-replay` | `GateriScenarioProof` (where a run writes when `--output` is not given) |
| `gateri_replay/proof/environment_prefix` | `GATERI_REPLAY_` | `GateriScenarioProof` (the prefix of its environment switches: `CHECKPOINT_INTERVAL`, `REPLAY_TELEMETRY`, `SAMPLE_INTEGRITY`) |
| `gateri_replay/replay/extension_script` | none | `GateriScenarioReplayContract` (see below) |

The store roots are read once, when `GateriScenarioStore` first loads. After you change a `gateri_replay/store/*`
folder in Project Settings, restart the editor. The plugin reminds you once in the Output panel.

`gateri_replay/replay/extension_script` names a script that declares your game's input schemas and tape header fields.
It can also declare actor roles and loadout refusals, which `GateriScenarioDocument` validates against. A game with no
rules content returns false from `replay_rules_content_required()`, and its tapes may then carry an empty rules content
hash.

## The host

Your game provides one scene whose root extends `GateriScenarioHost`. The runner is a node the caller adds. Nothing in
the addon is a singleton.

For each scenario, the caller builds the world with `build_world()` and `bind_world()`. It configures the runner with
`actor_adapters()`, `clock()`, `content_hash()` and `rules_domains()`, runs, then calls `teardown_world()`. The class
documents the order.

These methods are optional and have defaults: `bind()`, `viewport_size()`, `before_tick()`, `channel_profile_for()`,
`tape_provenance()`, `source_revision()`, `run_report_lines()`, the run observer and `release_after_free()`.
`viewport_size()` is the gameplay viewport's fixed logical size. If your simulation reads its viewport, that size is
gameplay input, so keep it fixed.

The clock's tick source is either a physics frame or your game's own step. With physics frames, the runner hooks in
at physics priority -60 and 500. With your own step, call the runner's `begin_tick()` and `end_tick()`.

## Telemetry

An adapter declares its channels and named channel sets with `telemetry_channels()` and `telemetry_channel_sets()`.
Each tick it builds one packet for the set the runner asks for, in `sample_channels()`.

The runner samples once at the end of each tick. Table channels are written only when they change. The runner then
either streams the run with `stream_telemetry_to()` or keeps it in memory for a reader in the same process. A live
reader calls `last_telemetry_sample()`.

The stream is format 3. It is written as the run goes, in zstd blocks that decompress to one compact JSON element per
line, with a SHA-256 of every hashed channel on every tick.

A capture profile sets which channels have their text written to the stream. Choose one with `configure_capture()`.
Every channel is hashed on every tick at every profile.

An exact replay builds no packets. `GateriScenarioSemanticTrack` compares it on every tick against the recording's
semantic hash. `GateriScenarioRunVerdict` reports how a run ended: `completed`, `failed` for a recording whose stream
or semantic state broke, or `diverged` for an exact replay that differed from its tape.
