## The player's body. It owns movement, jumping and being alive; the level calls step() once per physics tick with
## the tick's intent. Everything a run needs to repeat is in snapshot(). The look (animation, squash, dust) is the
## PlayerVisual child, which only ever hears about what happened.
class_name Player
extends CharacterBody2D

## What happened to the body this tick. Sound and the run record only listen; none of it feeds back into the rules.
signal jumped
## The feet touched ground after a fall; `fall_speed` is how fast they were going down, in pixels per second.
signal landed(fall_speed: float)
## Emitted on the tick a stomp lands, for camera shake and sound.
signal stomped
signal died
signal respawned

const DT := 1.0 / 60.0

@export var tuning: PlayerTuning

var facing: int = 1
var grounded: bool = false
var alive: bool = true
var _coyote: int = 0
var _jump_buffer: int = 0
var _rising: bool = false
var _dead_ticks: int = 0
var _grace: int = 0
## Where the feet were before this tick's move; a stomp has to start above the enemy.
var previous_feet_y: float = 0.0

@onready var _visual: PlayerVisual = $Visual
@onready var _hurtbox: ShapeCast2D = $Hurtbox


func _ready() -> void:
	assert(tuning != null, "Player needs a PlayerTuning")


func step(intent: PlayerIntent) -> void:
	previous_feet_y = global_position.y
	if not alive:
		_dead_ticks = maxi(_dead_ticks - 1, 0)
		return
	_grace = maxi(_grace - 1, 0)
	_jump_buffer = tuning.jump_buffer_ticks if intent.jump_pressed else maxi(_jump_buffer - 1, 0)
	_coyote = tuning.coyote_ticks if grounded else maxi(_coyote - 1, 0)

	var target := intent.move * tuning.run_speed
	var rate: float
	if grounded:
		rate = tuning.ground_acceleration if intent.move != 0.0 else tuning.ground_deceleration
	else:
		rate = tuning.air_acceleration if intent.move != 0.0 else tuning.air_deceleration
	velocity.x = move_toward(velocity.x, target, rate * DT)
	if intent.move != 0.0:
		facing = int(intent.move)

	if _jump_buffer > 0 and _coyote > 0:
		velocity.y = -tuning.jump_velocity
		_jump_buffer = 0
		_coyote = 0
		_rising = true
		_visual.on_jump()
		jumped.emit()
	if _rising and not intent.jump_held and velocity.y < 0.0:
		velocity.y *= tuning.jump_cut
		_rising = false
	if velocity.y >= 0.0:
		_rising = false

	var g := tuning.gravity * (tuning.fall_gravity_scale if velocity.y > 0.0 else 1.0)
	velocity.y = minf(velocity.y + g * DT, tuning.max_fall_speed)
	var fall_speed := velocity.y
	move_and_slide()
	var was_grounded := grounded
	grounded = is_on_floor()
	if grounded and not was_grounded:
		_visual.on_land(fall_speed)
		landed.emit(fall_speed)
	_visual.show_motion(velocity, grounded, facing)


## Everything the hurtbox overlaps this tick (enemies, pickups, hazards, markers), ordered by node name so the
## level handles them in the same order on every run.
func touching() -> Array[Node2D]:
	var found: Array[Node2D] = []
	if not alive:
		return found
	_hurtbox.force_shapecast_update()
	for i in _hurtbox.get_collision_count():
		var node := _hurtbox.get_collider(i) as Node2D
		if node != null and not found.has(node):
			found.append(node)
	found.sort_custom(func(a: Node2D, b: Node2D) -> bool: return String(a.name) < String(b.name))
	return found


func bounce(jump_held: bool) -> void:
	velocity.y = -(tuning.stomp_bounce_held if jump_held else tuning.stomp_bounce)
	_rising = jump_held
	grounded = false
	_coyote = 0
	_visual.on_jump()
	stomped.emit()


func kill() -> void:
	if not alive:
		return
	alive = false
	_dead_ticks = tuning.death_ticks
	velocity = Vector2.ZERO
	_visual.on_death()
	died.emit()


## False during the grace period after a respawn, when enemies pass through the player.
func can_be_hurt_by_enemies() -> bool:
	return _grace == 0


## True once the death pause has run out and the level should put the player back.
func ready_to_respawn() -> bool:
	return not alive and _dead_ticks == 0


func respawn(at: Vector2) -> void:
	alive = true
	grounded = false
	_coyote = 0
	_jump_buffer = 0
	_rising = false
	facing = 1
	_grace = tuning.respawn_grace_ticks
	BodyRestore.restore(self, at, Vector2.ZERO, false)
	_visual.on_respawn(true)
	respawned.emit()


func snapshot() -> Dictionary:
	return {
		"position": global_position,
		"velocity": velocity,
		"facing": facing,
		"grounded": grounded,
		"alive": alive,
		"coyote": _coyote,
		"jump_buffer": _jump_buffer,
		"rising": _rising,
		"dead_ticks": _dead_ticks,
		"grace": _grace,
	}


func restore(state: Dictionary) -> void:
	facing = state["facing"]
	grounded = state["grounded"]
	alive = state["alive"]
	_coyote = state["coyote"]
	_jump_buffer = state["jump_buffer"]
	_rising = state["rising"]
	_dead_ticks = state["dead_ticks"]
	_grace = state["grace"]
	BodyRestore.restore(self, state["position"], state["velocity"], grounded)
	_visual.show_restored(alive, _grace > 0, velocity, grounded, facing)
