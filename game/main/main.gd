## The game's flow: the title, a level, the pause menu and the end-of-level card. It owns which level is loaded;
## the level owns everything that happens inside it.
class_name Main
extends Node

@export var catalog: LevelCatalog
@export var run_stats: GateriStatTable

var _level: Level
var _index: int = -1
var _quitting := false
## What the player has finished so far; the complete card reads from it.
var record: RunRecord

@onready var _world: Node2D = $World
@onready var _hud: Hud = $Hud
@onready var _title: TitleScreen = $Title
@onready var _pause: PauseMenu = $Pause
@onready var _card: CompleteCard = $Complete
@onready var _sound: SoundBoard = $Sound


func _ready() -> void:
	assert(catalog != null and not catalog.levels.is_empty(), "Main needs a LevelCatalog with levels")
	assert(run_stats != null, "Main needs the run stats table")
	record = RunRecord.new(run_stats)
	record.recorded.connect(_on_recorded)
	for menu: CanvasLayer in [_title, _pause, _card]:
		_sound.watch_menu(menu)
	_sound.play_music()
	_title.play_pressed.connect(start_level.bind(0))
	# The window's close button asks first, so the sound board can let go of its playbacks before the engine quits.
	get_tree().auto_accept_quit = false
	_title.quit_pressed.connect(quit_game)
	_pause.resume_pressed.connect(_set_paused.bind(false))
	_pause.restart_pressed.connect(_restart)
	_pause.title_pressed.connect(show_title)
	_card.next_pressed.connect(_next)
	_card.retry_pressed.connect(_restart)
	_card.title_pressed.connect(show_title)
	show_title()


func _exit_tree() -> void:
	get_tree().auto_accept_quit = true


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_game()


## Leaves the game once the sound board has let go of its playbacks (see SoundBoard.release).
func quit_game() -> void:
	if _quitting:
		return
	_quitting = true
	await _sound.release()
	get_tree().quit()


func show_title() -> void:
	_clear_level()
	_title.open()


func start_level(index: int) -> void:
	_clear_level()
	_index = index
	_level = catalog.levels[index].instantiate() as Level
	_world.add_child(_level)
	_level.gems_changed.connect(_hud.show_gems)
	record.attach(_level, _level_id(index))
	_sound.attach(_level)
	_title.hide()
	_hud.open(_level.title, 0, _level.gem_total)


func _process(_delta: float) -> void:
	if _level != null:
		_hud.show_time(_level.tick)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and _level != null and not _level.completed:
		_set_paused(not get_tree().paused)
		get_viewport().set_input_as_handled()


func _set_paused(paused: bool) -> void:
	get_tree().paused = paused
	if paused:
		_pause.open()
	else:
		_pause.hide()


func _restart() -> void:
	start_level(_index)


func _next() -> void:
	if _index + 1 < catalog.levels.size():
		start_level(_index + 1)
	else:
		show_title()


func _on_recorded(_id: StringName, run: Dictionary, best: bool) -> void:
	_hud.hide()
	_card.open(_level.title, run, _level.gem_total, best, _index + 1 < catalog.levels.size())


func _level_id(index: int) -> StringName:
	return StringName("level_%d" % (index + 1))


func _clear_level() -> void:
	get_tree().paused = false
	_pause.hide()
	_card.hide()
	_hud.hide()
	if _level != null:
		_level.queue_free()
		_world.remove_child(_level)
		_level = null
