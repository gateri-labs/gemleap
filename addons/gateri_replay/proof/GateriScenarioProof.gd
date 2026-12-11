class_name GateriScenarioProof
extends Node
## A headless proof of one scenario on the game's host: a recorded run with its in-process exact replay (`--run`), or a
## persisted tape replayed in a process that has run nothing else (`--replay-tape=<path>`). The root of
## `GateriScenarioProof.tscn`; the command line (`cli/main.gd`, routes `run` and `replay`) and a chain of runs in one
## process add it, and it frees itself.
##
## It instantiates the host scene the project names (`gateri_replay/host_scene`), gives it the gameplay viewport at
## the host's declared size (`GateriScenarioHost.viewport_size()`), and drives a `GateriScenarioRunner` through the host's calling
## order. What a run records depends on the host, the document and the tape alone: no window, editor or workbench layout.
##
## Each pass prints one verdict line (`SCENARIO_RUN`, `SCENARIO_COLD_REPLAY`) and exits 0 when it holds, 1 when it does
## not, 2 when the arguments are refused. The flags are `GateriScenarioProofArguments`'.

## Project settings the proof reads, with the toolkit's defaults (the plugin registers them; a game states its own).
const SETTINGS := {
	"gateri_replay/host_scene": "",
	"gateri_replay/proof/artifact_root": "res://tmp/artifacts/gateri-replay",
	GateriScenarioProofArguments.ENVIRONMENT_PREFIX_SETTING: GateriScenarioProofArguments.ENVIRONMENT_PREFIX_DEFAULT,
}
const HOST_SCENE_SETTING := "gateri_replay/host_scene"
## A run's telemetry streams (stream format 3, `GateriScenarioTelemetryStream`): the recording, and the replay pass, kept only
## when the replay is not exact.
const RECORD_TELEMETRY_FILE := "telemetry.json.zst"
const REPLAY_TELEMETRY_FILE := "telemetry_exact_replay.json.zst"
## Ahead of the runner's head (-60): the host's per-tick update and the input custody below.
const INPUT_CUSTODY_PHYSICS_PRIORITY := -70
const SET_FULL := &"full"
const SET_DIGEST := &"digest"
const SET_MOTION_REVIEW := &"motion_review"

## The gameplay viewport; the host's world lives in it.
@export var game_viewport: SubViewport

## The parsed arguments (`GateriScenarioProofArguments.parse()`) of a proof the command line adds.
var arguments: Dictionary = {}
## Set by a chain of runs in one process (`GateriScenarioChainRunner`) before this instance enters the tree, with the parsed
## arguments of its segment: the proof then releases itself and reports its exit code instead of quitting.
var chain_segment := false
var chain_arguments: Dictionary = {}
signal chain_segment_finished(exit_code: int)

var _store: GateriScenarioStore
var _host: GateriScenarioHost
var _runner: GateriScenarioRunner
var _document: GateriScenarioDocument
## True when `--scenario` named nothing the library holds: an argument refused before any world was built (exit 2, EXIT_CODES.md).
var _scenario_refused := false
var _program: GateriScenarioProgram
var _tape: GateriScenarioTape
var _last_result: Dictionary = {}
var _cli: Dictionary = {}
var _mode := ""
var _replay_telemetry_samples := 0
## The run's capture profile (`--profile`); null records every channel every tick, as `full` does.
var _capture_profile: GateriScenarioCaptureProfile
var _shutting_down := false
var _script_errors := GateriScriptErrorWatch.new()


func _enter_tree() -> void:
	# The proof keeps running while the gameplay subtree is paused, as the runner does.
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	OS.add_logger(_script_errors)
	_store = GateriScenarioStore.new()
	GateriScenarioStore.ensure_directories()
	_cli = chain_arguments.duplicate(true) if chain_segment else arguments.duplicate(true)
	_mode = String(_cli.get("mode", ""))
	var host_errors := _instantiate_host()
	if not host_errors.is_empty():
		printerr("SCENARIO_PROOF failed: %s" % host_errors[0])
		await _shutdown_and_quit(2)
		return
	_runner = GateriScenarioRunner.new()
	_runner.name = "GateriScenarioRunner"
	_runner.checkpoint_interval_request = int(GateriScenarioProofArguments.environment("CHECKPOINT_INTERVAL"))
	add_child(_runner)
	_runner.run_finished.connect(_on_run_finished)
	set_physics_process(true)
	process_physics_priority = INPUT_CUSTODY_PHYSICS_PRIORITY
	var refusal := _argument_refusal()
	if refusal != "":
		printerr(refusal)
		await _shutdown_and_quit(2)
		return
	await get_tree().process_frame
	_load_document()
	match _mode:
		"run":
			await _run()
		"replay_tape":
			await _replay_tape()


