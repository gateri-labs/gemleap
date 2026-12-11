class_name GateriWorkbenchRecording
extends Node
## Arm, countdown, record, stop and save: the recording session. A recording is the intent the game's actors consumed, tick by
## tick, observed through the adapter's `consumed_intent_snapshot` seam and stored exactly as the toolkit's recorder takes it;
## the workbench never listens to raw input for the tape. What the operator sees while recording is the game and one bar.
##
## How the take was made travels with it (`provenance.pacing`): the render scale, the renderer and the frames that ran more
## than one simulation tick, so a take made on a box that could not keep up is told from a clean one.

const COUNTDOWN_SECONDS := 3
## A recording crashes with its data in memory unless it is written out; the partial tape is rewritten this often.
const FLUSH_SECONDS := 5.0
const BAR_REFRESH_SECONDS := 0.1
## The crash journal: one JSON line of header, then one line per recorded tick, appended as the take runs. Writing the whole tape
## again every few seconds cost 50 ms at 60 s of take and grew with it (measured, docs/WORKBENCH.md); an append costs the new ticks only.
const RECOVERY_FILE := "recording_recovery.tape.json.part"
## Basic's longest live take: 60 s of simulated time, so 60 x the project's physics tick rate in ticks. Reaching it closes the
## take exactly as Stop does, so the tape is whole and replays exactly.
const BASIC_TAKE_LIMIT_SECONDS := 60

## A finished take reached the disk (`path`) or could not (`path` is "" and `errors` says why). The write runs on a worker, so a
## stop frame costs the closing of the tape and never its serialisation, which grows with the take.
signal take_written(path: String, errors: PackedStringArray)
## A take was closed (before its file is written): the tape it became, which is also the tape in hand.
signal take_finished(tape: GateriScenarioTape)

var _wb: GateriWorkbench
var recorder := GateriScenarioRecorder.new()
var _recording := false
var _countdown := 0.0
var _observed: Array[GateriScenarioActorAdapter] = []
var _elapsed := 0.0
var _flush_in := FLUSH_SECONDS
## Seconds between partial-tape writes; a contract shortens it.
var flush_seconds := FLUSH_SECONDS
## The longest a live take may run, in simulation ticks; 0 is no limit, below 0 is Basic's 60 s at the project's tick rate. Only the
## workbench's live recording reads it: never the tape format, the runner, authored runs, replay, verify or the judge. A panel that
## records without the limit sets it to 0 (the seam is this property; there is no key and no check).
var take_limit_ticks := -1:
	set(value):
		take_limit_ticks = value
		_refresh_limit_tooltip()
var _bar_in := 0.0
## The compiled program's own duration limit, put back when the take ends: authored runs keep it.
var _program_limit_us := -1
var _last_input := "awaiting first sample"
var _layout_before: StringName = GateriWorkbench.LAYOUT_EDIT
var _camera_before: StringName = &""
var _steps_before := 8
var _frames := 0
var _frames_multi_tick := 0
var _longest_frame_us := 0
var _ticks_this_frame := 0
var _saved_paths: Array[String] = []
var _saved_tape: GateriScenarioTape
## Journal lines recorded since the last append.
var _journal := PackedStringArray()
## The journal file's first line, kept to begin the file again if it vanishes mid-take; whether its loss was reported.
var _journal_header := ""
var _journal_lost_reported := false
## The worker writing the closed take, -1 when none is. One at a time: a second take waits for the first.
var _write_task := -1
var _write_path := ""
var _write_tape: GateriScenarioTape
var _write_errors := PackedStringArray()
var _write_done := Callable()
## True from the end of the countdown until the runner starts, on the next physics frame's `physics_frame` signal.
var _start_pending := false
## The tick a branch take began at (the take shares every tick before it with `_branch_base`), -1 for a plain take.
var _branch_tick := -1
## Checkpoints the runner has sampled that this take has accounted for, and the last tick it put on the tape.
var _checkpoints_streamed := 0
var _last_checkpoint_tick := -1
var _branch_base: GateriScenarioTape
## What the closing work of the last stop took in each part, in microseconds, in the order it ran. A stop that costs more than
## the 16.6 ms of one frame names the part here; the numbers are read after the fact and change nothing the stop does.
var stop_sections_us: Dictionary = {}
var _section_mark_us := 0


