## Follows the player inside the level's bounds and shakes a little on a stomp. Presentation only: it reads the
## player's position and never changes the game. The shake uses its own random generator, never the game's.
class_name LevelCamera
extends Camera2D

## How far ahead of the player the view leads, in pixels, in the direction they face.
@export var look_ahead: float = 24.0
@export var shake_decay: float = 10.0

var _shake: float = 0.0
var _shake_rng := RandomNumberGenerator.new()


func _ready() -> void:
	_shake_rng.seed = 7


func set_bounds(bounds: Rect2) -> void:
	limit_left = int(bounds.position.x)
	# Two tiles of sky above the highest tile; levels are short enough that the rest of the height stays in view.
	limit_top = int(bounds.position.y) - 32
	limit_right = int(bounds.end.x)
	limit_bottom = int(bounds.end.y)


func follow(player: Player, snap: bool) -> void:
	global_position = player.global_position + Vector2(look_ahead * player.facing, -24.0)
	if snap:
		reset_smoothing()
		reset_physics_interpolation()


func shake(strength: float) -> void:
	_shake = maxf(_shake, strength)


func _process(delta: float) -> void:
	if _shake <= 0.05:
		offset = Vector2.ZERO
		return
	offset = Vector2(_shake_rng.randf_range(-_shake, _shake), _shake_rng.randf_range(-_shake, _shake)).round()
	_shake = move_toward(_shake, 0.0, shake_decay * delta)
