class_name GateriStatusSnapshot
extends RefCounted
## What the component announces when its statuses change: every active status in id text order. Read-only by
## convention; it shares nothing with the component's state.

class Entry extends RefCounted:
	var id: StringName
	var remaining := 0.0
	var stacks := 0
	var max_stacks := 0
	var tags: Array[StringName] = []
	var movement_multiplier := 1.0
	var incoming_damage_multiplier := 1.0
	var outgoing_damage_multiplier := 1.0
	var tick_index := 0

var entries: Array[Entry] = []


func entry_for(status_id: StringName) -> Entry:
	for entry in entries:
		if entry.id == status_id:
			return entry
	return null


func has(status_id: StringName) -> bool:
	return entry_for(status_id) != null