## The host scene, under the gameplay viewport's sibling, given the viewport at its declared size and bound.
func _instantiate_host() -> PackedStringArray:
	var path := String(ProjectSettings.get_setting(HOST_SCENE_SETTING, SETTINGS[HOST_SCENE_SETTING]))
	var scene := load(path) as PackedScene if not path.is_empty() else null
	var instance: Node = scene.instantiate() if scene != null else null
	if not instance is GateriScenarioHost:
		if instance != null:
			instance.free()
		return PackedStringArray(["%s names no scene whose root is a GateriScenarioHost (%s)." % [HOST_SCENE_SETTING, path]])
	_host = instance as GateriScenarioHost
	game_viewport.size = _host.viewport_size()
	# An explicit world the host may replace (a host renews its physics world before each run so a run starts in a space
	# with no history), never `own_world_3d`, which a host cannot replace.
	game_viewport.world_3d = World3D.new()
	add_child(_host)
	return _host.bind(game_viewport)


## "" or why the arguments are refused. The telemetry set and capture profile are chosen here, before the first tick.
func _argument_refusal() -> String:
	var refusal := GateriScenarioProofArguments.refusal(_cli)
	if refusal != "":
		return refusal
	if _mode == "replay_tape":
		# A cold replay is judged by its tape's checkpoints and final state; like the in-process replay pass, it builds
		# no telemetry packet unless it leaves footage (`GateriScenarioReplayFootage`: a stream, and a movie's frame index).
		_runner.configure_capture(null, GateriScenarioReplayFootage.requested(_cli))
		return ""
	var telemetry_set := SET_FULL
	if bool(_cli.get("motion_review_telemetry", false)):
		telemetry_set = SET_MOTION_REVIEW
	elif bool(_cli.get("digest_telemetry", false)):
		telemetry_set = SET_DIGEST
	_runner.set_telemetry_set(telemetry_set)
	return _select_capture_profile()


## The capture profile of a run (`--profile=<name or path>`, default `full`, and `--channel=<id>:<detail>` overrides;
## the format notes). A profile below full writes the full set's hashes with less of its text, so
## it needs the full set. "" or the reason the arguments are refused.
func _select_capture_profile() -> String:
	if not _cli.has("profile") and not _cli.has("channels"):
		return ""
	var profile := GateriScenarioCaptureProfile.named(String(_cli.get("profile", "full")))
	if profile == null:
		return "--profile=%s names no capture profile (quick, standard, full, or a GateriScenarioCaptureProfile path)." % String(_cli.get("profile", ""))
	var overrides: PackedStringArray = _cli.get("channels", PackedStringArray())
	var override_error := GateriScenarioCaptureProfile.override_error(overrides)
	if override_error != "":
		return override_error
	_capture_profile = profile.with_overrides(overrides)
	if not _capture_profile.is_full() and _runner.telemetry_set() != SET_FULL:
		return "--profile=%s needs the full channel set; it cannot be combined with another telemetry tier." % _capture_profile.profile_name
	_runner.configure_capture(_capture_profile, true)
	return ""


# ---- The document and the world ----

## Loads `--scenario`, builds its world and compiles it. A failure leaves `_document` or `_program` unusable, which the
## route reports as its own failure.
func _load_document() -> void:
	var requested := String(_cli.get("scenario", ""))
	var path := _store.resolve(requested) if not requested.is_empty() else ""
	if path.is_empty():
		_report("No scenario matched '%s'." % requested)
		_scenario_refused = true
		return
	var loaded := _store.load_document(path)
	var errors := loaded["errors"] as PackedStringArray
	if not errors.is_empty():
		_report("Scenario %s is invalid: %s" % [path, errors[0]])
		return
	_document = loaded["document"] as GateriScenarioDocument
	var viewport_refusal := GateriScenarioViewport.refusal(_document, null)
	if not viewport_refusal.is_empty():
		_report(viewport_refusal)
		_document = null
		return
	game_viewport.size = GateriScenarioViewport.resolve(_document, null, _host.viewport_size())
	var build_errors := _host.build_world(_document)
	_host.bind_world(_runner)
	if not build_errors.is_empty():
		_report("Stage setup: %s" % build_errors[0])
	_compile()