## Runs before the runner's head (-60) so the take starts at the top of a physics frame and tick 0 gets the game's step, as a replay's does.
func _init() -> void:
	process_physics_priority = -100


const RECORD_TOOLTIP := "Record a take. Three seconds frozen, then your input is recorded."


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	_wb.commands.register(&"record", "Record", "record", RECORD_TOOLTIP, toggle)
	_wb.commands.bind_button(_wb.get_node("%Record") as Button, &"record")
	_wb.transport.refresh()
	_refresh_limit_tooltip()
	_wb.runner.tick_advanced.connect(func(_tick: int, _us: int) -> void: _ticks_this_frame += 1)
	var recovery := GateriScenarioStore.PROJECT_SCRATCH_ROOT.path_join(RECOVERY_FILE)
	if FileAccess.file_exists(recovery):
		var kept := keep_earlier_journal(recovery)
		_wb.report("A recording from an earlier session ended before it was saved. The workbench cannot turn what is left into a tape; the raw log of its ticks is kept at %s, for support or to delete." % ProjectSettings.globalize_path(kept), true)


## The Record button names the limit while there is one, and says nothing once a panel has lifted it.
func _refresh_limit_tooltip() -> void:
	if _wb != null:
		_wb.commands.set_tooltip(&"record", RECORD_TOOLTIP + (" " + limit_text() if effective_limit_ticks() > 0 else ""))


## What the window tells the operator about the take limit, before the first take and when a take reaches it.
func limit_text() -> String:
	return "A live take stops at %d s." % roundi(float(effective_limit_ticks()) / float(maxi(1, Engine.physics_ticks_per_second)))


## Ticks a take may run: the take limit, whatever the scenario's own `max_duration_s` says (the take lifts that limit for the
## compiled program it records on, and an exact replay has no program, so the tape always fits). 0 is no limit.
func effective_limit_ticks() -> int:
	if take_limit_ticks < 0:
		return BASIC_TAKE_LIMIT_SECONDS * maxi(1, Engine.physics_ticks_per_second)
	return take_limit_ticks


func is_recording() -> bool:
	return _recording


func is_counting_down() -> bool:
	return _countdown > 0.0 or _start_pending


## True while the live take is a branch from a checkpoint of another tape.
func is_branch() -> bool:
	return _recording and _branch_tick >= 0


## Starts a take from a world that already stands at `tick` of a restored run, as a branch of the tape `base`: `base` is the tape
## the take extends (everything before `tick`, as the caller prepared it), the runner is paused at `tick` in its exact mode, and no
## countdown runs here (the caller's restore owns that). From here the take is the session every take is: the crash journal, the
## pacing facts, the take limit, custody of the pointer and every other input, the stop keys, and the save when it ends. Returns
## false, and says why, when the take cannot start.
func begin_from_checkpoint(base: GateriScenarioTape, tick: int) -> bool:
	if _recording or _countdown > 0.0 or _start_pending:
		return _refuse("A recording is already running.")
	if _wb.host == null or _wb.document == null or base == null:
		return _refuse("Open a scenario and a tape to branch from first.")
	if _wb.runner.state != GateriScenarioRunner.State.PAUSED or _wb.runner.current_tick() != tick:
		return _refuse("The world is not at tick %d, so a take cannot begin from it." % tick)
	var adapters := _wb.host.actor_adapters()
	_observed.clear()
	for adapter_variant: Variant in adapters.values():
		var adapter := adapter_variant as GateriScenarioActorAdapter
		if adapter.records_consumed_intent():
			_observed.append(adapter)
	if _observed.is_empty():
		return _refuse("No actor of this host records consumed intent, so there is nothing to record.")
	_branch_tick = tick
	_branch_base = base
	_layout_before = _wb.layout()
	var failure := _begin_take(adapters, base)
	if not failure.is_empty():
		_branch_tick = -1
		_branch_base = null
		return _refuse(failure)
	# The run being restored already holds checkpoints: the ones from the branch tick on belong to this take.
	for checkpoint: Dictionary in _wb.runner.checkpoints():
		var checkpoint_tick := int(checkpoint.get("tick", 0))
		if checkpoint_tick >= maxi(0, _branch_tick):
			recorder.record_checkpoint(checkpoint_tick, checkpoint.get("state", {}) as Dictionary)
			_last_checkpoint_tick = checkpoint_tick
	_checkpoints_streamed = _wb.runner.checkpoint_count()
	_recording = true
	_wb.runner.mode = GateriScenarioRunner.Mode.RECORD
	_wb.view_container().grab_focus()
	_wb.set_layout(GateriWorkbench.LAYOUT_RECORD)
	_wb.runner.resume()
	_wb.transport.refresh()
	_wb.report("Recording from tick %d. Play normally. Stop with %s or %s.%s" % [tick, OS.get_keycode_string(_wb.custody.key_record), OS.get_keycode_string(_wb.custody.key_stop), (" " + limit_text() if effective_limit_ticks() > 0 else "")])
	return true


