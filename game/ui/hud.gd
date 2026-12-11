## The strip at the top while playing: gems, the level's name and the clock.
class_name Hud
extends CanvasLayer

@onready var _gems: Label = %Gems
@onready var _title: Label = %Title
@onready var _time: Label = %Time


func open(level_title: String, gems: int, total: int) -> void:
	_title.text = level_title
	show_gems(gems, total)
	show_time(0)
	show()


func show_gems(gems: int, total: int) -> void:
	_gems.text = "%d/%d" % [gems, total]


func show_time(ticks: int) -> void:
	_time.text = Level.format_ticks(ticks)
