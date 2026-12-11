class_name GateriScenarioCompactEvents
extends RefCounted
## The events of a live take, held as packed columns instead of one nested dictionary per tick.
##
## A recorded take is thousands of ticks whose intent barely changes: a held key says the same thing for hundreds of them. As
## dictionaries every tick cost about 2.9 KB (the event, its payload, its intent and its metadata, each a table of variants), 14 times
## the tape's own bytes on disk; a 10 minute take held 100 MB for its events alone (measured, docs/WORKBENCH.md "Long takes").
## Here a tick is eight numbers in six packed columns (about 40 bytes), and every distinct intent is kept once, as the bytes
## `var_to_bytes` makes of it (the same value back from `bytes_to_var`, key order and types included).
##
## What this class holds is exactly what `GateriScenarioReplayContract` would have appended to a tape's `events`: the same
## fields in the same order, the same sequence numbers, so the dictionary events it builds (`event_at`, `append_events_to`) are
## the ones the dictionary route built and every hash and file written from them is unchanged. Only input events of the
## adapter-semantic schema are compact; any other event (a clock segment, an actor command) is rare and is kept as the
## dictionary it is, in its place in the order.

const Replay := preload("res://addons/gateri_replay/core/GateriScenarioReplayContract.gd")

## The sequence number of event 0: the tape's `next_sequence` when this store began, so a take that extends a tape of
## dictionary events carries on its numbering.
var first_sequence := 0

var _tick := PackedInt64Array()
var _gameplay_us := PackedInt64Array()
var _actor := PackedInt32Array()
## An input event: the index of its intent in `_intents`. Any other event: -1 minus its index in `_others`.
var _intent := PackedInt32Array()
var _segment := PackedInt32Array()
var _source := PackedInt32Array()
## The event index of each input event, in order: an input's ordinal is what readers ask for, and other events sit between them.
var _input_events := PackedInt32Array()
var _actors: Array[String] = []
var _actor_ids: Dictionary = {}
var _sources: Array[String] = []
var _source_ids: Dictionary = {}
var _intents: Array[PackedByteArray] = []
var _intent_ids: Dictionary = {}
var _others: Array[Dictionary] = []
var _last_tick := -1


func event_count() -> int:
	return _tick.size()


func input_count() -> int:
	return _input_events.size()


## The tick of the last event recorded here, -1 when there is none.
func last_tick() -> int:
	return _last_tick


## Seeds the order check of a take that extends a tape which already holds events up to `tick`.
func start_after(tick: int, next_sequence: int) -> void:
	_last_tick = tick
	first_sequence = next_sequence


## The sequence number the next event takes.
func next_sequence() -> int:
	return first_sequence + _tick.size()


## How many distinct intents the take has held: what the intent table costs is this, not the tick count.
func distinct_intents() -> int:
	return _intents.size()


## The caller has validated the snapshot and the tick order (`GateriScenarioTape`, with the contract's own refusals).
func append_input(tick: int, actor_id: String, intent: Dictionary, gameplay_us: int, clock_segment: int, source_kind: String) -> void:
	var intent_bytes := var_to_bytes(intent)
	var intent_id: int = _intent_ids.get(intent_bytes, -1)
	if intent_id < 0:
		intent_id = _intents.size()
		_intents.append(intent_bytes)
		_intent_ids[intent_bytes] = intent_id
	_input_events.append(_tick.size())
	_tick.append(tick)
	_gameplay_us.append(gameplay_us)
	_actor.append(_interned(actor_id, _actors, _actor_ids))
	_intent.append(intent_id)
	_segment.append(clock_segment)
	_source.append(_interned(source_kind, _sources, _source_ids))
	_last_tick = maxi(_last_tick, tick)


## `event` is the whole event the contract built (tick, sequence, kind, payload), kept as it is. Its sequence must be `next_sequence()`.
func append_other(tick: int, event: Dictionary) -> void:
	_others.append(event)
	_tick.append(tick)
	_gameplay_us.append(0)
	_actor.append(-1)
	_intent.append(-_others.size())
	_segment.append(0)
	_source.append(-1)
	_last_tick = maxi(_last_tick, tick)


## The actors an input was recorded for.
func actors() -> Array[String]:
	return _actors


## The events that are not inputs, in order, as dictionaries (a clock segment, an actor command).
func others() -> Array[Dictionary]:
	return _others


## Input number `ordinal` as `GateriScenarioTape.input_at` returns it: `{tick, sequence, actor_id, intent, metadata}`, built fresh.
func input_at(ordinal: int) -> Dictionary:
	var index := _input_events[ordinal]
	return {
		"tick": _tick[index],
		"sequence": first_sequence + index,
		"actor_id": _actors[_actor[index]],
		"intent": bytes_to_var(_intents[_intent[index]]),
		"metadata": _metadata_at(index),
	}


func input_tick(ordinal: int) -> int:
	return _tick[_input_events[ordinal]]


## The gameplay microseconds of the last input, 0 when there is none.
func last_input_gameplay_us() -> int:
	return 0 if _input_events.is_empty() else _gameplay_us[_input_events[_input_events.size() - 1]]


## How many inputs are at a tick before `tick`: the ordinal of the first input at `tick` or later. Ticks never decrease along a
## take, so this is a bisection.
func inputs_before_tick(tick: int) -> int:
	var low := 0
	var high := _input_events.size()
	while low < high:
		var middle := (low + high) / 2
		if _tick[_input_events[middle]] < tick:
			low = middle + 1
		else:
			high = middle
	return low


## Event `index` as the contract's dictionary: `{tick, sequence, kind, payload}`, the keys in the order `_append_event` wrote them.
func event_at(index: int) -> Dictionary:
	var intent_id := _intent[index]
	if intent_id < 0:
		return _others[-1 - intent_id].duplicate(true)
	return {
		"tick": _tick[index],
		"sequence": first_sequence + index,
		"kind": String(Replay.EVENT_INPUT),
		"payload": {
			"actor_id": _actors[_actor[index]],
			"intent": bytes_to_var(_intents[intent_id]),
			"snapshot_schema": String(Replay.INPUT_SCHEMA_ADAPTER_SEMANTIC),
			"metadata": _metadata_at(index),
		},
	}


## Appends every event, as dictionaries, to `events`: the whole take expanded, which the allocator keeps after the caller drops it
## (the stop of a ten minute take left 630 MB resident that the process never gave back). Only a caller that needs the whole list (`GateriScenarioTape.to_dictionary`,
## `replay_tape`) comes here; a write, a validation and a hash read `events_between` a window at a time.
func append_events_to(events: Array) -> void:
	for index in _tick.size():
		events.append(event_at(index))


## Events `from` up to but not including `to`, as dictionaries: a window of the take, for a job that must not hold all of it.
func events_between(from: int, to: int) -> Array:
	var events: Array = []
	for index in range(maxi(0, from), mini(to, _tick.size())):
		events.append(event_at(index))
	return events


func _metadata_at(index: int) -> Dictionary:
	return {"gameplay_us": _gameplay_us[index], "clock_segment": _segment[index], "source_kind": _sources[_source[index]]}


static func _interned(value: String, values: Array[String], ids: Dictionary) -> int:
	var id: int = ids.get(value, -1)
	if id < 0:
		id = values.size()
		values.append(value)
		ids[value] = id
	return id