func _compile() -> void:
	if _document == null:
		return
	var profiles: Dictionary = {}
	var adapters := _host.actor_adapters()
	for actor: Dictionary in _document.actors:
		var actor_id := StringName(actor.get("id", ""))
		if adapters.has(actor_id):
			profiles[actor_id] = (adapters[actor_id] as GateriScenarioActorAdapter).channel_profile()
		else:
			profiles[actor_id] = _host.channel_profile_for(actor)
	_program = GateriScenarioCompiler.compile(_document, profiles)


## "" or the first thing an adapter says is missing from its setup (a pointer adapter nobody gave a viewport pushes every click into
## nothing, and the run would still verify exact). Asked after the world is built: a host sets its adapters up in `build_world`.
func _adapter_refusal() -> String:
	var adapters := _host.actor_adapters()
	var ids := PackedStringArray()
	for actor_id: Variant in adapters:
		ids.append(String(actor_id))
	ids.sort()
	for id: String in ids:
		var problems := (adapters[StringName(id)] as GateriScenarioActorAdapter).validate_setup({})
		if not problems.is_empty():
			return "actor %s: %s" % [id, problems[0]]
	return ""


## Builds the world again before tick 0 (the host's calling order: a recording starts where its replay starts).
func _apply_document_to_host() -> bool:
	var errors := _host.build_world(_document)
	_host.bind_world(_runner)
	for error: String in errors:
		_report("The world could not be set up: %s. Check build_world() in your host." % error)
	return errors.is_empty()


## Each tick the host updates what the coming tick reads; while the runner is not driving, every actor gets explicit
## neutral input, so nothing outside a run reaches gameplay.
func _physics_process(_delta: float) -> void:
	if _host == null:
		return
	_host.before_tick()
	if _runner != null and _runner.state == GateriScenarioRunner.State.RUNNING and _runner.mode != GateriScenarioRunner.Mode.RECORD:
		return
	for adapter: GateriScenarioActorAdapter in _host.actor_adapters().values():
		var profile := adapter.channel_profile()
		if not profile.is_empty():
			adapter.apply_channel_state(profile.neutral_state())


func _on_run_finished(result: Dictionary) -> void:
	_last_result = result.duplicate(true)
	var status := String(result.get("status", ""))
	if _runner.mode == GateriScenarioRunner.Mode.RECIPE and status == "completed":
		var errors := PackedStringArray()
		_tape = GateriScenarioRunTape.generate(_runner, _host, _document, result, null, errors, game_viewport.size)
		for error: String in errors:
			_report(error)
	var divergence: Dictionary = result.get("divergence", {}) as Dictionary
	if _runner.mode == GateriScenarioRunner.Mode.EXACT_TAPE and not divergence.is_empty():
		_report("Replay DIVERGED from the tape at tick %d, first on %s. This run is not exact evidence." % [
			int(divergence.get("tick", 0)), String(divergence.get("first_divergent_field", "unknown")),
		])
		return
	if _runner.mode == GateriScenarioRunner.Mode.EXACT_TAPE and status == "completed":
		var compared := _tape.checkpoint_count() if _tape != null else 0
		if compared <= 0:
			_report("Replay completed, but the tape carries no checkpoints, so nothing verified it. Re-record to get a checkable tape.")
		else:
			_report("Replay matched the tape exactly across %d checkpoints (%d ticks, %.2f gameplay s)." % [
				compared, int(result.get("ticks", 0)), int(result.get("gameplay_us", 0)) / 1_000_000.0,
			], false)
		return
	_report("Run %s after %d ticks (%.2f gameplay s)." % [
		status, int(result.get("ticks", 0)), int(result.get("gameplay_us", 0)) / 1_000_000.0,
	], status != "completed")


## Start custody is explicit: the consumer-side result is cleared before every runner invocation, and the runner emits
## a fresh failed result even for a synchronous pre-tick failure, so an empty result after the run is itself a failure.
func _start_runner_fresh(run_mode: int) -> void:
	_last_result.clear()
	_runner.start(run_mode)


