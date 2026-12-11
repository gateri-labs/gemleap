## A flag that becomes the respawn point once the player touches it.
class_name Checkpoint
extends Area2D

var active: bool = false

@onready var _sprite: AnimatedSprite2D = $Sprite
@onready var _juice: AnimationPlayer = $Juice


func activate() -> void:
	if active:
		return
	active = true
	_sprite.play(&"wave")
	_juice.play(&"raise")


## Where the player reappears, a little in front of the pole.
func spawn_point() -> Vector2:
	return global_position + Vector2(8.0, 0.0)


func snapshot() -> Dictionary:
	return {"active": active}


func restore(state: Dictionary) -> void:
	active = state["active"]
	_sprite.play(&"wave" if active else &"idle")
