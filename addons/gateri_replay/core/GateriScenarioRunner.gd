class_name GateriScenarioRunner
extends Node
## Deterministic execution of a compiled scenario, or of an exact recorded tape, through
## production actor adapters.
##
## Authority boundaries this class must never cross:
##  - it queues complete semantic intent and nothing else;
##  - it never seeks animation, moves contact geometry or injects damage;
##  - it never writes engine timing behind the project's time authority;
##  - camera, UI, capture and timeline state never enter its hashes or its gameplay decisions.
##
## Time is counted in authoritative ticks and integer gameplay microseconds; a tick is what the host's `GateriScenarioClock`
## says (a physics frame, or a step of the game's own). Rendered frames are not gameplay time and are not counted here.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

signal state_changed(state: int)
## Emitted the moment a clock segment begins, carrying its own start tick.
signal clock_segment_recorded(segment: Dictionary)
signal tick_advanced(tick: int, gameplay_us: int)
signal bookmark_reached(bookmark: StringName, tick: int, gameplay_us: int)
signal run_finished(result: Dictionary)
## A checkpoint was sampled this tick (`state` is the one the run keeps; read it, never edit it). A recording host copies it onto
## its tape as it arrives, so the tape holds every checkpoint when the run ends and stopping copies none.
signal checkpoint_recorded(tick: int, gameplay_us: int, state: Dictionary)
## A loop-enabled run has closed and reset its own state, and is about to run again. See the emit site.
signal loop_restarting()
signal diagnostic_reported(message: String)

enum Mode {
	## Compiled authored recipe drives the actors.
	RECIPE,
	## A recorded exact tape drives the actors; the recipe is not consulted.
	EXACT_TAPE,
	## The human drives the actors; the runner only owns the clock, gates and observation.
	RECORD,
}

enum State { IDLE, READY, RUNNING, PAUSED, FINISHED, FAILED }

## Telemetry is `GateriScenarioTelemetryRecorder`'s: the runner hands it one sample a tick at the tail.

const PHASE_PRESS: StringName = &"press"
const PHASE_SUSTAIN: StringName = &"sustain"
const PHASE_RELEASE: StringName = &"release"

## The runner queues intent before any actor consumes it. A game's own AI usually runs at -10, so this
## sits comfortably ahead of every gameplay consumer.
const RUNNER_PHYSICS_PRIORITY := -60
const TAIL_PHYSICS_PRIORITY := 500
## The checkpoint packet's key for the streamed world's digest. It is not an actor id.
const WORLD_STATE_KEY := &"world"
## Bounded checkpoint cadence. Frequent enough to localise a divergence, cheap enough to run live.
const CHECKPOINT_TICK_INTERVAL := 30

var mode := Mode.RECIPE
var _checkpoint_ticks := CHECKPOINT_TICK_INTERVAL
## QA-only cadence request, so a divergence narrows to its exact tick and field instead of the 30-tick window.
## Both passes of a run read the same value, so the comparison stays valid; the tape carries more checkpoints.
## The host sets it before a run, production never does, and a value outside 1..CHECKPOINT_TICK_INTERVAL
## (0 included) is ignored rather than silently trusted.
var checkpoint_interval_request := 0
var state := State.IDLE

var _program: GateriScenarioProgram
var _adapters: Dictionary = {}
var _runtime: Dictionary = {}
var _tape: GateriScenarioTape
var _tape_cursor := 0
## Between-ticks delivery (`GateriScenarioActorAdapter.applies_consumed_intent_between_ticks()`): the tick whose recorded snapshots were
## already applied before it began, the actors they went to, and where the scan for the next tick's entries stands in the tape.
var _ahead_tick := -1
var _ahead_actors: Dictionary = {}
var _ahead_cursor := 0

var _tick := 0
var _gameplay_us := 0
## The authority tick most recently completed at the gameplay tail. `_tick` is deliberately the
## next-tick cursor after `_physics_tick_tail()` increments it, so rendered evidence must never use
## `current_tick()` to label the pose that just finished. These latches preserve the exact telemetry
## identity even on the terminal tick, after the runner has already transitioned to FINISHED.
var _completed_tick := -1
var _completed_gameplay_us := -1
## Evidence capture may opt into holding the just-completed production pose after FINISHED/FAILED.
## Ordinary gameplay/review runs keep the historical immediate administrative reset. The capture
## owner must explicitly release the held pose after rendering the terminal frame.
var _defer_terminal_reset := false
var _terminal_reset_pending := false
var _pre_roll_remaining_us := 0
var _post_roll_remaining_us := 0
var _closing := false
var _clock_segments: Array[Dictionary] = []
var _observed_spans: Array[Dictionary] = []
var _open_spans: Dictionary = {}
var _bookmarks: Array[Dictionary] = []
var _errors := PackedStringArray()
var _config_errors := PackedStringArray()
var _telemetry := GateriScenarioTelemetryRecorder.new()
## Every tick's semantic hash: a recording keeps it, an exact replay is judged by it (`GateriScenarioSemanticTrack`).
var semantic_track := GateriScenarioSemanticTrack.new()
var _checkpoints: Array[Dictionary] = []
## Ticks the loaded exact tape carries a checkpoint for, and how many of them this replay has
## actually compared. The cadence a replay samples at is its own, not the recording's: a tape
## recorded with a checkpoint on every tick replayed at the default cadence compares one tick in
## thirty while still reporting the tape's full count, which is a verifier that looks stronger than
## it is. An exact replay therefore stops at every checkpoint the tape carries, whatever cadence it
## was started with, and reports what it compared rather than what the tape holds.
var _tape_checkpoint_ticks: Dictionary = {}
var _checkpoints_compared := 0
## Checkpoints whose hashes differed only by one quantisation bucket. Reported, never hidden.
var _checkpoint_bucket_straddles := 0
var _divergence: Dictionary = {}
## Phase-invariant observation snapshot taken before any mode-specific input/external application
## for the current physics tick. Telemetry must use this rather than `_last_observations`, whose
## meaning is intentionally runner-mode-specific because recipe gates and exact-tape playback
## update it at different points while scheduling work.
var _tick_head_observations: Dictionary = {}
var _last_observations: Dictionary = {}
var _loop_enabled := false
var _seek_target_tick := -1
var _fast_forward_active := false
## The host's clock: every speed request goes through it. `_host_stepped`: the game's step brackets each tick.
var _clock := GateriScenarioClock.new()
var _host_stepped := false
var _profile_speed_applied := false
var _profile_speed_before_run := 1.0
var _profile_speed_for_run := 1.0
var _fast_forward_speed_before_seek := 1.0
var _pending_step := false
var _step_repause := false
var _pending_finish_status: StringName = &""
var _input_trace: Array[Dictionary] = []
var _external_trace: Array[Dictionary] = []
var _initial_semantic_state: Dictionary = {}
var _tail: Node
## An optional streamed world the stage built (the Spire). The runner knows it only as three callables, so it names
## no world class: `step(positions)` once per tick, `digest() -> String` for the checkpoint, `report() -> Dictionary` for
## telemetry. Empty callables leave every other stage's behaviour and hashes untouched.
var _world_step := Callable()
var _world_digest := Callable()
var _ui_target_rect := Callable()
## The game viewport logical rect: a pointer anchor outside it fails the run. Empty: not checked.
var _ui_bounds := Rect2()
var _world_report := Callable()
## Optional `state() -> Dictionary` of extra checkpoint keys, merged beside the digest; empty for every stage but one that hosts a run layer.
var _world_state := Callable()
## The keys `_world_state` returns, declared by the world that binds it. Like the digest they ride the checkpoint packet and are never actors.
var _world_state_keys: Array[StringName] = []


## Bound by whoever built the stage, again after every stage rebuild. `configure()` leaves it alone.
func set_world(step := Callable(), digest := Callable(), report := Callable(), state := Callable(), state_keys: Array[StringName] = []) -> void:
	_world_step = step
	_world_digest = digest
	_world_report = report
	_world_state = state
	_world_state_keys = state_keys.duplicate()


## Bound by whoever built the stage (`GateriScenarioHost.bind_world()` does it): the host's `ui_target_rect(name) -> Rect2`,
## which a pointer block that names a UI target is resolved through when its segment opens. Cleared by `dispose()`.
func set_ui_targets(rect_of := Callable(), bounds := Rect2()) -> void:
	_ui_target_rect = rect_of
	_ui_bounds = bounds


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_physics_priority = RUNNER_PHYSICS_PRIORITY
	_tail = GateriScenarioTickTail.new()
	_tail.name = "TickTail"
	add_child(_tail)
	(_tail as GateriScenarioTickTail).on_physics_frame = _physics_tick_tail


