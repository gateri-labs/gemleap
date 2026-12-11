## How the player looks: the animation for the current motion, squash and stretch, landing dust and the death blink.
## Presentation only. The Player calls in after each tick and nothing here feeds back into gameplay.
class_name PlayerVisual
extends Node2D

## A landing faster than this (pixels per second) squashes the sprite and kicks up dust.
const HARD_LANDING := 120.0

@onready var _sprite: AnimatedSprite2D = $Sprite
@onready var _juice: AnimationPlayer = $Juice
@onready var _dust: CPUParticles2D = $Dust


func show_motion(velocity: Vector2, grounded: bool, facing: int) -> void:
	_sprite.flip_h = facing < 0
	var next: StringName
	if not grounded:
		next = &"jump" if velocity.y < 0.0 else &"fall"
	elif _sprite.animation == &"land" and _sprite.is_playing():
		return
	elif absf(velocity.x) > 8.0:
		next = &"run"
	else:
		next = &"idle"
	if _sprite.animation != next:
		_sprite.play(next)


func on_jump() -> void:
	_juice.stop()
	_juice.play(&"jump")
	_puff(4)


func on_land(fall_speed: float) -> void:
	if fall_speed < HARD_LANDING:
		return
	_sprite.play(&"land")
	_juice.stop()
	_juice.play(&"land")
	_puff(8)


func on_death() -> void:
	_sprite.play(&"hurt")
	_juice.stop()
	_juice.play(&"die")


func on_respawn(grace: bool) -> void:
	_juice.play(&"grace" if grace else &"RESET")
	_sprite.play(&"idle")


func show_restored(alive: bool, grace: bool, velocity: Vector2, grounded: bool, facing: int) -> void:
	if alive:
		on_respawn(grace)
		show_motion(velocity, grounded, facing)
	else:
		on_death()


func _puff(amount: int) -> void:
	_dust.amount = amount
	_dust.restart()