func _await_runner() -> void:
	while _runner.state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]:
		await get_tree().process_frame


# ---- The routes ----

func _run() -> void:
	if _document == null or _program == null or not _program.is_valid():
		printerr("SCENARIO_RUN %s." % ("refused: no such scenario" if _scenario_refused else "failed: scenario did not compile"))
		for error: String in (_program.errors if _program != null else PackedStringArray()):
			printerr("  %s" % error)
		await _shutdown_and_quit(2 if _scenario_refused else 1)
		return
	var setup_refusal := _adapter_refusal()
	if setup_refusal != "":
		printerr("SCENARIO_RUN refused: %s" % setup_refusal)
		await _shutdown_and_quit(2)
		return
	var speed := clampf(float(_cli.get("speed", 1.0)), 0.25, 4.0)
	if not is_equal_approx(speed, 1.0):
		# Accelerated review reuses the host's time authority with precision preservation, so the logical gameplay step
		# is unchanged and only wall-clock time is compressed.
		var clock := _host.clock()
		if clock == null or not clock.set_review_speed(speed, true):
			printerr("SCENARIO_RUN failed: production time authority rejected speed %.2f." % speed)
			await _shutdown_and_quit(2)
			return
	_start_recipe_run()
	var output := String(_cli.get("output", _artifact_directory("run")))
	var stream_error := _runner.stream_telemetry_to("%s/%s" % [output, RECORD_TELEMETRY_FILE], _telemetry_stream_header("record"))
	if stream_error != OK:
		printerr("SCENARIO_RUN failed to open the telemetry stream: %s" % error_string(stream_error))
	var sample_integrity := GateriRecordedSampleIntegrity.watch(_runner, GateriScenarioProofArguments.environment("SAMPLE_INTEGRITY") == "1")
	# The replay pass is judged on every tick by this recording's semantic hashes, so it builds no packet of its own.
	_runner.semantic_track.retain = bool(_cli.get("verify_exact", false))
	_host.begin_run_observation(self)
	await _await_runner()
	_host.end_run_observation()
	for line: String in _host.run_report_lines():
		print(line)
	var recipe_result := _last_result.duplicate(true)
	var exact_result: Dictionary = {}
	var exact_verified := false
	var status := String(recipe_result.get("status", "failed"))
	if status == "completed" and _tape != null:
		var tape_errors := _store.write_tape(_tape, "%s/tape.json" % output)
		if not tape_errors.is_empty():
			printerr("SCENARIO_RUN failed to write generated tape: %s" % tape_errors[0])
			status = "failed"
	elif status == "completed":
		# A completed run with no tape must not leave an older tape.json beside its result for a later verify to pass on.
		var stale := "%s/tape.json" % output
		if FileAccess.file_exists(stale):
			DirAccess.remove_absolute(stale)
		printerr("SCENARIO_RUN completed but built no tape; no tape.json was written.")
		status = "failed"
	var recording := _close_recording_telemetry(output, sample_integrity)
	sample_integrity = null
	var telemetry_sample_count := int(recording["samples"])
	if not bool(recording["intact"]) or stream_error != OK:
		status = "failed"
	# A recipe that declared `accept_inexact_autonomy` runs autonomous behaviour on purpose. Its generated tape is still
	# worth writing, but demanding that a second pass reproduce it bit for bit asserts something the recipe refused to
	# claim, and it would pass or fail by luck depending on how the behaviour happened to branch.
	var accepts_inexact := _document_accepts_inexact_autonomy()
	if accepts_inexact:
		print("SCENARIO_RUN exact verification skipped: this recipe accepts inexact autonomous behaviour.")
	var replayed := false
	var inexact_divergence: Dictionary = {}
	if status == "completed" and bool(_cli.get("verify_exact", false)) and not accepts_inexact:
		exact_result = await _verify_generated_tape(recipe_result, "%s/%s" % [output, REPLAY_TELEMETRY_FILE])
		replayed = true
		exact_verified = (
			String(exact_result.get("status", "")) == "completed"
			and int(exact_result.get("ticks", -1)) == int(recipe_result.get("ticks", -2))
			and String(exact_result.get("final_state_hash", "")) == String(recipe_result.get("final_state_hash", "mismatch"))
			and (exact_result.get("divergence", {}) as Dictionary).is_empty()
		)
		if not exact_verified:
			printerr("SCENARIO_RUN exact replay diverged from its generated recipe tape.")
			if int((exact_result.get("divergence", {}) as Dictionary).get("tick", -1)) <= 0 and not _host.rebuild_before_record():
				printerr("SCENARIO_RUN the replay differs from the first tick: the recording started on the first build of the world and the replay on a rebuild. If that build differs from a rebuild (state the first build leaves behind), fix it, or override GateriScenarioHost.rebuild_before_record() to return true.")
			# Best effort reports where the run stopped being repeatable and claims nothing: the recording stands.
			if _judged_best_effort() and not (exact_result.get("divergence", {}) as Dictionary).is_empty() \
					and String(exact_result.get("status", "")) == "diverged":
				inexact_divergence = exact_result["divergence"] as Dictionary
			else:
				status = "failed"
	if status == "completed" and _script_errors.count() > 0:
		printerr("SCENARIO_RUN failed: %s" % _script_errors.summary())
		status = "failed"
	var result_error := _write_json("%s/result.json" % output, {
		"scenario": _document.name,
		"scenario_uuid": _document.uuid,
		"content_hash": _document.content_hash(),
		"commit": _host.source_revision(),
		"result": recipe_result,
		"telemetry_sample_count": telemetry_sample_count,
		# Which packet the stream holds, so a reader can say a field is outside the tier instead of absent from the run.
		"telemetry_detail": String(_runner.telemetry_set()),
		# How the stream is laid out; a compare refuses a run of another format (`GateriScenarioTelemetryStream.STREAM_FORMAT`).
		"telemetry_format": GateriScenarioTelemetryStream.STREAM_FORMAT,
		# What the stream wrote of each channel (its header names every channel below every tick); a baseline label holds
		# full-detail runs only, and a hash compare refuses a run with a channel off.
		"capture_profile": _capture_profile_record(),
		"accepts_inexact_autonomy": accepts_inexact,
		"exact_replay_verified": exact_verified,
		"exact_replay_result": exact_result,
		# The runtime domain this run ran in, as its host reports it: the witness checks it equals the headless probe's.
		"runtime_domain": _host.runtime_domain(),
	})
	if result_error != OK:
		printerr("SCENARIO_RUN failed to write %s/result.json: %s" % [output, error_string(result_error)])
		status = "failed"
	# A divergence is only useful if both sides survive it. The checkpoint report names one field at checkpoint
	# precision; the replay pass's own per-tick telemetry lets the first divergence be found at full precision, in the
	# shape of the recording it disagrees with. Kept only on failure, so a passing run keeps its artifact set unchanged.
	if replayed:
		var replay_path := "%s/%s" % [output, REPLAY_TELEMETRY_FILE]
		if exact_verified or _replay_telemetry_samples == 0:
			DirAccess.remove_absolute(replay_path)
		else:
			print("SCENARIO_RUN wrote replay-pass telemetry beside the recording for divergence analysis.")
	print("SCENARIO_RUN %s ticks=%d exact=%s output=%s" % [status, int(recipe_result.get("ticks", 0)), str(exact_verified), output])
	var run_exit := 0 if status == "completed" else 1
	if run_exit == 0 and not inexact_divergence.is_empty():
		print(GateriScenarioRunVerdict.inexact_line(inexact_divergence))
		run_exit = GateriScenarioRunVerdict.EXIT_INEXACT
	await _shutdown_and_quit(run_exit)