## `adapters` maps actor id -> GateriScenarioActorAdapter. `clock` is the host's (`GateriScenarioHost.clock()`); the runner
## only ever asks it for a review speed, never writes Engine timing itself. Null is a clock with no time authority.
func configure(program: GateriScenarioProgram, adapters: Dictionary, clock: GateriScenarioClock = null) -> PackedStringArray:
	_end_fast_forward()
	_release_clock_profile()
	_program = program
	_tape = null
	_adapters = adapters.duplicate()
	_set_clock(clock)
	_config_errors = PackedStringArray()
	if program == null:
		_config_errors.append("Scenario runner requires a compiled program.")
	else:
		_config_errors.append_array(program.errors)
		for actor_id: StringName in program.actor_order:
			var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
			if adapter == null:
				_config_errors.append("No valid adapter bound for scenario actor %s." % String(actor_id))
			elif adapter.actor_id() != actor_id:
				_config_errors.append("Scenario actor %s is bound to adapter identity %s." % [String(actor_id), String(adapter.actor_id())])
		for actor_variant: Variant in _adapters.keys():
			var actor_id := StringName(actor_variant)
			if not program.actor_order.has(actor_id):
				_config_errors.append("Scenario recipe bound unexpected actor %s outside the compiled authority set." % String(actor_id))
	_errors = _config_errors.duplicate()
	_set_state(State.READY if _errors.is_empty() else State.FAILED)
	return _errors


func configure_exact(
		tape: GateriScenarioTape,
		adapters: Dictionary,
		clock: GateriScenarioClock = null,
		expected_content_hash := "",
		expected_content_hashes: Dictionary = {},
) -> PackedStringArray:
	_end_fast_forward()
	_release_clock_profile()
	_program = null
	_tape = tape
	_tape_checkpoint_ticks = tape.checkpoint_tick_set() if tape != null else {}
	_checkpoints_compared = 0
	_checkpoint_bucket_straddles = 0
	_adapters = adapters.duplicate()
	_set_clock(clock)
	_config_errors = PackedStringArray()
	if tape == null:
		_config_errors.append("Exact playback requires a tape.")
	else:
		# Compatibility belongs at the runner authority boundary, not only in the workbench UI.
		# Direct QA/capture callers must not be able to replay a 60 Hz tape on a different live
		# physics cadence (or against an explicitly supplied different content revision) merely by
		# skipping the UI's preflight. Exact tapes are never resampled.
		_config_errors.append_array(tape.validate(expected_content_hash))
		_config_errors.append_array(tape.compatibility_errors(expected_content_hash,
			_clock.tick_rate(), expected_content_hashes))
		var required_actor_ids := _exact_tape_actor_ids(tape)
		for actor_id: StringName in required_actor_ids:
			var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
			if adapter == null:
				_config_errors.append("Exact tape requires adapter for recorded actor %s." % String(actor_id))
			elif adapter.actor_id() != actor_id:
				_config_errors.append("Exact tape actor %s is bound to adapter identity %s." % [String(actor_id), String(adapter.actor_id())])
		for actor_variant: Variant in _adapters.keys():
			var actor_id := StringName(actor_variant)
			if not required_actor_ids.has(actor_id):
				_config_errors.append("Exact replay bound unexpected actor %s that is absent from the tape's semantic authority set." % String(actor_id))
	_errors = _config_errors.duplicate()
	_set_state(State.READY if _errors.is_empty() else State.FAILED)
	return _errors


func _exact_tape_actor_ids(tape: GateriScenarioTape) -> Array[StringName]:
	var referenced: Dictionary = {}
	var initial_state := tape.replay_initial_state()
	for actor_variant: Variant in initial_state.keys():
		var actor_id := StringName(actor_variant)
		# The world's digest rides in the same packet but is not an actor.
		if actor_id != &"" and actor_id != WORLD_STATE_KEY and not _world_state_keys.has(actor_id):
			referenced[actor_id] = true
	for actor_text in tape.input_actor_ids():
		var actor_id := StringName(actor_text)
		if actor_id != &"":
			referenced[actor_id] = true
	# Command-only actors may have no input channels at all, so preserve their custody from the
	# external actor-command lane too. Clock/external events without actor_id remain actor-neutral.
	for envelope: Dictionary in tape.external_events():
		if StringName(envelope.get("event_type", "")) != &"actor_command":
			continue
		var payload := envelope.get("payload", {}) as Dictionary
		var actor_id := StringName(payload.get("actor_id", ""))
		if actor_id != &"":
			referenced[actor_id] = true
	var result: Array[StringName] = []
	for actor_variant: Variant in referenced.keys():
		result.append(StringName(actor_variant))
	# By name: `sort()` orders StringNames by interned address, which is process history.
	result.sort_custom(func(left: StringName, right: StringName) -> bool: return String(left) < String(right))
	return result


func set_loop_enabled(value: bool) -> void:
	_loop_enabled = value


## The channel set every adapter records from the next tick (`GateriScenarioActorAdapter.telemetry_channel_sets()`).
func set_telemetry_set(set_name: StringName) -> void:
	_telemetry.select(set_name, _adapters)


func telemetry_set() -> StringName:
	return _telemetry.channel_set()


## A set sampled beside the recorded one into the last sample only (`last_telemetry_sample()`), for a live reader such
## as the workbench panel; `&""` for none. The recorded sample keeps exactly the recorded set.
func set_telemetry_view(set_name: StringName) -> void:
	_telemetry.set_view(set_name, _adapters)


## The last tick's sample, recorded set and view set together. Shared with the game: read it, do not keep it.
func last_telemetry_sample() -> Dictionary:
	return _telemetry.last_sample()


## Streams the next pass's samples to `path` (stream format 3) instead of keeping them; open it after `start()`.
func stream_telemetry_to(path: String, header: Dictionary) -> Error:
	return _telemetry.open_stream(path, header, _adapters)


## Closes the open stream and returns its summary (`{samples, blocks, error}`), or `{}` when none is open.
func close_telemetry_stream() -> Dictionary:
	return _telemetry.close_stream()


## The next stream's capture profile (`GateriScenarioCaptureProfile`; null: every channel every tick), and whether the next
## passes build telemetry packets at all (false: a replay judged by `semantic_track` alone).
func configure_capture(profile: GateriScenarioCaptureProfile, packets: bool) -> void:
	_telemetry.set_profile(profile, _adapters)
	_telemetry.set_capture(packets)


func current_tick() -> int:
	return _tick


func current_gameplay_us() -> int:
	return _gameplay_us


## Exact identity of the gameplay state produced by the most recent completed authority tick.
## Returns -1 before the first tick has reached the gameplay tail.
func completed_tick() -> int:
	return _completed_tick


func completed_gameplay_us() -> int:
	return _completed_gameplay_us


func set_terminal_pose_hold(enabled: bool) -> void:
	# Never strand a previously held terminal pose when a caller disables the feature or begins a
	# new ownership regime. Capture enables this before start() and releases it after its last frame.
	if not enabled and _terminal_reset_pending:
		release_terminal_pose()
	_defer_terminal_reset = enabled


func release_terminal_pose() -> void:
	if _terminal_reset_pending:
		for adapter_variant: Variant in _adapters.values():
			(adapter_variant as GateriScenarioActorAdapter).administrative_reset()
		_terminal_reset_pending = false
	_defer_terminal_reset = false
	_set_tree_paused(false)


func is_running() -> bool:
	return state == State.RUNNING


## Deterministic start. Every run begins from an explicit neutral input baseline and an
## administratively reset actor, so nothing can be inherited from a previous run, a loop, or a
## recording that was stopped mid-hold.
func start(run_mode: int = Mode.RECIPE) -> void:
	# A caller that forgot to release a prior capture hold must not leak terminal actor state into
	# the next deterministic run. This is deliberately a no-op for ordinary runs.
	if _terminal_reset_pending:
		release_terminal_pose()
	mode = run_mode
	_resolve_checkpoint_cadence()
	# Every start attempt owns a fresh result identity, including failures that happen before the
	# first physics tick. Without this reset a synchronous exact-start failure can leave callers
	# observing the preceding successful recipe's ticks/hash through their last-result cache.
	_clear_start_result_state()
	if not _config_errors.is_empty():
		_errors = _config_errors.duplicate()
		_fail_start()
		return
	if not _apply_clock_profile():
		_errors = _config_errors.duplicate()
		_errors.append("Scenario clock profile could not acquire the production time authority.")
		_fail_start()
		return
	_reset_run_state()
	if not _errors.is_empty():
		# Reset is allowed to grow validation in future adapters. A pre-tick exact-state mismatch is
		# still a completed start attempt for result-custody purposes: emit a fresh failed result so
		# capture/replay callers can never reuse an earlier success.
		_fail_start()
		return
	_set_state(State.RUNNING)
	_set_tree_paused(false)
	# Outside a physics step the next one is tick 0, so its recorded input can land before it, as a key does. Started inside a
	# step (a recording's replay button pressed from a coroutine, say) tick 0 is that very step: its input lands at the head.
	if not Engine.is_in_physics_frame():
		_deliver_recorded_input_ahead(0)


func _clear_start_result_state() -> void:
	_tick = 0
	_gameplay_us = 0
	_completed_tick = -1
	_completed_gameplay_us = -1
	_observed_spans.clear()
	_open_spans.clear()
	_bookmarks.clear()
	_telemetry.clear_samples()
	_checkpoints.clear()
	_divergence.clear()
	_clock_segments.clear()
	_input_trace.clear()
	_external_trace.clear()
	_initial_semantic_state.clear()
	_pending_finish_status = &""


## Failures before RUNNING do not pass through `_finish()`, but they still must publish one fresh
## result for this invocation. This is deliberately non-destructive to actor state for configure/
## clock failures; `_reset_run_state()` has already neutralised actors when the failure originated
## from exact initial-state validation.
func _fail_start() -> void:
	_end_fast_forward()
	_release_clock_profile()
	_set_tree_paused(false)
	var result := _build_result(&"failed")
	_set_state(State.FAILED)
	run_finished.emit(result)


