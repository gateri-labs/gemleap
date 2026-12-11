## A menu button for one audio bus: it shows the volume and moves it a step on press, or either way with left and
## right. It applies and saves the choice itself, so the menu only has to hold it.
class_name VolumeStepper
extends Button

@export var bus: StringName = &"Master"
@export var caption: String = "VOLUME"

var step: int = VolumeSettings.DEFAULT_STEP


func _ready() -> void:
	step = VolumeSettings.load_step(bus)
	VolumeSettings.apply(bus, step)
	pressed.connect(change.bind(1, true))
	_show()


func _gui_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_left"):
		change(-1, false)
		accept_event()
	elif event.is_action_pressed("ui_right"):
		change(1, false)
		accept_event()


## Moves `by` steps. `wrap` lets a press go from full back to off; the arrow keys stop at the ends.
func change(by: int, wrap: bool) -> void:
	var count := VolumeSettings.LEVELS.size()
	step = posmod(step + by, count) if wrap else clampi(step + by, 0, count - 1)
	VolumeSettings.apply(bus, step)
	VolumeSettings.save_step(bus, step)
	_show()


func _show() -> void:
	text = "%s %d%%" % [caption, roundi(VolumeSettings.LEVELS[step] * 100.0)]
