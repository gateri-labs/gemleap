class_name GateriWorkbenchTransport
extends Node
## Play, pause, step, restart, stop, loop, scrub, replay exactly and load a tape: the runner's controls, and what the workbench
## does with a finished run. The runner owns the clock; nothing here writes an actor.

const RENDER_SCALES: Array[float] = [1.0, 0.75, 0.5]

var _wb: GateriWorkbench
var _tape_dialog: FileDialog
## The last take kept as a scenario's recording: once kept, it is no longer an unsaved change.
var _kept_take: GateriScenarioTape
## The tape the running or last exact replay plays, which Restart replays again.
var _exact_tape: GateriScenarioTape


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	var commands := _wb.commands
	commands.register(&"play", "Play", "play", "Play the scenario as it is now.", play)
	commands.register(&"pause", "Pause", "pause", "Pause the run.", toggle_pause)
	commands.register(&"step", "Step", "step", "Advance the paused run by one tick.", step)
	commands.register(&"restart", "Restart", "restart", "Build the scenario's world again and start over.", restart)
	commands.register(&"stop", "Stop", "stop", "Stop the run or the take.", stop)
	commands.register(&"play_original", "Play original recording", "replay", "Play the scenario as it was saved: its kept recording, or its saved actions when it has none. Your new take stays.", play_original)
	commands.register(&"revert_original", "Revert to original", "restart", "Go back to the scenario as it was saved: drop the new take and unsaved edits. The take's file stays in the Library.", revert_original)
	commands.register(&"load_tape", "Load tape", "load", "Load a tape file to replay or verify.", popup_tape_dialog)
	commands.register(&"loop", "Loop", "loop", "Start the run again each time it ends.", func() -> void: pass)
	commands.bind_button(_button(&"Play"), &"play", false)
	commands.bind_button(_button(&"Pause"), &"pause", false)
	commands.bind_button(_button(&"Step"), &"step", false)
	commands.bind_button(_button(&"Restart"), &"restart", false)
	commands.bind_button(_button(&"Stop"), &"stop", false)
	_build_more_menu()
	commands.bind_button(_button(&"LoadTape"), &"load_tape")
	commands.bind_button(_button(&"Loop"), &"loop", false)
	_button(&"Loop").toggled.connect(_wb.runner.set_loop_enabled)
	_wb.runner.state_changed.connect(func(_state: int) -> void: refresh())
	_wb.runner.run_finished.connect(_on_run_finished)
	_wb.runner.loop_restarting.connect(func() -> void: call_deferred("restart"))
	_wb.runner.diagnostic_reported.connect(func(message: String) -> void: _wb.report(message, true))
	_wb.document_changed.connect(_on_document_changed)
	_wb.tape_changed.connect(refresh)
	# An edit changes what Play original and Revert can do, so the ⋯ menu follows the unsaved mark.
	_wb.dirty_changed.connect(refresh)
	# An edit changes the run's length, so the readout's total follows it.
	_wb.dirty_changed.connect(refresh_time)
	_wb.tape_changed.connect(refresh_time)
	_wb.document_changed.connect(refresh_time)
	_wb.runner.state_changed.connect(func(_state: int) -> void: refresh_time())
	_wb.runner.tick_advanced.connect(func(_tick: int, _us: int) -> void: refresh_time())
	_fill_cameras()
	_fill_render_scales()
	refresh()
	refresh_time()