func restart() -> void:
	start(mode)


func pause() -> void:
	if state != State.RUNNING:
		return
	# Pausing freezes the gameplay subtree. Held input levels are preserved precisely because the
	# actor stops consuming ticks; pause never implies a release.
	_set_state(State.PAUSED)
	_set_tree_paused(true)


func resume() -> void:
	if state != State.PAUSED:
		return
	_set_state(State.RUNNING)
	_set_tree_paused(false)


## Advance exactly one authoritative physics tick while staying paused. Held state survives.
func step_once() -> void:
	if state != State.PAUSED:
		return
	_pending_step = true
	_step_repause = false
	_set_state(State.RUNNING)
	_set_tree_paused(false)


## Stop is administrative, not gameplay. It must never manufacture a release edge: stopping while
## the heavy button is held would otherwise commit a quick or charged heavy attack after Stop.
func stop(status := &"aborted") -> void:
	if state in [State.IDLE, State.FINISHED, State.FAILED]:
		_release_clock_profile()
		_set_tree_paused(false)
		return
	_administratively_close_open_spans()
	_end_fast_forward()
	_set_tree_paused(false)
	var result := _build_result(status)
	for adapter_variant: Variant in _adapters.values():
		(adapter_variant as GateriScenarioActorAdapter).administrative_reset()
	_release_clock_profile()
	_set_state(State.FINISHED)
	run_finished.emit(result)


## Releases runtime ownership after an administrative close. Adapter disposal belongs to the
## stage because it owns the actor bindings; this method only drops runner references and restores
## global pause/time state before the scene is freed.
func dispose() -> void:
	if state in [State.RUNNING, State.PAUSED, State.READY]:
		stop(&"disposed")
	if _terminal_reset_pending:
		release_terminal_pose()
	_end_fast_forward()
	_release_clock_profile()
	_set_tree_paused(false)
	if is_instance_valid(_tail):
		(_tail as GateriScenarioTickTail).on_physics_frame = Callable()
	_ui_target_rect = Callable()
	_ui_bounds = Rect2()
	_adapters.clear()
	_runtime.clear()
	_open_spans.clear()
	_tick_head_observations.clear()
	_last_observations.clear()
	_input_trace.clear()
	_external_trace.clear()
	_pending_finish_status = &""
	_program = null
	_tape = null
	_set_clock(null)


## Deterministic seek: reset and fast-forward to `target_tick`, then pause. The runner never
## writes actor, combat or AnimationTree state to fake a seek.
func seek_to_tick(target_tick: int) -> void:
	if target_tick < 0:
		return
	_seek_target_tick = target_tick
	start(mode)
	if target_tick > 0:
		_begin_fast_forward()
	else:
		_seek_target_tick = -1
		pause()


func observed_spans() -> Array[Dictionary]:
	return _observed_spans.duplicate(true)


func bookmarks() -> Array[Dictionary]:
	return _bookmarks.duplicate(true)


func clock_segments() -> Array[Dictionary]:
	return _clock_segments.duplicate(true)


func telemetry_samples() -> Array[Dictionary]:
	return _telemetry.samples()


## The run's samples without the deep copy `telemetry_samples()` makes (about 25 us a tick): read-only, and valid after the next
## run starts. For a host that folds them on a worker as the run ends.
func shared_telemetry_samples() -> Array[Dictionary]:
	return _telemetry.shared_samples()


func input_trace() -> Array[Dictionary]:
	return _input_trace.duplicate(true)


func external_trace() -> Array[Dictionary]:
	return _external_trace.duplicate(true)


func initial_semantic_state() -> Dictionary:
	return _initial_semantic_state.duplicate(true)


## Semantic checkpoints sampled this run. A recording copies these onto its exact tape so a later
## replay of that tape has something to be checked against; without them "replay the recording"
## can only look right, never be proven right.
func checkpoints() -> Array[Dictionary]:
	return _checkpoints.duplicate(true)


## How many checkpoints this run sampled: what `checkpoints().size()` says, without the deep copy.
func checkpoint_count() -> int:
	return _checkpoints.size()


func divergence() -> Dictionary:
	return _divergence.duplicate(true)


func _reset_run_state() -> void:
	_errors = _config_errors.duplicate()
	_tick = 0
	_gameplay_us = 0
	_completed_tick = -1
	_completed_gameplay_us = -1
	_closing = false
	_tape_cursor = 0
	_ahead_tick = -1
	_ahead_actors.clear()
	_ahead_cursor = 0
	_clock_segments.clear()
	_observed_spans.clear()
	_open_spans.clear()
	_bookmarks.clear()
	_telemetry.begin_pass(_adapters)
	semantic_track.begin(mode != Mode.EXACT_TAPE)
	_checkpoints.clear()
	_divergence.clear()
	_tick_head_observations.clear()
	_last_observations.clear()
	_runtime.clear()
	_pending_step = false
	_step_repause = false
	_pending_finish_status = &""
	_input_trace.clear()
	_external_trace.clear()
	_initial_semantic_state.clear()
	if _program != null:
		_pre_roll_remaining_us = _program.pre_roll_us
		_post_roll_remaining_us = _program.post_roll_us
	else:
		_pre_roll_remaining_us = 0
		_post_roll_remaining_us = 0
	for actor_variant: Variant in _adapters.keys():
		var actor_id := StringName(actor_variant)
		var adapter := _adapters[actor_id] as GateriScenarioActorAdapter
		# Administrative neutralisation, not respawn: clears queued intent, physical toggles,
		# held attack/charge state and input buffers without healing, moving or reviving.
		adapter.administrative_reset()
		adapter.drain_events()
		_runtime[actor_id] = {
			"cursor": 0,
			"active": [],
			"finished": _program == null,
			"released_this_tick": {},
		}
	_initial_semantic_state = _semantic_state()
	if mode == Mode.EXACT_TAPE and _tape != null:
		var expected_initial := _tape.replay_initial_state()
		var expected_initial_hash := _tape.replay_initial_state_hash()
		var actual_initial_hash := GateriScenarioTape.hash_state(_initial_semantic_state)
		if expected_initial_hash.is_empty() or actual_initial_hash != expected_initial_hash:
			var divergent_field := _first_divergent_field(expected_initial, _initial_semantic_state)
			_errors.append("Exact replay initial semantic state differs from the recorded tape before tick 0%s." % [
				" at %s" % divergent_field if not divergent_field.is_empty() else "",
			])
	_record_clock_segment(true)


func _set_clock(clock: GateriScenarioClock) -> void:
	_clock = clock if clock != null else GateriScenarioClock.new()
	_host_stepped = _clock.tick_source() == GateriScenarioClock.TickSource.HOST_STEPPED


## A host-stepped clock's game brackets each simulation step with these, as physics priorities -60 and 500 bracket a
## physics frame: `begin_tick()` (the tick's input) before the step's first gameplay consumer, `end_tick()` (the count,
## telemetry and checkpoint) after its last.
func begin_tick() -> void:
	if _host_stepped:
		_tick_head()
	else:
		push_error("GateriScenarioRunner.begin_tick() needs a host-stepped clock; this run counts physics frames.")


func end_tick() -> void:
	if _host_stepped:
		_tick_tail()
	else:
		push_error("GateriScenarioRunner.end_tick() needs a host-stepped clock; this run counts physics frames.")


func _physics_process(_delta: float) -> void:
	if not _host_stepped:
		_tick_head()


func _tick_head() -> void:
	if state != State.RUNNING:
		return
	if get_tree().paused:
		return
	_record_clock_segment(false)
	var tick_us := _tick_gameplay_us()
	_capture_tick_head_observations()
	match mode:
		Mode.RECIPE:
			_advance_recipe_tick(tick_us)
		Mode.EXACT_TAPE:
			_advance_tape_tick(tick_us)
		Mode.RECORD:
			_advance_record_tick(tick_us)
	if _pending_step:
		_step_repause = true


## Snapshot semantic actor state at one common phase for every runner mode: after the prior tick has
## fully settled, but before this tick's recipe/tape/record input or external commands are applied.
## `_last_observations` remains separate because it is scheduling state and is not phase-equivalent
## across modes.
func _capture_tick_head_observations() -> void:
	_tick_head_observations.clear()
	for actor_variant: Variant in _adapters.keys():
		var actor_id := StringName(actor_variant)
		var adapter := _adapters[actor_id] as GateriScenarioActorAdapter
		_tick_head_observations[actor_id] = adapter.observe().duplicate(true)


## Called by the tail node after every gameplay consumer has run this physics frame.
func _physics_tick_tail() -> void:
	if not _host_stepped:
		_tick_tail()