func _refuse(reason: String) -> bool:
	_wb.report(reason, true)
	return false


func toggle() -> void:
	if _recording:
		finish(&"operator")
	elif _countdown <= 0.0:
		arm()


## Rebuilds the authored baseline and freezes gameplay at once: the workbench is `ALWAYS`, so its countdown runs, but an
## autonomous actor cannot grow an unrecorded pre-roll that an exact replay could not reproduce.
func arm() -> void:
	if _recording or _countdown > 0.0 or _start_pending:
		return
	if _wb.host == null:
		_wb.report("Set the host scene first: Project Settings, gateri_replay/host_scene (docs/START_GUIDE.md, step B-4), then reopen the workbench.", true)
		return
	if _wb.document == null:
		return
	# A take arms from the authored baseline; rebuilding the world under a runner that is still ticking would start it from a moved world.
	if _wb.runner.state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]:
		_wb.report("Stop the run before recording: a take starts from the authored baseline.", true)
		return
	_wb.recompile()
	if _wb.program == null or not _wb.program.is_valid() or not _wb.apply_document():
		return
	# A game that installs its actions at run time has them now; a conflict it added since the window opened is said before the take.
	_wb.custody.check_hotkey_conflicts()
	if _wb.host.actor_adapters().values().filter(func(adapter: GateriScenarioActorAdapter) -> bool: return adapter.records_consumed_intent()).is_empty() \
			and GateriWorkbenchCustody.door_actor(_wb.host.actor_adapters()) == null:
		_wb.report("No actor of this host records consumed intent or takes a pointer, so there is nothing to record.", true)
		return
	var door := GateriWorkbenchCustody.door_actor(_wb.host.actor_adapters())
	if door != null:
		var lost := GateriWorkbenchCustody.uncaptured_door_channels(door)
		if not lost.is_empty():
			_wb.report("Actor %s takes a pointer and also declares %s, which a take cannot capture: return true from samples_door_channels() and give sample_door_channels() the channel state, or the take would record the mouse alone." % [door.actor_id(), ", ".join(lost)], true)
			return
	get_tree().paused = true
	_countdown = float(COUNTDOWN_SECONDS)
	_wb.commands.set_enabled(&"record", false, "A take is being recorded.")
	_layout_before = _wb.layout()
	_wb.set_layout(GateriWorkbench.LAYOUT_RECORD)
	_show_countdown(COUNTDOWN_SECONDS)
	_wb.report("Recording after a %d s countdown.%s" % [COUNTDOWN_SECONDS, " " + limit_text() if effective_limit_ticks() > 0 else ""])


func _physics_process(delta: float) -> void:
	if _countdown > 0.0:
		_countdown -= delta
		if _countdown <= 0.0:
			_countdown = 0.0
			_begin()
		else:
			_show_countdown(int(ceil(_countdown)))
	if _recording:
		_elapsed += delta
		if effective_limit_ticks() > 0 and _wb.runner.current_tick() >= effective_limit_ticks():
			finish(&"limit")
			return
		_flush_in -= delta
		if _flush_in <= 0.0:
			_flush_in = flush_seconds
			_flush()


