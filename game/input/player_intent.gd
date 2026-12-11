## The only way input reaches gameplay. Once per physics tick the level calls sample(), and the player reads the
## result. Live play reads the input map; a replay or a test switches `live` off and calls feed() with the recorded
## bits before each tick, so a run repeats exactly from its inputs.
class_name PlayerIntent
extends Node

const LEFT := 1
const RIGHT := 2
const JUMP := 4

## Reads the keyboard and gamepad when true. When false, the bits passed to feed() are used instead.
@export var live: bool = true

## This tick's input as bits, the form a recording stores.
var bits: int = 0
## -1, 0 or 1.
var move: float = 0.0
var jump_held: bool = false
## True only on the tick the jump button goes down.
var jump_pressed: bool = false

var _queued: int = 0
var _previous: int = 0


func feed(next_bits: int) -> void:
	_queued = next_bits


func sample() -> void:
	bits = _read_input() if live else _queued
	move = float(int(bits & RIGHT != 0) - int(bits & LEFT != 0))
	jump_held = bits & JUMP != 0
	jump_pressed = jump_held and _previous & JUMP == 0
	_previous = bits


func snapshot() -> Dictionary:
	return {"previous": _previous}


func restore(state: Dictionary) -> void:
	_previous = state["previous"]
	_queued = 0


func _read_input() -> int:
	var next := 0
	if Input.is_action_pressed("move_left"):
		next |= LEFT
	if Input.is_action_pressed("move_right"):
		next |= RIGHT
	# A tap shorter than one tick is released before the tick reads it; just_pressed still sees it.
	if Input.is_action_pressed("jump") or Input.is_action_just_pressed("jump"):
		next |= JUMP
	return next