## Each button is enabled by exactly what makes its action possible, so none promises a run or a tape that is not there.
func refresh() -> void:
	var state := _wb.runner.state if _wb.runner != null else GateriScenarioRunner.State.IDLE
	var recording := _wb.recording != null and _wb.recording.is_recording()
	var live := state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]
	var has_program := _wb.program != null and _wb.program.is_valid()
	var commands := _wb.commands
	var busy := "A take is being recorded." if recording else "A run is playing. Stop it first."
	var no_scenario := "Open a scenario first."
	var no_tape := "Record a take or load a tape first."
	commands.set_enabled(&"play", not (recording or live or not has_program), busy if recording or live else no_scenario)
	var paused := state == GateriScenarioRunner.State.PAUSED
	commands.set_label(&"pause", "Resume" if paused else "Pause")
	commands.set_tooltip(&"pause", "Resume the run." if paused else "Pause the run.")
	commands.set_enabled(&"pause", not (recording or not live), "Nothing is running.")
	commands.set_enabled(&"step", not (recording or not live), "Nothing is running.")
	commands.set_enabled(&"restart", not (recording or _wb.document == null), no_scenario if _wb.document == null else busy)
	var counting := _wb.recording != null and _wb.recording.is_counting_down()
	commands.set_enabled(&"stop", live or recording or counting, "Nothing is running.")
	commands.set_tooltip(&"play", "Play your new take, exactly as recorded." if playable_take() != null else "Play the scenario's actions, including unsaved edits.")
	var saved := _wb.document != null and not _wb.document_path.is_empty()
	commands.set_enabled(&"play_original", saved and not (recording or live or _wb.dirty),
			busy if recording or live else ("Save the scenario first: it has no original yet." if not saved else "Your edits to the actions replace the original. Press Revert to original first."))
	commands.set_enabled(&"revert_original", saved and not recording and (_wb.dirty or has_new_take()),
			busy if recording else ("Save the scenario first: it has no original yet." if not saved else "Nothing has changed since it was saved."))
	commands.set_enabled(&"load_tape", not (recording or live), busy)
	if commands.has(&"verify"):
		commands.set_enabled(&"verify", not (recording or live or _wb.tape == null), busy if recording or live else no_tape)
	if commands.has(&"record"):
		commands.set_enabled(&"record", not (live or _wb.document == null or has_program == false), busy if live else no_scenario)


## The time and speed readout: where the run stands in gameplay seconds, how long it is, and the game's time scale. The label
## is written only when its text changes, which at two decimals is once per 10 ms of gameplay, so a tick rarely costs a write.
func refresh_time() -> void:
	var label := _wb.get_node("%TimeReadout") as Label
	var total_us := 0
	if _wb.runner.mode == GateriScenarioRunner.Mode.EXACT_TAPE and _exact_tape != null:
		total_us = _exact_tape.gameplay_duration_us()
	elif _wb.program != null and _wb.program.is_valid():
		total_us = _wb.program.planned_duration_us()
	elif _wb.tape != null:
		total_us = _wb.tape.gameplay_duration_us()
	var scale := float(_wb.host.clock().time_scale()) if _wb.host != null and _wb.host.clock() != null else 1.0
	var now_us := _wb.runner.current_gameplay_us()
	# A run that goes past its plan (the world settling after the last action) shows its real length, never 1.50 / 1.40.
	var text := "Time %.2f / %.2f s   Speed %.1fx" % [now_us / 1_000_000.0, maxi(total_us, now_us) / 1_000_000.0, scale]
	if label.text != text:
		label.text = text


## Play plays the scenario as it is now: the take in hand when it is a take of the open scenario (a new recording, or a take
## opened or loaded), otherwise the actions. An edit to the actions makes the take stale, so Play runs the edited actions.
func play() -> void:
	if playable_take() != null:
		replay_exact()
	else:
		_start_recipe()


## The take Play replays, or null when Play runs the actions. A tape the actions generated on their last run is not a take.
func playable_take() -> GateriScenarioTape:
	var tape := _wb.tape
	if tape == null or tape.kind == GateriScenarioTape.KIND_GENERATED or not scenario_mismatch(tape).is_empty():
		return null
	return tape


## The tape the running or last exact replay plays: the new take, a loaded tape or the original recording.
func exact_tape() -> GateriScenarioTape:
	return _exact_tape


## True while this session's recording is in hand and still belongs to the open scenario: the change Revert to original drops.
func has_new_take() -> bool:
	return _wb.source_tape != null and _wb.tape == _wb.source_tape and _wb.source_tape != _kept_take and scenario_mismatch(_wb.tape).is_empty()


## The Library kept `tape` as a scenario's recording: the new take is saved, so the unsaved mark and Revert let it go.
func mark_kept(tape: GateriScenarioTape) -> void:
	_kept_take = tape
	refresh()
	_wb.refresh_take_state()