func _process(delta: float) -> void:
	if _write_task >= 0 and WorkerThreadPool.is_task_completed(_write_task):
		_complete_write()
	if not _recording:
		return
	_frames += 1
	if _ticks_this_frame > 1:
		_frames_multi_tick += 1
	_ticks_this_frame = 0
	_longest_frame_us = maxi(_longest_frame_us, int(delta * 1_000_000.0))
	_bar_in -= delta
	if _bar_in <= 0.0:
		_bar_in = BAR_REFRESH_SECONDS
		# How to stop is on the banner over the game; this note only counts.
		_wb.set_take_note("Recording %.1f s, %d samples, %s." % [_elapsed, recorder.sample_count(), _last_input])


func _begin() -> void:
	# The engine emits `physics_frame` before it processes any node's physics in that frame (scene_tree.cpp
	# `SceneTree::physics_process`, 4.7.2), so the runner starts ahead of every game node whatever priority the game uses:
	# tick 0 includes the game's first step, exactly as an exact replay's does. Starting here, inside this node's own
	# physics callback, would put tick 0's tail after nodes that had already stepped. Connected before the adapters'
	# observation below, so on that frame the runner is running before an adapter samples tick 0's input.
	_start_pending = true
	get_tree().physics_frame.connect(_start_runner, CONNECT_ONE_SHOT)
	var adapters := _wb.host.actor_adapters()
	_observed.clear()
	for adapter_variant: Variant in adapters.values():
		var adapter := adapter_variant as GateriScenarioActorAdapter
		# A key still down from operating the tool must not appear as a gameplay press.
		adapter.administrative_reset()
		if adapter.records_consumed_intent():
			_observed.append(adapter)
	var errors := _wb.runner.configure(_wb.program, adapters, _wb.host.clock())
	if not errors.is_empty():
		_wb.report(errors[0], true)
		_cancel_pending_start()
		get_tree().paused = false
		_end_session()
		return
	# A live take is bounded by the take limit alone. The lift is on the compiled program, never the document, so the scenario's
	# hash, and every tape bound to it, is untouched.
	_program_limit_us = _wb.program.max_duration_us
	_wb.program.max_duration_us = (effective_limit_ticks() + 1) * (1_000_000 / maxi(1, Engine.physics_ticks_per_second)) if effective_limit_ticks() > 0 else 1 << 60
	var failure := _begin_take(adapters, null)
	if not failure.is_empty():
		_wb.report(failure, true)
		_cancel_pending_start()
		get_tree().paused = false
		_end_session()
		return


## What every take sets up the same way, from a countdown or from a restored checkpoint: the recorder (on `base` when the take
## extends a tape), the observation of what the actors consume, the journal, the gameplay camera and the pacing counters.
## Returns "" when the take is under way, otherwise the plain reason it stopped before it began (nothing is left connected).
func _begin_take(adapters: Dictionary, base: GateriScenarioTape) -> String:
	# The door opens first: every adapter it told must answer that it is live, or the take stops before it holds anything.
	_wb.custody.begin_door(adapters)
	var refusal := _wb.custody.live_take_refusal()
	if not refusal.is_empty():
		_wb.custody.end_door()
		return refusal
	var document := _wb.document
	recorder.begin(adapters, _wb.host.content_hash(), document.seed_value, _wb.initial_semantic_state(),
			Engine.physics_ticks_per_second, document.uuid, document.content_hash(),
			GateriScenarioViewport.stamp(_wb.host.tape_provenance(document), _wb.game_viewport().size),
			_wb.host.rules_domains(document))
	if base != null:
		# The base's index is built here, at the start, so it grows with the take instead of being built in the stop frame.
		recorder.adopt(base)
	for adapter: GateriScenarioActorAdapter in _observed:
		adapter.consumed_intent_snapshot.connect(_on_intent_consumed.bind(adapter.actor_id()))
		adapter.start_consumed_intent_observation()
	_wb.runner.clock_segment_recorded.connect(_on_clock_segment)
	# Checkpoints go onto the tape as the runner samples them: gathered in the stop frame, the take's semantic states were copied
	# and hashed there (48 ms for 60 s of a real game).
	_checkpoints_streamed = 0
	_last_checkpoint_tick = -1
	_wb.runner.checkpoint_recorded.connect(_on_checkpoint)
	_start_journal(document)
	_take_gameplay_camera()
	_steps_before = Engine.max_physics_steps_per_frame
	# A frame that runs several ticks is a frame the operator reacted to late: refuse the catch-up and count the lag instead.
	Engine.max_physics_steps_per_frame = 1
	_frames = 0
	_frames_multi_tick = 0
	_longest_frame_us = 0
	_ticks_this_frame = 0
	_elapsed = 0.0
	_flush_in = flush_seconds
	_last_input = "no input yet"
	return ""


