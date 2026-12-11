## The card at the end of a level: the time, the gems found, and where to go next.
class_name CompleteCard
extends CanvasLayer

signal next_pressed
signal retry_pressed
signal title_pressed

@onready var _level: Label = %LevelName
@onready var _time: Label = %Time
@onready var _gems: Label = %Gems
@onready var _deaths: Label = %Deaths
@onready var _jumps: Label = %Jumps
@onready var _best: Label = %Best
@onready var _next: Button = %Next


func _ready() -> void:
	_next.pressed.connect(next_pressed.emit)
	(%Retry as Button).pressed.connect(retry_pressed.emit)
	(%ToTitle as Button).pressed.connect(title_pressed.emit)


## `run` is the finished run as the RunRecord reports it; `best` is whether it is the level's best so far.
func open(level_title: String, run: Dictionary, gem_total: int, best: bool, has_next: bool) -> void:
	_level.text = level_title
	_time.text = "TIME  %s" % Level.format_ticks(run[&"time"])
	_gems.text = "GEMS  %d/%d" % [run[&"gems"], gem_total]
	_deaths.text = "DEATHS  %d" % run[&"deaths"]
	_jumps.text = "JUMPS  %d" % run[&"jumps"]
	_best.text = "NEW BEST!" if best else ""
	_next.text = "NEXT LEVEL" if has_next else "FINISH"
	show()
	_next.grab_focus()
