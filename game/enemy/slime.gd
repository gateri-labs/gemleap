## A slime that patrols its floor: it walks until a wall or a ledge, rests a moment and turns back. Jump on it from
## above to squash it; touch it any other way and you lose a life. The level steps it once per physics tick and hands
## it the game's random generator for the length of each rest, so a recorded run rests the same way.
class_name Slime
extends CharacterBody2D

const DT := 1.0 / 60.0
const GRAVITY := 900.0

@export var speed: float = 22.0
@export var rest_ticks_min: int = 20
@export var rest_ticks_max: int = 60
## The squashed body stays on screen this long before it disappears.
@export var corpse_ticks: int = 30
## -1 walks left first, 1 walks right first.
@export_enum("Left:-1", "Right:1") var start_direction: int = -1

var direction: int = -1
var alive: bool = true
var grounded: bool = false
var _rest: int = 0
var _corpse: int = 0

@onready var _sprite: AnimatedSprite2D = $Sprite
@onready var _ledge_probe: RayCast2D = $LedgeProbe
@onready var _shape: CollisionShape2D = $Shape


func _ready() -> void:
	direction = start_direction


func step(rng: RandomNumberGenerator) -> void:
	if not alive:
		_corpse = maxi(_corpse - 1, 0)
		_present()
		return
	if _rest > 0:
		_rest -= 1
		if _rest == 0:
			direction = -direction
		velocity.x = 0.0
	else:
		velocity.x = direction * speed
	velocity.y = minf(velocity.y + GRAVITY * DT, 240.0)
	move_and_slide()
	grounded = is_on_floor()
	if _rest == 0 and grounded and (is_on_wall() or not _floor_ahead()):
		_rest = rng.randi_range(rest_ticks_min, rest_ticks_max)
		velocity.x = 0.0
	_present()


## The top of the slime in world space; a stomp has to come from above it.
func top() -> float:
	return global_position.y - 7.0


func squash() -> void:
	alive = false
	_corpse = corpse_ticks
	velocity = Vector2.ZERO
	_present()


func is_dangerous() -> bool:
	return alive


func snapshot() -> Dictionary:
	return {
		"position": global_position,
		"velocity": velocity,
		"direction": direction,
		"grounded": grounded,
		"alive": alive,
		"rest": _rest,
		"corpse": _corpse,
	}


func restore(state: Dictionary) -> void:
	direction = state["direction"]
	grounded = state["grounded"]
	alive = state["alive"]
	_rest = state["rest"]
	_corpse = state["corpse"]
	BodyRestore.restore(self, state["position"], state["velocity"], grounded)
	_present()


func _floor_ahead() -> bool:
	_ledge_probe.position.x = direction * 7.0
	_ledge_probe.force_raycast_update()
	return _ledge_probe.is_colliding()


func _present() -> void:
	# A squashed slime stops being a body the player can touch.
	_shape.disabled = not alive
	visible = alive or _corpse > 0
	_sprite.flip_h = direction > 0
	var next := &"walk" if alive else &"flat"
	if _sprite.animation != next:
		_sprite.play(next)
