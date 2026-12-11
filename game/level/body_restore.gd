## Puts a CharacterBody2D back into a recorded state, including the floor contact that move_and_slide() keeps to
## itself.
##
## move_and_slide() remembers whether the body was on the floor and uses that on the next call (floor snapping and
## the floor_block_on_wall check, character_body_2d.cpp lines 77, 189 and 378 in Godot 4.7.2), and there is no setter
## for it. So a restore clears it with one floating move, which never reports a floor, and sets it again with
## apply_floor_snap() when the recorded body stood on the ground. docs/ENGINE_NOTES.md has the details.
class_name BodyRestore
extends RefCounted


static func restore(body: CharacterBody2D, position: Vector2, velocity: Vector2, grounded: bool) -> void:
	var mode := body.motion_mode
	body.global_position = position
	body.velocity = Vector2.ZERO
	body.motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	body.move_and_slide()
	body.motion_mode = mode
	body.global_position = position
	if grounded:
		body.apply_floor_snap()
		body.global_position = position
	body.velocity = velocity
	body.reset_physics_interpolation()
