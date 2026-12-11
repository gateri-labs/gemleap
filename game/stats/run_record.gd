## The player's best run of each level, kept with Gateri Stats. Every level has its own GateriStatBlock over the same
## table (time in ticks, gems, deaths, jumps); a finished run goes in as one FLAT modifier per stat under the source
## "run". Only a faster run replaces the one already there.
##
## It listens to a level's `finished` signal and changes nothing in the level, so the run it watches is the same
## with or without a record.
class_name RunRecord
extends RefCounted

## A level was finished. `run` has the stat ids as keys (time, gems, deaths, jumps) and `best` says whether it is now
## the level's best.
signal recorded(level_id: StringName, run: Dictionary, best: bool)

const SOURCE := &"run"
const STATS: Array[StringName] = [&"time", &"gems", &"deaths", &"jumps"]

var _table: GateriStatTable
## Level id -> GateriStatBlock.
var _blocks: Dictionary[StringName, GateriStatBlock] = {}


func _init(table: GateriStatTable) -> void:
	_table = table


## Records `level` when it finishes, under `level_id`.
func attach(level: Level, level_id: StringName) -> void:
	level.finished.connect(_on_finished.bind(level, level_id))


## The best run recorded for `level_id` (a dictionary like `recorded` sends), or an empty one.
func best_run(level_id: StringName) -> Dictionary:
	var block := _blocks.get(level_id) as GateriStatBlock
	if block == null:
		return {}
	var run := {}
	for stat in STATS:
		run[stat] = int(block.final(stat))
	return run


## Level ids that have a recorded run, in text order.
func completed_levels() -> PackedStringArray:
	var ids := PackedStringArray()
	for id: StringName in _blocks:
		ids.append(String(id))
	ids.sort()
	return ids


func record(level_id: StringName, run: Dictionary) -> void:
	var block := _blocks.get(level_id) as GateriStatBlock
	var best: bool = block == null or run["time"] < block.final(&"time")
	if best:
		block = GateriStatBlock.new(_table)
		var modifiers: Array[GateriStatModifier] = []
		for stat in STATS:
			modifiers.append(GateriStatModifier.make(stat, GateriStatModifier.Op.FLAT, float(run[stat]), SOURCE))
		if not block.set_source(SOURCE, modifiers):
			push_error("RunRecord: the stats refused the run: %s" % block.last_refusal)
			return
		_blocks[level_id] = block
	recorded.emit(level_id, run, best)


func _on_finished(ticks: int, gems: int, _total: int, level: Level, level_id: StringName) -> void:
	record(level_id, {&"time": ticks, &"gems": gems, &"deaths": level.deaths, &"jumps": level.jumps})