## Plays the scenario as it was saved: its kept recording when it has one, otherwise its saved actions. The take in hand stays,
## so Play goes back to the new take after.
func play_original() -> void:
	if _wb.document == null or _wb.document_path.is_empty() or _wb.dirty:
		return
	var kept_path := GateriWorkbenchLibrary.kept_take_path(_wb.document_path)
	if not FileAccess.file_exists(kept_path):
		_start_recipe()
		if _wb.runner.state == GateriScenarioRunner.State.RUNNING:
			_wb.report("Playing the saved actions: this scenario has no kept recording yet.")
		return
	var loaded := _wb.store.load_tape(kept_path)
	var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	var kept := loaded.get("tape", null) as GateriScenarioTape
	if kept == null or not errors.is_empty():
		_wb.report("The kept recording could not be read: %s" % (errors[0] if not errors.is_empty() else "no tape"), true)
		return
	replay_exact(kept)
	# A refused replay has already said why; only a started one is reported as playing.
	if _wb.runner.state == GateriScenarioRunner.State.RUNNING:
		_wb.report("Playing the original recording.")


## Goes back to the scenario as it was saved: unsaved edits to the actions are dropped and the new take leaves your hands. The
## take's file stays in the Library, so nothing recorded is lost.
func revert_original() -> void:
	if _wb.document_path.is_empty() or (_wb.recording != null and _wb.recording.is_recording()):
		return
	var had_take := has_new_take()
	var path := _wb.document_path
	if not _wb.open_path(path):
		return
	_wb.source_tape = null
	_wb.set_tape(null, false)
	if _wb.library != null:
		_wb.library.refresh(path)
	_wb.report("Back to %s as it was saved.%s" % [_wb.document.name, " The new take is still in the Library." if had_take else ""])


func _build_more_menu() -> void:
	var load_tape := _button(&"LoadTape")
	var more := MenuButton.new()
	more.name = "TransportMore"
	more.flat = true
	more.icon = GateriWorkbenchCommands._icon("more")
	more.tooltip_text = "More: Play original recording, Revert to original."
	_wb.commands.bind_menu_item(more.get_popup(), &"play_original")
	_wb.commands.bind_menu_item(more.get_popup(), &"revert_original")
	load_tape.get_parent().add_child(more)
	load_tape.get_parent().move_child(more, load_tape.get_index())


func toggle_pause() -> void:
	match _wb.runner.state:
		GateriScenarioRunner.State.RUNNING:
			_wb.runner.pause()
		GateriScenarioRunner.State.PAUSED:
			_wb.runner.resume()


func step() -> void:
	if _wb.runner.state == GateriScenarioRunner.State.RUNNING:
		_wb.runner.pause()
	_wb.runner.step_once()


## Restart is Play again: the authored baseline is rebuilt first and the runner is configured against the adapters that build
## made, in the mode it was in, so a restarted run never drives actors that are no longer in the tree.
func restart() -> void:
	if _wb.document == null or (_wb.recording != null and _wb.recording.is_recording()):
		return
	var mode := _wb.runner.mode
	if mode == GateriScenarioRunner.Mode.EXACT_TAPE and _exact_tape != null \
			and _wb.runner.state not in [GateriScenarioRunner.State.IDLE, GateriScenarioRunner.State.READY]:
		replay_exact(_exact_tape)
	else:
		_start_recipe()


func stop() -> void:
	if _wb.recording != null and (_wb.recording.is_recording() or _wb.recording.is_counting_down()):
		_wb.recording.finish(&"operator")
		return
	_wb.runner.stop(&"aborted")


## Seeking is a deterministic reset plus fast-forward, then a pause: nothing here writes state to fake a scrub.
func scrub(gameplay_us: int) -> void:
	var program := _wb.program
	if program == null or not program.is_valid() or not _wb.apply_document():
		return
	var errors := _wb.runner.configure(program, _wb.host.actor_adapters(), _wb.host.clock())
	if not errors.is_empty():
		_wb.report(errors[0], true)
		return
	var precision := maxf(1.0, program.gameplay_scale) if program.preserve_precision else 1.0
	var tick_us := maxi(1, int(round(1_000_000.0 * program.gameplay_scale / (float(maxi(1, program.base_physics_ticks)) * precision))))
	var target := int(round(float(gameplay_us) / float(tick_us)))
	_wb.report("Seeking to tick %d. This replays the scenario up to that tick." % target)
	_wb.runner.seek_to_tick(target)


