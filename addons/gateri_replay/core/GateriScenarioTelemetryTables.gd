class_name GateriScenarioTelemetryTables
extends RefCounted
## The table kind's rule (`GateriScenarioTelemetryChannel.Kind.TABLE`) for one actor's recorded packets.
##
## Each table is kept on the first sample of a pass and on a sample where it is not the version last written, and
## erased otherwise; `<key>_serial`, the number of versions written so far, is appended to the table's parent on every
## sample where that parent exists. A table the actor stops publishing is a version too: the serial moves and the key
## is absent. Nothing is summarised: carrying the last version forward gives back the table on every tick. Tables are
## ruled in declaration order, so their serials sit at the end of the parent in that order.
##
## "Differs" is the engine's `Dictionary ==` on `{key: value}` (type and value at every depth; an absent table is `{}`),
## which returns at its identity test when the actor hands the same object again. A version once written is held, not
## copied, and never written into: the rule copies the dictionaries on the path to the table before it erases.

var _paths: Array[PackedStringArray] = []
var _written: Array[Dictionary] = []
var _serials: PackedInt64Array = []


func _init(tables: Array[GateriScenarioTelemetryChannel]) -> void:
	for channel: GateriScenarioTelemetryChannel in tables:
		if channel.kind == GateriScenarioTelemetryChannel.Kind.TABLE:
			_paths.append(channel.owned_paths()[0].split("."))
	reset()


func is_empty() -> bool:
	return _paths.is_empty()


## Begins a pass: the next sample writes every table.
func reset() -> void:
	_written.clear()
	_written.resize(_paths.size())
	_serials.clear()
	_serials.resize(_paths.size())


## `packet` with the rule applied, sharing everything off the table paths with `packet`, which is not written.
func apply(packet: Dictionary) -> Dictionary:
	if _paths.is_empty():
		return packet
	var ruled := packet.duplicate()
	var copies := {}
	for index in _paths.size():
		var steps := _paths[index]
		var holder := _parent_copy(ruled, steps, copies)
		var key := steps[steps.size() - 1]
		var parent: Dictionary = holder[0] if not holder.is_empty() else {}
		var current: Dictionary = {key: parent[key]} if parent.has(key) else {}
		if _serials[index] == 0 or current != _written[index]:
			_serials[index] += 1
			_written[index] = current
		elif not holder.is_empty():
			parent.erase(key)
		if not holder.is_empty():
			parent[key + "_serial"] = _serials[index]
	return ruled


# `[the table's parent]` inside `ruled`, each dictionary on the way copied once per sample (`copies`, by path); `[]` when
# a step is missing or not a dictionary.
static func _parent_copy(ruled: Dictionary, steps: PackedStringArray, copies: Dictionary) -> Array:
	var container := ruled
	var prefix := ""
	for index in steps.size() - 1:
		prefix += "." + steps[index]
		if copies.has(prefix):
			container = copies[prefix]
			continue
		if not container.get(steps[index]) is Dictionary:
			return []
		var child := (container[steps[index]] as Dictionary).duplicate()
		container[steps[index]] = child
		copies[prefix] = child
		container = child
	return [container]
