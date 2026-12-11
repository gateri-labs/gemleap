class_name GateriScenarioConditions
extends RefCounted
## Evaluates authored event gates against adapter-published observations.
##
## Conditions address a plain observation dictionary by dotted path. They never touch the scene
## tree, ClassDB or the filesystem, so a scenario file can gate on gameplay state without being
## able to reach anything else, and an adapter can rename its internals without changing this file.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")


## `context` carries the per-block evaluation state:
##   observation:        the adapter's latest observation dictionary
##   events_since_start: Dictionary of edge-event name -> true, accumulated since the block opened
##   start_position:     Vector3 captured when the block opened
##   elapsed_us:         gameplay microseconds since the block opened
static func evaluate(condition: Dictionary, context: Dictionary) -> bool:
	var type := StringName(condition.get("type", ""))
	match type:
		Schema.CONDITION_STATE:
			var observation: Dictionary = context.get("observation", {}) as Dictionary
			var found: Variant = resolve_path(observation, String(condition.get("path", "")))
			return _compare(found, condition)
		Schema.CONDITION_EVENT:
			var events: Dictionary = context.get("events_since_start", {}) as Dictionary
			return bool(events.get(StringName(condition.get("event", "")), false))
		Schema.CONDITION_DISPLACEMENT:
			var observation_2: Dictionary = context.get("observation", {}) as Dictionary
			var current: Variant = observation_2.get("position", null)
			var start: Variant = context.get("start_position", null)
			if current is Vector3 and start is Vector3:
				return (current as Vector3).distance_to(start as Vector3) >= float(condition.get("min_m", 0.0))
			return false
		Schema.CONDITION_ELAPSED:
			return int(context.get("elapsed_us", 0)) >= int(round(float(condition.get("seconds", 0.0)) * 1_000_000.0))
	return false


## Dotted-path lookup with a sentinel for "absent". A missing path never silently reads as false;
## the caller can tell "gate on a field that does not exist" apart from "field is false".
static func resolve_path(observation: Dictionary, path: String) -> Variant:
	if path.is_empty():
		return null
	var cursor: Variant = observation
	for segment: String in path.split("."):
		# A vector's own components are part of the path. An observation publishes `position` as a
		# Vector3, and "wait until the body has fallen below the top" is a height gate -- without this
		# a recipe has to spend a bare `wait` on it, which is the thing that keeps passing after the
		# behaviour it was written for stops happening.
		if cursor is Vector3 or cursor is Vector2:
			var axis := ["x", "y", "z"].find(segment)
			if axis < 0 or (cursor is Vector2 and axis > 1):
				return null
			cursor = (cursor as Vector3)[axis] if cursor is Vector3 else (cursor as Vector2)[axis]
			continue
		if not cursor is Dictionary:
			return null
		var dictionary := cursor as Dictionary
		if dictionary.has(segment):
			cursor = dictionary[segment]
		elif dictionary.has(StringName(segment)):
			cursor = dictionary[StringName(segment)]
		else:
			return null
	return cursor


static func describe(condition: Dictionary) -> String:
	var type := StringName(condition.get("type", ""))
	match type:
		Schema.CONDITION_STATE:
			var op := String(condition.get("op", Schema.OP_EQ))
			if op in [String(Schema.OP_TRUTHY), String(Schema.OP_FALSY)]:
				return "%s is %s" % [String(condition.get("path", "?")), op]
			return "%s %s %s" % [String(condition.get("path", "?")), op, str(condition.get("value", ""))]
		Schema.CONDITION_EVENT:
			return "event %s" % String(condition.get("event", "?"))
		Schema.CONDITION_DISPLACEMENT:
			return "moved >= %.2f m" % float(condition.get("min_m", 0.0))
		Schema.CONDITION_ELAPSED:
			return "elapsed >= %.2f s" % float(condition.get("seconds", 0.0))
	return "unknown condition"


static func _compare(found: Variant, condition: Dictionary) -> bool:
	var op := StringName(condition.get("op", Schema.OP_EQ))
	match op:
		Schema.OP_TRUTHY:
			return _truthy(found)
		Schema.OP_FALSY:
			return not _truthy(found)
	if found == null:
		return false
	var expected: Variant = condition.get("value", null)
	match op:
		Schema.OP_EQ:
			return _equal(found, expected)
		Schema.OP_NE:
			return not _equal(found, expected)
	if not _numeric(found) or not _numeric(expected):
		return false
	var left := float(found)
	var right := float(expected)
	match op:
		Schema.OP_LT:
			return left < right
		Schema.OP_LTE:
			return left <= right
		Schema.OP_GT:
			return left > right
		Schema.OP_GTE:
			return left >= right
	return false


static func _equal(found: Variant, expected: Variant) -> bool:
	if _numeric(found) and _numeric(expected):
		return is_equal_approx(float(found), float(expected))
	if typeof(found) in [TYPE_STRING, TYPE_STRING_NAME] and typeof(expected) in [TYPE_STRING, TYPE_STRING_NAME]:
		return String(found) == String(expected)
	if typeof(found) == TYPE_BOOL or typeof(expected) == TYPE_BOOL:
		return _truthy(found) == _truthy(expected)
	return found == expected


static func _numeric(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or (typeof(value) == TYPE_FLOAT and is_finite(float(value)))


static func _truthy(value: Variant) -> bool:
	match typeof(value):
		TYPE_NIL:
			return false
		TYPE_BOOL:
			return bool(value)
		TYPE_INT:
			return int(value) != 0
		TYPE_FLOAT:
			return not is_zero_approx(float(value))
		TYPE_STRING, TYPE_STRING_NAME:
			return not String(value).is_empty()
	return value != null