## Replays `tape` (the tape in hand when null) through the production actors, judged tick by tick against its checkpoints. Exact
## playback fails closed: a tape recorded on another clock or other content is refused, never resampled.
func replay_exact(tape: GateriScenarioTape = null) -> void:
	if tape == null:
		tape = _wb.tape
	if tape == null:
		_wb.report("No exact tape loaded. Record one, or load a saved tape.", true)
		return
	var host := _wb.host
	var mismatch := scenario_mismatch(tape)
	if not mismatch.is_empty():
		_wb.report(mismatch, true)
		return
	var compatibility := tape.compatibility_errors(host.content_hash(), Engine.physics_ticks_per_second, host.rules_domains(_wb.document))
	if not compatibility.is_empty():
		_wb.report(compatibility[0], true)
		return
	if not _wb.apply_document(tape):
		return
	var errors := _wb.runner.configure_exact(tape, host.actor_adapters(), host.clock(), host.content_hash(), host.rules_domains(_wb.document))
	if not errors.is_empty():
		_wb.report(errors[0], true)
		return
	_exact_tape = tape
	_wb.timeline.clear_observed()
	_wb.runner.start(GateriScenarioRunner.Mode.EXACT_TAPE)
	_wb.report("Replaying the tape.")


## Why `tape` cannot be replayed over the open scenario, naming both identities, or "" when it belongs to it. A tape replayed over
## another scenario with the same actors diverges early and reads as a gameplay fault, so it is refused by name instead.
func scenario_mismatch(tape: GateriScenarioTape) -> String:
	var document := _wb.document
	if document == null:
		return "Open the scenario this tape was recorded on before replaying it."
	if tape.scenario_uuid == document.uuid and tape.scenario_content_hash == document.content_hash():
		return ""
	return "This tape was recorded on scenario %s (content %s), and the open scenario is %s (content %s). Open the scenario it belongs to." % [
			tape.scenario_uuid, tape.scenario_content_hash.left(12), document.uuid, document.content_hash().left(12)]


## Loads a tape file, refusing one that is not a valid tape, and makes it the tape in hand.
func load_tape_path(path: String) -> bool:
	var loaded := _wb.store.load_tape(path)
	var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	var tape := loaded.get("tape", null) as GateriScenarioTape
	if tape == null or not errors.is_empty():
		_wb.report("%s is not a readable tape: %s" % [path.get_file(), errors[0] if not errors.is_empty() else "no tape"], true)
		return false
	# The tape's scenario opens with it, so Replay starts from the document the tape was recorded on.
	var note := ""
	if _wb.document == null or _wb.document.uuid != tape.scenario_uuid:
		var scenario_path := _wb.store.resolve(tape.scenario_uuid) if not tape.scenario_uuid.is_empty() else ""
		if not scenario_path.is_empty() and _wb.open_path(scenario_path):
			note = " Opened its scenario, %s." % _wb.document.name
		else:
			note = " Its scenario (%s) is not in the library; open it before replaying." % tape.scenario_uuid
	_wb.set_tape(tape, false)
	_wb.report("Loaded %s: %d ticks of recorded input.%s" % [path.get_file(), tape.last_tick() + 1, note], false)
	return true


func select_camera(id: StringName) -> void:
	_wb.host.workbench_select_camera(id)


## The camera id the picker shows, or "" when the host offers none.
func current_camera() -> StringName:
	var picker := _wb.get_node("%Camera") as OptionButton
	return StringName(String(picker.get_item_metadata(picker.selected))) if picker.item_count > 0 and picker.selected >= 0 else &""


## Shows `id` in the picker and on the host.
func show_camera(id: StringName) -> void:
	var picker := _wb.get_node("%Camera") as OptionButton
	for index: int in picker.item_count:
		if StringName(String(picker.get_item_metadata(index))) == id:
			picker.select(index)
	select_camera(id)


## The game view's render scale while it matters: the viewport keeps its logical size, only the pixels drawn change.
func set_render_scale(scale: float) -> void:
	_wb.game_viewport().scaling_3d_scale = clampf(scale, 0.25, 1.0)