func _start_recipe_run() -> void:
	if _document == null:
		return
	_compile()
	if not _program.is_valid():
		_report("Fix the compile errors before playing.")
		return
	# The world was built once, when the document loaded, and a recording starts on that build. A host whose first build
	# differs from a rebuild (the replay rebuilds a world that has already run) answers `rebuild_before_record()` true and
	# is built again here, so the recording starts where its replay starts. The default costs one build, not two.
	if _host.rebuild_before_record() and not _apply_document_to_host():
		return
	var errors := _runner.configure(_program, _host.actor_adapters(), _host.clock())
	if not errors.is_empty():
		_report(errors[0])
		return
	_runner.set_loop_enabled(false)
	_start_runner_fresh(GateriScenarioRunner.Mode.RECIPE)


## Replays a persisted tape in a process that has run nothing else: the only place exactness can be asserted.
##
## An in-process replay re-runs the tape in the space that just finished recording it, and that space is not the one the
## recording started in: bodies have been created and freed. Measured on `terrain_stairs`, one tick entered
## `move_and_slide()` with a bit-identical transform, velocity and requested motion in both passes, found the stair tread
## at exactly the same height, and came out 0.106 mm higher in one of them. So the proof moves to a process whose space has
## the history the recording had: none.
func _replay_tape() -> void:
	if _document == null or _program == null or not _program.is_valid():
		printerr("SCENARIO_COLD_REPLAY %s." % ("refused: no such scenario" if _scenario_refused else "failed: scenario did not compile"))
		await _shutdown_and_quit(2 if _scenario_refused else 1)
		return
	var tape_path := String(_cli.get("replay_tape", ""))
	var loaded := _store.load_tape(tape_path)
	var load_errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	var replay_tape := loaded.get("tape", null) as GateriScenarioTape
	if not load_errors.is_empty() or replay_tape == null:
		printerr("SCENARIO_COLD_REPLAY failed to load %s: %s" % [
			tape_path, load_errors[0] if not load_errors.is_empty() else "no tape object",
		])
		await _shutdown_and_quit(1)
		return
	# A tape is only evidence about the world it was recorded in. Refuse one whose scenario identity or compiled content
	# has moved rather than replaying it against a different world and reporting the mismatch as a divergence.
	if replay_tape.scenario_uuid != _document.uuid \
			or replay_tape.scenario_content_hash != _document.content_hash():
		printerr("SCENARIO_COLD_REPLAY failed: tape identity does not match scenario %s." % _document.name)
		await _shutdown_and_quit(1)
		return
	# A tape with no checkpoints replays without being compared to anything and would report "exact" on a matching tick
	# count alone. Refuse it.
	var checkpoints := replay_tape.checkpoint_count()
	if checkpoints <= 0:
		printerr("SCENARIO_COLD_REPLAY failed: %s carries no checkpoints, so nothing could verify it." % tape_path)
		await _shutdown_and_quit(1)
		return
	# The size a take was made at is part of it: the replay's viewport takes the tape's, and a tape and scenario that disagree are refused.
	var viewport_refusal := GateriScenarioViewport.refusal(_document, replay_tape)
	if not viewport_refusal.is_empty():
		printerr("SCENARIO_COLD_REPLAY failed: %s" % viewport_refusal)
		await _shutdown_and_quit(1)
		return
	game_viewport.size = GateriScenarioViewport.resolve(_document, replay_tape, _host.viewport_size())
	_tape = replay_tape
	if not _apply_document_to_host():
		printerr("SCENARIO_COLD_REPLAY failed: stage setup failed.")
		await _shutdown_and_quit(1)
		return
	var setup_refusal := _adapter_refusal()
	if setup_refusal != "":
		printerr("SCENARIO_COLD_REPLAY refused: %s" % setup_refusal)
		await _shutdown_and_quit(2)
		return
	# Bind the tape to the live content. Scenario identity is not content identity: a tape whose scenario and
	# checkpoints still match would replay happily against a build whose rules have moved, and report exact.
	var configure_errors := _configure_live_exact(replay_tape)
	if not configure_errors.is_empty():
		printerr("SCENARIO_COLD_REPLAY failed: %s" % configure_errors[0])
		await _shutdown_and_quit(1)
		return
	var footage := GateriScenarioReplayFootage.prepare(self, _runner, _host, game_viewport, _cli, replay_tape,
		_telemetry_stream_header("exact_replay"))
	if footage != null and footage.refusal != "":
		printerr("SCENARIO_COLD_REPLAY refused: %s" % footage.refusal)
		await _shutdown_and_quit(2)
		return
	_start_runner_fresh(GateriScenarioRunner.Mode.EXACT_TAPE)
	var footage_errors := footage.begin() if footage != null else PackedStringArray()
	await _await_runner()
	var result := _last_result.duplicate(true)
	if footage != null:
		footage_errors.append_array(footage.finish(result))
	var best_effort := _judged_best_effort()
	var exact := GateriScenarioRunVerdict.cold_replay(result, checkpoints, int(_cli.get("expect_ticks", -1)),
		String(_cli.get("expect_hash", "")), tape_path, footage_errors, best_effort)
	var exit_code := 0 if exact else 1
	if not exact and footage_errors.is_empty() and GateriScenarioRunVerdict.is_inexact(result, best_effort):
		exit_code = GateriScenarioRunVerdict.EXIT_INEXACT
	if footage != null and footage.records_movie():
		# The movie holds a frame for every main iteration, so it ends on the last tick only if the exit is asked for in the
		# iteration that ran that tick (its draw still follows, with the world present). The clean shutdown below would run
		# several more iterations, drawn with the world gone; the engine frees the tree itself on this exit.
		_shutting_down = true
		set_physics_process(false)
		get_tree().quit(exit_code)
		return
	await _shutdown_and_quit(exit_code)