func _cancel_pending_start() -> void:
	_start_pending = false
	if get_tree().physics_frame.is_connected(_start_runner):
		get_tree().physics_frame.disconnect(_start_runner)


func _start_runner() -> void:
	_start_pending = false
	_recording = true
	_wb.show_countdown(0)
	_wb.get_viewport().gui_release_focus()
	_wb.view_container().grab_focus()
	_wb.runner.start(GateriScenarioRunner.Mode.RECORD)
	_wb.set_layout(GateriWorkbench.LAYOUT_RECORD)
	_wb.transport.refresh()
	_wb.report("Recording. Play normally; a key still held at Stop gets no release.%s" % (" " + limit_text() if effective_limit_ticks() > 0 else ""))


func _on_intent_consumed(snapshot: Dictionary, source_kind: StringName, actor_id: StringName) -> void:
	if not _recording:
		return
	var segments := _wb.runner.clock_segments()
	recorder.record(actor_id, snapshot, _wb.runner.current_tick(), _wb.runner.current_gameplay_us(), maxi(0, segments.size() - 1), source_kind)
	_journal.append(JSON.stringify(JSON.from_native({"tick": _wb.runner.current_tick(), "actor": String(actor_id), "gameplay_us": _wb.runner.current_gameplay_us(),
			"clock_segment": maxi(0, segments.size() - 1), "source": String(source_kind), "snapshot": snapshot}), "", false, true))
	_last_input = "input: %s" % _input_text(actor_id, snapshot)


## A door actor's `sample_door_channels()` left a declared channel out: the take ends here rather than record without it.
func finish_uncaptured(actor_id: StringName, channel: StringName) -> void:
	_wb.report("Actor %s declares channel %s but its sample_door_channels() holds no value for it; the take stopped." % [actor_id, channel], true)
	finish(&"uncaptured_channel")


## A pointer actor's tick, which the workbench's custody applied through the adapter and hands over to be recorded.
func record_door(actor_id: StringName, snapshot: Dictionary) -> void:
	_on_intent_consumed(snapshot, &"door", actor_id)


func _on_checkpoint(tick: int, _gameplay_us: int, state: Dictionary) -> void:
	_checkpoints_streamed += 1
	# A branch's earlier checkpoints are the source's, already on the tape it extends.
	if not _recording or tick < maxi(0, _branch_tick):
		return
	recorder.record_checkpoint(tick, state)
	_last_checkpoint_tick = tick


func _on_clock_segment(segment: Dictionary) -> void:
	if not _recording or int(segment.get("start_tick", 0)) < maxi(0, _branch_tick):
		return
	var errors := recorder.record_clock_segment(int(segment.get("start_tick", 0)), segment)
	if not errors.is_empty():
		_wb.report("The recording was rejected because its tick timing is invalid: %s" % errors[0], true)