func _start_recipe() -> void:
	if _wb.document == null:
		return
	_wb.recompile()
	var program := _wb.program
	if program == null or not program.is_valid():
		_wb.report("Fix the compile errors before playing.", true)
		return
	if not _wb.apply_document():
		return
	var errors := _wb.runner.configure(program, _wb.host.actor_adapters(), _wb.host.clock())
	if not errors.is_empty():
		_wb.report(errors[0], true)
		return
	_wb.timeline.clear_observed()
	_wb.runner.start(GateriScenarioRunner.Mode.RECIPE)


func _on_run_finished(result: Dictionary) -> void:
	var status := String(result.get("status", ""))
	if status == "recorded" or (_wb.recording != null and _wb.recording.is_recording()):
		return
	var mode := _wb.runner.mode
	_wb.timeline.set_observed(result.get("observed_spans", []) as Array)
	if mode == GateriScenarioRunner.Mode.RECIPE and status == "completed":
		var errors := PackedStringArray()
		var generated := GateriScenarioRunTape.generate(_wb.runner, _wb.host, _wb.document, result, null, errors, _wb.game_viewport().size)
		for error: String in errors:
			_wb.report(error, true)
		# The take Play plays stays in hand when the actions ran beside it (Play original recording): playing the original never
		# replaces the new take.
		if playable_take() == null:
			_wb.set_tape(generated, false)
	var divergence := result.get("divergence", {}) as Dictionary
	if mode == GateriScenarioRunner.Mode.EXACT_TAPE and not divergence.is_empty():
		_wb.report("Replay differs from the tape at tick %d, first on %s." % [
			int(divergence.get("tick", 0)), String(divergence.get("first_divergent_field", "unknown"))], true)
	elif mode == GateriScenarioRunner.Mode.EXACT_TAPE and status == "completed":
		var compared := _exact_tape.checkpoint_count() if _exact_tape != null else 0
		if compared <= 0:
			_wb.report("Replay done. The tape has no checkpoints, so there is nothing to compare.", true)
		else:
			_wb.report("Replay matches the tape 100%% (%d checkpoints, %d ticks)." % [compared, int(result.get("ticks", 0))])
	else:
		_wb.report("Run %s: %.2f s, %d ticks." % [status, int(result.get("gameplay_us", 0)) / 1_000_000.0, int(result.get("ticks", 0))], status != "completed" and status != "aborted")
	refresh()


func _on_document_changed() -> void:
	_wb.timeline.clear_observed()
	refresh()


func _fill_cameras() -> void:
	var picker := _wb.get_node("%Camera") as OptionButton
	picker.clear()
	var cameras: Array[Dictionary] = []
	if _wb.host != null:
		cameras.assign(_wb.host.workbench_cameras())
	picker.visible = not cameras.is_empty()
	for camera: Dictionary in cameras:
		picker.add_item(String(camera.get("label", camera.get("id", ""))))
		picker.set_item_metadata(picker.item_count - 1, String(camera.get("id", "")))
	picker.item_selected.connect(func(index: int) -> void: select_camera(StringName(String(picker.get_item_metadata(index)))))
	# The picker never names a camera the host is not showing.
	if picker.item_count > 0:
		select_camera(current_camera())


func _fill_render_scales() -> void:
	var picker := _wb.get_node("%RenderScale") as OptionButton
	picker.clear()
	for scale: float in RENDER_SCALES:
		picker.add_item("Render %d%%" % int(round(scale * 100.0)))
	picker.item_selected.connect(func(index: int) -> void: set_render_scale(RENDER_SCALES[index]))


func popup_tape_dialog() -> void:
	if _tape_dialog == null:
		_tape_dialog = FileDialog.new()
		_tape_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_tape_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_tape_dialog.filters = PackedStringArray(["*.json ; Tape"])
		_tape_dialog.file_selected.connect(load_tape_path)
		_wb.add_child(_tape_dialog)
	_tape_dialog.popup_centered_ratio(0.7)


func _button(id: StringName) -> Button:
	return _wb.get_node("%" + String(id)) as Button
