## Shown while the game is paused. It keeps running when the tree is paused (process_mode Always in the scene).
class_name PauseMenu
extends CanvasLayer

signal resume_pressed
signal restart_pressed
signal title_pressed

@onready var _resume: Button = %Resume


func _ready() -> void:
	_resume.pressed.connect(resume_pressed.emit)
	(%Restart as Button).pressed.connect(restart_pressed.emit)
	(%ToTitle as Button).pressed.connect(title_pressed.emit)


func open() -> void:
	show()
	_resume.grab_focus()
