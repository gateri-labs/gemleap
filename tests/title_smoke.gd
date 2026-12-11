## Start-menu smoke: the real first screen, the way a player uses it. Loads the project's main scene, checks PLAY has focus,
## presses it through the UI (ui_accept), and checks the first level is loaded and keeps running for a few seconds. Needs a
## rendering driver (run under xvfb-run on a box with no display); tests/title_smoke.sh wraps it and fails on any logged
## script error.
##   godot --path . --script res://tests/title_smoke.gd
extends SceneTree


func _initialize() -> void:
	var main_path: String = ProjectSettings.get_setting("application/run/main_scene")
	var main := (load(main_path) as PackedScene).instantiate() as Main
	root.add_child(main)
	current_scene = main
	await create_timer(0.8).timeout
	var title := main.get_node_or_null("Title")
	var play: Button = title.get_node_or_null("%Play") if title != null else null
	if play == null or root.gui_get_focus_owner() != play:
		return _fail("PLAY is not focused on the title screen")
	for pressed in [true, false]:
		var accept := InputEventAction.new()
		accept.action = &"ui_accept"
		accept.pressed = pressed
		Input.parse_input_event(accept)
		await process_frame
	await create_timer(1.0).timeout
	var world := main.get_node("World")
	var level: Level = world.get_child(0) as Level if world.get_child_count() > 0 else null
	if level == null:
		return _fail("pressing PLAY did not load the first level")
	var frames_before := Engine.get_process_frames()
	var tick_before: int = level.tick
	await create_timer(3.0).timeout
	if Engine.get_process_frames() - frames_before < 30:
		return _fail("the game is not running (frames stalled)")
	if level.tick <= tick_before:
		return _fail("the level clock is not advancing")
	print("title_smoke: ok")
	quit(0)


func _fail(message: String) -> void:
	print("title_smoke: FAIL ", message)
	quit(1)