func _tick_tail() -> void:
	if state != State.RUNNING:
		return
	# Latch the authority identity before advancing the runner cursor. Telemetry and the rendered
	# pose visible after this tail both describe this completed tick, including the terminal one.
	_completed_tick = _tick
	_completed_gameplay_us = _gameplay_us
	# After every gameplay consumer and before telemetry and the checkpoint, so a body the world adds this tick is first
	# seen by the next tick's physics in every run, and both records describe the stepped world.
	if _world_step.is_valid():
		_world_step.call(_actor_positions())
	if _telemetry.wants_sample() or semantic_track.active():
		var semantic := _semantic_state()
		var semantic_hash := GateriScenarioTape.hash_state(semantic)
		if mode == Mode.EXACT_TAPE:
			semantic_track.judge(_tick, semantic_hash, semantic, _compare_semantic)
		else:
			semantic_track.record(_tick, semantic_hash, semantic)
		if _telemetry.wants_sample():
			_telemetry.record(_telemetry.capture([_tick, _gameplay_us, maxi(0, _clock_segments.size() - 1), semantic_hash], _world_report, _tick_head_observations, _adapters))
	var checkpoint_state: Dictionary = _record_checkpoint() if _tick % _checkpoint_ticks == 0 or _tape_checkpoint_ticks.has(_tick) else {}
	if mode != Mode.EXACT_TAPE:
		var broken := GateriScenarioRunVerdict.recording_errors(_tick, checkpoint_state, _telemetry.stream_error())
		if not broken.is_empty():
			_errors.append_array(broken)
			_request_finish(&"failed")
	_tick += 1
	_gameplay_us += _tick_gameplay_us()
	# Last, after every gameplay consumer and the checkpoint: this is the end of physics frame N-1, where the engine still counts
	# N-1, so a press applied now is the one `is_action_just_pressed()` reports in step N.
	if _pending_finish_status == &"":
		_deliver_recorded_input_ahead(_tick)
	tick_advanced.emit(_tick, _gameplay_us)
	# Completion requested while composing input is committed only after every gameplay consumer
	# has sampled that tick. Otherwise administrative_reset() would clear the just-queued neutral or
	# release state and the actor would fall back to physical input on the terminal frame.
	if _pending_finish_status != &"":
		var finish_status := _pending_finish_status
		_pending_finish_status = &""
		_finish(finish_status)
		return
	if _seek_target_tick >= 0 and _tick >= _seek_target_tick:
		_end_fast_forward()
		_seek_target_tick = -1
		pause()
		return
	if _step_repause:
		_pending_step = false
		_step_repause = false
		_set_state(State.PAUSED)
		_set_tree_paused(true)
		return
	if _program != null and _gameplay_us >= _program.max_duration_us:
		_errors.append("Scenario exceeded its %.2f s hard duration limit." % (_program.max_duration_us / 1_000_000.0))
		_finish(&"failed")


func _advance_record_tick(_tick_us: int) -> void:
	for actor_variant: Variant in _adapters.keys():
		var actor_id := StringName(actor_variant)
		var adapter := _adapters[actor_id] as GateriScenarioActorAdapter
		adapter.drain_events()
		_last_observations[actor_id] = adapter.observe()


func _advance_tape_tick(_tick_us: int) -> void:
	# Record order is command-then-intent: `_advance_recipe_tick` runs `_advance_cursor` (which
	# executes `actor_command` externals such as `reset_actor`) BEFORE `_compose_channel_state` /
	# `_apply_and_trace` re-queues the still-held intent. Replay must feed the same order: a taped
	# reset clears the actor's `_queued_intent` (via `reset_transient_input_state`), and the taped
	# intent for that tick is what the recording re-queued after it. Intents-first replayed the
	# reset over the intent, resting one tick the recording moved on (P0A-DODGE-HARNESS-01: t97
	# onset, t120 checkpoint).
	for external: Dictionary in _tape.externals_at_tick(_tick):
		_apply_external_event(external)
	var applied_actors: Dictionary = {}
	while _tape_cursor < _tape.input_count():
		var entry := _tape.input_at(_tape_cursor)
		var entry_tick := int(entry.get("tick", -1))
		if entry_tick > _tick:
			break
		var actor_id := StringName(entry.get("actor_id", ""))
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter != null:
			# A recorded snapshot already applied at the tail before this tick is not applied twice.
			if not (entry_tick == _ahead_tick and _ahead_actors.has(actor_id) and not _is_generated(entry)):
				adapter.apply_intent_snapshot(entry.get("intent", {}) as Dictionary)
			applied_actors[actor_id] = true
		_tape_cursor += 1
	# Absence is explicit neutral, never permission to sample a physical device. Recorder- and
	# recipe-generated tapes write every actor tick, while this fallback keeps malformed/sparse old
	# data deterministic until validation can explain the missing sample.
	for actor_variant: Variant in _adapters.keys():
		var neutral_actor_id := StringName(actor_variant)
		if applied_actors.has(neutral_actor_id):
			continue
		var neutral_adapter := _adapters[neutral_actor_id] as GateriScenarioActorAdapter
		var profile := neutral_adapter.channel_profile()
		if not profile.is_empty():
			neutral_adapter.apply_channel_state(profile.neutral_state())
	# Command-only actors deliberately declare no input channels, but their adapter can still own
	# persistent production command state (for example a scripted enemy approach/retreat span).
	# Recipe mode calls apply_channel_state() for every actor every tick after command execution;
	# exact replay must do the same or it replays the command edge without advancing its state.
	for actor_variant: Variant in _adapters.keys():
		var command_actor_id := StringName(actor_variant)
		var command_adapter := _adapters[command_actor_id] as GateriScenarioActorAdapter
		if command_adapter.channel_profile().is_empty():
			command_adapter.apply_channel_state({})
	for actor_variant: Variant in _adapters.keys():
		var actor_id_2 := StringName(actor_variant)
		var adapter_2 := _adapters[actor_id_2] as GateriScenarioActorAdapter
		adapter_2.drain_events()
		_last_observations[actor_id_2] = adapter_2.observe()
	if _tape_cursor >= _tape.input_count() and _tick >= _tape.last_tick():
		_request_finish(&"completed")


## What the runner decided at the head of a tick (a recipe's output) is `generated`; anything else is what a game read, recorded.
static func _is_generated(entry: Dictionary) -> bool:
	return String((entry.get("metadata", {}) as Dictionary).get("source_kind", "generated")) == "generated"


## Applies, to every adapter that asks for it, the recorded snapshots of tick `tick` before that tick's physics step begins.
##
## Why. The engine stamps `Input`'s edges with a physics frame: `action_press()` and a parsed key event record
## `pressed_physics_frame = Engine.get_physics_frames() + 1` (core/input/input.cpp, `action_press` and `_parse_input_event_impl`,
## Godot 4.7.2), and `is_action_just_pressed()` in a physics step is true when that stamp equals the step's own frame count
## (same file, `is_action_just_pressed`). The frame counter goes up at the start of a step (main/main.cpp, `Main::iteration`,
## `_physics_frames++`). A key reaches `Input` between two steps, so the stamp is the next step's number and the game's step N sees the
## level and the edge together; the recorder samples exactly that. Applied at the head of step N, the counter already reads N, so the
## stamp is N+1 and the edge shows one step late. The only moment the counter still reads N-1 and every consumer of step N-1 is done is
## the tail of step N-1, which is where this runs for tick N. The same holds for the release edge (`action_release()`).
##
## Only a recording's snapshot comes here: a snapshot the runner generated at the head of N is part of tick N's own input and
## stays there. An adapter that does not ask, a host-stepped clock (ticks outside the engine's frames) and every other mode keep the
## head.
func _deliver_recorded_input_ahead(tick: int) -> void:
	_ahead_tick = tick
	_ahead_actors.clear()
	if mode != Mode.EXACT_TAPE or _tape == null or _host_stepped:
		return
	var count := _tape.input_count()
	while _ahead_cursor < count and int(_tape.input_at(_ahead_cursor).get("tick", -1)) < tick:
		_ahead_cursor += 1
	var cursor := _ahead_cursor
	while cursor < count:
		var entry := _tape.input_at(cursor)
		if int(entry.get("tick", -1)) > tick:
			break
		cursor += 1
		var actor_id := StringName(entry.get("actor_id", ""))
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter == null or not adapter.applies_consumed_intent_between_ticks() or _is_generated(entry):
			continue
		adapter.apply_intent_snapshot(entry.get("intent", {}) as Dictionary)
		_ahead_actors[actor_id] = true


func _advance_recipe_tick(tick_us: int) -> void:
	if _pre_roll_remaining_us > 0:
		# Neutral pre-roll: the actor is settled and provably neutral before the recipe's first
		# press, so the first authored edge is the first thing that happens in the capture.
		for actor_variant: Variant in _adapters.keys():
			var actor_id := StringName(actor_variant)
			var adapter := _adapters[actor_id] as GateriScenarioActorAdapter
			_apply_and_trace(actor_id, adapter, adapter.channel_profile().neutral_state())
			adapter.drain_events()
			_last_observations[actor_id] = adapter.observe()
		_pre_roll_remaining_us -= tick_us
		return

	var all_finished := true
	for actor_id: StringName in _program.actor_order:
		var adapter := _adapters[actor_id] as GateriScenarioActorAdapter
		var runtime: Dictionary = _runtime[actor_id]
		var observation := adapter.observe()
		_last_observations[actor_id] = observation
		var events := adapter.drain_events()
		_accumulate_events(runtime, events)
		_resolve_active_closures(runtime, observation)
		if not _closing:
			_advance_cursor(actor_id, adapter, runtime, observation)
		var state_dict := _compose_channel_state(adapter, runtime, tick_us)
		_apply_and_trace(actor_id, adapter, state_dict)
		_tick_active_blocks(runtime, tick_us)
		if not _track_finished(runtime):
			all_finished = false

	if all_finished and not _closing:
		# Normal gameplay closure has happened for every authored block. What follows is neutral
		# post-roll so recovery and blend-out are visible in review footage.
		_closing = true
	if _closing:
		_post_roll_remaining_us -= tick_us
		if _post_roll_remaining_us <= 0:
			if _loop_enabled:
				# Looping is legal only after real closure plus neutral post-roll, and it always
				# restarts from the explicit neutral baseline rather than inheriting held state.
				#
				# That baseline is only the part this runner owns: its own counters, and the neutral
				# input levels its adapters are reset to. It is NOT the stage the document authored --
				# spawn transforms, props, whatever a run moved. A consumer that owns the stage
				# rebuilds it from here, which is what makes a loop the same run as Play rather than
				# the same run over a world the last pass left behind (SYSTEM-01). Nothing connected
				# leaves the previous behaviour exactly as it was.
				_reset_run_state()
				loop_restarting.emit()
				return
			_request_finish(&"completed")


