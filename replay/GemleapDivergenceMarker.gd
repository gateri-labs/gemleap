## A red ring around the player, drawn by a rendered replay from the tick it first differs from its tape
## (`GemleapHost.draw_divergence`). It sits beside the level in the viewport and only reads the player's position, so no
## tick reads it and the recording's hashes do not move.
class_name GemleapDivergenceMarker
extends Node2D

const RADIUS := 14.0
const COLOR := Color(0.95, 0.15, 0.15)

var _player: Node2D


func _init(player: Node2D) -> void:
	_player = player
	z_index = 100


func _process(_delta: float) -> void:
	if is_instance_valid(_player):
		global_position = _player.global_position
	queue_redraw()


func _draw() -> void:
	draw_arc(Vector2(0.0, -10.0), RADIUS, 0.0, TAU, 32, COLOR, 1.5)