## Ends the recording administratively: the semantic checkpoints go onto the tape (without them a take could never report a
## divergence), no release edge is appended, and the tape becomes the one in hand. `reason` is stored as `stopped_by`.
func finish(reason: StringName) -> void:
	if not _recording:
		return
	stop_sections_us = {}
	_section_mark_us = Time.get_ticks_usec()
	_recording = false
	# `_end_session` below clears the branch, and the saved-text closure still names it.
	var branch_tick := _branch_tick
	_wb.custody.end_door()
	for adapter: GateriScenarioActorAdapter in _observed:
		adapter.stop_consumed_intent_observation()
		adapter.consumed_intent_snapshot.disconnect(_on_intent_consumed.bind(adapter.actor_id()))
	if _wb.runner.clock_segment_recorded.is_connected(_on_clock_segment):
		_wb.runner.clock_segment_recorded.disconnect(_on_clock_segment)
	if _wb.runner.checkpoint_recorded.is_connected(_on_checkpoint):
		_wb.runner.checkpoint_recorded.disconnect(_on_checkpoint)
	_end_section(&"observers")
	# The runner's checkpoints reached the tape as they were sampled. One it sampled that this take did not hear (a branch starts
	# on a run that already has some) is added here, so the tape holds exactly the checkpoints of the run at or after its start.
	if _wb.runner.checkpoint_count() != _checkpoints_streamed:
		for checkpoint: Dictionary in _wb.runner.checkpoints():
			var checkpoint_tick := int(checkpoint.get("tick", 0))
			if checkpoint_tick >= maxi(0, _branch_tick) and checkpoint_tick > _last_checkpoint_tick:
				recorder.record_checkpoint(checkpoint_tick, checkpoint.get("state", {}) as Dictionary)
	_end_section(&"checkpoints")
	var outcome := {"stopped_by": String(reason), "ticks": _wb.runner.current_tick()}
	if _branch_tick >= 0:
		outcome["branched_at"] = _branch_tick
	var tape := recorder.stop_administratively(outcome)
	tape.provenance["pacing"] = _pacing()
	_end_section(&"tape")
	_wb.runner.stop(&"recorded")
	Engine.max_physics_steps_per_frame = _steps_before
	_end_section(&"runner")
	_end_session()
	_end_section(&"session")
	_wb.set_tape(tape, true)
	_end_section(&"set_tape")
	# The recovery journal is closed here (a cheap append) and dropped only once the saved copy exists; a take that could not be
	# saved keeps it, and the next start finds it.
	_flush()
	_journal.clear()
	_end_section(&"journal")
	var held := " A key still held at Stop is marked TRUNCATED HOLD (admin closed)." if tape.has_truncated_hold() else ""
	var limit_seconds := roundi(float(effective_limit_ticks()) / float(maxi(1, Engine.physics_ticks_per_second)))
	var ticks := tape.input_count()
	var shared := _shared_inputs(tape, branch_tick)
	_begin_write(tape, func(saved: String, errors: PackedStringArray) -> void:
		# The take's file is in the Library under its scenario, so the message says what to do next rather than where it is.
		var where := (" Saved as a new take: Play watches it, Save keeps it. File: %s" % ProjectSettings.globalize_path(saved)) if not saved.is_empty() else " NOT saved (%s); the recovery file keeps it." % (errors[0] if not errors.is_empty() else "unknown error")
		if not saved.is_empty() and FileAccess.file_exists(_recovery_path()):
			DirAccess.remove_absolute(_recovery_path())
		if reason == &"limit":
			_wb.report("Saved the first %d s. Pro records any length.%s%s" % [limit_seconds, held, where], saved.is_empty())
		elif branch_tick >= 0:
			_wb.report("Branch recorded from tick %d: %d ticks of input, %d shared with the source.%s%s" % [branch_tick, ticks, shared, held, where], saved.is_empty())
		else:
			_wb.report("Take recorded: %.1f s, %d ticks.%s%s" % [tape.gameplay_duration_us() / 1_000_000.0, ticks, held, where], saved.is_empty()))
	_end_section(&"write_started")
	take_finished.emit(tape)
	_end_section(&"take_finished_listeners")


func _end_section(section: StringName) -> void:
	var now := Time.get_ticks_usec()
	stop_sections_us[section] = now - _section_mark_us
	_section_mark_us = now


## How many of a branch's inputs are the source's: the ones before the branch tick.
static func _shared_inputs(tape: GateriScenarioTape, branch_tick: int) -> int:
	return 0 if branch_tick < 0 else tape.input_count_before_tick(branch_tick)


