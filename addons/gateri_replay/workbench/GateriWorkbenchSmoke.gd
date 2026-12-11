class_name GateriWorkbenchSmoke
extends Node
## The workbench's headless contract (`workbench --smoke`), run on the real workbench scene with the project's own host: the
## layout, the library and the outline, a recipe run and what it costs the UI, then the operator flow itself: arm, count down,
## record real key events, stop from a hotkey, replay the take exactly, save it and have a fresh process verify it. Each check
## is a line; the last line is `WORKBENCH_SMOKE <passed> passed, <failed> failed`, and the exit code is 0 only when none failed.
## The host must offer a scenario named by `--scenario` with an actor that records consumed intent, reading the arrow keys.

## What the stop frame may cost: two 60 Hz frames of the 16.7 ms budget, the old stage's end-of-run limit (33 ms).
const STOP_FRAME_BUDGET_US := 33_000
const ARROW_KEYS := {"left": KEY_LEFT, "right": KEY_RIGHT, "up": KEY_UP, "down": KEY_DOWN}

## The keys the recording flow presses; `--move-keys=<left>,<right>,<up>,<down>` (engine key names, `A,D,W,S`) swaps them for a
## host whose actions are bound to other keys than the arrows.
var move_keys := ARROW_KEYS.duplicate()

var scenario := ""
## A scenario in the library with no actor that records consumed intent (the refusal check), or "" to skip it.
var door_scenario := ""
## A scenario whose actor takes a pointer (a `POINTER` channel, no consumed-intent report), recorded through the replay door
## from synthetic mouse events: the click and the drag it holds are the ones the smoke makes. "" skips the check.
var pointer_scenario := ""
## A scenario whose actor is driven through the InputMap by a game that reads the edges of its actions (`is_action_just_pressed()` and
## `is_action_just_released()`): its take is a key held while the game jumps and let go while it still rises, and the take must replay
## the same edge reads, in the process and in a fresh one. "" skips the flow.
var edge_scenario := ""
## A scenario whose pointer actor also declares a key channel (a cursor and the hotkeys beside it). Its take must hold the key beside the
## mouse and replay it, in the process and in a fresh one, and an actor that declares a key channel it cannot sample is refused before
## the take. "" skips the flow.
var keys_scenario := ""
## `--operator`: no synthetic events. The window waits for a human, or `xdotool` under Xvfb, to arm, click, drag and stop the
## recording of `scenario`; then it replays, saves and verifies the take like the other flows (`tools/xvfb_pointer_proof.sh`).
var operator := false
## `--full`: also runs the take-limit flow, which lets a take run to the 60 s cap in real time. The default smoke is the short
## contract a buyer runs first.
var full := false
## `--idle=<seconds>`: the workbench sits open this long (real time, nothing pressed) before the take is armed.
var idle_seconds := 0.0
## Where the recorded tape and a result are written for the command line to verify again, or "".
var output := ""

var _wb: GateriWorkbench
var _passed := 0
var _failed := 0
var _motion_probe: MotionProbe


## Counts what reaches the game viewport's `_input`: the contract that a recording merges motion to one event a tick.
class MotionProbe extends Node:
	var events := 0
	var relative := Vector2.ZERO
	## Key and joypad events that reached `_unhandled_input`, by class name.
	var other := {}

	func _unhandled_input(event: InputEvent) -> void:
		other[event.get_class()] = int(other.get(event.get_class(), 0)) + 1

	func _input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			events += 1
			relative += (event as InputEventMouseMotion).relative


func _ready() -> void:
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--pointer-scenario="):
			pointer_scenario = argument.trim_prefix("--pointer-scenario=")
		elif argument.begins_with("--keys-scenario="):
			keys_scenario = argument.trim_prefix("--keys-scenario=")
		elif argument.begins_with("--edge-scenario="):
			edge_scenario = argument.trim_prefix("--edge-scenario=")
		elif argument.begins_with("--move-keys="):
			var names := argument.trim_prefix("--move-keys=").split(",")
			if names.size() == 4:
				for index in 4:
					move_keys[["left", "right", "up", "down"][index]] = OS.find_keycode_from_string(names[index])
		elif argument == "--operator":
			operator = true
		elif argument == "--full":
			full = true
		elif argument.begins_with("--idle="):
			idle_seconds = float(argument.trim_prefix("--idle="))
	_wb = get_parent() as GateriWorkbench
	_run.call_deferred()


func _run() -> void:
	Input.use_accumulated_input = false
	if _wb.host == null:
		await _no_host_flow()
	elif operator:
		await _operator_flow()
	else:
		await _layout_and_library()
		await _host_seams_flow()
		await _recipe_run()
		await _recording_flow()
		if full:
			await _take_limit_flow()
		if not pointer_scenario.is_empty():
			await _pointer_flow()
		if not edge_scenario.is_empty():
			await _edge_flow()
		if not keys_scenario.is_empty():
			await _keys_flow()
		await _refusals()
	Input.use_accumulated_input = true
	print("WORKBENCH_SMOKE %d passed, %d failed" % [_passed, _failed])
	await _wb.shutdown()
	var code := 0 if _failed == 0 and _passed > 0 else 1
	var timer := get_tree().create_timer(0.0, true, false, true)
	timer.timeout.connect(get_tree().quit.bind(code), CONNECT_ONE_SHOT)


func _check(condition: bool, label: String) -> void:
	if condition:
		_passed += 1
		print("ok   %s" % label)
	else:
		_failed += 1
		printerr("FAIL %s" % label)


## Every wait in the contract has a wall-clock limit and a name. A step that never completes (a take the workbench refused, a run
## that stalls) fails with its name and ends the smoke with the usual summary line, so a wrapper never has to kill it.
const STEP_SECONDS := 120.0


func _wait_for(step: String, done: Callable, seconds := STEP_SECONDS) -> void:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call():
		if Time.get_ticks_msec() > deadline:
			await _abort("step \"%s\" did not complete within %d s (last workbench line: %s)" % [step, int(seconds), _wb.log_lines()[-1] if not _wb.log_lines().is_empty() else "none"])
			return
		await get_tree().physics_frame


func _abort(reason: String) -> void:
	_failed += 1
	printerr("FAIL %s" % reason)
	print("WORKBENCH_SMOKE %d passed, %d failed (aborted)" % [_passed, _failed])
	get_tree().paused = false
	Input.use_accumulated_input = true
	get_tree().quit(1)
	# Nothing after this point of the aborted flow may run: the coroutine waits on a frame that never comes.
	await get_tree().create_timer(3600.0).timeout


func _frames(count: int) -> void:
	for _frame in count:
		await get_tree().physics_frame


func _press(id: String) -> void:
	(_wb.get_node("%" + id) as Button).pressed.emit()


var _pad_push := 0.0
var _pad_frame := 0


## From now on, every frame a pad trigger event arrives: resting at 0.04 or 0.05, and when `push` is above 0 it is held at that
## value for three frames of every twenty.
func _pad_noise(push: float) -> void:
	_pad_push = push
	_pad_frame = 0
	if not get_tree().process_frame.is_connected(_pad_tick):
		get_tree().process_frame.connect(_pad_tick)


func _pad_noise_stop() -> void:
	if get_tree().process_frame.is_connected(_pad_tick):
		get_tree().process_frame.disconnect(_pad_tick)
	_pad_axis(0.0)


func _pad_tick() -> void:
	_pad_frame += 1
	# Pushes start a few frames in, when the run owns its actions; a pad already pushed before a run starts is released once at the start.
	var pushed := _pad_push > 0.0 and _pad_frame > 8 and _pad_frame % 20 < 3
	_pad_axis(_pad_push if pushed else (0.04 if _pad_frame % 2 == 0 else 0.05))


func _pad_axis(value: float) -> void:
	var event := InputEventJoypadMotion.new()
	event.axis = JOY_AXIS_TRIGGER_RIGHT
	event.axis_value = value
	Input.parse_input_event(event)


func _pad_button(pressed: bool) -> void:
	var event := InputEventJoypadButton.new()
	event.button_index = JOY_BUTTON_A
	event.pressed = pressed
	Input.parse_input_event(event)


