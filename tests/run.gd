## The headless test runner. Plain SceneTree script, no test framework:
##   godot --headless --fixed-fps 60 --path . --script res://tests/run.gd
## Prints one line per check and exits with 0 when all pass, 1 when any fails.
## `-- --probe=N` instead plays level N with its route and prints where the player is once a second, for tuning a route.
extends SceneTree

const CATALOG := "res://game/levels/levels.tres"
## What a driven run leaves behind once its level is gone.
class Run:
	var played: PackedInt32Array
	var hashes: PackedStringArray
	var states: Array[Dictionary]
	var snapshot: Dictionary
	var finished: bool
	var heard: Array[StringName]


var _catalog: LevelCatalog
## Every level the tests spawn gets the game's sound board and a shared run record, so each determinism check below
## also proves that listening to the level changes nothing. `_extras` turns them off for the one check that compares.
var _extras: bool = true
var _bank: SoundBank
var _record: RunRecord
var _failures: int = 0
var _checks: int = 0


func _initialize() -> void:
	_catalog = load(CATALOG)
	_bank = load("res://game/audio/sounds.tres")
	_record = RunRecord.new(load("res://game/stats/run_stats.tres"))
	_main.call_deferred()


func _main() -> void:
	var probe := ""
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--probe="):
			probe = arg.trim_prefix("--probe=")
	if not probe.is_empty():
		await _probe(int(probe) - 1)
		quit(0)
		return
	await _test_levels_boot()
	for index in _catalog.levels.size():
		await _test_route_and_replay(index)
	await _test_jump_feel()
	await _test_stomp()
	await _test_death_and_checkpoint()
	await _test_sound()
	await _test_stats()
	await _test_main_flow()
	await _await_audio_release()
	print("tests: %d check(s), %d failure(s)" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print("%s  %s" % ["PASS" if ok else "FAIL", what])


func _spawn(index: int) -> Level:
	var level := _catalog.levels[index].instantiate() as Level
	root.add_child(level)
	if _extras:
		var board := SoundBoard.new()
		board.bank = _bank
		level.add_child(board)
		board.attach(level)
		var heard: Array[StringName] = []
		board.played.connect(heard.append)
		level.set_meta("heard", heard)
		_record.attach(level, StringName("level_%d" % (index + 1)))
	return level


## The sounds a spawned level has made so far, in order.
func _heard(level: Level) -> Array[StringName]:
	var heard: Array[StringName] = []
	heard.assign(level.get_meta("heard", []))
	return heard


func _ticks(count: int) -> void:
	for i in count:
		await physics_frame


## Plays a level with a driver until the driver stops, then frees the level.
func _play(index: int, tape: PackedInt32Array, bot: RouteBot, snapshot_tick: int = -1, start: Dictionary = {}) -> Run:
	var level := _spawn(index)
	if not start.is_empty():
		level.restore(start)
	var driver := TapeDriver.new()
	driver.level = level
	driver.tape = tape
	driver.bot = bot
	driver.snapshot_tick = snapshot_tick
	level.add_child(driver)
	while not driver.done:
		await physics_frame
	var run := Run.new()
	run.played = driver.played
	run.hashes = driver.hashes
	run.states = driver.states
	run.snapshot = driver.snapshot
	run.finished = level.completed
	run.heard = _heard(level)
	level.queue_free()
	await process_frame
	return run


func _test_levels_boot() -> void:
	for index in _catalog.levels.size():
		var level := _spawn(index)
		level.intent.live = false
		await _ticks(5)
		_check(level.player.alive and level.player.grounded and level.gem_total > 0 and level.tick >= 4,
				"level %d '%s' boots and steps: tick %d, player on the ground, %d gems" % [index + 1, level.title,
				level.tick, level.gem_total])
		level.queue_free()
		await process_frame


func _test_route_and_replay(index: int) -> void:
	var cut := 300
	var straight := await _play(index, PackedInt32Array(), RouteBot.new(Routes.CUES[index]), cut)
	_check(straight.finished, "level %d: the scripted route reaches the goal in %d ticks" % [index + 1, straight.played.size()])
	if not straight.finished:
		return
	var again := await _play(index, straight.played, null)
	_check(again.hashes == straight.hashes,
			"level %d: replaying the tape gives identical per-tick hashes (%d ticks)" % [index + 1, again.hashes.size()])
	_explain(straight.states, again.states)
	# Restore at several points along the run, into a fresh level and by rewinding the same level, and the rest of the
	# run must repeat exactly each time.
	var fresh_ok := true
	var rewind_ok := true
	var cuts: Array[int] = []
	for at in range(cut >> 1, straight.played.size(), cut >> 1):
		cuts.append(at)
	for at: int in cuts:
		var from_snapshot := straight.states[at]
		var resumed := await _play(index, straight.played.slice(at), null, -1, from_snapshot)
		if resumed.hashes != straight.hashes.slice(at):
			fresh_ok = false
			_explain(straight.states.slice(at), resumed.states)
		var rewound := await _rewind_in_place(index, straight, at)
		if rewound.hashes != straight.hashes.slice(at):
			rewind_ok = false
			_explain(straight.states.slice(at), rewound.states)
	_check(fresh_ok, "level %d: restoring a snapshot into a fresh level at ticks %s and replaying gives the same hashes"
			% [index + 1, cuts])
	_check(rewind_ok, "level %d: rewinding the finished level in place to each of those ticks gives the same hashes"
			% [index + 1])
	var rest := straight.played.slice(cut)
	# The comparison has to be able to fail: nudge the player by a hundredth of a pixel and the run must differ.
	var nudged := straight.snapshot.duplicate(true)
	nudged["player"]["position"] += Vector2(0.01, 0.0)
	var drifted := await _play(index, rest, null, -1, nudged)
	_check(drifted.hashes != straight.hashes.slice(cut),
			"level %d: a snapshot nudged by 0.01 px gives different hashes (the check can fail)" % [index + 1])


## Plays the whole tape on one level, restores the snapshot taken at `cut` on that same level and plays the rest of
## the tape again. Returns the second pass.
func _rewind_in_place(index: int, straight: Run, cut: int) -> Run:
	var level := _spawn(index)
	var first := TapeDriver.new()
	first.level = level
	first.tape = straight.played
	level.add_child(first)
	while not first.done:
		await physics_frame
	first.queue_free()
	level.restore(straight.states[cut])
	var second := TapeDriver.new()
	second.level = level
	second.tape = straight.played.slice(cut)
	level.add_child(second)
	while not second.done:
		await physics_frame
	var run := Run.new()
	run.hashes = second.hashes
	run.states = second.states
	level.queue_free()
	await process_frame
	return run


## Prints the first tick at which two runs' states differ and the values that differ, or nothing when they agree.
func _explain(expected: Array[Dictionary], actual: Array[Dictionary]) -> void:
	for i in mini(expected.size(), actual.size()):
		if Level.state_hash(expected[i]) != Level.state_hash(actual[i]):
			print("      first difference at tick %d:" % expected[i]["tick"])
			_print_differences(expected[i], actual[i], "")
			return
	if expected.size() != actual.size():
		print("      runs differ in length: %d and %d ticks" % [expected.size(), actual.size()])


func _print_differences(a: Dictionary, b: Dictionary, path: String) -> void:
	for key: Variant in a:
		var here := "%s/%s" % [path, key]
		if a[key] is Dictionary and b.get(key) is Dictionary:
			_print_differences(a[key], b[key], here)
		elif var_to_bytes(a[key]) != var_to_bytes(b.get(key)):
			print("        %s: expected %s, got %s" % [here, var_to_str(a[key]), var_to_str(b.get(key))])


## Coyote time, the jump buffer and variable jump height, each measured through the intent like real input.
func _test_jump_feel() -> void:
	var tuning: PlayerTuning = load("res://game/player/player_tuning.tres")
	var late := await _jump_after_ledge(tuning.coyote_ticks - 2)
	var too_late := await _jump_after_ledge(tuning.coyote_ticks + 3)
	_check(late and not too_late, "coyote time: a jump %d ticks after the ledge works, %d ticks after does not"
			% [tuning.coyote_ticks - 2, tuning.coyote_ticks + 3])
	var tap := await _jump_height(1, 0)
	var hold := await _jump_height(30, 0)
	_check(tap < hold * 0.5, "variable height: a tapped jump rises %.0f px, a held one %.0f px" % [tap, hold])
	var buffered := await _jump_height(30, tuning.jump_buffer_ticks - 2)
	var forgotten := await _jump_height(30, tuning.jump_buffer_ticks + 4)
	_check(buffered > hold * 0.9 and forgotten < 2.0,
			"jump buffer: a press %d ticks before landing jumps (%.0f px), one %d ticks before does not (%.0f px)"
			% [tuning.jump_buffer_ticks - 2, buffered, tuning.jump_buffer_ticks + 4, forgotten])


## Runs right off the first pit's edge in level 1 and presses jump `delay` ticks after leaving the ground.
func _jump_after_ledge(delay: int) -> bool:
	var level := _spawn(0)
	level.intent.live = false
	await _ticks(2)
	level.player.restore(_player_state(Vector2(32 * 16 - 12, 160), Vector2(110, 0), true))
	var airborne := -1
	var jumped := false
	for tick in 40:
		var bits := PlayerIntent.RIGHT
		if airborne >= 0 and tick - airborne >= delay:
			bits |= PlayerIntent.JUMP
		level.intent.feed(bits)
		await physics_frame
		if airborne < 0 and not level.player.grounded:
			airborne = tick + 1
		if level.player.velocity.y < -level.player.tuning.jump_velocity * 0.9:
			jumped = true
			break
	level.queue_free()
	await process_frame
	return jumped


## Jumps on the spot in level 1, holding jump for `hold` ticks, and returns the height reached in pixels. With
## `early` > 0 the player starts in the air and presses jump that many ticks before touching down.
func _jump_height(hold: int, early: int) -> float:
	var level := _spawn(0)
	level.intent.live = false
	await _ticks(2)
	var floor_y := level.player.global_position.y
	if early > 0:
		var fall := level.player.tuning.gravity * level.player.tuning.fall_gravity_scale
		var speed := fall * early / 60.0
		var drop := speed * early / 60.0 - fall * early * (early - 1) / 2.0 / 3600.0
		level.player.restore(_player_state(Vector2(level.player.global_position.x, floor_y - drop), Vector2(0, 1), false))
	var top := floor_y
	var landed := early == 0
	for tick in 90:
		level.intent.feed(PlayerIntent.JUMP if tick < hold else 0)
		await physics_frame
		# Height counts from the landing, so the starting drop is not mistaken for a jump.
		landed = landed or level.player.grounded
		if landed:
			top = minf(top, level.player.global_position.y)
	level.queue_free()
	await process_frame
	return floor_y - top


func _test_stomp() -> void:
	var level := _spawn(1)
	level.intent.live = false
	await _ticks(2)
	var slime := level.get_node("Entities/Slime01") as Slime
	var above := slime.global_position + Vector2(0.0, -20.0)
	level.player.restore(_player_state(above, Vector2(0.0, 120.0), false))
	await _ticks(10)
	_check(not slime.alive and level.player.alive and level.deaths == 0, "a fall onto a slime squashes it and the player lives")
	_check(_heard(level).has(&"stomp"), "a stomp plays the stomp sound")
	level.queue_free()
	await process_frame


func _test_death_and_checkpoint() -> void:
	var level := _spawn(1)
	level.intent.live = false
	await _ticks(2)
	var start := level.player.global_position
	var slime := level.get_node("Entities/Slime01") as Slime
	level.player.restore(_player_state(slime.global_position + Vector2(-12.0, 0.0), Vector2.ZERO, true))
	level.intent.feed(PlayerIntent.RIGHT)
	await _ticks(12)
	_check(level.deaths == 1 and not level.player.alive, "walking into a slime from the side costs a life")
	_check(_heard(level).has(&"hurt"), "losing a life plays the hurt sound")
	level.intent.feed(0)
	await _ticks(level.player.tuning.death_ticks + 2)
	_check(level.player.alive and level.player.global_position.distance_to(start) < 2.0,
			"after the death pause the player respawns at the start")

	var checkpoint := level.get_node("Entities/Checkpoint01") as Checkpoint
	level.player.restore(_player_state(checkpoint.global_position, Vector2.ZERO, true))
	await _ticks(2)
	_check(checkpoint.active, "touching a checkpoint activates it")
	_check(_heard(level).has(&"checkpoint"), "a checkpoint plays its sound")
	var pit := level.get_node("Entities/Spikes01") as Hazard
	level.player.restore(_player_state(pit.global_position + Vector2(0.0, -10.0), Vector2(0.0, 60.0), false))
	await _ticks(6)
	_check(level.deaths == 2, "falling onto spikes costs a life")
	await _ticks(level.player.tuning.death_ticks + 2)
	_check(level.player.alive and level.player.global_position.distance_to(checkpoint.spawn_point()) < 2.0,
			"the player respawns at the activated checkpoint")
	level.queue_free()
	await process_frame


## Every sound a signal triggers exists in the bank, listening changes nothing, and the real route makes the sounds.
func _test_sound() -> void:
	var wanted: Array[StringName] = [SoundBoard.LANDED_SOUND]
	wanted.append_array(SoundBoard.LEVEL_EVENTS.values())
	wanted.append_array(SoundBoard.MENU_SOUNDS)
	var absent := _bank.missing(wanted)
	_check(absent.is_empty(), "every sound a signal or a menu triggers exists in the bank and has samples %s" % [absent])
	var level := _spawn(0)
	var wired := true
	for signal_name: StringName in SoundBoard.LEVEL_EVENTS:
		wired = wired and level.has_signal(signal_name)
	_check(wired and level.has_signal(&"landed"), "the level has every signal the sound board listens to")
	level.queue_free()
	await process_frame
	var music := load("res://audio/music/bed.wav") as AudioStreamWAV
	_check(music.loop_mode == AudioStreamWAV.LOOP_FORWARD and music.get_length() > 5.0, "the music bed loops")
	var with_sound := await _play(0, PackedInt32Array(), RouteBot.new(Routes.CUES[0]))
	_extras = false
	var without := await _play(0, PackedInt32Array(), RouteBot.new(Routes.CUES[0]))
	_extras = true
	_check(with_sound.hashes == without.hashes and with_sound.finished and without.finished,
			"level 1 played with the sound board and the run record attached has the same %d per-tick hashes as without"
			% with_sound.hashes.size())
	var made: Array[StringName] = []
	for id in [&"jump", &"land", &"gem", &"goal"]:
		if with_sound.heard.has(id):
			made.append(id)
	_check(made.size() == 4, "the level 1 route makes the jump, land, gem and goal sounds (heard %s)" % [made])
	for bus in ["Master", "Music", "SFX"]:
		_check(AudioServer.get_bus_index(bus) >= 0, "the %s audio bus exists" % bus)
	VolumeSettings.apply(&"Music", 0)
	var muted := AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Music"))
	VolumeSettings.apply(&"Music", VolumeSettings.DEFAULT_STEP)
	_check(muted and not AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Music")), "volume step 0 mutes a bus and a higher step unmutes it")


## One record per completed level, the best run kept, and the numbers match what the level did.
func _test_stats() -> void:
	var expected: PackedStringArray = []
	for index in _catalog.levels.size():
		expected.append("level_%d" % (index + 1))
	_check(_record.completed_levels() == expected,
			"stats hold one entry per completed level, %s, after every run above finished (more than one per level)" % [expected])
	var level := _spawn(1)
	var fresh := RunRecord.new(load("res://game/stats/run_stats.tres"))
	fresh.attach(level, &"level_2")
	var driver := TapeDriver.new()
	driver.level = level
	driver.bot = RouteBot.new(Routes.CUES[1])
	level.add_child(driver)
	while not driver.done:
		await physics_frame
	var run := fresh.best_run(&"level_2")
	_check(run == {&"time": level.tick, &"gems": level.gems, &"deaths": level.deaths, &"jumps": level.jumps} and level.jumps > 0,
			"the entry holds the level's own time (%d ticks), gems (%d), deaths (%d) and jumps (%d)" % [level.tick, level.gems,
			level.deaths, level.jumps])
	level.queue_free()
	await process_frame
	var slower := run.duplicate()
	slower[&"time"] += 30
	fresh.record(&"level_2", slower)
	_check(fresh.best_run(&"level_2") == run and fresh.completed_levels().size() == 1,
			"a slower run does not replace the best and adds no entry")
	var faster := run.duplicate()
	faster[&"time"] -= 30
	fresh.record(&"level_2", faster)
	_check(fresh.best_run(&"level_2") == faster and fresh.completed_levels().size() == 1,
			"a faster run replaces the best and still adds no entry")


## The whole game: the title opens, a level plays through to its goal, and the card shows the run the stats recorded.
func _test_main_flow() -> void:
	var main := (load("res://game/main/main.tscn") as PackedScene).instantiate() as Main
	root.add_child(main)
	await _ticks(2)
	_check((main.get_node("Title") as CanvasLayer).visible, "the title screen shows when the game starts")
	main.start_level(0)
	var level := main.get_node("World").get_child(0) as Level
	var driver := TapeDriver.new()
	driver.level = level
	driver.bot = RouteBot.new(Routes.CUES[0])
	level.add_child(driver)
	while not driver.done:
		await physics_frame
	await _ticks(3)
	_check((main.get_node("Complete") as CanvasLayer).visible and main.record.completed_levels() == PackedStringArray(["level_1"]),
			"finishing level 1 in the real game shows the card and records one entry")
	_check((main.get_node("Complete/Dim/Panel/Lines/Best") as Label).text == "NEW BEST!", "the first run of a level is a new best")
	var board := main.get_node("Sound") as SoundBoard
	var heard: Array[StringName] = []
	board.played.connect(heard.append)
	var pause := main.get_node("Pause") as PauseMenu
	pause.open()
	await _ticks(2)
	var quiet_open := heard.is_empty()
	(pause.find_child("Restart") as Button).grab_focus()
	var moved := heard.duplicate()
	(pause.find_child("Restart") as Button).pressed.emit()
	_check(quiet_open and moved == [&"menu_move"] and heard == [&"menu_move", &"menu_select"],
			"a menu is silent as it opens, then plays menu_move on a focus change and menu_select on a press (heard %s)" % [heard])
	main.queue_free()
	await process_frame


func _player_state(at: Vector2, velocity: Vector2, grounded: bool) -> Dictionary:
	return {"position": at, "velocity": velocity, "facing": 1, "grounded": grounded, "alive": true, "coyote": 0,
			"jump_buffer": 0, "rising": false, "dead_ticks": 0, "grace": 0}


func _probe(index: int) -> void:
	var level := _spawn(index)
	var driver := TapeDriver.new()
	driver.level = level
	driver.bot = RouteBot.new(Routes.CUES[index])
	driver.max_ticks = 4000
	level.add_child(driver)
	var deaths := 0
	while not driver.done:
		await physics_frame
		var p := level.player.global_position
		if level.deaths != deaths:
			deaths = level.deaths
			print("tick %d: died at x %.1f y %.1f (tiles)" % [level.tick, p.x / 16.0, p.y / 16.0])
		elif level.tick % 10 == 0:
			print("tick %d: x %.1f y %.1f gems %d" % [level.tick, p.x / 16.0, p.y / 16.0, level.gems])
	print("probe: level %d %s at tick %d, gems %d/%d, deaths %d" % [index + 1,
			"finished" if level.completed else "NOT finished", level.tick, level.gems, level.gem_total, level.deaths])


## A freed player's playbacks outlive the free until the mixer has run a pass; see SoundBoard.release for why.
func _await_audio_release() -> void:
	_check(await SoundBoard.wait_for_mixer_pass(self), "the audio mixer finishes a pass after the last player is freed")
