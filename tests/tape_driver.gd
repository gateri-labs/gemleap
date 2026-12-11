## Feeds a level's PlayerIntent before each physics tick and records the run, so a test can play a level from a tape
## or a RouteBot and compare runs tick by tick. It runs before the level in every physics frame
## (process_physics_priority), the same place live input would arrive, and the level steps itself as it does in play.
class_name TapeDriver
extends Node

var level: Level
## Bits to play first. When the tape runs out, `bot` decides; with no bot the run stops.
var tape: PackedInt32Array = PackedInt32Array()
var bot: RouteBot
var max_ticks: int = 7200
## Take level.snapshot() when the level reaches this tick.
var snapshot_tick: int = -1
var snapshot: Dictionary = {}
## What was fed, one entry per tick.
var played: PackedInt32Array = PackedInt32Array()
## hashes[i] is the level's state hash before the i-th tick this driver fed (and the last one after the final tick).
var hashes: PackedStringArray = PackedStringArray()
## The snapshots behind `hashes`, kept so a failed comparison can name the first tick and value that differ.
var states: Array[Dictionary] = []
var done: bool = false


func _ready() -> void:
	process_physics_priority = -10
	level.intent.live = false


func _physics_process(_delta: float) -> void:
	if done:
		return
	var state := level.snapshot()
	states.append(state)
	hashes.append(Level.state_hash(state))
	if level.tick == snapshot_tick:
		snapshot = level.snapshot()
	var index := played.size()
	if level.completed or level.tick >= max_ticks or (index >= tape.size() and bot == null):
		done = true
		return
	var bits := tape[index] if index < tape.size() else bot.next_bits(level)
	played.append(bits)
	level.intent.feed(bits)
