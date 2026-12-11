## Runs the real Main, delivers the window's close request and lets the game quit itself. `--control` quits the engine
## directly instead, which must leak: that proves the run.sh leak check can see the problem this test guards.
extends SceneTree


func _initialize() -> void:
	var main := (load("res://game/main/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	for i in 5:
		await process_frame
	if OS.get_cmdline_user_args().has("--control"):
		quit()
		return
	main.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	# The game quits after the mixer has released its playbacks; a game that ignored the request would hang here.
	var deadline := Time.get_ticks_msec() + 15000
	while Time.get_ticks_msec() < deadline:
		await process_frame
	push_error("close request did not quit the game")
	quit(1)