func _apply_and_trace(actor_id: StringName, adapter: GateriScenarioActorAdapter, state_dict: Dictionary) -> void:
	adapter.apply_channel_state(state_dict)
	if adapter.channel_profile().is_empty():
		return
	var snapshot := adapter.encode_channel_state(state_dict)
	if snapshot.is_empty():
		_errors.append("Actor %s did not encode its generated semantic input on tick %d." % [String(actor_id), _tick])
		_request_finish(&"failed")
		return
	_input_trace.append({
		"tick": _tick,
		"actor_id": String(actor_id),
		"intent": snapshot.duplicate(true),
		"gameplay_us": _gameplay_us,
		"clock_segment": maxi(0, _clock_segments.size() - 1),
		"source_kind": "generated",
	})


func _accumulate_events(runtime: Dictionary, events: Array[StringName]) -> void:
	if events.is_empty():
		return
	for active_variant: Variant in (runtime["active"] as Array):
		var active := active_variant as Dictionary
		var bag: Dictionary = active["events"]
		for event: StringName in events:
			bag[event] = true


func _resolve_active_closures(runtime: Dictionary, observation: Dictionary) -> void:
	var released: Dictionary = {}
	var still_active: Array = []
	for active_variant: Variant in (runtime["active"] as Array):
		var active := active_variant as Dictionary
		var block := active["block"] as GateriScenarioCompiledBlock
		var phase := StringName(active["phase"])
		if phase == PHASE_RELEASE:
			# The release edge was written last tick; retire the block now.
			_close_span(active, Schema.CLOSURE_GAMEPLAY)
			released[block.channel] = true
			continue
		if phase == PHASE_PRESS:
			# The press tick has been written; from here the block is sustaining. Closure is then
			# evaluated on this same pass so a one-tick duration means exactly one tick.
			active["phase"] = PHASE_SUSTAIN
		if _should_close(active, block, observation):
			if _needs_release_tick(block):
				active["phase"] = PHASE_RELEASE
				still_active.append(active)
			else:
				_close_span(active, Schema.CLOSURE_GAMEPLAY)
				# VECTOR2 has level-replacement semantics, not a discrete release edge. Marking a
				# bounded set_axis as `released_this_tick` forced the next adjacent set_axis to wait
				# one physics tick, inserting an artificial neutral frame that a real stick/WASD
				# direction change does not contain. Other channel kinds retain the same-tick edge
				# guard; an analog replacement may be opened immediately below by `_advance_cursor()`.
				if block.kind != Schema.ACTION_SET_AXIS:
					released[block.channel] = true
			continue
		still_active.append(active)
	runtime["active"] = still_active
	runtime["released_this_tick"] = released
	if not _errors.is_empty() and state == State.RUNNING:
		_request_finish(&"failed")
		return
	# Nothing here may retire a Down: an open Down is closed by its Up, by normal end-of-scenario
	# auto-closure, or administratively by Stop/Restart — never by elapsed time.


func _should_close(active: Dictionary, block: GateriScenarioCompiledBlock, observation: Dictionary) -> bool:
	match block.kind:
		Schema.ACTION_DOWN:
			return false
		Schema.ACTION_SET_AXIS:
			# An open-ended analog set is closed by its replacement or by scenario-end neutralisation.
			return block.duration_us >= 0 and int(active["elapsed_us"]) >= block.duration_us
		Schema.ACTION_TAP, Schema.ACTION_HOLD, Schema.ACTION_WAIT:
			if block.single_tick:
				return int(active["elapsed_us"]) > 0
			return int(active["elapsed_us"]) >= block.duration_us
		Schema.ACTION_HOLD_UNTIL, Schema.ACTION_WAIT_FOR:
			var context := {
				"observation": observation,
				"events_since_start": active["events"],
				"start_position": active.get("start_position", null),
				"elapsed_us": int(active["elapsed_us"]),
			}
			if GateriScenarioConditions.evaluate(block.condition, context):
				active["closure_reason"] = &"condition"
				return true
			if int(active["elapsed_us"]) >= block.timeout_us:
				active["closure_reason"] = &"timeout"
				if block.on_timeout == Schema.ON_TIMEOUT_FAIL:
					_errors.append("%s: gate '%s' timed out after %.2f s." % [
						_block_label(block), GateriScenarioConditions.describe(block.condition), block.timeout_us / 1_000_000.0,
					])
				return true
			return false
	return true


## Only a press/hold/release channel needs a dedicated release tick, because release is a distinct
## field the controller reads exactly once. A press+held channel releases through the falling edge
## of its held level, so it simply stops being written.
func _needs_release_tick(block: GateriScenarioCompiledBlock) -> bool:
	return block.is_channel_block() and block.channel_kind == Schema.ChannelKind.PRESS_HOLD_RELEASE


func _advance_cursor(actor_id: StringName, adapter: GateriScenarioActorAdapter, runtime: Dictionary, observation: Dictionary) -> void:
	var blocks := _program.blocks_for(actor_id)
	while true:
		if _has_sequential_active(runtime):
			return
		var cursor := int(runtime["cursor"])
		if cursor >= blocks.size():
			_auto_close_open_channels(runtime)
			runtime["finished"] = not _has_active(runtime)
			return
		var block := blocks[cursor] as GateriScenarioCompiledBlock
		if block.disabled:
			runtime["cursor"] = cursor + 1
			continue
		if block.kind == Schema.ACTION_END:
			runtime["cursor"] = blocks.size()
			_auto_close_open_channels(runtime)
			runtime["finished"] = not _has_active(runtime)
			return
		# A channel released on this tick cannot be re-pressed on the same tick; the press waits
		# for the next authoritative tick so the edge sequence stays physically representable.
		if block.is_channel_block() and (runtime["released_this_tick"] as Dictionary).has(block.channel):
			return
		match block.kind:
			Schema.ACTION_UP:
				_execute_up(runtime, block)
				runtime["cursor"] = cursor + 1
				continue
			Schema.ACTION_COMMAND:
				_execute_command(adapter, block)
				runtime["cursor"] = cursor + 1
				continue
			Schema.ACTION_BOOKMARK:
				_bookmarks.append({"name": String(block.bookmark), "tick": _tick, "gameplay_us": _gameplay_us, "actor": String(actor_id)})
				bookmark_reached.emit(block.bookmark, _tick, _gameplay_us)
				runtime["cursor"] = cursor + 1
				continue
		if not _claim_channel(runtime, block):
			return
		var active := _open_block(block, observation)
		(runtime["active"] as Array).append(active)
		runtime["cursor"] = cursor + 1
		# A raw Down owns this tick's press edge even though its hold length is controlled by a
		# later Up/end. Advancing into an immediate Up on the same tick would erase that press.
		if block.kind == Schema.ACTION_DOWN:
			return
		if not block.parallel and not block.is_instantaneous():
			return


func _execute_up(runtime: Dictionary, block: GateriScenarioCompiledBlock) -> void:
	for active_variant: Variant in (runtime["active"] as Array):
		var active := active_variant as Dictionary
		var owner := active["block"] as GateriScenarioCompiledBlock
		if owner.kind != Schema.ACTION_DOWN or owner.channel != block.channel:  # analog sets are replaced, never released
			continue
		if _needs_release_tick(owner):
			active["phase"] = PHASE_RELEASE
		else:
			_close_span(active, Schema.CLOSURE_GAMEPLAY)
			(runtime["active"] as Array).erase(active)
		return
	_errors.append("%s: Button Up found no open Button Down on channel %s at runtime." % [_block_label(block), String(block.channel)])
	_request_finish(&"failed")


func _execute_command(adapter: GateriScenarioActorAdapter, block: GateriScenarioCompiledBlock) -> void:
	if not adapter.supports_command(block.command):
		_errors.append("%s: actor does not support command %s." % [_block_label(block), String(block.command)])
		_request_finish(&"failed")
		return
	var result := adapter.execute_command(block.command, block.params)
	if result.has("error"):
		_errors.append("%s: command %s failed: %s." % [_block_label(block), String(block.command), String(result["error"])])
		_request_finish(&"failed")
		return
	_external_trace.append({
		"tick": _tick,
		"event_type": "actor_command",
		"payload": {
			"actor_id": String(block.actor_id),
			"command": String(block.command),
			"params": block.params.duplicate(true),
		},
	})
	_observed_spans.append({
		"block_id": block.id,
		"actor": String(block.actor_id),
		"kind": String(block.kind),
		"channel": "",
		"label": block.label,
		"start_tick": _tick,
		"end_tick": _tick,
		"start_us": _gameplay_us,
		"end_us": _gameplay_us,
		"closure": String(Schema.CLOSURE_GAMEPLAY),
		"result": result,
	})


