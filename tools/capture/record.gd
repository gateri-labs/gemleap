## Plays one level of the real game with its test route for a fixed number of ticks, for tools/record.sh to film. The
## movie writer (--write-movie) renders every frame at the fixed rate, so the film runs at normal speed whatever the
## machine's speed is.
extends SceneTree

const LEVEL_INDEX := 1
const TICKS := 330


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var main := (load("res://game/main/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	await process_frame
	main.start_level(LEVEL_INDEX)
	var level := main.get_node("World").get_child(0) as Level
	var driver := TapeDriver.new()
	driver.level = level
	driver.bot = RouteBot.new(Routes.CUES[LEVEL_INDEX])
	level.add_child(driver)
	while level.tick < TICKS:
		await physics_frame
	await process_frame
	quit(0)
