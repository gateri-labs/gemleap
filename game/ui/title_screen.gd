## The first screen: the game's name, Play and Quit.
class_name TitleScreen
extends CanvasLayer

signal play_pressed
signal quit_pressed

@onready var _play: Button = %Play
@onready var _quit: Button = %Quit


func _ready() -> void:
	_play.pressed.connect(play_pressed.emit)
	_quit.pressed.connect(quit_pressed.emit)
	# A browser build cannot close its own tab.
	_quit.visible = not OS.has_feature("web")


func open() -> void:
	show()
	_play.grab_focus()