## True when a divergence is to be reported, not failed: the flag asks for it, or the scenario says `exactness: best_effort`.
func _judged_best_effort() -> bool:
	return bool(_cli.get("best_effort", false)) or (_document != null and _document.is_best_effort())


func _configure_live_exact(tape: GateriScenarioTape) -> PackedStringArray:
	return _runner.configure_exact(tape, _host.actor_adapters(), _host.clock(), _host.content_hash(),
		_host.rules_domains(_document))


## The replay pass builds no telemetry packet: it is judged by the recording's semantic hash on every tick
## (`GateriScenarioSemanticTrack`) and by the tape's checkpoints. With `<prefix>REPLAY_TELEMETRY=1` it also streams its telemetry
## to `telemetry_path`, kept beside the recording when the replay diverges, so the first divergent field can be named at
## full precision.
func _verify_generated_tape(recipe_result: Dictionary, telemetry_path := "") -> Dictionary:
	if _tape == null:
		return {"status": "failed", "errors": PackedStringArray(["No generated tape was produced."])}
	if not _apply_document_to_host():
		return {"status": "failed", "errors": PackedStringArray(["Exact replay stage setup failed."])}
	var errors := _configure_live_exact(_tape)
	if not errors.is_empty():
		return {"status": "failed", "errors": errors}
	if GateriScenarioProofArguments.environment("REPLAY_TELEMETRY") != "1":
		telemetry_path = ""
	_runner.semantic_track.expect(_runner.semantic_track.take_record())
	_runner.configure_capture(_capture_profile, telemetry_path != "")
	_start_runner_fresh(GateriScenarioRunner.Mode.EXACT_TAPE)
	if telemetry_path != "" and _runner.stream_telemetry_to(telemetry_path, _telemetry_stream_header("exact_replay")) != OK:
		printerr("SCENARIO_RUN failed to open the replay telemetry stream %s." % telemetry_path)
	await _await_runner()
	var stream := _runner.close_telemetry_stream()
	_replay_telemetry_samples = int(stream.get("samples", 0))
	var result := _last_result.duplicate(true)
	if String(stream.get("error", "")) != "":
		var stream_errors := result.get("errors", PackedStringArray()) as PackedStringArray
		stream_errors.append("Replay telemetry stream: %s" % String(stream["error"]))
		result["errors"] = stream_errors
	if int(result.get("ticks", -1)) != int(recipe_result.get("ticks", -2)):
		var result_errors := result.get("errors", PackedStringArray()) as PackedStringArray
		result_errors.append("Exact replay tick count differs from generated recipe.")
		result["errors"] = result_errors
	return result