func _claim_channel(runtime: Dictionary, block: GateriScenarioCompiledBlock) -> bool:
	if not block.is_channel_block():
		return true
	for active_variant: Variant in (runtime["active"] as Array).duplicate():
		var active := active_variant as Dictionary
		var owner := active["block"] as GateriScenarioCompiledBlock
		if owner.channel != block.channel:
			continue
		# Replacing an analog value is not a conflicting write: an analog channel carries one
		# level, and setting it again is what a stick physically does.
		if block.kind == Schema.ACTION_SET_AXIS and owner.kind == Schema.ACTION_SET_AXIS:
			_close_span(active, Schema.CLOSURE_GAMEPLAY)
			(runtime["active"] as Array).erase(active)
			continue
		_errors.append("%s conflicts with %s: two blocks would write channel %s on the same authoritative tick." % [
			_block_label(block), _block_label(owner), String(block.channel),
		])
		_request_finish(&"failed")
		return false
	return true


func _open_block(block: GateriScenarioCompiledBlock, observation: Dictionary) -> Dictionary:
	var active := {
		"block": block,
		"phase": PHASE_PRESS,
		"elapsed_us": 0,
		"start_tick": _tick,
		"start_us": _gameplay_us,
		"events": {},
		"start_position": observation.get("position", null),
		"closure_reason": &"",
	}
	_open_spans[block.id] = active
	if not block.anchor.is_empty():
		_resolve_pointer_anchors(block, active)
	return active


func _tick_active_blocks(runtime: Dictionary, tick_us: int) -> void:
	for active_variant: Variant in (runtime["active"] as Array):
		var active := active_variant as Dictionary
		if StringName(active["phase"]) == PHASE_RELEASE:
			continue
		active["elapsed_us"] = int(active["elapsed_us"]) + tick_us


func _auto_close_open_channels(runtime: Dictionary) -> void:
	# An unmatched Down reaching the end of the recipe closes through a real gameplay release, and
	# is reported as AUTO-CLOSED so it can never be mistaken for a deliberate sustained input.
	for active_variant: Variant in (runtime["active"] as Array).duplicate():
		var active := active_variant as Dictionary
		var block := active["block"] as GateriScenarioCompiledBlock
		if block.kind not in [Schema.ACTION_DOWN, Schema.ACTION_SET_AXIS]:
			continue
		if StringName(active["phase"]) == PHASE_RELEASE:
			continue
		active["auto_closed"] = true
		# Terminal closure can be discovered on the scheduler tick that opened this Down. Preserve
		# one consumed press tick; the next tick advances to sustain and emits the real release.
		if StringName(active["phase"]) == PHASE_PRESS:
			continue
		if block.terminal_closure == Schema.CLOSURE_ADMIN:
			_close_span(active, Schema.CLOSURE_ADMIN)
			(runtime["active"] as Array).erase(active)
			continue
		if _needs_release_tick(block):
			active["phase"] = PHASE_RELEASE
		else:
			_close_span(active, Schema.CLOSURE_AUTO)
			(runtime["active"] as Array).erase(active)


func _compose_channel_state(adapter: GateriScenarioActorAdapter, runtime: Dictionary, tick_us: int) -> Dictionary:
	# Start from the explicit neutral baseline. Nothing is inherited from a constructor default,
	# from the previous tick, or from another actor.
	var profile := adapter.channel_profile()
	var state_dict := profile.neutral_state()
	var claimed: Dictionary = {}
	for active_variant: Variant in (runtime["active"] as Array):
		var active := active_variant as Dictionary
		var block := active["block"] as GateriScenarioCompiledBlock
		if not block.is_channel_block():
			continue
		if claimed.has(block.channel):
			var other := (claimed[block.channel] as Dictionary)["block"] as GateriScenarioCompiledBlock
			_errors.append("%s and %s both wrote channel %s on tick %d." % [
				_block_label(block), _block_label(other), String(block.channel), _tick,
			])
			_request_finish(&"failed")
			return state_dict
		claimed[block.channel] = active
		var kind := profile.kind_of(block.channel)
		state_dict[block.channel] = _channel_value(kind, StringName(active["phase"]), block, active, tick_us)
	return state_dict


static func _channel_value(kind: int, phase: StringName, block: GateriScenarioCompiledBlock, active: Dictionary, tick_us: int) -> Dictionary:
	match kind:
		Schema.ChannelKind.PULSE:
			return {"pulse": phase == PHASE_PRESS}
		Schema.ChannelKind.PRESS_HOLD_RELEASE:
			return {
				"pressed": phase == PHASE_PRESS,
				"held": phase != PHASE_RELEASE,
				"released": phase == PHASE_RELEASE,
			}
		Schema.ChannelKind.PRESS_HOLD:
			return {"pressed": phase == PHASE_PRESS, "held": phase != PHASE_RELEASE}
		Schema.ChannelKind.LEVEL:
			return {"level": phase != PHASE_RELEASE}
		Schema.ChannelKind.VECTOR2:
			return {"vector": block.vector if phase != PHASE_RELEASE else Vector2.ZERO}
		Schema.ChannelKind.POINTER:
			return GateriPointerValue.for_tick(_pointer_authored(block, active, tick_us), phase == PHASE_PRESS, phase != PHASE_RELEASE)
	return {}


## The pointer value a segment holds this tick: its authored one, with the position a UI target resolved to when the segment
## opened, or, for a sweep, the point this tick has reached on the line between its two ends (a whole pixel, the last tick
## on the far end). The program is never changed: a loop or a second run resolves again.
static func _pointer_authored(block: GateriScenarioCompiledBlock, active: Dictionary, tick_us: int) -> Dictionary:
	if block.anchor.is_empty():
		return block.pointer
	if active.has("unresolved"):
		return GateriPointerValue.neutral()
	var authored := block.pointer.duplicate()
	if block.sweep:
		var travelled := clampf(float(int(active["elapsed_us"]) + tick_us) / float(maxi(1, block.duration_us)), 0.0, 1.0)
		authored[GateriPointerValue.KEY_POSITION] = GateriPointerValue.snap((active["from"] as Vector2).lerp(active["to"] as Vector2, travelled))
	else:
		authored[GateriPointerValue.KEY_POSITION] = active["position"]
	return authored


## Resolves the UI targets of the segment `active` just opened, at the head of this tick (the settle segment before it
## kept the tick before for layout). A target the host cannot answer fails the run, naming the block and the target.
func _resolve_pointer_anchors(block: GateriScenarioCompiledBlock, active: Dictionary) -> void:
	var from := GateriPointerBlocks.resolve(block.anchor, _ui_target_rect, _ui_bounds)
	var failure := String(from["error"])
	active["position"] = from["position"]
	if block.sweep:
		var to := GateriPointerBlocks.resolve(block.anchor_to, _ui_target_rect, _ui_bounds)
		failure = failure if not failure.is_empty() else String(to["error"])
		active["from"] = from["position"]
		active["to"] = to["position"]
	if not failure.is_empty():
		# The run fails on this tick; its input is neutral, so no press lands at a position nobody resolved.
		active["unresolved"] = true
		_errors.append("%s: %s." % [_block_label(block), failure])
		_request_finish(&"failed")


func _close_span(active: Dictionary, closure: StringName) -> void:
	var block := active["block"] as GateriScenarioCompiledBlock
	var effective_closure := closure
	if bool(active.get("auto_closed", false)) and closure == Schema.CLOSURE_GAMEPLAY:
		effective_closure = Schema.CLOSURE_AUTO
	_observed_spans.append({
		"block_id": block.id,
		"actor": String(block.actor_id),
		"kind": String(block.kind),
		"channel": String(block.channel),
		"label": block.label,
		"start_tick": int(active["start_tick"]),
		"end_tick": _tick,
		"start_us": int(active["start_us"]),
		"end_us": _gameplay_us,
		"closure": String(effective_closure),
		"closure_reason": String(active.get("closure_reason", &"")),
	})
	_open_spans.erase(block.id)


func _administratively_close_open_spans() -> void:
	for block_id_variant: Variant in _open_spans.keys():
		var active := _open_spans[block_id_variant] as Dictionary
		var block := active["block"] as GateriScenarioCompiledBlock
		_observed_spans.append({
			"block_id": block.id,
			"actor": String(block.actor_id),
			"kind": String(block.kind),
			"channel": String(block.channel),
			"label": block.label,
			"start_tick": int(active["start_tick"]),
			"end_tick": _tick,
			"start_us": int(active["start_us"]),
			"end_us": _gameplay_us,
			"closure": String(Schema.CLOSURE_ADMIN),
			"closure_reason": "administrative_stop",
		})
	_open_spans.clear()


