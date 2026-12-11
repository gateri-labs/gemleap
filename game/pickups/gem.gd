## A gem the player collects by touching it. The level counts them; the gem only remembers whether it is gone.
class_name Gem
extends Area2D

var collected: bool = false

@onready var _sprite: AnimatedSprite2D = $Sprite
@onready var _burst: CPUParticles2D = $Burst


func collect() -> void:
	collected = true
	_sprite.visible = false
	_burst.restart()


func snapshot() -> Dictionary:
	return {"collected": collected}


func restore(state: Dictionary) -> void:
	collected = state["collected"]
	_sprite.visible = not collected