# ---- Telemetry and artifacts ----

## Closes the recording's stream. `intact` is false when the stream reported a problem or a line differs from its
## sample's text as it was taken (`GateriRecordedSampleIntegrity`, armed by `<prefix>SAMPLE_INTEGRITY=1`).
func _close_recording_telemetry(output: String, sample_integrity: GateriRecordedSampleIntegrity) -> Dictionary:
	var summary := _runner.close_telemetry_stream()
	var intact := String(summary.get("error", "")) == ""
	if not intact:
		printerr("SCENARIO_RUN telemetry stream: %s" % String(summary["error"]))
	if sample_integrity != null:
		var change := sample_integrity.first_change("%s/%s" % [output, RECORD_TELEMETRY_FILE])
		print("SCENARIO_SAMPLE_INTEGRITY %s samples=%d" % ["changed " + change if change != "" else "ok", int(summary.get("samples", 0))])
		intact = intact and change == ""
	return {"samples": int(summary.get("samples", 0)), "intact": intact}


func _capture_profile_record() -> Dictionary:
	if _capture_profile == null:
		return {"name": "full", "content_hash": "", "full": true, "channels": PackedStringArray()}
	return {
		"name": String(_capture_profile.profile_name), "content_hash": _capture_profile.content_hash(),
		"full": _capture_profile.is_full(), "channels": _cli.get("channels", PackedStringArray()),
	}