func _has_sequential_active(runtime: Dictionary) -> bool:
	for active_variant: Variant in (runtime["active"] as Array):
		var block := (active_variant as Dictionary)["block"] as GateriScenarioCompiledBlock
		if block.parallel or block.kind == Schema.ACTION_DOWN:
			continue
		if block.kind == Schema.ACTION_SET_AXIS and block.duration_us < 0:
			continue
		return true
	return false


func _has_active(runtime: Dictionary) -> bool:
	return not (runtime["active"] as Array).is_empty()


func _track_finished(runtime: Dictionary) -> bool:
	return bool(runtime.get("finished", false)) and not _has_active(runtime)


func _apply_external_event(event: Dictionary) -> void:
	var event_type := StringName(event.get("event_type", ""))
	var payload: Dictionary = event.get("payload", {}) as Dictionary
	if event_type == &"actor_command":
		var actor_id := StringName(payload.get("actor_id", ""))
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter != null:
			adapter.execute_command(StringName(payload.get("command", "")), payload.get("params", {}) as Dictionary)


## Resolve the checkpoint cadence once per run rather than per tick, from the host's request.
## No parameters. Returns void.
func _resolve_checkpoint_cadence() -> void:
	var requested := checkpoint_interval_request
	_checkpoint_ticks = requested if requested >= 1 and requested <= CHECKPOINT_TICK_INTERVAL \
		else CHECKPOINT_TICK_INTERVAL


func _record_checkpoint() -> Dictionary:
	var semantic := _semantic_state()
	_checkpoints.append({"tick": _tick, "gameplay_us": _gameplay_us, "state": semantic})
	checkpoint_recorded.emit(_tick, _gameplay_us, semantic)
	if mode == Mode.EXACT_TAPE and _tape != null:
		var expected := _tape.checkpoint_hash_at(_tick)
		if not expected.is_empty():
			_checkpoints_compared += 1
			if _compare_semantic(expected, _tape.checkpoint_state_at(_tick), GateriScenarioTape.hash_state(semantic), semantic):
				_checkpoint_bucket_straddles += 1
	return semantic


# Records the first divergence of `semantic` from the recording's state at this tick (a checkpoint, or `semantic_track`'s
# tick); true when the two hashes differ by one quantisation bucket only (a straddle, counted by the caller).
func _compare_semantic(expected: String, expected_state: Dictionary, actual: String, semantic: Dictionary) -> bool:
	# A differing hash is not yet a divergence. Every recorded number is snapped onto a grid
	# whose step is already declared to be below any gameplay decision -- but snapping does
	# not absorb noise, it moves the cliff to the bucket edge. Two runs that settle 0.1 um
	# apart astride one land in different buckets and hash differently, which is a false
	# divergence on a body that never moved: seen the moment captures began checkpointing
	# every tick instead of every thirtieth, as `expected (13.15, 0.901, -10.0), got
	# (13.15, 0.9, -10.0)`. Adjacent buckets are what the snapping was trying to say were the
	# same; anything further apart is not.
	if actual != expected and _adjacent_state(expected_state, semantic):
		return true
	elif actual != expected and _divergence.is_empty():
		_divergence = {
			"tick": _tick,
			"gameplay_us": _gameplay_us,
			"expected_hash": expected,
			"actual_hash": actual,
			"first_divergent_field": _first_divergent_field(expected_state, semantic),
			"divergent_field_count": _divergent_field_count(expected_state, semantic),
		}
		# Naming the field without its two values leaves the reader to rediscover the
		# magnitude by hand, which is the difference between "a float moved in the last
		# digit" and "the body went somewhere else". One field, both sides, bounded.
		var field := String(_divergence.get("first_divergent_field", ""))
		_divergence["expected_value"] = str(_value_at_path(expected_state, field))
		_divergence["actual_value"] = str(_value_at_path(semantic, field))
		diagnostic_reported.emit(GateriScenarioRunVerdict.divergence_message(_divergence))
	return false


## Read a dotted semantic path out of a checkpoint state.
## state is a checkpoint dictionary; path is what `_first_divergent_field` returned. Returns the
## value, or "<missing>" when the path does not resolve — which is itself the answer for a field one
## side never recorded.
static func _value_at_path(state: Dictionary, path: String) -> Variant:
	if path.is_empty():
		return "<none>"
	var cursor: Variant = state
	for segment in path.split("."):
		if not (cursor is Dictionary):
			return "<missing>"
		var branch := cursor as Dictionary
		if branch.has(segment):
			cursor = branch[segment]
		elif branch.has(StringName(segment)):
			cursor = branch[StringName(segment)]
		else:
			return "<missing>"
	return cursor


## Whether two checkpoint states differ only by landing in adjacent quantisation buckets.
##
## Everything non-numeric must match outright: a different action, a different target, a different
## life state is a divergence whatever its neighbours do. Numbers are allowed to sit one step apart,
## because that is the distance the recording already declared meaningless when it snapped them, and
## a bucket edge can put two equal-to-a-micrometre values on either side of it. Two steps is not a
## boundary effect; it is motion.
static func _adjacent_state(expected: Variant, actual: Variant) -> bool:
	if expected is Dictionary and actual is Dictionary:
		var left := expected as Dictionary
		var right := actual as Dictionary
		if left.size() != right.size():
			return false
		for key: Variant in left:
			if not right.has(key) or not _adjacent_state(left[key], right[key]):
				return false
		return true
	if expected is Array and actual is Array:
		var left_array := expected as Array
		var right_array := actual as Array
		if left_array.size() != right_array.size():
			return false
		for index in range(left_array.size()):
			if not _adjacent_state(left_array[index], right_array[index]):
				return false
		return true
	if expected is Vector3 and actual is Vector3:
		# Positions and velocities are the vectors, and both are snapped at the position step. Compared
		# per axis: `Vector3 <= Vector3` is a lexicographic ordering, not a component-wise bound, and
		# would call a body that moved a metre in z "adjacent" for having a smaller x.
		var gap := ((expected as Vector3) - (actual as Vector3)).abs()
		var bound := GateriScenarioActorAdapter.CHECKPOINT_POSITION_STEP * 1.5
		return gap.x <= bound and gap.y <= bound and gap.z <= bound
	if expected is float and actual is float:
		return absf(float(expected) - float(actual)) \
			<= GateriScenarioActorAdapter.CHECKPOINT_SCALAR_STEP * 1.5
	return expected == actual


## How many leaf fields of `actual` differ from `expected` (a field only one side holds counts once): the `fields=` of a
## best-effort replay's `REPLAY_INEXACT` line.
static func _divergent_field_count(expected: Dictionary, actual: Dictionary) -> int:
	var count := 0
	for key: Variant in expected.keys():
		var other_key: Variant = key if actual.has(key) else (String(key) if actual.has(String(key)) else StringName(key))
		if not actual.has(other_key):
			count += 1
			continue
		var left: Variant = expected[key]
		var right: Variant = actual[other_key]
		if left is Dictionary and right is Dictionary:
			count += _divergent_field_count(left as Dictionary, right as Dictionary)
		elif str(left) != str(right):
			count += 1
	for key: Variant in actual.keys():
		if not expected.has(key) and not expected.has(String(key)) and not expected.has(StringName(key)):
			count += 1
	return maxi(count, 1)


static func _first_divergent_field(expected: Dictionary, actual: Dictionary, prefix := "") -> String:
	# Empty dictionaries are equal when both sides are empty. If only the actual side has data,
	# report its first stable key instead of claiming an unknown missing recorded state.
	if expected.is_empty():
		if actual.is_empty():
			return ""
		var actual_keys: Array = actual.keys()
		actual_keys.sort_custom(func(left: Variant, right: Variant) -> bool:
			return String(left) < String(right)
		)
		var first_actual_key := String(actual_keys[0])
		return first_actual_key if prefix.is_empty() else "%s.%s" % [prefix, first_actual_key]
	var keys: Array = expected.keys()
	keys.sort_custom(func(left: Variant, right: Variant) -> bool:
		return String(left) < String(right)
	)
	for key_variant: Variant in keys:
		var key := String(key_variant)
		var path := key if prefix.is_empty() else "%s.%s" % [prefix, key]
		if not actual.has(key_variant) and not actual.has(key):
			return path
		var left: Variant = expected[key_variant] if expected.has(key_variant) else expected[key]
		var right: Variant = actual[key_variant] if actual.has(key_variant) else actual[key]
		if left is Dictionary and right is Dictionary:
			var nested := _first_divergent_field(left as Dictionary, right as Dictionary, path)
			if not nested.is_empty():
				return nested
			continue
		if str(left) != str(right):
			return path
	# Hashes also differ when replay adds a key that the recording did not contain. Walk actual
	# keys after the expected side so the report names that first extra semantic field.
	var extra_keys: Array = actual.keys()
	extra_keys.sort_custom(func(left: Variant, right: Variant) -> bool:
		return String(left) < String(right)
	)
	for key_variant: Variant in extra_keys:
		if expected.has(key_variant) or expected.has(String(key_variant)):
			continue
		var key := String(key_variant)
		return key if prefix.is_empty() else "%s.%s" % [prefix, key]
	return ""