## Writes the take where the operator will find it again, beside the personal library. A take is already written when it stops, so
## this is for callers (the Library's Save keeps the take with its scenario; this reports where the stop wrote it). The write runs on a worker and is reported
## when it lands (`take_written`); the return is the path the take is going to, "" when there is nothing to save. Deriving an
## editable recipe from the take is a separate, Pro, step.
func save_recording() -> String:
	var tape := _wb.source_tape
	if tape == null:
		_wb.report("Record something first: there is no exact tape to save.", true)
		return ""
	# A take saved when it finished is not written a second time by the Save button.
	if tape == _saved_tape and not _saved_paths.is_empty() and FileAccess.file_exists(_saved_paths[-1]):
		_wb.report("Saved at %s." % ProjectSettings.globalize_path(_saved_paths[-1]))
		return _saved_paths[-1]
	if _write_task >= 0 and tape == _write_tape:
		_wb.report("Still writing %s." % ProjectSettings.globalize_path(_write_path))
		return _write_path
	return _begin_write(tape, func(saved: String, errors: PackedStringArray) -> void:
		if saved.is_empty():
			_wb.report("The recording could not be saved: %s" % errors[0], true)
		else:
			_wb.report("Saved the recording to %s." % ProjectSettings.globalize_path(saved)))


## Starts writing `tape` on a worker; `done(path, errors)` runs on the main thread when it lands. The tape is closed and only
## read from here on, so the worker and the window share it safely.
func _begin_write(tape: GateriScenarioTape, done: Callable) -> String:
	wait_for_write()
	var stem := (_wb.document.name if _wb.document != null else "recording").to_snake_case()
	var stamp := Time.get_datetime_string_from_system(true, false).replace(":", "").replace("-", "")
	_write_path = "%s/%s_%s.tape.json" % [GateriScenarioStore.PERSONAL_ROOT, stem, stamp]
	_write_tape = tape
	_write_done = done
	_write_errors = PackedStringArray()
	var store := _wb.store
	var path := _write_path
	_write_task = WorkerThreadPool.add_task(func() -> void: _write_errors = store.write_tape(tape, path), false, "gateri take write")
	return _write_path


## Blocks until a write in flight has landed and been reported. Close and shutdown call it, so a take is never cut off.
func wait_for_write() -> void:
	if _write_task < 0:
		return
	_complete_write()


func is_writing() -> bool:
	return _write_task >= 0


## A task the pool has finished is still owned by its caller until it is waited for, so every path to here waits.
func _complete_write() -> void:
	WorkerThreadPool.wait_for_task_completion(_write_task)
	_write_task = -1
	var saved := "" if not _write_errors.is_empty() else _write_path
	if not saved.is_empty():
		_saved_paths.append(saved)
		_saved_tape = _write_tape
	var done := _write_done
	var errors := _write_errors
	_write_done = Callable()
	_write_tape = null
	if done.is_valid():
		done.call(saved, errors)
	take_written.emit(saved, errors)


func last_saved_path() -> String:
	return "" if _saved_paths.is_empty() else _saved_paths[-1]


func _end_session() -> void:
	_cancel_pending_start()
	if _program_limit_us >= 0 and _wb.program != null:
		_wb.program.max_duration_us = _program_limit_us
	_program_limit_us = -1
	_branch_tick = -1
	_branch_base = null
	_observed.clear()
	_restore_camera()
	_wb.set_layout(_layout_before)
	_countdown = 0.0
	_recording = false
	_wb.commands.set_enabled(&"record", true)
	_wb.view_container().release_focus()
	_wb.custody.release_pointer()
	_wb.show_countdown(0)
	_wb.set_take_note("")
	_wb.transport.refresh()


## The facts of how this take was made.
func _pacing() -> Dictionary:
	return {
		"frames": _frames,
		"frames_over_one_tick": _frames_multi_tick,
		"longest_frame_ms": snappedf(float(_longest_frame_us) / 1000.0, 0.1),
		"max_physics_steps_per_frame": 1,
		"render_scale": _wb.game_viewport().scaling_3d_scale,
		"renderer": String(ProjectSettings.get_setting("rendering/renderer/rendering_method", "")),
		"display": DisplayServer.get_name(),
	}


## Moves the journal an earlier session left under a name of its own (the file's own time, `recording_recovery.20261204T050835.tape.json.part`),
## so the next take's journal never overwrites it. Returns the path it is at now: the new one, or the old one when it cannot be moved.
static func keep_earlier_journal(path: String) -> String:
	var stamp := Time.get_datetime_string_from_unix_time(FileAccess.get_modified_time(path)).replace("-", "").replace(":", "")
	var stem := RECOVERY_FILE.trim_suffix(".tape.json.part")
	var target := path.get_base_dir().path_join("%s.%s.tape.json.part" % [stem, stamp])
	var counter := 2
	while FileAccess.file_exists(target):
		target = path.get_base_dir().path_join("%s.%s-%d.tape.json.part" % [stem, stamp, counter])
		counter += 1
	if DirAccess.rename_absolute(ProjectSettings.globalize_path(path), ProjectSettings.globalize_path(target)) != OK:
		return path
	return target