func _key(keycode: int, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode as Key
	event.physical_keycode = keycode as Key
	event.pressed = pressed
	Input.parse_input_event(event)


func _hotkey(keycode: int) -> void:
	_key(keycode, true)
	_key(keycode, false)


## The take is on disk once the worker that writes it has landed.
## The library workflow (UI standards 5.2 to 5.4): the take just recorded is listed under its scenario and selected, Save as keeps it
## beside a new scenario, a kept take lists first and deletes alone, unsaved changes show a mark and ask before they are lost.
## The original scenario is opened again afterwards so the rest of the contract runs where it was.
func _check_library_keeps_the_take(take_path: String) -> void:
	var original := _wb.document_path
	var library := _wb.library
	_check(library.selected_path() == take_path and library.selected_kind() == GateriWorkbenchLibrary.KIND_NEW, "the take just recorded is selected in the library")
	var tree := _wb.get_node("%LibraryTree") as Tree
	_check(tree.get_selected().get_parent().get_metadata(0) == original, "the new take is listed under the scenario it was recorded from")
	_check(library.has_fresh_take(), "a selected new take is the one Save keeps")
	_check(_wb.commands.is_enabled(&"library_keep_take") and _wb.commands.is_enabled(&"library_save"), "Keep take and Save are offered for a new take")
	_check(not (_wb.view_container().get_node("EmptyStateCover") as Control).visible, "the empty state is hidden while a scenario is open")
	_check(not _wb.remember_state, "a smoke run does not read or write the per-user state")
	# Unsaved changes: the mark, then the guard.
	_wb.mark_dirty()
	_check(_wb.dirty and (_wb.get_node("%ScenarioName") as Label).text.ends_with(" *"), "the header marks unsaved changes")
	var proceeded := [false]
	library.guard_unsaved(func() -> void: proceeded[0] = true)
	_check(not proceeded[0] and library._unsaved_dialog.visible, "opening another scenario while dirty asks first")
	library._unsaved_dialog.hide()
	library._unsaved_dialog.custom_action.emit(&"discard")
	_check(proceeded[0] and not _wb.dirty and not (_wb.get_node("%ScenarioName") as Label).text.ends_with(" *"), "Discard continues and clears the mark")
	_check(library.save_as("Smoke kept take"), "save as with a new take selected writes the copy")
	var copy_path := _wb.document_path
	var beside := "%s.tape.json" % copy_path.trim_suffix(".%s" % GateriScenarioStore.FILE_EXTENSION)
	_check(FileAccess.file_exists(beside), "the take is kept beside the saved scenario")
	_check(library.selected_path() == beside and library.selected_kind() == GateriWorkbenchLibrary.KIND_KEPT, "the kept take is selected after keeping")
	_check(not library.has_fresh_take() and not _wb.commands.is_enabled(&"library_save") and not _wb.commands.is_enabled(&"library_keep_take"), "a kept take has nothing to save or keep")
	var loaded := _wb.store.load_tape(beside)
	_check((loaded["errors"] as PackedStringArray).is_empty() and (loaded["tape"] as GateriScenarioTape).input_count() == _wb.source_tape.input_count(), "the kept take is the one recorded")
	var kept_item := tree.get_selected()
	_check(kept_item.get_parent().get_metadata(0) == copy_path and kept_item.get_index() == 0, "the kept take is the first child of its scenario")
	_check(kept_item.get_parent().get_child_count() == 1, "the take just kept is not also listed as a new take")
	_check(library.delete_selected() and FileAccess.file_exists(copy_path) and not FileAccess.file_exists(beside), "deleting a kept take removes only the take")
	var listed := false
	for item_entry: Dictionary in _wb.store.list_scenarios():
		listed = listed or String(item_entry.get("path", "")) == copy_path
	_check(listed, "the saved scenario is in the library")
	_check_unsaved_guard_legs(library, copy_path)
	_wb.store.delete_document(copy_path, _wb.document.uuid)
	if not original.is_empty():
		_wb.open_path(original)
	library.refresh()


## The three legs of the unsaved-changes guard, and the window's close going through the same guard. The scenario is a saved,
## writable copy selected in the Library, so Save writes it and clears the mark.
func _check_unsaved_guard_legs(library: GateriWorkbenchLibrary, scenario_path: String) -> void:
	library.refresh(scenario_path)
	_check(library.selected_kind() == GateriWorkbenchLibrary.KIND_SCENARIO and not _wb.dirty, "the saved copy is selected and clean")
	var proceeded := [false]
	var proceed := func() -> void: proceeded[0] = true
	_wb.mark_dirty()
	library.guard_unsaved(proceed)
	library._unsaved_dialog.confirmed.emit()
	_check(proceeded[0] and not _wb.dirty, "Save writes the scenario, clears the mark and then continues")
	proceeded[0] = false
	_wb.mark_dirty()
	library.guard_unsaved(proceed)
	library._unsaved_dialog.hide()
	library._unsaved_dialog.canceled.emit()
	_check(not proceeded[0] and _wb.dirty, "Cancel neither continues nor clears the mark")
	# The close request: held while there are unsaved changes, and let through by Save and by Discard only.
	var closed := [0]
	var closer := func() -> void: closed[0] += 1
	_wb.request_close(closer)
	_check(closed[0] == 0 and library._unsaved_dialog.visible, "closing the window with unsaved changes asks first")
	library._unsaved_dialog.hide()
	library._unsaved_dialog.canceled.emit()
	_check(closed[0] == 0 and _wb.dirty, "Cancel keeps the window open")
	_wb.request_close(closer)
	library._unsaved_dialog.confirmed.emit()
	_check(closed[0] == 1 and not _wb.dirty, "Save on close writes the scenario and then closes")
	_wb.mark_dirty()
	_wb.request_close(closer)
	library._unsaved_dialog.hide()
	library._unsaved_dialog.custom_action.emit(&"discard")
	_check(closed[0] == 2 and not _wb.dirty, "Discard on close closes without saving")
	_wb.request_close(closer)
	_check(closed[0] == 3, "a clean window closes at once")


func _written() -> void:
	await _wait_for("the take is written to disk", func() -> bool: return not _wb.recording.is_writing())


## Closes the take the way a hotkey does and returns what the stop frame cost, in microseconds. The tape is serialised and written on a
## worker, so the cost is the closing of the tape and does not grow with the take.
func _timed_finish(reason: StringName) -> int:
	var began := Time.get_ticks_usec()
	_wb.recording.finish(reason)
	return Time.get_ticks_usec() - began


func _finished(state_target: int) -> void:
	await _wait_for("the runner reaches %s" % GateriScenarioRunner.State.keys()[state_target], func() -> bool: return _wb.runner.state == state_target)


# ---- Layout, library, outline ----

func _layout_and_library() -> void:
	_check(_wb.host != null, "the project's host scene is the workbench's host")
	# The host project may move the keys; the contract is that the workbench reads them from the settings, defaulting to F4 and Esc.
	_check(_wb.custody.key_record == int(ProjectSettings.get_setting(GateriWorkbenchCustody.SETTING_KEY_RECORD, KEY_F4))
			and _wb.custody.key_stop == int(ProjectSettings.get_setting(GateriWorkbenchCustody.SETTING_KEY_STOP, KEY_ESCAPE)),
			"the workbench keys are read from project settings and default to F4 and Esc")
	_hotkey_conflict_flow()
	_lane_path_and_branch_entry()
	# The minimum is the smallest layout at the scale the screen allows: a scale lowered to fit a small screen lowers it too.
	_check(get_window().min_size == Vector2i((Vector2(GateriWorkbench.MIN_WINDOW_SIZE) * _wb.ui_scale()).round()) and not get_window().unresizable, "the workbench window has a usable minimum size and can be resized")
	var silent := GateriWorkbenchVerify.verdict_of(0, "no verdict was printed here")
	_check(int(silent["state"]) != GateriWorkbenchVerify.VerdictReader.State.PASSED, "a child that exits 0 without a verdict line is not verified")
	_check(_wb.open_scenario(scenario), "the scenario opens from the library by name")
	await _frames(3)
	_check(_wb.library.library_row_count() > 0, "the library lists scenarios")
	await _workbench_look_and_fit()
	await _ui_scale_follows_setting()
	await _fit_contract()
	await _shell_contract()
	_check(_wb.library.outline_row_count() > 0, "the outline lists the open scenario's blocks")
	var viewport := _wb.game_viewport()
	_check(viewport.size == _wb.host.viewport_size(), "the game viewport keeps the host's fixed size, whatever the layout")
	var frame := _wb.get_node("%Frame") as AspectRatioContainer
	_check(absf(frame.ratio - float(viewport.size.x) / float(viewport.size.y)) < 0.001, "the game is shown at its own aspect ratio")
	var slot_control := Control.new()
	_check(_wb.add_panel(&"right", slot_control) and slot_control.is_inside_tree(), "a panel joins a slot")
	var stray := Control.new()
	_check(not _wb.add_panel(&"nowhere", stray), "a slot that does not exist refuses the panel")
	stray.free()
	_wb.set_layout(GateriWorkbench.LAYOUT_RECORD)
	_check(not (_wb.get_node("%Left") as Control).visible and not (_wb.get_node("%BottomTabs") as Control).visible, "the record layout hides every panel")
	_check(viewport.size == _wb.host.viewport_size(), "changing the layout does not change the game's viewport size")
	_wb.set_layout(GateriWorkbench.LAYOUT_EDIT)
	_check((_wb.get_node("%Left") as Control).visible, "the edit layout shows them again")
	var before := _wb.library.library_row_count()
	_check(_wb.library.save_as("Smoke copy") and _wb.document.name == "Smoke copy", "save as writes a personal copy and opens it")
	_check(_wb.library.library_row_count() == before + 1, "the copy is in the library")
	_check(_wb.library.rename("Smoke renamed") and _wb.document.name == "Smoke renamed", "rename writes the new name")
	_check(_wb.library.delete_open() and _wb.library.library_row_count() == before, "delete removes the copy")
	_check(_wb.open_scenario(scenario), "the original reopens after the copy is gone")
	await _frames(2)


## The interface scale is the window's content scale, set by `gateri_replay/workbench/ui_scale` (a number) or the screen (auto, 1.0
## headless). The game's viewport, its logical size and where a window point lands in it do not move with it.
func _ui_scale_follows_setting() -> void:
	var window := get_window()
	var game_size := _wb.game_viewport().size
	var configured: Variant = ProjectSettings.get_setting(GateriWorkbench.SETTING_UI_SCALE, 0.0)
	# What the workbench must hold on this screen: the setting or the screen's own scale (1 headless), lowered to fit.
	var opened_screen := DisplayServer.screen_get_usable_rect(window.current_screen).size if window.current_screen >= 0 else Vector2i.ZERO
	var screen_scale := GateriWorkbench.fit_ui_scale(GateriWorkbench.resolve_ui_scale(window.current_screen), opened_screen)
	_check(is_equal_approx(_wb.ui_scale(), screen_scale) and is_equal_approx(window.content_scale_factor, screen_scale), "the window holds the screen's scale (%.2f, window %.2f)" % [screen_scale, window.content_scale_factor])
	var point := Vector2(_wb.view_container().get_global_rect().position + _wb.view_container().get_global_rect().size * 0.25)
	var logical_before: Vector2 = _wb.custody._logical(point)
	var screen := window.current_screen
	var usable := DisplayServer.screen_get_usable_rect(screen).size if screen >= 0 else Vector2i.ZERO
	var fit_cases := {Vector2i(1280, 720): 1.0, Vector2i(1152, 900): 0.9, Vector2i(1920, 1080): 1.5}
	for size: Vector2i in fit_cases:
		_check(is_equal_approx(GateriWorkbench.fit_ui_scale(3.0, size), fit_cases[size]) and is_equal_approx(GateriWorkbench.fit_ui_scale(1.0, size), minf(1.0, fit_cases[size])), "a %dx%d screen takes at most scale %s" % [size.x, size.y, fit_cases[size]])
	_check(is_equal_approx(GateriWorkbench.fit_ui_scale(2.0, Vector2i.ZERO), 2.0), "a screen of unknown size keeps the requested scale")
	for requested: float in [1.0, 1.5, 2.0]:
		ProjectSettings.set_setting(GateriWorkbench.SETTING_UI_SCALE, requested)
		_wb.apply_ui_scale()
		var expected := GateriWorkbench.fit_ui_scale(requested, usable)
		var label := "scale %s on a %dx%d screen" % [requested, usable.x, usable.y]
		await _window_settles()
		_check(is_equal_approx(window.content_scale_factor, expected) and is_equal_approx(_wb.ui_scale(), expected), "%s: the content scale is %s" % [label, expected])
		_check(window.min_size == Vector2i((Vector2(GateriWorkbench.MIN_WINDOW_SIZE) * expected).round()) and window.size.x >= window.min_size.x and window.size.y >= window.min_size.y, "%s: the minimum window size and the window follow the scale" % label)
		if usable != Vector2i.ZERO:
			_check(Rect2i(Vector2i.ZERO, usable).encloses(Rect2i(Vector2i.ZERO, window.size)), "%s: the window (%s) is no bigger than the screen" % [label, window.size])
			_check(_wb.ui_scale_message().is_empty() == (expected >= requested - 0.001), "%s: a lowered scale is said in words, a kept one is not" % label)
			if not _wb.ui_scale_message().is_empty():
				_check((_wb.get_node("%Status") as Label).text == _wb.ui_scale_message() and "lowered from" in _wb.ui_scale_message(), "%s: the status line says the scale was lowered" % label)
		_check(_wb.game_viewport().size == game_size, "%s: the game viewport keeps its logical size" % label)
		# A quarter of the way across the picture is a quarter of the way across the game: the pixel it names can differ by the rounding
		# of a half, whatever the layout, and no more.
		var landed: Vector2 = _wb.custody._logical(_wb.view_container().get_global_rect().position + _wb.view_container().get_global_rect().size * 0.25)
		_check(absf(landed.x - game_size.x * 0.25) <= 0.51 and absf(landed.y - game_size.y * 0.25) <= 0.51 and (landed - logical_before).abs().x <= 1.0 and (landed - logical_before).abs().y <= 1.0, "%s: a window point lands on the same game pixel (%s, was %s)" % [label, landed, logical_before])
		var logical_rect := Rect2(Vector2.ZERO, Vector2(window.size) / expected)
		for path: String in ["%Transport", "%Left", "%BottomTabs", "%Status"]:
			_check(logical_rect.encloses((_wb.get_node(path) as Control).get_global_rect()), "%s: %s sits inside the window's real size %s" % [label, path.trim_prefix("%"), window.size])
	# Opening scales the game's own window once. A minimum larger than the window grows it at once, so a size read after the
	# minimum is set is scaled a second time and the tool opens at 90% of the screen: more pixels to draw at a lower desktop scale.
	if usable == Vector2i.ZERO or (usable.x * GateriWorkbench.SCREEN_FILL >= 2560.0 and usable.y * GateriWorkbench.SCREEN_FILL >= 1440.0):
		ProjectSettings.set_setting(GateriWorkbench.SETTING_UI_SCALE, 2.0)
		window.min_size = Vector2i.ZERO
		window.size = Vector2i(1280, 720)
		await _window_settles()
		_wb.apply_ui_scale(true)
		await _window_settles()
		_check(window.size == Vector2i(2560, 1440), "opening at scale 2 doubles a 1280x720 game window once (window %s)" % window.size)
	ProjectSettings.set_setting(GateriWorkbench.SETTING_UI_SCALE, configured)
	_wb.apply_ui_scale()
	await _window_settles()
	_check(is_equal_approx(window.content_scale_factor, screen_scale) and is_equal_approx(_wb.ui_scale(), screen_scale), "the configured scale comes back")


## The fit contract (UI_STANDARDS 7.1), the regression gate for a cropped or pushed-out panel: at the smallest supported window
## (1280x720 logical) at scale 1, and at scale 1.5 where that window is 1920x1080 on screen, in the edit layout, every visible
## control lies inside the window, the transport bar and status bar are fully shown, and each bottom tab, made current in turn,
## fits its slot without the window growing. A tab's body may scroll; its slot may not. It runs with whatever panels are installed,
## so an edition's panels are held to it by running this smoke with them.
func _fit_contract() -> void:
	var window := get_window()
	var configured: Variant = ProjectSettings.get_setting(GateriWorkbench.SETTING_UI_SCALE, 0.0)
	_wb.set_layout(GateriWorkbench.LAYOUT_EDIT)
	for requested: float in [1.0, 1.5]:
		ProjectSettings.set_setting(GateriWorkbench.SETTING_UI_SCALE, requested)
		_wb.apply_ui_scale()
		# On a real screen smaller than the window the scale is lowered and the window is the screen's: judge what the workbench holds.
		var held := _wb.ui_scale()
		window.size = Vector2i((Vector2(GateriWorkbench.MIN_WINDOW_SIZE) * held).round())
		await _window_settles()
		var label := "fit contract at scale %s, window %s" % [String.num(held, 2), window.size]
		var logical := Rect2(Vector2.ZERO, Vector2(window.size) / held)
		var spilled: Array[String] = []
		_collect_spilled(_wb.get_node("Root") as Control, logical, spilled)
		_check(spilled.is_empty(), "%s: every visible control lies inside the window%s" % [label, "" if spilled.is_empty() else " (outside: %s)" % ", ".join(spilled.slice(0, 4))])
		for path: String in ["%Transport", "%StatusBar", "%HeaderBar", "%Left"]:
			var bar := _wb.get_node(path) as Control
			_check(bar.is_visible_in_tree() and logical.encloses(bar.get_global_rect()) and bar.size.x + 0.5 >= bar.get_combined_minimum_size().x, "%s: %s is fully shown (rect %s)" % [label, path.trim_prefix("%"), bar.get_global_rect()])
		var tabs := _wb.get_node("%BottomTabs") as TabContainer
		var first := tabs.current_tab
		for index in tabs.get_tab_count():
			tabs.current_tab = index
			await _frames(2)
			var tab := tabs.get_tab_control(index)
			_check(window.size == Vector2i((Vector2(GateriWorkbench.MIN_WINDOW_SIZE) * held).round()) and tabs.get_global_rect().encloses(tab.get_global_rect()) and logical.encloses(tabs.get_global_rect()),
					"%s: the %s tab fits its slot and the window does not grow" % [label, tabs.get_tab_title(index)])
			_check(tab is ScrollContainer, "%s: the %s tab is a scroll container, so its body cannot be cropped" % [label, tabs.get_tab_title(index)])
		tabs.current_tab = first
	ProjectSettings.set_setting(GateriWorkbench.SETTING_UI_SCALE, configured)
	_wb.apply_ui_scale()
	await _window_settles()


## The shell's seams: the command registry, the View menu, the panel slots and the layouts.
func _shell_contract() -> void:
	var commands := _wb.commands
	var missing: Array[String] = []
	for id: StringName in commands.ids():
		var button: Button = null
		if id == &"layout":
			button = _wb.get_node("%Cinema") as Button
		if button != null and button.icon == null:
			missing.append(String(id))
	_check(missing.is_empty(), "every command shown on a button has its icon (%s)" % ", ".join(missing))
	var record := _wb.get_node("%Record") as Button
	_check(record.text == "Record" and record.icon != null and record.tooltip_text.contains("(%s)" % OS.get_keycode_string(_wb.custody.key_record)),
			"Record is built from its command: label, icon, and its key in the tooltip")
	var play := _wb.get_node("%Play") as Button
	_check(play.text.is_empty() and play.icon != null and play.flat and not play.tooltip_text.is_empty(), "an icon-only transport button names its action in the tooltip")
	_wb.document = null
	_wb.program = null
	_wb.transport.refresh()
	_check(play.disabled and play.tooltip_text.contains("Open a scenario first."), "a disabled command says why in its tooltip")
	_wb.open_scenario(scenario)
	await _frames(2)
	_check(not play.disabled and not play.tooltip_text.contains("Open a scenario first."), "and the reason goes when the command is enabled")
	_check(commands.label_of(&"pause") == "Pause" and (_wb.get_node("%Pause") as Button).tooltip_text.begins_with("Pause"), "Pause is labelled by the registry")
	# The View menu holds the host's tools and the `view_menu` slot's items; a `tools` button becomes an item that presses it.
	var pressed := [0]
	_check(_wb.add_panel(&"view_menu", {"id": &"smoke_item", "label": "Smoke item", "callable": func() -> void: pressed[0] += 1}), "view_menu takes an item")
	var legacy := Button.new()
	legacy.name = "LegacyTool"
	legacy.text = "Legacy tool"
	legacy.pressed.connect(func() -> void: pressed[0] += 10)
	_check(_wb.add_panel(&"tools", legacy), "the tools slot still takes a button")
	_check(_wb.view_menu_labels().has("Smoke item") and _wb.view_menu_labels().has("Legacy tool") and not legacy.visible, "both are View menu items, and the legacy button is not drawn")
	var popup := (_wb.get_node("%ViewMenu") as MenuButton).get_popup()
	popup.id_pressed.emit(_find_item(popup, "Smoke item"))
	popup.id_pressed.emit(_find_item(popup, "Legacy tool"))
	_check(pressed[0] == 11, "choosing a View menu item runs it (and a legacy button's own press)")
	var stray := Control.new()
	_check(not _wb.add_panel(&"view_menu", stray) and not _wb.add_panel(&"left", {"a": 1}), "a slot refuses what it cannot hold")
	stray.free()
	# Bottom tabs are wrapped in a scroll container by the workbench itself.
	var tabs := _wb.get_node("%BottomTabs") as TabContainer
	var before := tabs.get_tab_count()
	var wide := Label.new()
	wide.name = "SmokeWide"
	wide.custom_minimum_size = Vector2(4000, 3000)
	_check(_wb.add_panel(&"bottom_tabs", wide), "bottom_tabs takes a panel")
	await _frames(2)
	var wrapped := tabs.get_tab_control(tabs.get_tab_count() - 1)
	_check(tabs.get_tab_count() == before + 1 and wrapped is ScrollContainer and wide.get_parent() == wrapped and tabs.get_tab_title(tabs.get_tab_count() - 1) == "SmokeWide",
			"a panel added to bottom_tabs sits in a scroll container named for it")
	tabs.current_tab = tabs.get_tab_count() - 1
	await _frames(2)
	_check(tabs.get_global_rect().encloses(wrapped.get_global_rect()) and get_window().size == Vector2i((Vector2(GateriWorkbench.MIN_WINDOW_SIZE) * _wb.ui_scale()).round()), "a panel far larger than its slot scrolls and the window does not grow")
	tabs.current_tab = 0
	tabs.remove_child(wrapped)
	wrapped.free()
	# The action list takes a replacement for the outline, and gets the outline back when it goes.
	var outline := _wb.get_node("%OutlineTree") as Control
	var recipe := Tree.new()
	_check(_wb.add_panel(&"action_list", recipe) and not outline.visible and recipe.get_parent() == _wb.get_node("%ActionList"), "an action_list panel replaces the read-only outline")
	recipe.get_parent().remove_child(recipe)
	recipe.free()
	await _frames(2)
	_check(outline.visible, "the outline returns when the replacement goes")
	# Layouts: record keeps the transport and the status bar, cinema shows the game alone.
	_wb.set_layout(GateriWorkbench.LAYOUT_RECORD)
	_check((_wb.get_node("%Transport") as Control).visible and (_wb.get_node("%StatusBar") as Control).visible and not (_wb.get_node("%HeaderBar") as Control).visible and not (_wb.get_node("%Left") as Control).visible, "the record layout keeps the transport and status bar")
	_wb.set_layout(GateriWorkbench.LAYOUT_CINEMA)
	_check(not (_wb.get_node("%Transport") as Control).visible and not (_wb.get_node("%StatusBar") as Control).visible, "the cinema layout shows the game alone")
	_wb.set_layout(GateriWorkbench.LAYOUT_EDIT)
	await _frames(1)


func _find_item(popup: PopupMenu, text: String) -> int:
	for index in popup.item_count:
		if popup.get_item_text(index) == text:
			return popup.get_item_id(index)
	return -1


## The visible controls under `node` whose rect leaves `bounds`. A scroll container's content may be larger than the container:
## the container is judged, not what scrolls inside it. The game's viewport holds the game's nodes, not the workbench's.
func _collect_spilled(node: Node, bounds: Rect2, spilled: Array[String]) -> void:
	for child: Node in node.get_children():
		if child is SubViewport or child is Window:
			continue
		if child is Control and (child as Control).is_visible_in_tree():
			var rect := (child as Control).get_global_rect()
			if not bounds.grow(0.5).encloses(rect):
				spilled.append("%s %s" % [child.name, rect])
		if not child is ScrollContainer:
			_collect_spilled(child, bounds, spilled)


## Waits for the window manager to finish resizing: the size has to hold for three frames, for at most 30. A fixed few frames is
## not enough, a window manager answers a resize request when it likes.
func _window_settles() -> void:
	var last := Vector2i(-1, -1)
	var steady := 0
	for _frame in 30:
		await get_tree().process_frame
		steady = steady + 1 if get_window().size == last else 0
		last = get_window().size
		if steady >= 3:
			return


## The workbench is a tool window: the game's own theme (`gui/theme/custom`) must not reach it, and its bars must sit inside the
## window it opens in, with Record usable once a scenario is open.
func _workbench_look_and_fit() -> void:
	var record := _wb.get_node("%Record") as Button
	_check(_wb.theme != null and _wb.theme.has_default_font() and _wb.theme.has_default_font_size(), "the workbench holds its own default font, so a project font cannot reach it")
	_check(record.get_theme_font_size("font_size") == 13, "a button in the workbench has the workbench's font size whatever the project theme says")
	var ground := _wb.get_node_or_null("Ground") as Panel
	_check(ground != null and ground.get_theme_stylebox("panel").bg_color.a == 1.0, "the workbench paints an opaque ground, so a game's clear colour cannot show through")
	_check(record.theme_type_variation == &"PrimaryButton" and record.get_theme_stylebox("normal") != _wb.get_node("%Play").get_theme_stylebox("normal"), "Record is the one accent button")
	# The status line sits on its own opaque panel, so its text reads over a white or a black game clear colour alike.
	var status := _wb.get_node("%Status") as Label
	var status_box := status.get_theme_stylebox("normal") as StyleBoxFlat
	var status_text := status.get_theme_color("font_color")
	_check(status_box != null and status_box.bg_color.a == 1.0, "the status line has its own opaque panel")
	if status_box != null:
		# The clear colour is global renderer state; put it back so the smoke leaves nothing behind.
		var original_clear := RenderingServer.get_default_clear_color()
		for clear_colour: Color in [Color.WHITE, Color.BLACK]:
			RenderingServer.set_default_clear_color(clear_colour)
			await _frames(2)
			var light := maxf(_luminance(status_text), _luminance(status_box.bg_color))
			var dark := minf(_luminance(status_text), _luminance(status_box.bg_color))
			var ratio := (light + 0.05) / (dark + 0.05)
			_check(ratio >= 4.5, "the status line keeps a contrast floor of 4.5 over a clear colour of %s (ratio %.2f)" % [clear_colour, ratio])
		RenderingServer.set_default_clear_color(original_clear)
	var window_rect := Rect2(Vector2.ZERO, Vector2(get_window().size) / _wb.ui_scale())
	for path: String in ["%Transport", "%Left", "%BottomTabs", "%Status"]:
		var rect := (_wb.get_node(path) as Control).get_global_rect()
		_check(window_rect.encloses(rect), "%s sits inside the %dx%d window (rect %s)" % [path.trim_prefix("%"), window_rect.size.x, window_rect.size.y, rect])
	_check(not record.disabled, "Record is usable with a scenario open")
	var long_status := "Saved to " + "/very/long/path".repeat(20) + "/take.tape.json"
	_wb.report(long_status, false)
	await _frames(2)
	_check((_wb.get_node("%Status") as Label).get_combined_minimum_size().x < 400 and (_wb.get_node("%Status") as Label).tooltip_text == long_status, "a long status line is clipped and keeps its full text in the tooltip")
	_wb.report("Ready.", false)


# ---- The host's optional authoring seams ----

## Runs only for a host that answers them: each seam the workbench reads reaches the host, and nothing reaches it during a take.
func _host_seams_flow() -> void:
	var seams := _wb.host_seams
	var overlays := _wb.host.workbench_overlays()
	var presets := _wb.host.workbench_stage_presets()
	var templates := _wb.host.workbench_actor_templates()
	if overlays.is_empty() and presets.is_empty() and templates.is_empty():
		return
	# Only the fixture host keeps a log of what the workbench asked of it; a game's own host answers the seams without one, and
	# its calls are then judged by what the seam returns and what the document holds.
	var logged: bool = "seam_log" in _wb.host
	if not overlays.is_empty():
		seams.set_overlay(true, overlays[0])
		_check(seams.overlay_is_on(overlays[0]) and (not logged or (_seam_log().size() > 0 and _seam_log()[-1] == "overlay %s true" % overlays[0])), "an overlay switch reaches the host")
		_wb.apply_document()
		_wb.document_changed.emit()
		_check(seams.overlay_is_on(overlays[0]) and (not logged or _seam_log()[-1] == "overlay %s true" % overlays[0]), "an overlay still on is switched on again in the rebuilt world")
	var cameras := _wb.host.workbench_cameras()
	var inspect_camera := StringName(String(cameras[-1].get("id", ""))) if not cameras.is_empty() else &""
	if cameras.size() > 1 and bool(cameras[-1].get("inspect", false)):
		_wb.transport.show_camera(StringName(String(cameras[0].get("id", ""))))
		var before := _seam_log().size()
		_check(not seams.inspect(&"orbit", Vector2(3, 0)) and _seam_log().size() == before, "a camera that is not an inspection camera refuses an inspect move")
		_wb.transport.show_camera(inspect_camera)
		_check(seams.inspect(&"orbit", Vector2(3, 0)) and (not logged or _seam_log()[-1].begins_with("inspect orbit")), "a move on the inspection camera reaches the host")
		var drag := InputEventMouseMotion.new()
		drag.relative = Vector2(5, 1)
		drag.button_mask = MOUSE_BUTTON_MASK_LEFT
		_wb.view_container().gui_input.emit(drag)
		_check(not logged or _seam_log()[-1] == "inspect orbit %s" % drag.relative, "a drag on the game view orbits")
		_wb.transport.show_camera(StringName(String(cameras[0].get("id", ""))))
	if not presets.is_empty():
		var other: StringName = presets[-1] if StringName(String(_wb.document.stage.get("preset", ""))) != presets[-1] else presets[0]
		_check(seams.set_stage_preset(other) and StringName(String(_wb.document.stage.get("preset", ""))) == other, "a stage preset picked is the open document's stage")
		_check(not seams.set_stage_preset(&"no_such_preset"), "a preset the host does not offer is refused")
	if not templates.is_empty():
		var count := _wb.document.actors.size()
		var first := seams.add_actor(StringName(String(templates[0]["id"])))
		var second := seams.add_actor(StringName(String(templates[0]["id"])))
		_check(not first.is_empty() and first != second and _wb.document.actors.size() == count + 2 and _wb.document.track_for(StringName(first)).has("actor"), "an actor template adds an actor and its track under a free id each time")
		_check(_wb.document.validate().is_empty() and seams.add_actor(&"no_such_template").is_empty(), "the document stays valid, and an unknown template adds nothing")
	_check(_wb.open_scenario(scenario), "the scenario reopens as saved after the seam edits")
	await _frames(2)




## What the fixture host logged of the seams, or nothing for a host that keeps no log.
func _seam_log() -> PackedStringArray:
	return _wb.host.get("seam_log") if "seam_log" in _wb.host else PackedStringArray()


# ---- A recipe run and what the editor costs it ----

## A project that has not named a host scene yet: the workbench opens with its one message and no script error, and Record
## refuses by saying what to set instead of reaching for the host.
func _no_host_flow() -> void:
	await _frames(30)
	_check(_wb.log_lines().size() > 0 and _wb.log_lines()[0].contains("host_scene"), "the workbench says which setting names the host")
	_wb.recording.arm()
	_check(not _wb.recording.is_counting_down() and not get_tree().paused, "Record without a host does not arm")
	_check(_wb.log_lines()[-1].contains("host scene") and _wb.log_lines()[-1].contains("START_GUIDE"), "and points to the start guide step")


## "Save quick actions as JSON" belongs to a host that reads the file: one that overrides the list owns it. The project's own host
## may be either, so its button is checked against what it reports, and each answer is also made by a synthetic host of its own.
func _quick_actions_ownership() -> void:
	_check(_wb.has_view_item(&"save_quick_actions") and _wb.view_item_shown(&"save_quick_actions") == _wb.host.workbench_reads_quick_actions_file(), "the save-quick-actions menu item follows whether the host keeps the default list")
	var keeps := _probe_host("extends GateriScenarioHost\n")
	keeps.workbench_quick_actions({})
	_check(keeps.workbench_reads_quick_actions_file(), "a host that keeps the default quick actions offers the saved JSON")
	keeps.free()
	var overrides := _probe_host("extends GateriScenarioHost\nfunc workbench_quick_actions(_actor: Dictionary) -> Array[Dictionary]:\n\treturn []\n")
	overrides.workbench_quick_actions({})
	_check(not overrides.workbench_reads_quick_actions_file(), "a host that overrides the list does not offer the saved JSON")
	overrides.free()


## A synthetic host built from `source`, so a check asserts its own fixture and never the project's host.
func _probe_host(source: String) -> GateriScenarioHost:
	var script := GDScript.new()
	script.source_code = source
	_check(script.reload() == OK, "the probe host script compiles")
	var probe := Node.new()
	probe.set_script(script)
	return probe as GateriScenarioHost


## The engine's `ui_*` actions are never a conflict; a game's own action on a workbench key is one, named once, as a warning.
func _hotkey_conflict_flow() -> void:
	# Installed at run time only, as a game with a binding table or a rebinding screen does: `project.godot` never lists it.
	InputMap.add_action(&"zz_conflict_probe")
	var key := InputEventKey.new()
	key.keycode = KEY_F4
	InputMap.action_add_event(&"zz_conflict_probe", key)
	var second := InputEventKey.new()
	second.keycode = KEY_ESCAPE
	InputMap.action_add_event(&"zz_conflict_probe", second)
	var found := GateriWorkbenchCustody.hotkey_conflicts([KEY_F4, KEY_ESCAPE, KEY_F11, KEY_F12])
	var names: Array[String] = []
	for conflict: Dictionary in found:
		names.append(String(conflict["action"]))
	# The host's own actions may conflict too (a pause on Esc is a true warning); the fixture asserts only its own effect.
	var own: Array[String] = names.filter(func(name: String) -> bool: return name.begins_with("zz_"))
	_check(own == ["zz_conflict_probe"] and not names.any(func(name: String) -> bool: return name.begins_with("ui_")),
			"a run-time game action on two workbench keys is one conflict and the engine's ui_* actions are none (%s)" % str(names))
	InputMap.erase_action(&"zz_conflict_probe")


func _lane_path_and_branch_entry() -> void:
	var sample := {"tick": 4, "actors": {"walker": {"anim": "run", "pos": [1, 2], "none": null}}}
	_check(GateriWorkbenchTimeline.lane_value(sample, "tick") == "4", "a lane field that is a top level key reads it")
	_check(GateriWorkbenchTimeline.lane_value(sample, "actors/walker/anim") == "run", "a lane field is a path to an actor's state")
	_check(GateriWorkbenchTimeline.lane_value(sample, "actors/walker/missing") == "" and GateriWorkbenchTimeline.lane_value(sample, "actors/walker") == ""
			and GateriWorkbenchTimeline.lane_value(sample, "actors/walker/pos") == "" and GateriWorkbenchTimeline.lane_value(sample, "actors/walker/none") == "",
			"a missing step, a container and a null draw nothing")
	# A branch take starts only from a world a restore left paused at the tick; any other state is refused by name.
	_check(not _wb.recording.begin_from_checkpoint(GateriScenarioTape.new(), 30) and _wb.log_lines()[-1].begins_with("ERROR")
			and not _wb.recording.is_recording(), "a take cannot begin from a checkpoint the world is not at")


func _recipe_run() -> void:
	var redraws: Array[int] = []
	var counter := func(_tick: int, _us: int) -> void: redraws.append(_wb.timeline.redraw_count())
	_wb.runner.tick_advanced.connect(counter)
	var first_x := _wb.timeline.playhead_x()
	var refreshes_before := _wb.telemetry.refresh_count()
	_press("Play")
	await _frames(2)
	_check(_wb.runner.state == GateriScenarioRunner.State.RUNNING, "Play starts the recipe")
	# The Record button is disabled during a run, so the hotkey reaches `arm()` directly: it must refuse, not rebuild the world.
	_wb.recording.arm()
	_check(not _wb.recording.is_counting_down() and not get_tree().paused and _wb.runner.state == GateriScenarioRunner.State.RUNNING,
			"arming while a run is live is refused and the run goes on")
	_check(_wb.log_lines()[-1].begins_with("ERROR") and _wb.log_lines()[-1].contains("Stop the run"), "and says to stop the run first")
	await _finished(GateriScenarioRunner.State.FINISHED)
	_wb.runner.tick_advanced.disconnect(counter)
	await _frames(2)
	var ticks := redraws.size()
	_check(ticks > 30, "the recipe ran a real number of ticks (%d)" % ticks)
	_check(redraws.size() > 4 and redraws[3] == redraws[-1], "the timeline redraws nothing while the run ticks")
	_check(_wb.timeline.playhead_x() > first_x, "the playhead moved")
	_check(_wb.telemetry.refresh_count() - refreshes_before <= maxi(1, ticks / 4), "the telemetry strip refreshes far less often than the tick")
	_check(_wb.tape != null and _wb.tape.kind == GateriScenarioTape.KIND_GENERATED, "a finished recipe leaves its generated tape in hand")
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the generated tape replays exactly in the process")
	_check(_wb.timeline.redraw_count() > 0, "the timeline drew its data")
	var readout := (_wb.get_node("%TimeReadout") as Label).text
	_check(readout.contains(" / ") and readout.contains("Speed ") and not readout.begins_with("Time 0.00 / 0.00"), "the transport reads the time, the length and the speed (%s)" % readout)
	var spans := _wb.program.planned_spans()
	_check(not spans.is_empty() and _wb.timeline.segment_count() >= spans.size(), "the timeline holds one segment for every planned action")
	var rect := _wb.timeline.segment_rect(0)
	_check(_wb.timeline._get_tooltip(rect.get_center()) == GateriWorkbenchTimeline.segment_text(spans[0]), "hovering a segment names its action, span, length and flags")
	_check(GateriWorkbenchTimeline.segment_text({"label": "Tap jump", "kind": "jump", "start_us": 1_500_000, "end_us": 1_600_000}) == "Tap jump, 1.50 to 1.60 s (0.10 s), flags: jump", "a segment's tooltip reads as one line")
	_check(GateriWorkbenchTimeline.segment_text({"label": "Wait", "kind": "wait", "start_us": 0, "end_us": 1_500_000, "gated": true}, true) == "Wait, 0.00 to 1.50 s (1.50 s), observed, flags: wait, gated", "a gated, observed segment says so")
	var drawn := _wb.timeline.redraw_count()
	_wb.tape_changed.emit()
	await _frames(2)
	_check(_wb.timeline.redraw_count() > drawn, "the timeline rebuilds when the tape in hand changes")
	# Zoom survives the relayout it causes (the scrollbar appearing resizes the timeline), and Fit shows the whole run again.
	# Twice in, which every smoke scenario is long enough for (the view never narrows below half a second).
	_wb.timeline.zoom_by(2.0)
	await _frames(3)
	_check(_wb.timeline.zoom() > 1.9 and _wb.timeline.view_us() < _wb.program.planned_duration_us(), "a zoom holds after the frames that lay it out")
	_wb.timeline.fit()
	await _frames(2)
	_check(is_equal_approx(_wb.timeline.zoom(), 1.0), "Fit shows the whole run")


# ---- The operator flow ----

func _recording_flow() -> void:
	_wb.recording.flush_seconds = 0.2
	var steps_before := Engine.max_physics_steps_per_frame
	_motion_probe = MotionProbe.new()
	_wb.game_viewport().add_child(_motion_probe)
	if idle_seconds > 0.0:
		await get_tree().create_timer(idle_seconds, true, false, true).timeout
	_press("Record")
	if not _wb.recording.is_counting_down():
		await _abort("Record was refused: %s (the smoke records the --scenario's own actors: pass a scenario whose host has an actor that reports consumed intent or takes a pointer)" % _wb.log_lines()[-1])
		return
	_check(_wb.recording.is_counting_down() and get_tree().paused, "arming freezes gameplay for the countdown")
	_check(_wb.game_viewport().process_mode == Node.PROCESS_MODE_PAUSABLE, "the game viewport pauses with the tree, set by the workbench and not by the host")
	_check(_wb.layout() == GateriWorkbench.LAYOUT_RECORD, "arming switches to the record layout")
	var overlay := _wb.get_node("%CountdownOverlay") as Control
	_check(overlay.visible and (_wb.get_node("%CountdownNumber") as Label).text == str(GateriWorkbenchRecording.COUNTDOWN_SECONDS)
			and (_wb.get_node("%CountdownLine") as Label).text.begins_with("Recording starts in"), "the countdown is shown over the game frame with the seconds left")
	_check((_wb.get_node("%TakeState") as Label).text.begins_with("Recording starts in"), "the status bar says the same in the record layout")
	_check(overlay.get_parent() == _wb.view_container(), "the countdown sits on the game frame")
	await _wait_for("the recording starts after the countdown", func() -> bool: return _wb.recording.is_recording(), 30.0)
	_check(not get_tree().paused and _wb.runner.mode == GateriScenarioRunner.Mode.RECORD, "the recording runs on the runner's record mode")
	_check(not overlay.visible, "the countdown is gone once the take is recording")
	_check(Engine.max_physics_steps_per_frame == 1, "a recording refuses catch-up ticks")
	# Real key events through the engine's input path. A keyboard's events are in `Input` before the frame's physics runs, so the
	# first one is injected between frames, ahead of the adapter's sample for the next tick.
	await get_tree().process_frame
	_key(move_keys["right"], true)
	await _frames(20)
	_check((_wb.get_node("%TakeState") as Label).text.begins_with("Recording ") and (_wb.get_node("%TimeReadout") as Label).text.begins_with("Time "), "the status bar and the time readout follow the take")
	_key(move_keys["down"], true)
	await _frames(10)
	_key(move_keys["right"], false)
	_key(move_keys["down"], false)
	# Custody forwards every non-hotkey event of a take (keys, joypad) to the game viewport, so `_unhandled_input` sees them.
	var pad := InputEventJoypadMotion.new()
	pad.axis = JOY_AXIS_RIGHT_X
	pad.axis_value = 0.3
	Input.parse_input_event(pad)
	await _frames(2)
	_check(int(_motion_probe.other.get("InputEventKey", 0)) >= 4, "a take forwards key events to the game's _unhandled_input (%s)" % str(_motion_probe.other))
	_check(int(_motion_probe.other.get("InputEventJoypadMotion", 0)) >= 1, "a take forwards joypad events to the game's _unhandled_input (%s)" % str(_motion_probe.other))
	var asks := _wb.host.has_method("workbench_captures_mouse") and bool(_wb.host.call("workbench_captures_mouse"))
	var expected_mode := Input.MOUSE_MODE_CAPTURED if asks and DisplayServer.window_is_focused() else Input.MOUSE_MODE_VISIBLE
	_check(Input.mouse_mode == expected_mode, "the pointer follows what the host asks for in a take (asks %s, mode %d)" % [str(asks), Input.mouse_mode])
	await _frames(3)
	_key(move_keys["left"], true)
	await _frames(15)
	_key(move_keys["left"], false)
	var recovery := GateriScenarioStore.PROJECT_SCRATCH_ROOT.path_join(GateriWorkbenchRecording.RECOVERY_FILE)
	_check(FileAccess.file_exists(recovery), "a recording writes its journal out while it runs")
	var journal := FileAccess.get_file_as_string(recovery).split("\n", false)
	var head: Variant = JSON.parse_string(journal[0]) if not journal.is_empty() else null
	var first: Variant = JSON.to_native(JSON.parse_string(journal[1])) if journal.size() > 1 else null
	_check(head is Dictionary and int((head as Dictionary).get("recovery_journal", 0)) == 1 and first is Dictionary and (first as Dictionary).has("snapshot"),
			"the journal is a header line and one line per recorded tick, appended (%d lines so far)" % journal.size())
	# Another process on the project that finishes its take removes this shared file; this take's journal begins it again, header first.
	DirAccess.remove_absolute(recovery)
	await _wait_for("the journal is written again after its file vanished", func() -> bool: return FileAccess.file_exists(recovery), 5.0)
	var again := FileAccess.get_file_as_string(recovery).split("\n", false)
	var again_head: Variant = JSON.parse_string(again[0]) if not again.is_empty() else null
	_check(again_head is Dictionary and int((again_head as Dictionary).get("recovery_journal", 0)) == 1,
			"a journal whose file vanished is begun again with its header (%d lines)" % again.size())
	# Eight motion events inside one frame reach the game as one.
	var ticks_before := _motion_probe.events
	var pushed := Vector2.ZERO
	for index in 8:
		var motion := InputEventMouseMotion.new()
		motion.relative = Vector2(3.0 + index, -1.0) * _window_scale()
		motion.position = _wb.view_container().get_global_rect().get_center() * _window_scale()
		pushed += Vector2(3.0 + index, -1.0)
		Input.parse_input_event(motion)
	await _frames(2)
	_check(_wb.custody.motions_merged() == 8, "the workbench saw all eight motion events")
	# A pointer actor's motion reaches the game in the viewport's pixels (the picture is scaled), so a view that is not 1:1 scales the sum.
	var expected := pushed
	if GateriWorkbenchCustody.door_actor(_wb.host.actor_adapters()) != null:
		var rect := _wb.view_container().get_global_rect()
		expected = pushed * Vector2(_wb.game_viewport().size) / Vector2(maxf(1.0, rect.size.x), maxf(1.0, rect.size.y))
	_check(_motion_probe.events - ticks_before == 1 and _motion_probe.relative.is_equal_approx(expected), "the game received one merged motion event with their sum")
	var stop_us := _timed_finish(&"operator")
	print("stop frame: %.1f ms for a %d-tick take" % [stop_us / 1000.0, _wb.runner.current_tick()])
	_check(stop_us < STOP_FRAME_BUDGET_US, "the stop frame closes the take inside the %d ms end-of-run budget (%.1f ms)" % [STOP_FRAME_BUDGET_US / 1000, stop_us / 1000.0])
	_check(_wb.recording.is_writing(), "the take is written on a worker, not in the stop frame")
	await _written()
	_check(not _wb.recording.is_recording(), "the stop closes the recording")
	_check(Engine.max_physics_steps_per_frame == steps_before, "the engine's catch-up limit is restored")
	_check(_wb.layout() == GateriWorkbench.LAYOUT_EDIT, "the layout it came from is restored")
	_check(not FileAccess.file_exists(recovery), "a finished recording clears its partial tape")
	# The take is on disk when it finishes, before anyone presses Save: closing the window now loses nothing.
	var kept := _wb.recording.last_saved_path()
	_check(not kept.is_empty() and FileAccess.file_exists(kept), "a finished take is saved to disk without pressing Save")
	var reloaded := _wb.store.load_tape(kept) if not kept.is_empty() else {}
	_check(reloaded.get("tape", null) != null and (reloaded["tape"] as GateriScenarioTape).input_count() == _wb.source_tape.input_count(),
			"the saved take loads again with every tick")
	_check(_wb.log_lines()[-1].contains(ProjectSettings.globalize_path(kept)), "the window names the absolute path it saved to")
	var tape := _wb.source_tape
	_check(tape != null and tape.input_count() >= 40, "the take holds the ticks that were played (%d)" % (tape.input_count() if tape != null else 0))
	_check(tape != null and tape.checkpoint_count() > 0, "the take carries checkpoints, so a replay can be judged")
	_check(tape != null and (tape.provenance.get("pacing", {}) as Dictionary).has("frames_over_one_tick"), "the take says how it was paced")
	_check(_wb.tape == tape, "the take is the tape in hand")
	for _frame in 60:
		if _wb.timeline.shown_take() == tape:
			break
		await _frames(1)
	_check(_wb.timeline.shown_take() == tape, "the timeline reads the take's own inputs, not the actions (%d spans)" % _wb.timeline.take_span_count())
	_motion_probe.queue_free()
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the take replays exactly in the process")
	_wb.recording.save_recording()
	await _written()
	var saved := _wb.recording.last_saved_path()
	_check(not saved.is_empty() and FileAccess.file_exists(saved) and saved == kept, "saving the recording again reports the saved take instead of writing it twice")
	if not output.is_empty() and tape != null:
		DirAccess.make_dir_recursive_absolute(output)
		_wb.store.write_tape(tape, output.path_join("tape.json"))
	_press("VerifyTape")
	var report: Dictionary = await _wb.verify.finished
	_check(bool(report.get("verified", false)), "a fresh process replays the take exactly (exit %d)" % int(report.get("exit_code", -1)))
	_check_library_keeps_the_take(saved)
	if not saved.is_empty():
		DirAccess.remove_absolute(saved)
		_wb.library.refresh()


# ---- The live-take limit ----

## A take left running stops by itself at the Basic limit, closed exactly like Stop, says so, and replays and verifies exactly. The
## limit is the recording's own property: a panel that lifts it takes the same take to any length.
func _take_limit_flow() -> void:
	var rate := Engine.physics_ticks_per_second
	_check(_wb.recording.effective_limit_ticks() == GateriWorkbenchRecording.BASIC_TAKE_LIMIT_SECONDS * rate,
			"a live take is limited to 60 s of simulated time (%d ticks at %d Hz) by default" % [60 * rate, rate])
	Engine.physics_ticks_per_second = 120
	_check(_wb.recording.effective_limit_ticks() == 7200 and _wb.recording.limit_text() == "A live take stops at 60 s.", "the limit is 60 s at 120 Hz too")
	Engine.physics_ticks_per_second = 30
	_check(_wb.recording.effective_limit_ticks() == 1800 and _wb.recording.limit_text() == "A live take stops at 60 s.", "and 60 s at 30 Hz")
	Engine.physics_ticks_per_second = rate
	# The scenario's own duration limit (30 s unless it says more) does not bound a live take: the take limit alone ends it.
	_check(_wb.open_scenario(scenario), "the scenario opens from the library again")
	_check(_wb.document.max_duration_s() < 60.0, "its own duration limit (%.0f s) is shorter than the take limit" % _wb.document.max_duration_s())
	await _frames(2)
	_press("Record")
	_check(_wb.log_lines()[-1].contains("60 s"), "arming states the limit before the take starts")
	await _wait_for("the recording starts after the countdown", func() -> bool: return _wb.recording.is_recording(), 30.0)
	var waited := 0
	var limit := _wb.recording.effective_limit_ticks()
	while _wb.recording.is_recording() and _wb.runner.current_tick() < limit - 1 and waited < 60 * 120:
		await get_tree().physics_frame
		waited += 1
	# The stop frame of a full 60 s take, timed as the limit closes it.
	var limit_stop_us := 0
	if _wb.recording.is_recording():
		limit_stop_us = _timed_finish(&"limit")
	print("stop frame: %.1f ms for a 60 s take" % [limit_stop_us / 1000.0])
	_check(limit_stop_us > 0 and limit_stop_us < STOP_FRAME_BUDGET_US, "the stop frame of a 60 s take is inside the budget (%.1f ms)" % [limit_stop_us / 1000.0])
	await _written()
	_check(not _wb.recording.is_recording(), "a take left running stops at the limit by itself")
	var tape := _wb.source_tape
	_check(tape != null and tape.input_count() >= 3599 and tape.input_count() <= 3601, "the capped take holds the first 60 s (%d ticks)" % (tape.input_count() if tape != null else 0))
	_check(tape != null and String(tape.outcome.get("stopped_by", "")) == "limit", "the take records that it was stopped by the limit")
	_check(_wb.log_lines()[-1].begins_with("Saved the first 60 s. Pro records any length.") and not _wb.recording.last_saved_path().is_empty()
			and FileAccess.file_exists(_wb.recording.last_saved_path()), "reaching the limit says so and the take is already on disk")
	_check(tape != null and tape.checkpoint_count() > 0, "the capped take carries checkpoints, like one Stop closed")
	_check(_wb.program.max_duration_us == int(round(_wb.document.max_duration_s() * 1_000_000.0)), "the scenario's own limit is back on the program once the take ends")
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the capped take replays exactly in the process")
	if not output.is_empty() and tape != null:
		DirAccess.make_dir_recursive_absolute(output)
		_wb.store.write_tape(tape, output.path_join("capped_tape.json"))
	# A panel that lifts the limit through the property is not stopped.
	_wb.recording.take_limit_ticks = 0
	_check(_wb.recording.effective_limit_ticks() == 0, "the limit is a property a panel sets (0 lifts it)")
	_check(not (_wb.get_node("%Record") as Button).tooltip_text.contains("A live take stops"), "a panel that lifts the limit takes the cap off the Record button's tooltip")
	_wb.recording.take_limit_ticks = -1
	_check((_wb.get_node("%Record") as Button).tooltip_text.contains(_wb.recording.limit_text()), "and the tooltip names the cap again when it is back")


# ---- What is refused ----

func _refusals() -> void:
	var tape := _wb.tape
	_quick_actions_ownership()
	# Loading a tape opens the scenario it was recorded on.
	var tape_path := "user://gateri_smoke_loaded_tape.json"
	if not door_scenario.is_empty() and _wb.store.write_tape(tape, tape_path).is_empty() and _wb.open_scenario(door_scenario):
		await _frames(2)
		_check(_wb.document.uuid != tape.scenario_uuid, "another scenario is open before the tape loads")
		_check(_wb.transport.load_tape_path(tape_path) and _wb.document.uuid == tape.scenario_uuid, "loading a tape opens the scenario it was recorded on")
		await _frames(2)
		DirAccess.remove_absolute(tape_path)
	# A tape recorded on another scenario is refused by name, never replayed as a divergence.
	var other := GateriScenarioTape.from_dictionary(tape.to_dictionary())
	other.scenario_uuid = "00000000-0000-4000-8000-00000000beef"
	_wb.set_tape(other, false)
	_wb.transport.replay_exact()
	await _frames(2)
	var refusal := _wb.log_lines()[-1]
	_check(refusal.begins_with("ERROR") and refusal.contains(other.scenario_uuid) and refusal.contains(_wb.document.uuid) and _wb.runner.state != GateriScenarioRunner.State.RUNNING,
			"a tape of another scenario is refused, naming both ids")
	var drifted := GateriScenarioTape.from_dictionary(tape.to_dictionary())
	drifted.scenario_content_hash = "drifted"
	_wb.set_tape(drifted, false)
	_wb.transport.replay_exact()
	await _frames(2)
	_check(_wb.log_lines()[-1].begins_with("ERROR") and _wb.log_lines()[-1].contains("drifted"), "a tape of the same scenario with other content is refused, naming both hashes")
	_wb.set_tape(tape, false)
	var foreign := GateriScenarioTape.from_dictionary(tape.to_dictionary())
	foreign.content_hashes = {"imaginary": "x"}
	_wb.set_tape(foreign, false)
	_wb.transport.replay_exact()
	await _frames(2)
	_check(_wb.log_lines()[-1].begins_with("ERROR") and _wb.runner.state != GateriScenarioRunner.State.RUNNING, "a tape bound to other content is refused, not resampled")
	_wb.set_tape(tape, false)
	# A scenario whose actors only apply state (no actor records consumed intent) cannot be recorded, and says so.
	if not door_scenario.is_empty() and _wb.open_scenario(door_scenario):
		await _frames(2)
		_press("Record")
		await _frames(2)
		_check(not _wb.recording.is_counting_down() and not _wb.recording.is_recording() and not get_tree().paused, "a scenario with no recordable actor refuses to arm")
		_check(_wb.log_lines()[-1].begins_with("ERROR"), "and says why")


# ---- A pointer actor, recorded through the replay door ----

## Where a point of the game's logical viewport is in the window.
func _window_of(logical: Vector2) -> Vector2:
	var rect := _wb.view_container().get_global_rect()
	return rect.position + logical * rect.size / Vector2(_wb.game_viewport().size)


## The real scale between the workbench's logical units and the window's pixels, as the window applies it: the engine holds the content
## scale at 1 or more, so a workbench scale of 0.75 still lays out in 1:1 pixels and `ui_scale()` is then not what an event is cut by.
func _window_scale() -> float:
	return get_window().get_final_transform().get_scale().x


## `position` is in the workbench's logical units; the window turns an event it is handed from its own pixels into them, so a
## synthetic event is given in pixels (an event from the OS is already).
func _mouse(position: Vector2, pressed: Variant, mask: int) -> void:
	var event: InputEvent
	if pressed == null:
		var motion := InputEventMouseMotion.new()
		motion.position = position * _window_scale()
		motion.global_position = motion.position
		motion.button_mask = mask
		event = motion
	else:
		var button := InputEventMouseButton.new()
		button.position = position * _window_scale()
		button.global_position = button.position
		button.button_index = MOUSE_BUTTON_LEFT
		button.pressed = bool(pressed)
		button.button_mask = MOUSE_BUTTON_MASK_LEFT if bool(pressed) else 0
		event = button
	Input.parse_input_event(event)


func _pointer_observed() -> Dictionary:
	return (_wb.host.actor_adapters().values()[0] as GateriScenarioActorAdapter).observe()


func _pointer_flow() -> void:
	_check(_wb.open_scenario(pointer_scenario), "the pointer scenario opens from the library")
	await _frames(3)
	# The recipe first: its pushed events must reach the game's GUI inside the workbench's own viewport.
	_press("Play")
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	var played := _pointer_observed()
	_check(int(played.get("clicks", 0)) == 1 and int(played.get("drops", 0)) == 1, "the recipe's pushed events reach the game's GUI in the workbench viewport")
	_press("Record")
	await _wait_for("the recording starts after the countdown", func() -> bool: return _wb.recording.is_recording(), 30.0)
	_check(GateriWorkbenchCustody.door_actor(_wb.host.actor_adapters()) != null, "a pointer actor is recorded through the door")
	# Click the button, then drag the item from the first cell to the second, with real events and a few frames between them.
	var count_button := _window_of(Vector2(45.0, 22.0))
	_mouse(count_button, null, 0)
	await _frames(3)
	_mouse(count_button, true, 1)
	await _frames(3)
	_mouse(count_button, false, 0)
	await _frames(3)
	var from := _window_of(Vector2(135.0, 35.0))
	var to := _window_of(Vector2(225.0, 35.0))
	_mouse(from, null, 0)
	await _frames(2)
	_mouse(from, true, 1)
	await _frames(2)
	for step in 8:
		_mouse(from.lerp(to, float(step + 1) / 8.0), null, 1)
		await _frames(2)
	_mouse(to, false, 0)
	await _frames(4)
	var state := _pointer_observed()
	_check(int(state.get("clicks", 0)) == 1 and int(state.get("drops", 0)) == 1 and int(state.get("item_slot", 0)) == 1, "the door's events reached the game: one click, one drop into the second cell")
	_hotkey(_wb.custody.key_stop)
	await _frames(3)
	_check(not _wb.recording.is_recording(), "Esc stops the pointer recording")
	await _written()
	await _take_checks()


## What a pointer take must hold, and that it replays, saves and verifies.
func _take_checks() -> void:
	var tape := _wb.source_tape
	_check(tape != null and tape.input_count() >= 30, "the pointer take holds the ticks that were played (%d)" % (tape.input_count() if tape != null else 0))
	var pressed_ticks := 0
	var moved_while_held := 0
	var last_position := Vector2(-1.0, -1.0)
	var door_ticks := 0
	var key_ticks := 0
	for index in (tape.input_count() if tape != null else 0):
		var entry := tape.input_at(index)
		var mark := (entry.get("intent", {}) as Dictionary).get("mark", {}) as Dictionary
		if bool(mark.get("held", false)) or bool(mark.get("pressed", false)):
			key_ticks += 1
		if String((entry.get("metadata", {}) as Dictionary).get("source_kind", "")) == "door":
			door_ticks += 1
		var value := (entry.get("intent", {}) as Dictionary).get("pointer", {}) as Dictionary
		var position: Vector2 = value.get("position", last_position)
		if int(value.get("buttons", 0)) & 1:
			pressed_ticks += 1
			if position != last_position:
				moved_while_held += 1
		last_position = position
	_check(pressed_ticks > 0 and moved_while_held >= 4, "the take holds the held left button and the cursor moving under it (%d, %d)" % [pressed_ticks, moved_while_held])
	_check(tape != null and door_ticks == tape.input_count(), "every tick of the pointer actor was recorded through the door (%d)" % door_ticks)
	# A pointer actor that declares a key channel (the bare project's `mark`) must have the key in its take, beside the mouse.
	var keyed := _pointer_observed().has("marks")
	if keyed:
		_check(key_ticks > 0, "the take holds the key the pointer actor declares, beside the mouse (%d ticks)" % key_ticks)
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the pointer take replays exactly in the process")
	var replayed := _pointer_observed()
	if keyed:
		_check(int(replayed.get("marks", 0)) >= 1, "the replay pressed the key, as the take did (marks %d)" % int(replayed.get("marks", 0)))
	_check(int(replayed.get("clicks", 0)) >= 1 and int(replayed.get("drops", 0)) >= 1, "the replay clicked and dropped, as the take did (clicks %d, drops %d)" % [int(replayed.get("clicks", 0)), int(replayed.get("drops", 0))])
	_wb.recording.save_recording()
	var saved := _wb.recording.last_saved_path()
	_check(not saved.is_empty() and FileAccess.file_exists(saved), "the pointer take is saved")
	if not output.is_empty() and tape != null:
		DirAccess.make_dir_recursive_absolute(output)
		_wb.store.write_tape(tape, output.path_join("tape.json" if operator else "pointer_tape.json"))
	_press("VerifyTape")
	var report: Dictionary = await _wb.verify.finished
	_check(bool(report.get("verified", false)), "a fresh process replays the pointer take exactly (exit %d)" % int(report.get("exit_code", -1)))
	if not saved.is_empty():
		DirAccess.remove_absolute(saved)


# ---- The edge flow ----

## The game's reads as `[steps since its first read, just_pressed, pressed, just_released]`, so two worlds that began counting at
## different moments still compare on what they read.
static func _normalized_reads(reads: Array) -> Array:
	var origin := int((reads[0] as Array)[0]) if not reads.is_empty() else 0
	var out: Array = []
	for read: Array in reads:
		out.append([int(read[0]) - origin, read[1], read[2], read[3]])
	return out


## A key is down between two physics steps (a keyboard's events are in `Input` before the frame's physics runs), so the game reads the
## level and the edge on the same step. The replay must give the game those same reads: the take of a game that jumps on
## `is_action_just_pressed()` and cuts the jump on `is_action_just_released()` replays them step for step, in the process and in a fresh
## one. The engine fact this rests on is in `GateriScenarioRunner._deliver_recorded_input_ahead()`.
func _edge_flow() -> void:
	_check(_wb.open_scenario(edge_scenario), "the edge scenario opens from the library")
	await _frames(3)
	_press("Record")
	await _wait_for("the recording starts after the countdown", func() -> bool: return _wb.recording.is_recording(), 30.0)
	# A pad whose trigger rests under the action's deadzone keeps reporting while the take runs: it is not what the game consumed.
	_pad_noise(0.0)
	await get_tree().process_frame
	_key(KEY_SPACE, true)
	await _frames(6)
	await get_tree().process_frame
	_key(KEY_SPACE, false)
	await _frames(40)
	await get_tree().process_frame
	_key(KEY_SPACE, true)
	await _frames(30)
	await get_tree().process_frame
	_key(KEY_SPACE, false)
	await _frames(30)
	# A tap shorter than a step: down and up before the next step reads either, so the game gets the press edge with no level.
	await get_tree().process_frame
	_key(KEY_SPACE, true)
	_key(KEY_SPACE, false)
	await _frames(10)
	_pad_noise_stop()
	var adapter := _wb.host.actor_adapters().values()[0] as GateriScenarioActorAdapter
	var recorded: Array = adapter.call("reads")
	var recorded_reads := _normalized_reads(recorded)
	_wb.recording.finish(&"operator")
	await _written()
	var tape := _wb.source_tape
	var presses := recorded.filter(func(read: Array) -> bool: return bool(read[1])).size()
	var releases := recorded.filter(func(read: Array) -> bool: return bool(read[3])).size()
	var together := recorded.filter(func(read: Array) -> bool: return bool(read[1]) and bool(read[2])).size()
	_check(presses == 3 and releases == 3, "the game read three presses and three releases as edges (%d, %d)" % [presses, releases])
	_check(together == 2, "two press edges came with the level, on the same step, and the tap shorter than a step came without it (%d)" % together)
	_check(tape != null and tape.input_count() >= 100, "the edge take holds the ticks that were played (%d)" % (tape.input_count() if tape != null else 0))
	_wb.transport.replay_exact()
	# The pad is still connected while the take replays: it rests, and is pushed past the deadzone three times. The tape owns the
	# action, so neither changes what the game reads.
	_pad_noise(0.95)
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_pad_noise_stop()
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the edge take replays exactly in the process, a pad resting and pushed beside it")
	var replayed := _normalized_reads((_wb.host.actor_adapters().values()[0] as GateriScenarioActorAdapter).call("reads") as Array)
	_check(replayed == recorded_reads, "the replay gave the game the same edge reads, step for step (%d reads)" % recorded_reads.size())
	if not output.is_empty() and tape != null:
		DirAccess.make_dir_recursive_absolute(output)
		_wb.store.write_tape(tape, output.path_join("edge_tape.json"))
	_press("VerifyTape")
	var report: Dictionary = await _wb.verify.finished
	_check(bool(report.get("verified", false)), "a fresh process replays the edge take exactly (exit %d)" % int(report.get("exit_code", -1)))
	var saved := _wb.recording.last_saved_path()
	if not saved.is_empty():
		DirAccess.remove_absolute(saved)
	await _edge_recipe_with_pad()


## The recipe of the same scenario (a tap on the jump action) played with the pad resting and pushed past the deadzone beside it:
## a recipe drives the adapter through `apply_channel_state`, which owns its actions like a recorded take does, so the pad's pushes
## press nothing, and the generated tape replays exactly in the process and in a fresh one.
func _edge_recipe_with_pad() -> void:
	_check(_wb.transport.playable_take() == _wb.source_tape and _wb.source_tape != null, "after a take, Play plays the new take")
	_wb.commands.run(&"revert_original")
	_check(_wb.tape == null and _wb.transport.playable_take() == null, "Revert to original drops the new take, so Play runs the actions")
	_pad_noise(0.95)
	_press("Play")
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_pad_noise_stop()
	var tape := _wb.tape
	_check(tape != null and tape.kind == GateriScenarioTape.KIND_GENERATED, "the edge recipe leaves a generated tape with a pad beside it")
	var presses := ((_wb.host.actor_adapters().values()[0] as GateriScenarioActorAdapter).call("reads") as Array).filter(func(read: Array) -> bool: return bool(read[1])).size()
	_check(presses == 1, "the pad's pushes pressed nothing: the game read the recipe's one tap (%d presses)" % presses)
	_pad_noise(0.95)
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_pad_noise_stop()
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the generated tape replays exactly in the process with a pad beside it")
	if not output.is_empty() and tape != null:
		DirAccess.make_dir_recursive_absolute(output)
		_wb.store.write_tape(tape, output.path_join("edge_recipe_tape.json"))
	_press("VerifyTape")
	var report: Dictionary = await _wb.verify.finished
	_check(bool(report.get("verified", false)), "a fresh process replays the generated tape exactly (exit %d)" % int(report.get("exit_code", -1)))


## A pointer actor that declares a key channel: refused while nothing samples the key (the fixture's `BARE_KEYS=blind`), recorded
## once it does, with the key on the tape beside the mouse and a replay that presses it again.
func _keys_flow() -> void:
	OS.set_environment("BARE_KEYS", "blind")
	_check(_wb.open_scenario(keys_scenario), "the pointer-and-keys scenario opens from the library")
	await _frames(3)
	_press("Record")
	await _frames(3)
	_check(not _wb.recording.is_recording() and _wb.log_lines()[-1].contains("cannot capture") and _wb.log_lines()[-1].contains("mark"),
			"a pointer actor whose key channel nothing samples is refused before the take, naming the channel")
	OS.set_environment("BARE_KEYS", "")
	_check(_wb.open_scenario(keys_scenario), "the scenario reopens once the actor samples its key")
	await _frames(3)
	_press("Record")
	await _wait_for("the recording starts after the countdown", func() -> bool: return _wb.recording.is_recording(), 30.0)
	_mouse(_window_of(Vector2(45.0, 22.0)), null, 0)
	await _frames(3)
	await get_tree().process_frame
	_key(KEY_M, true)
	await _frames(8)
	await get_tree().process_frame
	_key(KEY_M, false)
	await _frames(8)
	# The operator's pad button beside the key: it must reach the game, be recorded through the door, and replay.
	await get_tree().process_frame
	_pad_button(true)
	await _frames(8)
	await get_tree().process_frame
	_pad_button(false)
	await _frames(8)
	var live_marks := int(_pointer_observed().get("marks", 0))
	var live_events := int(_pointer_observed().get("key_events", 0))
	_wb.recording.finish(&"operator")
	await _written()
	var tape := _wb.source_tape
	var key_ticks := 0
	for index in (tape.input_count() if tape != null else 0):
		var mark := (tape.input_at(index).get("intent", {}) as Dictionary).get("mark", {}) as Dictionary
		if bool(mark.get("held", false)):
			key_ticks += 1
	_check(live_marks == 2, "the game counted the key and the pad button the take pressed (%d)" % live_marks)
	_check(live_events == 2, "a game that reads the action as an input event saw the key and the pad button once each while the take ran (%d)" % live_events)
	_check(key_ticks >= 12, "the take holds the key and the pad button beside the mouse (%d held ticks)" % key_ticks)
	_wb.transport.replay_exact()
	await _frames(2)
	await _finished(GateriScenarioRunner.State.FINISHED)
	_check(_wb.log_lines()[-1].begins_with("Replay matches the tape 100%"), "the pointer-and-keys take replays exactly in the process")
	_check(int(_pointer_observed().get("marks", 0)) == 2, "the replay pressed the key and the pad button, as the take did")
	_check(int(_pointer_observed().get("key_events", 0)) == live_events, "the replay delivered the key as an input event as often as the take did")
	_press("VerifyTape")
	var report: Dictionary = await _wb.verify.finished
	_check(bool(report.get("verified", false)), "a fresh process replays the pointer-and-keys take exactly (exit %d)" % int(report.get("exit_code", -1)))
	var saved := _wb.recording.last_saved_path()
	if not saved.is_empty():
		DirAccess.remove_absolute(saved)


## The operator flow for a person or `xdotool`: nothing here makes an event. `view.json` tells the driver where the game's
## picture is in the window, once the recording runs.
func _operator_flow() -> void:
	_check(_wb.open_scenario(scenario), "the scenario opens from the library by name")
	await _frames(3)
	# A window prints no status line the driver could read, so the refusals it shows are echoed to the log for the driver.
	_wb.reported.connect(func(text: String, is_error: bool) -> void: print("WORKBENCH %s%s" % ["ERROR " if is_error else "", text]))
	# The driver presses F4; the countdown runs, then the recording, which Esc stops.
	var waited := 0
	while not _wb.recording.is_recording() and waited < 60 * 40:
		await get_tree().physics_frame
		waited += 1
	_check(_wb.recording.is_recording(), "the operator armed a recording")
	if _wb.recording.is_recording() and not output.is_empty():
		# The record layout is in place a few frames after the recording starts; `recording` tells the driver where the game's
		# picture is in the window then. `scale` is the window's own content scale, which is what X sees: the engine holds it at 1
		# or more, so a workbench scale of 0.75 (a screen of 800 pixels or less) still lays out in 1:1 pixels.
		await _frames(6)
		var rect := _wb.view_container().get_global_rect()
		DirAccess.make_dir_recursive_absolute(output)
		var ready := FileAccess.open(output.path_join("recording"), FileAccess.WRITE)
		ready.store_string(JSON.stringify({"x": rect.position.x, "y": rect.position.y, "w": rect.size.x, "h": rect.size.y,
				"viewport_w": _wb.game_viewport().size.x, "viewport_h": _wb.game_viewport().size.y, "scale": get_window().content_scale_factor}))
		ready.close()
	waited = 0
	while _wb.recording.is_recording() and waited < 60 * 60:
		await get_tree().physics_frame
		waited += 1
	_check(not _wb.recording.is_recording(), "the operator stopped the recording")
	await _frames(3)
	var state := _pointer_observed()
	_check(int(state.get("clicks", 0)) >= 1 and int(state.get("drops", 0)) >= 1, "the operator's real clicks and drag reached the game (clicks %d, drops %d)" % [int(state.get("clicks", 0)), int(state.get("drops", 0))])
	await _take_checks()


## WCAG relative luminance of an sRGB colour.
func _luminance(c: Color) -> float:
	var channels: Array[float] = []
	for v: float in [c.r, c.g, c.b]:
		channels.append(v / 12.92 if v <= 0.03928 else pow((v + 0.055) / 1.055, 2.4))
	return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