## The identities a stream header carries beside the runner's channel tables.
func _telemetry_stream_header(pass_name: String) -> Dictionary:
	return {
		"pass": pass_name,
		"scenario": {"name": _document.name, "uuid": _document.uuid, "content_hash": _document.content_hash()},
		"tape_hash": _tape.tape_hash() if pass_name == "exact_replay" and _tape != null else "",
	}


func _document_accepts_inexact_autonomy() -> bool:
	if _document == null:
		return false
	for actor: Dictionary in _document.actors:
		if bool(actor.get("accept_inexact_autonomy", false)):
			return true
	return false


## A run with no `--output` writes under the project's artifact root, one directory a run.
func _artifact_directory(kind: String) -> String:
	var stamp := Time.get_datetime_string_from_system(true, false).replace(":", "").replace("-", "")
	var slug := _document.name.to_snake_case() if _document != null else "scenario"
	var root := String(ProjectSettings.get_setting("gateri_replay/proof/artifact_root",
		SETTINGS["gateri_replay/proof/artifact_root"]))
	var path := "%s/%s_%s_%s" % [root, slug, kind, stamp]
	DirAccess.make_dir_recursive_absolute(path)
	hide_from_editor(root)
	return path


## Writes a `.gdignore` into `root` when it lies inside the project (`res://`), so the editor does not scan and import every
## run directory a run leaves there. A game still lists the folder in its version control's ignore file; nothing here can.
static func hide_from_editor(root: String) -> void:
	if not root.begins_with("res://"):
		return
	var marker := root.path_join(".gdignore")
	if not FileAccess.file_exists(marker):
		FileAccess.open(marker, FileAccess.WRITE)


static func _write_json(path: String, value: Dictionary) -> Error:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(value, "\t", false, true))
	file.flush()
	var written := file.get_error()
	file.close()
	return written


func _report(message: String, is_error := true) -> void:
	if is_error:
		printerr("[scenario] %s" % message)
	else:
		print("[scenario] %s" % message)


# ---- Shutdown ----

## A clean exit is part of the contract: the wrappers treat ObjectDB, resource and RID leak diagnostics as failures. The
## runner stops administratively, the host tears its world down, and queued frees get frames to drain before the tree
## exits.
func _shutdown_and_quit(exit_code: int) -> void:
	if _shutting_down:
		return
	_shutting_down = true
	set_physics_process(false)

	var live_playbacks := GateriScenarioProcessExit.live_audio_playbacks(get_tree())
	if _runner != null:
		_runner.dispose()
	var release := Callable()
	if is_instance_valid(_host):
		_host.teardown()
		release = _host.release_after_free()
	_document = null
	_program = null
	_tape = null
	_last_result.clear()
	if is_instance_valid(_runner):
		_runner.queue_free()
	if is_instance_valid(_host):
		_host.queue_free()
	_runner = null
	_host = null
	# The world's frees run first; then the host's process-lifetime caches go, and the rest drains.
	await get_tree().process_frame
	if release.is_valid():
		release.call()
	release = Callable()
	await GateriScenarioProcessExit.drain(get_tree(), live_playbacks)
	# Every route, after the host's own teardown hooks ran: a run that ended well in a world whose scripts broke did not end well.
	if exit_code == 0 and _script_errors.count() > 0:
		printerr("SCENARIO_PROOF failed: %s" % _script_errors.summary())
		exit_code = 1
	OS.remove_logger(_script_errors)
	if chain_segment:
		chain_segment_finished.emit(exit_code)
		return
	# Quit from a SceneTree-owned timer on the following frame so every awaited coroutine fully unwinds first; quitting
	# from inside the suspended chain retains its typed Variant stack until after ObjectDB diagnostics.
	var quit_timer := get_tree().create_timer(0.0, true, false, true)
	quit_timer.timeout.connect(get_tree().quit.bind(exit_code), CONNECT_ONE_SHOT)

