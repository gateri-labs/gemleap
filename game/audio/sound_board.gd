## Plays the game's sounds and music. It only listens: a level's signals say what happened, and nothing here is read
## back by gameplay, so a run is the same with the sound on, off or never installed.
class_name SoundBoard
extends Node

## A sound was started (by gameplay or by a menu). The tests listen to it; the game does not need to.
signal played(id: StringName)

## Which sound each of the level's signals plays. Kept as data so a test can check every one of them exists.
const LEVEL_EVENTS: Dictionary[StringName, StringName] = {
	&"jumped": &"jump",
	&"stomped": &"stomp",
	&"hurt": &"hurt",
	&"gem_collected": &"gem",
	&"checkpoint_reached": &"checkpoint",
	&"goal_reached": &"goal",
}
const LANDED_SOUND := &"land"
const MENU_SOUNDS: Array[StringName] = [&"menu_move", &"menu_select"]
const SFX_BUS := &"SFX"
const MUSIC_BUS := &"Music"

@export var bank: SoundBank
@export var music: AudioStream
## Slower landings than this are a step, not a thud (the squash and dust use the same cut).
@export var landing_min_speed: float = 120.0

var _players: Dictionary[StringName, AudioStreamPlayer] = {}
var _music_player: AudioStreamPlayer
## Menus that opened this frame, whose first focus is the menu choosing a button, not the player.
var _menu_just_opened: Dictionary[CanvasLayer, bool] = {}


func _ready() -> void:
	assert(bank != null, "SoundBoard needs a SoundBank")
	# Menus make sound while the tree is paused.
	process_mode = Node.PROCESS_MODE_ALWAYS
	var ids: Array[StringName] = []
	ids.assign(bank.sounds.keys())
	ids.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	for id in ids:
		var player := AudioStreamPlayer.new()
		player.stream = bank.sounds[id]
		player.bus = SFX_BUS
		player.name = String(id)
		add_child(player)
		_players[id] = player
	_music_player = AudioStreamPlayer.new()
	_music_player.stream = music
	_music_player.bus = MUSIC_BUS
	_music_player.name = "Music"
	add_child(_music_player)


func play(id: StringName) -> void:
	var player := _players.get(id) as AudioStreamPlayer
	if player == null:
		push_error("SoundBoard: no sound named '%s'" % id)
		return
	player.play()
	played.emit(id)


func play_music() -> void:
	if music != null and not _music_player.playing:
		_music_player.play()


## Listens to one level for as long as it lives.
func attach(level: Level) -> void:
	for signal_name: StringName in LEVEL_EVENTS:
		level.connect(signal_name, play.bind(LEVEL_EVENTS[signal_name]))
	level.landed.connect(_on_landed)


## Gives every button under `menu` its sounds: moving focus onto one, and pressing it.
func watch_menu(menu: CanvasLayer) -> void:
	menu.visibility_changed.connect(_on_menu_visibility.bind(menu))
	for node in menu.find_children("*", "BaseButton", true, false):
		var button := node as BaseButton
		button.focus_entered.connect(_on_menu_focus.bind(menu))
		button.pressed.connect(play.bind(&"menu_select"))


func _on_menu_visibility(menu: CanvasLayer) -> void:
	_menu_just_opened[menu] = true
	_forget_menu.call_deferred(menu)


func _forget_menu(menu: CanvasLayer) -> void:
	_menu_just_opened.erase(menu)


func _on_landed(fall_speed: float) -> void:
	if fall_speed >= landing_min_speed:
		play(LANDED_SOUND)


## The focus a menu grabs as it opens (before the deferred erase above runs) stays quiet.
func _on_menu_focus(menu: CanvasLayer) -> void:
	if not _menu_just_opened.has(menu):
		play(&"menu_move")


## Frees the board's players and waits until the engine has released their playbacks. Freeing a player only marks each
## playback FADE_OUT_TO_DELETION (servers/audio/audio_server.cpp ~l.1318); the mixer's next pass drops it from
## playback_list (~l.534) and a later AudioServer::update() frees it (_cleanup_lists, ~l.1626). The engine never does
## that itself at shutdown (AudioServer::finish, ~l.1653), so quitting without this reports the playbacks and their
## samples as leaked at exit. The mixer's progress is exposed as get_time_since_last_mix (~l.1703), which drops when a
## pass finishes: the wait ends on that event, with a deadline only so a dead mixer cannot hang the quit.
func release() -> void:
	for child in get_children():
		child.queue_free()
	await wait_for_mixer_pass(get_tree())


## Waits for one finished mixer pass and the frame after it that sweeps what the pass released.
static func wait_for_mixer_pass(tree: SceneTree) -> bool:
	var last := AudioServer.get_time_since_last_mix()
	var seen := false
	var deadline := Time.get_ticks_msec() + 10000
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var now := AudioServer.get_time_since_last_mix()
		if now < last:
			seen = true
			break
		last = now
	await tree.process_frame
	return seen