func _recovery_path() -> String:
	return GateriScenarioStore.PROJECT_SCRATCH_ROOT.path_join(RECOVERY_FILE)


func _start_journal(document: GateriScenarioDocument) -> void:
	_journal.clear()
	_journal_lost_reported = false
	_journal_header = JSON.stringify({"recovery_journal": 1, "scenario_uuid": document.uuid, "scenario_content_hash": document.content_hash(),
			"seed": document.seed_value, "tick_rate": Engine.physics_ticks_per_second, "started_utc": Time.get_datetime_string_from_system(true),
			"branch_from_tick": _branch_tick, "source_tape_uuid": _branch_base.source_tape_uuid if _branch_base != null else ""}, "", false, true)
	DirAccess.make_dir_recursive_absolute(_recovery_path().get_base_dir())
	var file := FileAccess.open(_recovery_path(), FileAccess.WRITE)
	if file != null:
		file.store_line(_journal_header)


## Appends the ticks recorded since the last call; the cost is the new ticks, never the take so far. The journal is a recovery aid
## and the take itself is held by the recorder, so a journal that cannot be written is dropped (reported once) and never kept:
## kept, it would grow by a line a tick, about 1.5 KB, for as long as the take runs.
func _flush() -> void:
	if _journal.is_empty():
		return
	var file := FileAccess.open(_recovery_path(), FileAccess.READ_WRITE)
	if file == null:
		# The file is gone: another process on this project finished its take and cleared the one shared recovery file. Begin it
		# again with this take's header so the lines written from here on are still a journal of this take.
		DirAccess.make_dir_recursive_absolute(_recovery_path().get_base_dir())
		file = FileAccess.open(_recovery_path(), FileAccess.WRITE)
		if file != null:
			file.store_line(_journal_header)
	if file == null:
		if not _journal_lost_reported:
			_journal_lost_reported = true
			_wb.report("The recovery journal at %s cannot be written (%s); this take is still recorded, but a crash would not leave a journal of it." % [
					ProjectSettings.globalize_path(_recovery_path()), error_string(FileAccess.get_open_error())], true)
		_journal.clear()
		return
	file.seek_end()
	for line: String in _journal:
		file.store_line(line)
	_journal.clear()


## Record through the camera the input is relative to: steering against a view the operator cannot see records a take
## whose directions mean something else.
func _take_gameplay_camera() -> void:
	_camera_before = &""
	for camera: Dictionary in _wb.host.workbench_cameras():
		if bool(camera.get("gameplay", false)):
			var gameplay := StringName(camera.get("id", ""))
			if _wb.transport.current_camera() != gameplay:
				_camera_before = _wb.transport.current_camera()
				_wb.transport.show_camera(gameplay)
			return


func _restore_camera() -> void:
	if _camera_before != &"":
		_wb.transport.show_camera(_camera_before)
	_camera_before = &""


func _input_text(actor_id: StringName, snapshot: Dictionary) -> String:
	var adapter := _wb.host.actor_adapters().get(actor_id, null) as GateriScenarioActorAdapter
	if adapter == null:
		return "?"
	var neutral := adapter.channel_profile().neutral_state()
	var decoded := adapter.decode_intent_snapshot(snapshot)
	var engaged := PackedStringArray()
	for channel: Variant in decoded.keys():
		if decoded[channel] != neutral.get(channel, null):
			engaged.append(String(channel))
	engaged.sort()
	return ", ".join(engaged) if not engaged.is_empty() else "none"


## The countdown, over the game frame and in the status bar; it is gone once the first tick of the take is recorded.
func _show_countdown(seconds: int) -> void:
	_wb.show_countdown(seconds)
	_wb.set_take_note("Recording starts in %d s." % seconds)
