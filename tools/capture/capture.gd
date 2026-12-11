## Plays the real game (main.tscn) with each level's test route and saves screenshots at fixed ticks, scaled 4x, into
## tmp/captures/, plus the pause menu once. It needs a renderer, so run it through tools/capture.sh, which starts a virtual display.
extends SceneTree

const OUT_DIR := "res://tmp/captures"
## Ticks at which each level is photographed; the last shot is the level-complete card.
const SHOTS: Array[int] = [40, 200, 420]

var _main: Main


func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	_run.call_deferred()


func _run() -> void:
	_main = (load("res://game/main/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(_main)
	await _frames(20)
	_save("title")
	for index in _main.catalog.levels.size():
		_main.start_level(index)
		var level := _main.get_node("World").get_child(0) as Level
		var driver := TapeDriver.new()
		driver.level = level
		driver.bot = RouteBot.new(Routes.CUES[index])
		level.add_child(driver)
		for shot: int in SHOTS:
			while level.tick < shot and not driver.done:
				await physics_frame
			await process_frame
			_save("level%d_tick%04d" % [index + 1, level.tick])
			if index == 0 and shot == SHOTS[1]:
				await _pause_shot()
		while not driver.done:
			await physics_frame
		await _frames(10)
		_save("level%d_complete" % [index + 1])
	quit(0)


## Presses the pause action the way a player would, photographs the menu and presses it again to resume.
func _pause_shot() -> void:
	for pressed_twice in 2:
		var press := InputEventAction.new()
		press.action = &"pause"
		press.pressed = true
		root.push_input(press)
		await _frames(4)
		if pressed_twice == 0:
			_save("pause")
	await _frames(2)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _save(label: String) -> void:
	var image := root.get_texture().get_image()
	image.resize(image.get_width() * 4, image.get_height() * 4, Image.INTERPOLATE_NEAREST)
	image.save_png(OUT_DIR.path_join(label + ".png"))
	print("capture: %s" % label)
