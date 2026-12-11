## A take made by hand replays exactly, however long the workbench sat open first and whatever a pad does beside the keys.
##
## It opens the workbench on the real Gemleap host, waits `--idle=<seconds>` of real time with nothing pressed, arms a take, and plays
## it as a hand would: real key events and a stick through the engine's input path (`Input.parse_input_event`), on a fixed schedule of
## ticks. The schedule pushes the stick to the left while the right key is still down, which is what a pad or a rolled key does in
## play: the game reads `move_left` and `move_right` separately, so holding both means no move. The take is then replayed in the
## process and verified in a fresh one. The tests/live_take.sh wrapper runs it for several idle times; one run prints one
## `LIVE_TAKE` line and exits 0 only when the take held both ends, replayed exactly and verified.
extends SceneTree

const SCENARIO := "run_right_collect"
const TAKE_TICKS := 480
const STICK_LEFT := -0.8

var _wb: GateriWorkbench
var _idle := 0.0
var _held := KEY_NONE
var _stick := 0.0
## Frames in which the game could read both move actions held, counted from the engine's own state, so the case is shown to have
## happened whatever the toolkit recorded.
var _both_held := 0


func _initialize() -> void:
	for argument: String in OS.get_cmdline_user_args():
		if argument.begins_with("--idle="):
			_idle = float(argument.trim_prefix("--idle="))
	_run.call_deferred()


func _fail(why: String) -> void:
	print("LIVE_TAKE FAIL idle=%s %s | %s" % [str(int(_idle)), why, _wb.log_lines()[-1] if _wb != null and not _wb.log_lines().is_empty() else ""])
	quit(1)


func _key(code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.physical_keycode = code
	event.pressed = pressed
	Input.parse_input_event(event)


func _set_held(code: Key) -> void:
	if code == _held:
		return
	if _held != KEY_NONE:
		_key(_held, false)
	_held = code
	if _held != KEY_NONE:
		_key(_held, true)


func _set_stick(value: float) -> void:
	if is_equal_approx(value, _stick):
		return
	_stick = value
	var event := InputEventJoypadMotion.new()
	event.device = 0
	event.axis = JOY_AXIS_LEFT_X
	event.axis_value = value
	Input.parse_input_event(event)


## What the hands do at one tick: right held, the stick pushed left from 60 to 120 with the key still down, the key let go, left held
## for a while, and the same key released and pressed again within one frame (a roll).
func _hands(tick: int) -> void:
	if tick >= 400:
		_set_held(KEY_NONE)
	elif tick >= 300:
		_set_held(KEY_LEFT)
	elif tick >= 150:
		_set_held(KEY_NONE if tick < 200 else KEY_RIGHT)
	else:
		_set_held(KEY_RIGHT)
	_set_stick(STICK_LEFT if tick >= 60 and tick < 120 else (0.04 if tick >= 120 and tick < 140 else 0.0))
	if tick == 250:
		_key(KEY_RIGHT, false)
		_key(KEY_RIGHT, true)


func _run() -> void:
	_wb = (load("res://addons/gateri_replay/workbench/GateriWorkbench.tscn") as PackedScene).instantiate() as GateriWorkbench
	_wb.set("initial_scenario", SCENARIO)
	root.add_child(_wb)
	for frame in 60:
		await process_frame
	if _idle > 0.0:
		await create_timer(_idle, true, false, true).timeout
	_wb.recording.arm()
	var guard := Time.get_ticks_msec() + 30000
	while not _wb.recording.is_recording():
		if Time.get_ticks_msec() > guard:
			return _fail("the take did not start")
		await process_frame
	while _wb.runner.current_tick() < TAKE_TICKS:
		if not _wb.recording.is_recording():
			return _fail("the take closed itself at tick %d" % _wb.runner.current_tick())
		_hands(_wb.runner.current_tick())
		await process_frame
		_both_held += int(Input.is_action_pressed("move_left") and Input.is_action_pressed("move_right"))
	_set_held(KEY_NONE)
	_set_stick(0.0)
	for frame in 5:
		await process_frame
	_wb.recording.finish(&"operator")
	while _wb.recording.is_writing():
		await process_frame
	var tape := _wb.source_tape
	if tape == null:
		return _fail("no tape after the take")
	if _both_held == 0:
		return _fail("the game never read both ends held, so the take proves nothing")
	# Play plays the new take after a recording (1.2.0 has no separate replay button).
	_wb.transport.replay_exact()
	for frame in 5:
		await process_frame
	guard = Time.get_ticks_msec() + 120000
	while _wb.runner.state != GateriScenarioRunner.State.FINISHED:
		if _wb.runner.state == GateriScenarioRunner.State.IDLE or Time.get_ticks_msec() > guard:
			return _fail("the replay did not finish")
		await create_timer(0.2, true, false, true).timeout
	var replay_line := _wb.log_lines()[-1]
	if not replay_line.begins_with("Replay matches the tape 100%"):
		return _fail("the replay in the process is not exact: %s" % replay_line)
	(_wb.get_node("%VerifyTape") as Button).pressed.emit()
	var report: Dictionary = await _wb.verify.finished
	if not bool(report.get("verified", false)):
		return _fail("a fresh process did not verify the take (exit %d)" % int(report.get("exit_code", -1)))
	print("LIVE_TAKE ok idle=%s ticks=%d both_held_frames=%d replay=exact verify=fresh" % [str(int(_idle)), tape.input_count(), _both_held])
	await _wb.shutdown()
	quit(0)