func _tick_gameplay_us() -> int:
	# Exact playback reuses the recorded gameplay step. This keeps a tape in its original clock
	# domain even when the current recipe or global time authority has a different profile.
	if mode == Mode.EXACT_TAPE:
		var recorded_segment := _tape_clock_segment_for_tick(_tick)
		var recorded_step := int(recorded_segment.get("tick_gameplay_us", 0))
		if recorded_step > 0:
			return recorded_step
	# The authoritative logical step is the same scaled delta consumed by the actors, combat, AI
	# and projectiles. A recipe clock profile is applied through the game's
	# time controller before the run starts; multiplying it here as well would create a second
	# scenario-only clock and make authored input timing disagree with production gameplay.
	var ticks := maxi(1, _clock.tick_rate())
	return int(round(1_000_000.0 * _clock.time_scale() / float(ticks)))


func _record_clock_segment(force: bool) -> void:
	var ticks := maxi(1, _clock.tick_rate())
	var scale := float(_clock.time_scale())
	var gameplay_scale := 1.0
	var tick_us := _tick_gameplay_us()
	if mode == Mode.RECIPE and _program != null:
		gameplay_scale = _program.gameplay_scale
	if mode == Mode.EXACT_TAPE:
		var recorded_segment := _tape_clock_segment_for_tick(_tick)
		if not recorded_segment.is_empty():
			ticks = int(recorded_segment.get("physics_ticks_per_second", ticks))
			scale = float(recorded_segment.get("engine_time_scale", scale))
			tick_us = int(recorded_segment.get("tick_gameplay_us", tick_us))
			gameplay_scale = float(recorded_segment.get("gameplay_scale", gameplay_scale))
	if not force and not _clock_segments.is_empty():
		var last := _clock_segments.back() as Dictionary
		if int(last.get("physics_ticks_per_second", 0)) == ticks \
				and is_equal_approx(float(last.get("engine_time_scale", 0.0)), scale) \
				and is_equal_approx(float(last.get("gameplay_scale", 1.0)), gameplay_scale) \
				and int(last.get("tick_gameplay_us", 0)) == tick_us:
			return
	var segment := {
		"id": _clock_segments.size(),
		"start_tick": _tick,
		"start_gameplay_us": _gameplay_us,
		"physics_ticks_per_second": ticks,
		"engine_time_scale": scale,
		"tick_gameplay_us": tick_us,
		"gameplay_scale": gameplay_scale,
	}
	_clock_segments.append(segment)
	# Announced as it happens, so a recorder can write it into the hashed replay stream at the tick
	# it actually belongs to. Collecting the segments and replaying them after the run is over is
	# what produced tapes whose clock envelope and hashed stream disagreed: the replay contract
	# refuses an out-of-order tick, and by the end of a recording every segment's start tick is in
	# the past.
	clock_segment_recorded.emit(segment.duplicate(true))


func _tape_clock_segment_for_tick(tick: int) -> Dictionary:
	if _tape == null:
		return {}
	var selected: Dictionary = {}
	var selected_tick := -1
	for segment_variant: Variant in _tape.clock_segments:
		var segment := segment_variant as Dictionary
		var start_tick := int(segment.get("start_tick", -1))
		if start_tick <= tick and start_tick >= selected_tick:
			selected = segment
			selected_tick = start_tick
	return selected


func _begin_fast_forward() -> void:
	# Accelerated review reuses the project's own time authority with precision preservation, so
	# the logical gameplay step is unchanged and only wall-clock time is compressed.
	if _fast_forward_active:
		return
	# the game's time controller's existing base-speed seam preserves the ordinary 1x logical step. A
	# non-default recipe profile has a different logical step (for example 1/120 s at 0.5x), so
	# replacing it with 4x would change the simulation being sought. Replay that uncommon profile
	# without wall-clock acceleration until the time authority grows a separately composable review
	# multiplier; deterministic correctness is more important than a faster scrub.
	if not is_equal_approx(_profile_speed_for_run, 1.0):
		return
	_fast_forward_speed_before_seek = _clock.review_speed()
	if _clock.set_review_speed(4.0, true):
		_fast_forward_active = true


func _end_fast_forward() -> void:
	if not _fast_forward_active:
		return
	_clock.set_review_speed(_fast_forward_speed_before_seek, true)
	_fast_forward_active = false


func _apply_clock_profile() -> bool:
	_release_clock_profile()
	_profile_speed_for_run = _clock_profile_speed()
	if is_equal_approx(_profile_speed_for_run, 1.0):
		return true
	_profile_speed_before_run = _clock.review_speed()
	# Combining an already-active QA speed with an authored clock profile through one scalar would
	# lose one layer's precision contract. Fail closed instead of running actors and the scheduler in
	# subtly different time domains.
	if not is_equal_approx(_profile_speed_before_run, 1.0):
		return false
	var preserve_precision := _program.preserve_precision if mode == Mode.RECIPE and _program != null else true
	_profile_speed_applied = _clock.set_review_speed(_profile_speed_for_run, preserve_precision)
	return _profile_speed_applied


func _release_clock_profile() -> void:
	if not _profile_speed_applied:
		return
	_clock.set_review_speed(_profile_speed_before_run, true)
	_profile_speed_applied = false


func _clock_profile_speed() -> float:
	if mode == Mode.RECIPE and _program != null:
		return _program.gameplay_scale
	if mode == Mode.EXACT_TAPE and _tape != null and not _tape.clock_segments.is_empty():
		return float((_tape.clock_segments[0] as Dictionary).get("gameplay_scale", 1.0))
	return 1.0


func _request_finish(status: StringName) -> void:
	if status == &"failed" or _pending_finish_status == &"":
		_pending_finish_status = status


func _semantic_state() -> Dictionary:
	var semantic: Dictionary = {}
	for actor_variant: Variant in _adapters.keys():
		var actor_id := StringName(actor_variant)
		semantic[String(actor_id)] = (_adapters[actor_id] as GateriScenarioActorAdapter).checkpoint_state()
	if _world_digest.is_valid():
		semantic[String(WORLD_STATE_KEY)] = String(_world_digest.call())
	if _world_state.is_valid():
		semantic.merge(_world_state.call() as Dictionary, true)
	return semantic


## Each adapter's `position_field()` (Vector3 or Vector2) in actor-id text order, not interned-address order (a StringName sort orders by interned address, which is process history).
func _actor_positions() -> Array:
	var ids: Array[String] = []
	for actor_variant: Variant in _adapters.keys():
		ids.append(String(StringName(actor_variant)))
	ids.sort()
	var positions: Array = []
	for actor_id: String in ids:
		var adapter := _adapters[StringName(actor_id)] as GateriScenarioActorAdapter
		var observed := adapter.observe()
		if observed.get(adapter.position_field()) is Vector3 or observed.get(adapter.position_field()) is Vector2:
			positions.append(observed[adapter.position_field()])
	return positions


func _finish(status: StringName) -> void:
	if state in [State.FINISHED, State.FAILED]:
		return
	_administratively_close_open_spans()
	_end_fast_forward()
	var result := _build_result(status)
	if _defer_terminal_reset:
		# Keep the exact post-tail production pose inert for one evidence frame. The gameplay subtree
		# remains paused so no physical input/render-loop work can mutate it after the semantic hash
		# and telemetry sample were recorded. Capture releases this hold explicitly after rendering.
		_terminal_reset_pending = true
		_set_tree_paused(true)
	else:
		for adapter_variant: Variant in _adapters.values():
			(adapter_variant as GateriScenarioActorAdapter).administrative_reset()
		_set_tree_paused(false)
	_release_clock_profile()
	_set_state(State.FAILED if status == &"failed" else State.FINISHED)
	run_finished.emit(result)


func _build_result(status: StringName) -> Dictionary:
	return {
		"status": String(GateriScenarioRunVerdict.status(status, _divergence)),
		"mode": mode,
		"ticks": _tick,
		"gameplay_us": _gameplay_us,
		"errors": GateriScenarioRunVerdict.errors(_errors, _divergence),
		"observed_spans": _observed_spans.duplicate(true),
		"bookmarks": _bookmarks.duplicate(true),
		"clock_segments": _clock_segments.duplicate(true),
		# The list, not a deep copy of every sampled state: the entries are written once when sampled and replaced wholesale at the
		# next run's start, so a result that shares them is never changed under its reader, and a take's stop frame no longer pays
		# for the take's length in checkpoints.
		"checkpoints": _checkpoints.duplicate(),
		# What this replay actually compared against the tape, which is the only number a gate may
		# assert on. See `_tape_checkpoint_ticks`.
		"checkpoints_compared": _checkpoints_compared,
		"checkpoint_bucket_straddles": _checkpoint_bucket_straddles,
		"semantic_ticks_compared": semantic_track.compared,
		"semantic_tick_straddles": semantic_track.straddles,
		"checkpoints_expected": _tape_checkpoint_ticks.size(),
		"divergence": _divergence.duplicate(true),
		"final_state_hash": GateriScenarioTape.hash_state(_semantic_state()),
		"content_hash": _program.content_hash if _program != null else "",
	}


func _set_state(next: int) -> void:
	if state == next:
		return
	state = next
	state_changed.emit(state)


func _set_tree_paused(value: bool) -> void:
	var tree := get_tree()
	if tree != null:
		tree.paused = value


func _block_label(block: GateriScenarioCompiledBlock) -> String:
	return "%s block %d (%s)" % [String(block.actor_id), block.index, block.label]
