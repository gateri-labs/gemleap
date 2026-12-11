class_name GateriScenarioReplayContract
extends RefCounted
## Versioned, rendering-independent deterministic replay data contract: the generic half.
##
## This class does not own simulation. It records the semantic inputs/external events that an
## authoritative simulation consumes and hashes caller-supplied stable gameplay snapshots at
## bounded checkpoints. Camera, skeleton, audio, VFX and raw Node/Object references are rejected
## from replay state so the format remains suitable for offline/headless reproduction.
##
## A game extends the contract from one declared source, the same in every process. The project setting
## `gateri_replay/replay/extension_script` (a `res://` script path; unset means no extensions) names a script
## with three static functions: `replay_input_schemas() -> Dictionary` (schema id to `Callable(snapshot) ->
## PackedStringArray` of errors), `replay_legacy_input_schema() -> StringName` (the schema a packet with no
## discriminator is read as, or `&""`) and `replay_header_extensions() -> Dictionary` (header key to
## `{"value": int, "label": String}`). The contract loads it once, on first use, so nothing depends on which
## classes a process happened to load. A script that does not load or lacks a function fails closed: every
## validation and input recording reports one error naming the setting. A header field that is neither standard
## nor declared is refused by name.
##
## The same script may declare the game's document vocabulary, each part optional: `replay_actor_roles() ->
## Array[StringName]` (the roles a scenario actor may take; none declared accepts any identifier role) and
## `replay_loadout_errors(loadout: Dictionary) -> PackedStringArray` (what the game refuses in a document's opaque
## `loadout`). `GateriScenarioDocument.validate()` asks for both through `actor_roles()` and `loadout_errors()`.

const PROTOCOL_VERSION := 1
## v2 adds optional per-event metadata (integer gameplay microseconds, clock-segment id, input
## source kind). It is strictly additive: every v1 tape stays valid and `migrate_tape` upgrades a
## v1 header without touching its recorded semantics.
##
## v3 adds the pointer channel's per-tick value (`GateriPointerValue`: a position, a held-button mask, wheel notches, relative
## motion and the in-tick button edges) inside an input event's intent. Also strictly additive, and written for every new
## tape: a reader that only knows schema 2 refuses a v3 tape instead of replaying a pointer tape with neutral pointer input.
## A v1 or v2 tape is still read as it is.
const REPLAY_SCHEMA_VERSION := 3
const SUPPORTED_REPLAY_SCHEMA_VERSIONS: Array[int] = [1, 2, 3]
const DEFAULT_TICK_RATE := 60
const STATE_QUANTIZATION := 0.00001

const EVENT_INPUT: StringName = &"input"
const EVENT_EXTERNAL: StringName = &"external"

## Input packet schema is explicit in v2. Adapter-neutral scenario packets opt in to generic semantic
## validation and are decoded only by their bound actor adapter; every other schema is registered by the
## game. A packet with no schema takes the registered legacy default (the tapes written before the
## discriminator existed), and is refused when none is registered.
const INPUT_SCHEMA_ADAPTER_SEMANTIC: StringName = &"adapter_semantic"

## External event type reserved for authoritative clock-profile changes. Recording these is what
## lets an exact tape fail closed instead of being silently resampled to a different tick rate.
const EXTERNAL_CLOCK_SEGMENT: StringName = &"clock_segment"

## The project setting that names the game's extension script. The plugin registers it with its editor hint.
const EXTENSION_SETTING := "gateri_replay/replay/extension_script"
const _EXTENSION_FUNCTIONS: Array[StringName] = [
	&"replay_input_schemas", &"replay_legacy_input_schema", &"replay_header_extensions",
]
## The header keys the contract itself writes; any other key must be a declared extension.
const _STANDARD_HEADER_KEYS: Array[String] = [
	"protocol_version", "replay_schema_version", "content_hash", "session_seed", "tick_rate",
	"migrated_from_replay_schema_version",
]

static var _extensions_loaded := false
static var _extension_error := ""
## Input schema id -> `Callable(snapshot: Dictionary) -> PackedStringArray` of errors.
static var _input_validators: Dictionary = {}
## The schema a packet without a discriminator is read as; "" when the game declares none.
static var _legacy_input_schema: StringName = &""
## Header key -> `{"value": int, "label": String}`. Written into every new tape's header and required, equal,
## by `validate_tape`.
static var _header_extensions: Dictionary = {}
## The actor roles the extension script declares; empty when it declares none.
static var _actor_roles: Array[StringName] = []
## The extension script's `replay_loadout_errors`, or an invalid Callable when it declares none.
static var _loadout_validator := Callable()
## Whether a tape must carry the game's rules content hash. A game that declares no replay extension has no rules
## content, so its tapes may leave the hash empty; an extension binds one unless its optional
## `replay_rules_content_required()` says otherwise.
static var _rules_content_required := false


## Reads the declared extension script once. Safe to call from every entry point.
static func _ensure_extensions() -> void:
	if _extensions_loaded:
		return
	_extensions_loaded = true
	var path := String(ProjectSettings.get_setting(EXTENSION_SETTING, ""))
	if path.is_empty():
		return
	var script: Script = null
	if ResourceLoader.exists(path):
		script = load(path) as Script
	if script == null:
		_fail_extensions("%s does not load as a script" % path)
		return
	var declared: Array[StringName] = []
	for method: Dictionary in script.get_script_method_list():
		declared.append(StringName(method["name"]))
	for function_name: StringName in _EXTENSION_FUNCTIONS:
		if not declared.has(function_name):
			_fail_extensions("%s has no static %s()" % [path, function_name])
			return
	var schemas := script.call(&"replay_input_schemas") as Dictionary
	for schema: StringName in schemas:
		_input_validators[String(schema)] = schemas[schema]
	_legacy_input_schema = StringName(script.call(&"replay_legacy_input_schema"))
	var extensions := script.call(&"replay_header_extensions") as Dictionary
	for key: StringName in extensions:
		_header_extensions[String(key)] = (extensions[key] as Dictionary).duplicate()
	if declared.has(&"replay_actor_roles"):
		_actor_roles.assign(script.call(&"replay_actor_roles") as Array)
	if declared.has(&"replay_loadout_errors"):
		_loadout_validator = Callable(script, &"replay_loadout_errors")
	_rules_content_required = bool(script.call(&"replay_rules_content_required")) if declared.has(&"replay_rules_content_required") else true


static func _fail_extensions(reason: String) -> void:
	_extension_error = "Replay extension script from project setting %s is unusable: %s." % [EXTENSION_SETTING, reason]
	push_error(_extension_error)


## The actor roles the game declares, or an empty list when it declares none and any identifier role is accepted.
static func actor_roles() -> Array[StringName]:
	_ensure_extensions()
	return _actor_roles.duplicate()


## What the game refuses in a document's `loadout`. An unusable extension script is reported here, once a document, so a
## document is never accepted on the generic rules alone.
static func loadout_errors(loadout: Dictionary) -> PackedStringArray:
	_ensure_extensions()
	if not _extension_error.is_empty():
		return PackedStringArray([_extension_error])
	if not _loadout_validator.is_valid():
		return PackedStringArray()
	return _loadout_validator.call(loadout) as PackedStringArray


## The registered header keys in text order, so a tape's header is built the same way in every process.
static func header_extension_keys() -> Array[String]:
	_ensure_extensions()
	var keys: Array[String] = []
	for key: String in _header_extensions:
		keys.append(key)
	keys.sort()
	return keys


static func create_tape(
		content_hash: String,
		session_seed: int,
		initial_state: Dictionary,
		tick_rate := DEFAULT_TICK_RATE,
		initial_tick := 0,
) -> Dictionary:
	var initial_hash := state_hash(initial_state)
	var header := {
		"protocol_version": PROTOCOL_VERSION,
		"replay_schema_version": REPLAY_SCHEMA_VERSION,
	}
	for key: String in header_extension_keys():
		header[key] = (_header_extensions[key] as Dictionary)["value"]
	header["content_hash"] = content_hash
	header["session_seed"] = session_seed
	header["tick_rate"] = tick_rate
	return {
		"header": header,
		"initial_tick": initial_tick,
		"initial_state": initial_state.duplicate(true),
		"initial_state_hash": initial_hash,
		"events": [],
		"checkpoints": [],
		"next_sequence": 0,
	}


## Adapter-neutral recording seam. Scenario tooling records the semantic snapshot produced by an
## actor adapter. A game's own input schema records through `record_input_snapshot_as`.
##
## `metadata` is optional schema-v2 evidence recorded beside the semantic intent: integer gameplay
## elapsed microseconds, the clock-segment id in force, and whether the intent came from physical
## sampling or a queued semantic source. It never participates in gameplay decisions.
static func record_input_snapshot(
		tape: Dictionary,
		tick: int,
		actor_id: StringName,
		intent_snapshot: Dictionary,
		metadata: Dictionary = {},
) -> PackedStringArray:
	return record_input_snapshot_as(
		tape, tick, actor_id, intent_snapshot, metadata,
		INPUT_SCHEMA_ADAPTER_SEMANTIC,
	)


static func record_input_snapshot_as(
		tape: Dictionary,
		tick: int,
		actor_id: StringName,
		intent_snapshot: Dictionary,
		metadata: Dictionary,
		snapshot_schema: StringName,
) -> PackedStringArray:
	var errors := input_snapshot_errors(actor_id, intent_snapshot, metadata)
	if not errors.is_empty():
		return errors
	var payload := {
		"actor_id": String(actor_id),
		"intent": intent_snapshot.duplicate(true),
		"snapshot_schema": String(snapshot_schema),
	}
	if not metadata.is_empty():
		payload["metadata"] = metadata.duplicate(true)
	return _append_event(tape, tick, EVENT_INPUT, payload, true)


## Why an input snapshot may not be recorded, without a tape to record it on: the refusals of `record_input_snapshot_as`, so a
## recorder that keeps its events another way (`GateriScenarioCompactEvents`) refuses exactly what a tape dictionary refuses.
static func input_snapshot_errors(actor_id: StringName, intent_snapshot: Dictionary, metadata: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	_ensure_extensions()
	if not _extension_error.is_empty():
		return PackedStringArray([_extension_error])
	if actor_id == &"":
		errors.append("Replay input actor id is required.")
	if intent_snapshot.is_empty():
		errors.append("Replay input semantic snapshot is required.")
	# `is_semantic_value` is the one-walk verdict this runs every tick; the messages are built only for a value it refuses.
	if not is_semantic_value(intent_snapshot):
		for error: String in validate_semantic_value(intent_snapshot):
			errors.append("Replay input snapshot: %s" % error)
	if not is_semantic_value(metadata):
		for error: String in validate_semantic_value(metadata):
			errors.append("Replay input metadata: %s" % error)
	return errors


## Why an external event may not be recorded, without a tape (see `input_snapshot_errors`).
static func external_event_errors(event_type: StringName, payload: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	if event_type == &"":
		errors.append("Replay external event type is required.")
	for error: String in validate_semantic_value(payload):
		errors.append("External event payload: %s" % error)
	return errors


## Why an event at `tick` may not follow the events recorded so far, without a tape (see `input_snapshot_errors`): the two refusals
## `_append_event` gives. `last_tick` is the last recorded event's tick, or -1 when there is none.
static func tick_order_errors(initial_tick: int, last_tick: int, tick: int) -> PackedStringArray:
	var errors := PackedStringArray()
	if tick < initial_tick:
		errors.append("Replay tick may not precede the initial stable-state tick.")
	elif last_tick >= 0 and tick < last_tick:
		errors.append("Replay events must be recorded in nondecreasing tick order.")
	return errors


## Records an authoritative clock-profile change through the normal external-event lane. The
## caller reads these values from the project's time authority; this contract never writes engine
## timing itself.
static func record_clock_segment(
		tape: Dictionary,
		tick: int,
		segment_id: int,
		physics_ticks_per_second: int,
		engine_time_scale: float,
		tick_gameplay_us: int,
) -> PackedStringArray:
	return record_external_event(tape, tick, EXTERNAL_CLOCK_SEGMENT, {
		"segment_id": segment_id,
		"physics_ticks_per_second": physics_ticks_per_second,
		"engine_time_scale": engine_time_scale,
		"tick_gameplay_us": tick_gameplay_us,
	})


## Upgrades an older tape header to the current schema generation. v1 -> v2 -> v3 is a header-only
## change because every addition is optional, so no recorded semantics are rewritten.
static func migrate_tape(tape: Dictionary) -> Dictionary:
	var migrated := tape.duplicate(true)
	var header: Dictionary = migrated.get("header", {}) as Dictionary
	var version := int(header.get("replay_schema_version", 0))
	if version == REPLAY_SCHEMA_VERSION:
		return migrated
	if not SUPPORTED_REPLAY_SCHEMA_VERSIONS.has(version):
		return {}
	header["replay_schema_version"] = REPLAY_SCHEMA_VERSION
	header["migrated_from_replay_schema_version"] = version
	migrated["header"] = header
	return migrated


static func record_external_event(
		tape: Dictionary,
		tick: int,
		event_type: StringName,
		payload: Dictionary,
) -> PackedStringArray:
	var errors := external_event_errors(event_type, payload)
	if not errors.is_empty():
		return errors
	return _append_event(tape, tick, EVENT_EXTERNAL, {
		"event_type": String(event_type),
		"payload": payload.duplicate(true),
	})


static func record_checkpoint(tape: Dictionary, tick: int, semantic_state: Dictionary) -> PackedStringArray:
	var errors := _validate_tick(tape, tick)
	if not is_semantic_value(semantic_state):
		for error: String in validate_semantic_value(semantic_state):
			errors.append("Checkpoint state: %s" % error)
	if not errors.is_empty():
		return errors
	var checkpoints: Array = tape.get("checkpoints", []) as Array
	if not checkpoints.is_empty():
		var last := checkpoints.back() as Dictionary
		var last_tick := int(last.get("tick", -1))
		if tick < last_tick:
			errors.append("Replay checkpoints must be recorded in nondecreasing tick order.")
		elif tick == last_tick:
			errors.append("Replay may contain only one checkpoint per tick.")
	if not errors.is_empty():
		return errors
	checkpoints.append({
		"tick": tick,
		"state_hash": state_hash(semantic_state),
	})
	tape["checkpoints"] = checkpoints
	return errors


static func events_at_tick(tape: Dictionary, tick: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var events: Array = tape.get("events", []) as Array
	for event: Dictionary in events:
		if int(event.get("tick", -1)) == tick:
			result.append(event.duplicate(true))
	return result


static func checkpoint_matches(tape: Dictionary, tick: int, semantic_state: Dictionary) -> bool:
	var actual := state_hash(semantic_state)
	if actual.is_empty():
		return false
	var checkpoints: Array = tape.get("checkpoints", []) as Array
	for checkpoint_variant: Variant in checkpoints:
		var checkpoint := checkpoint_variant as Dictionary
		if int(checkpoint.get("tick", -1)) == tick:
			return String(checkpoint.get("state_hash", "")) == actual
	return false


## A damaged or hand-edited tape can hold any type anywhere; `as Dictionary`, `int()` and `String()` on the wrong one are engine
## script errors, so every field `validate_tape` reads goes through one of these and a wrong type is reported by the caller.
static func _object(value: Variant) -> Dictionary:
	return value as Dictionary if value is Dictionary else {}


static func _list(value: Variant) -> Array:
	return value as Array if value is Array else []


static func _text(value: Variant) -> String:
	return value as String if value is String or value is StringName else ""


static func _whole(value: Variant, fallback := 0) -> int:
	return int(value) if typeof(value) == TYPE_INT else fallback


static func validate_tape(tape: Dictionary, expected_content_hash := "") -> PackedStringArray:
	var errors := PackedStringArray()
	var state := _validate_head(tape, expected_content_hash, errors)
	if not tape.get("events", []) is Array:
		errors.append("Replay events must be a list.")
	validate_event_window(_list(tape.get("events", [])), state, errors)
	_validate_checkpoints(tape, state, errors)
	return errors


## `validate_tape` for a tape whose events are not held as one list: `shell` is the tape without its `events`, and `feed_events` is
## called once with a sink and hands it every event, a window (an array) at a time, in order. The answer is `validate_tape`'s, error
## for error, and no more than one window of events is alive at once.
static func validate_streamed(shell: Dictionary, feed_events: Callable, expected_content_hash := "") -> PackedStringArray:
	var errors := PackedStringArray()
	var state := _validate_head(shell, expected_content_hash, errors)
	feed_events.call(func(window: Array) -> void: validate_event_window(window, state, errors))
	_validate_checkpoints(shell, state, errors)
	return errors


## Everything about a tape except its events and checkpoints. The returned state carries the event order into the windows.
static func _validate_head(tape: Dictionary, expected_content_hash: String, errors: PackedStringArray) -> Dictionary:
	_ensure_extensions()
	if not _extension_error.is_empty():
		errors.append(_extension_error)
	var header: Dictionary = _object(tape.get("header", {}))
	if not tape.get("header", {}) is Dictionary:
		errors.append("Replay header must be an object.")
	if _whole(header.get("protocol_version", 0)) != PROTOCOL_VERSION:
		errors.append("Replay protocol version is incompatible.")
	if not SUPPORTED_REPLAY_SCHEMA_VERSIONS.has(_whole(header.get("replay_schema_version", 0))):
		errors.append("Replay schema version is incompatible.")
	for key: String in header_extension_keys():
		var extension := _header_extensions[key] as Dictionary
		if _whole(header.get(key, 0)) != int(extension["value"]):
			errors.append("Replay header field %s (%s) is missing or incompatible." % [key, String(extension["label"])])
	for key: String in header:
		if not _STANDARD_HEADER_KEYS.has(key) and not _header_extensions.has(key):
			errors.append("Replay header field %s is not declared by %s." % [key, EXTENSION_SETTING])
	# The header's `content_hash` is the game's rules content (what the recording's gameplay was computed under), not the
	# scenario document's own content hash.
	var content_hash := _text(header.get("content_hash", ""))
	if content_hash.is_empty():
		if _rules_content_required:
			errors.append("Replay tape has no rules content hash, but this game's replay extension (%s) binds one; record the tape with the SHA-256 of the game's rules content." % String(ProjectSettings.get_setting(EXTENSION_SETTING, "")))
	elif not _is_sha256(content_hash):
		errors.append("Replay rules content hash %s is not a SHA-256 (64 hexadecimal digits); pass the SHA-256 of the game's rules content%s." % [
			JSON.stringify(content_hash.left(24)), "" if _rules_content_required else ", or \"\" for a game with none",
		])
	if not expected_content_hash.is_empty() and content_hash != expected_content_hash:
		errors.append("Replay tape was recorded under rules content %s, not the %s this runtime provides: the rules changed since the recording; record it again." % [
			content_hash.left(12) if not content_hash.is_empty() else "(none)", expected_content_hash.left(12),
		])
	if typeof(header.get("session_seed", null)) != TYPE_INT:
		errors.append("Replay session seed must be an integer.")
	var tick_rate := _whole(header.get("tick_rate", 0))
	if tick_rate <= 0 or tick_rate > 1000:
		errors.append("Replay tick rate must be inside (0, 1000].")
	var initial_tick_variant: Variant = tape.get("initial_tick", null)
	if typeof(initial_tick_variant) != TYPE_INT or int(initial_tick_variant) < 0:
		errors.append("Replay initial tick must be a nonnegative integer.")
	if not tape.get("initial_state", {}) is Dictionary:
		errors.append("Replay initial state must be an object.")
	var initial_state: Dictionary = _object(tape.get("initial_state", {}))
	for error: String in validate_semantic_value(initial_state):
		errors.append("Initial replay state: %s" % error)
	var expected_initial_hash := state_hash(initial_state)
	if expected_initial_hash.is_empty() or _text(tape.get("initial_state_hash", "")) != expected_initial_hash:
		errors.append("Replay initial-state hash does not match its semantic state.")

	if tape.has("next_sequence") and typeof(tape["next_sequence"]) != TYPE_INT:
		errors.append("Replay next sequence must be a whole number.")
	var initial_tick_value := int(initial_tick_variant) if typeof(initial_tick_variant) == TYPE_INT else 0
	return {"previous_tick": initial_tick_value, "previous_sequence": -1, "index": 0, "initial_tick_ok": typeof(initial_tick_variant) == TYPE_INT,
			"initial_tick": initial_tick_value}


## The events of one window, checked against the order the earlier windows left in `state` (from `_validate_head`).
static func validate_event_window(events: Array, state: Dictionary, errors: PackedStringArray) -> void:
	var previous_tick: int = state["previous_tick"]
	var previous_sequence: int = state["previous_sequence"]
	var first_index: int = state["index"]
	for offset in events.size():
		var index := first_index + offset
		if not events[offset] is Dictionary:
			errors.append("Replay event %d must be an object." % index)
			continue
		var event := events[offset] as Dictionary
		var tick := _whole(event.get("tick", -1), -1)
		var sequence := _whole(event.get("sequence", -1), -1)
		if typeof(event.get("tick", null)) != TYPE_INT or typeof(event.get("sequence", null)) != TYPE_INT:
			errors.append("Replay event %d tick and sequence must be whole numbers." % index)
		if tick < previous_tick:
			errors.append("Replay event %d is out of tick order." % index)
		if sequence <= previous_sequence:
			errors.append("Replay event %d has a non-monotonic sequence id." % index)
		previous_tick = maxi(previous_tick, tick)
		previous_sequence = maxi(previous_sequence, sequence)
		var kind := StringName(_text(event.get("kind", "")))
		if not event.get("payload", {}) is Dictionary:
			errors.append("Replay event %d payload must be an object." % index)
		var payload: Dictionary = _object(event.get("payload", {}))
		if kind == EVENT_INPUT:
			if _text(payload.get("actor_id", "")).is_empty():
				errors.append("Replay input event %d has no actor id." % index)
			if not payload.get("intent", {}) is Dictionary:
				errors.append("Replay input event %d intent must be an object." % index)
			var intent_snapshot: Dictionary = _object(payload.get("intent", {}))
			var snapshot_schema := StringName(_text(payload.get("snapshot_schema", String(_legacy_input_schema))))
			if snapshot_schema == INPUT_SCHEMA_ADAPTER_SEMANTIC:
				for error: String in validate_semantic_value(intent_snapshot):
					errors.append("Replay input event %d adapter snapshot: %s" % [index, error])
			elif _input_validators.has(String(snapshot_schema)):
				for error: String in (_input_validators[String(snapshot_schema)] as Callable).call(intent_snapshot) as PackedStringArray:
					errors.append("Replay input event %d: %s" % [index, error])
			else:
				errors.append("Replay input event %d has unsupported snapshot schema %s." % [index, String(snapshot_schema)])
		elif kind == EVENT_EXTERNAL:
			if _text(payload.get("event_type", "")).is_empty():
				errors.append("Replay external event %d has no event type." % index)
			if not payload.get("payload", {}) is Dictionary:
				errors.append("Replay external event %d payload must be an object." % index)
			for error: String in validate_semantic_value(_object(payload.get("payload", {}))):
				errors.append("Replay external event %d payload: %s" % [index, error])
		else:
			errors.append("Replay event %d has unsupported kind %s." % [index, String(kind)])
	state["previous_tick"] = previous_tick
	state["previous_sequence"] = previous_sequence
	state["index"] = first_index + events.size()


static func _validate_checkpoints(tape: Dictionary, state: Dictionary, errors: PackedStringArray) -> void:
	var checkpoint_tick: int = int(state["initial_tick"]) - 1 if bool(state["initial_tick_ok"]) else -1
	if not tape.get("checkpoints", []) is Array:
		errors.append("Replay checkpoints must be a list.")
	var checkpoints: Array = _list(tape.get("checkpoints", []))
	for index in checkpoints.size():
		if not checkpoints[index] is Dictionary:
			errors.append("Replay checkpoint %d must be an object." % index)
			continue
		var checkpoint := checkpoints[index] as Dictionary
		var tick := _whole(checkpoint.get("tick", -1), -1)
		if typeof(checkpoint.get("tick", null)) != TYPE_INT:
			errors.append("Replay checkpoint %d tick must be a whole number." % index)
		if tick <= checkpoint_tick:
			errors.append("Replay checkpoint %d is duplicate or out of order." % index)
		checkpoint_tick = maxi(checkpoint_tick, tick)
		if not _is_sha256(_text(checkpoint.get("state_hash", ""))):
			errors.append("Replay checkpoint %d has an invalid state hash." % index)


static func state_hash(semantic_state: Dictionary) -> String:
	var pieces := PackedStringArray()
	if not _canonical_semantic(semantic_state, pieces):
		return ""
	return "".join(pieces).sha256_text()


## True when `validate_semantic_value` would report nothing. One pass that builds no path strings: the hot callers (an input and a
## checkpoint per tick) only need the verdict, and ask `validate_semantic_value` for its messages when it is false.
static func is_semantic_value(value: Variant) -> bool:
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
			return true
		TYPE_FLOAT:
			return is_finite(value as float)
		TYPE_VECTOR2:
			var v2 := value as Vector2
			return is_finite(v2.x) and is_finite(v2.y)
		TYPE_VECTOR3:
			var v3 := value as Vector3
			return is_finite(v3.x) and is_finite(v3.y) and is_finite(v3.z)
		TYPE_VECTOR2I, TYPE_VECTOR3I, TYPE_RECT2I:
			return true
		TYPE_RECT2:
			var rect := value as Rect2
			return is_semantic_value(rect.position) and is_semantic_value(rect.size)
		TYPE_TRANSFORM2D:
			var t2 := value as Transform2D
			return is_semantic_value(t2.x) and is_semantic_value(t2.y) and is_semantic_value(t2.origin)
		TYPE_COLOR:
			var color := value as Color
			return is_finite(color.r) and is_finite(color.g) and is_finite(color.b) and is_finite(color.a)
		TYPE_QUATERNION:
			var q := value as Quaternion
			return is_finite(q.x) and is_finite(q.y) and is_finite(q.z) and is_finite(q.w)
		TYPE_BASIS:
			var basis := value as Basis
			return is_semantic_value(basis.x) and is_semantic_value(basis.y) and is_semantic_value(basis.z)
		TYPE_TRANSFORM3D:
			var transform := value as Transform3D
			return is_semantic_value(transform.basis) and is_semantic_value(transform.origin)
		TYPE_ARRAY:
			for item: Variant in (value as Array):
				if not is_semantic_value(item):
					return false
			return true
		TYPE_DICTIONARY:
			var dictionary := value as Dictionary
			for raw_key: Variant in dictionary:
				if typeof(raw_key) != TYPE_STRING and typeof(raw_key) != TYPE_STRING_NAME:
					return false
				if not is_semantic_value(dictionary[raw_key]):
					return false
			return true
	return false


static func tape_hash(tape: Dictionary) -> String:
	if not validate_tape(tape).is_empty():
		return ""
	return validated_tape_hash(tape)


## The hash `tape_hash` gives a tape that `validate_tape` has already passed, without validating it again.
static func validated_tape_hash(tape: Dictionary) -> String:
	# Only a top-level key is dropped, so a shallow copy is the whole of what `_canonical` must not see.
	var stable := tape.duplicate()
	stable.erase("next_sequence")
	return _canonical(stable).sha256_text()


## `validated_tape_hash` for a tape whose events are fed in windows (`validate_streamed`): the same canonical text, handed to the
## hash a piece at a time, so no whole copy of the tape's text is ever built. `shell` is the tape without its `events`.
static func streamed_tape_hash(shell: Dictionary, feed_events: Callable) -> String:
	var values: Dictionary = {}
	for raw_key: Variant in shell.keys():
		if String(raw_key) != "next_sequence":
			values[String(raw_key)] = shell[raw_key]
	values["events"] = null
	var keys: Array[String] = []
	for key: Variant in values.keys():
		keys.append(String(key))
	keys.sort()
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update("{".to_utf8_buffer())
	for position in keys.size():
		var key := keys[position]
		context.update((("," if position > 0 else "") + JSON.stringify(key) + ":").to_utf8_buffer())
		if key != "events":
			context.update(_canonical(values[key]).to_utf8_buffer())
			continue
		context.update("[".to_utf8_buffer())
		var started := [false]
		feed_events.call(func(window: Array) -> void:
			var pieces := PackedStringArray()
			for event: Variant in window:
				pieces.append(_canonical(event))
			if pieces.is_empty():
				return
			context.update((("," if started[0] else "") + ",".join(pieces)).to_utf8_buffer())
			started[0] = true)
		context.update("]".to_utf8_buffer())
	context.update("}".to_utf8_buffer())
	return context.finish().hex_encode()


static func validate_semantic_value(value: Variant, path := "root") -> PackedStringArray:
	var errors := PackedStringArray()
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
			pass
		TYPE_FLOAT:
			if not is_finite(float(value)):
				errors.append("%s contains a non-finite float." % path)
		TYPE_VECTOR2:
			var v2 := value as Vector2
			if not is_finite(v2.x) or not is_finite(v2.y):
				errors.append("%s contains a non-finite Vector2." % path)
		TYPE_VECTOR3:
			var v3 := value as Vector3
			if not is_finite(v3.x) or not is_finite(v3.y) or not is_finite(v3.z):
				errors.append("%s contains a non-finite Vector3." % path)
		TYPE_VECTOR2I, TYPE_VECTOR3I, TYPE_RECT2I:
			pass
		TYPE_RECT2:
			var rect := value as Rect2
			if not is_semantic_value(rect.position) or not is_semantic_value(rect.size):
				errors.append("%s contains a non-finite Rect2." % path)
		TYPE_TRANSFORM2D:
			var t2 := value as Transform2D
			if not is_semantic_value(t2):
				errors.append("%s contains a non-finite Transform2D." % path)
		TYPE_COLOR:
			if not is_semantic_value(value):
				errors.append("%s contains a non-finite Color." % path)
		TYPE_QUATERNION:
			var q := value as Quaternion
			if not is_finite(q.x) or not is_finite(q.y) or not is_finite(q.z) or not is_finite(q.w):
				errors.append("%s contains a non-finite Quaternion." % path)
		TYPE_BASIS:
			var basis := value as Basis
			for axis: Vector3 in [basis.x, basis.y, basis.z]:
				if not is_finite(axis.x) or not is_finite(axis.y) or not is_finite(axis.z):
					errors.append("%s contains a non-finite Basis." % path)
					break
		TYPE_TRANSFORM3D:
			var transform := value as Transform3D
			for error: String in validate_semantic_value(transform.basis, "%s.basis" % path):
				errors.append(error)
			for error: String in validate_semantic_value(transform.origin, "%s.origin" % path):
				errors.append(error)
		TYPE_ARRAY:
			var array := value as Array
			for index in array.size():
				for error: String in validate_semantic_value(array[index], "%s[%d]" % [path, index]):
					errors.append(error)
		TYPE_DICTIONARY:
			var dictionary := value as Dictionary
			# The tape file writes an integer, vector, quaternion, basis or transform as an object with one of these keys; one that
			# stays an object after loading is a tag whose payload is the wrong shape (or a state that collides with the encoding).
			if dictionary.size() == 1 and (dictionary.has("__i") or dictionary.has("__v2") or dictionary.has("__v3") \
					or dictionary.has("__q") or dictionary.has("__b") or dictionary.has("__t") or dictionary.has("__v2i") \
					or dictionary.has("__v3i") or dictionary.has("__r2") or dictionary.has("__r2i") or dictionary.has("__t2") or dictionary.has("__c")):
				errors.append("%s is a malformed tape value tag (%s)." % [path, String(dictionary.keys()[0])])
			for raw_key: Variant in dictionary.keys():
				if typeof(raw_key) not in [TYPE_STRING, TYPE_STRING_NAME]:
					errors.append("%s has a non-semantic dictionary key type." % path)
					continue
				var key := String(raw_key)
				for error: String in validate_semantic_value(dictionary[raw_key], "%s.%s" % [path, key]):
					errors.append(error)
		_:
			errors.append("%s contains unsupported type %s; %s" % [path, type_string(typeof(value)), _how_to_convert(typeof(value))])
	return errors


## `payload_checked`: the caller has already walked every value of `payload` (an input event does, to name the failing part), so
## the payload is not walked a third time here.
static func _append_event(tape: Dictionary, tick: int, kind: StringName, payload: Dictionary, payload_checked := false) -> PackedStringArray:
	var errors := _validate_tick(tape, tick)
	if not payload_checked and not is_semantic_value(payload):
		for error: String in validate_semantic_value(payload):
			errors.append("Replay event payload: %s" % error)
	if not errors.is_empty():
		return errors
	var events: Array = tape.get("events", []) as Array
	if not events.is_empty() and tick < int((events.back() as Dictionary).get("tick", -1)):
		errors.append("Replay events must be recorded in nondecreasing tick order.")
		return errors
	var sequence := int(tape.get("next_sequence", 0))
	events.append({
		"tick": tick,
		"sequence": sequence,
		"kind": String(kind),
		"payload": payload.duplicate(true),
	})
	tape["events"] = events
	tape["next_sequence"] = sequence + 1
	return errors


static func _validate_tick(tape: Dictionary, tick: int) -> PackedStringArray:
	var errors := PackedStringArray()
	var initial_tick := int(tape.get("initial_tick", 0))
	if tick < initial_tick:
		errors.append("Replay tick may not precede the initial stable-state tick.")
	return errors


static func _is_sha256(value: String) -> bool:
	if value.length() != 64:
		return false
	for character_index in value.length():
		var code := value.unicode_at(character_index)
		var digit := code >= 48 and code <= 57
		var lower := code >= 97 and code <= 102
		var upper := code >= 65 and code <= 70
		if not digit and not lower and not upper:
			return false
	return true


## The canonical text of a semantic value (`_canonical`'s text for every value `validate_semantic_value` accepts) appended to
## `pieces`; false at the first value it rejects. Validation and text in one walk: state_hash ran both walks every tick.
static func _canonical_semantic(value: Variant, pieces: PackedStringArray) -> bool:
	match typeof(value):
		TYPE_NIL:
			pieces.append("null")
		TYPE_BOOL:
			pieces.append("true" if value else "false")
		TYPE_INT:
			pieces.append(str(value))
		TYPE_FLOAT:
			var number: float = value
			if number == 0.0:
				pieces.append("0.000000")
			elif is_finite(number):
				pieces.append("%.6f" % _q(number))
			else:
				return false
		TYPE_STRING, TYPE_STRING_NAME:
			pieces.append(_json_text(String(value)))
		TYPE_VECTOR2:
			var v2 := value as Vector2
			if not (is_finite(v2.x) and is_finite(v2.y)):
				return false
			pieces.append("v2(%.6f,%.6f)" % [_q(v2.x), _q(v2.y)])
		TYPE_VECTOR3:
			var v3 := value as Vector3
			if not (is_finite(v3.x) and is_finite(v3.y) and is_finite(v3.z)):
				return false
			pieces.append("v3(%.6f,%.6f,%.6f)" % [_q(v3.x), _q(v3.y), _q(v3.z)])
		TYPE_VECTOR2I:
			var v2i := value as Vector2i
			pieces.append("v2i(%d,%d)" % [v2i.x, v2i.y])
		TYPE_VECTOR3I:
			var v3i := value as Vector3i
			pieces.append("v3i(%d,%d,%d)" % [v3i.x, v3i.y, v3i.z])
		TYPE_RECT2I:
			var r2i := value as Rect2i
			pieces.append("r2i(%d,%d,%d,%d)" % [r2i.position.x, r2i.position.y, r2i.size.x, r2i.size.y])
		TYPE_RECT2, TYPE_TRANSFORM2D, TYPE_COLOR:
			if not is_semantic_value(value):
				return false
			pieces.append(_canonical(value))
		TYPE_QUATERNION:
			var q := value as Quaternion
			if not (is_finite(q.x) and is_finite(q.y) and is_finite(q.z) and is_finite(q.w)):
				return false
			pieces.append("q(%.6f,%.6f,%.6f,%.6f)" % [_q(q.x), _q(q.y), _q(q.z), _q(q.w)])
		TYPE_BASIS:
			var basis := value as Basis
			pieces.append("basis(")
			for axis_index in 3:
				if axis_index > 0:
					pieces.append(",")
				if not _canonical_semantic(basis[axis_index], pieces):
					return false
			pieces.append(")")
		TYPE_TRANSFORM3D:
			var transform := value as Transform3D
			pieces.append("t3(")
			if not _canonical_semantic(transform.basis, pieces):
				return false
			pieces.append(",")
			if not _canonical_semantic(transform.origin, pieces):
				return false
			pieces.append(")")
		TYPE_ARRAY:
			pieces.append("[")
			var first := true
			for item: Variant in (value as Array):
				if not first:
					pieces.append(",")
				first = false
				if not _canonical_semantic(item, pieces):
					return false
			pieces.append("]")
		TYPE_DICTIONARY:
			var dictionary := value as Dictionary
			var keys := PackedStringArray()
			for raw_key: Variant in dictionary:
				if typeof(raw_key) != TYPE_STRING and typeof(raw_key) != TYPE_STRING_NAME:
					return false
				keys.append(String(raw_key))
			keys.sort()
			pieces.append("{")
			var first_pair := true
			for key: String in keys:
				if not first_pair:
					pieces.append(",")
				first_pair = false
				pieces.append(_json_text(key))
				pieces.append(":")
				if not _canonical_semantic(dictionary[key], pieces):
					return false
			pieces.append("}")
		_:
			return false
	return true


## `JSON.stringify(text)`, without the engine call for the text a state is nearly all made of: an identifier has nothing to escape.
static func _json_text(text: String) -> String:
	return '"' + text + '"' if text.is_valid_ascii_identifier() else JSON.stringify(text)


## What to do about a value the format does not carry; the sentence a refusal ends with.
static func _how_to_convert(type: int) -> String:
	var name := type_string(type)
	if name.begins_with("Packed"):
		return "a packed array changes type when a tape is saved and read back; store it as an Array of numbers."
	match type:
		TYPE_VECTOR4, TYPE_VECTOR4I, TYPE_AABB, TYPE_PLANE, TYPE_PROJECTION:
			return "store its components as numbers (a list, or one key each)."
		TYPE_NODE_PATH:
			return "store it as text: String(path)."
		TYPE_RID:
			return "an RID is different every run; store a stable integer id of your own."
	return "replay state may not contain Nodes/Objects/resources/callables or presentation handles; store numbers, text, bools, Vector2, Vector3, Quaternion, Basis, Transform3D, integer vectors, Rect2, Transform2D, Color, lists and dictionaries of them."


static func _q(value: float) -> float:
	var result := snappedf(value, STATE_QUANTIZATION)
	return 0.0 if is_zero_approx(result) else result


static func _canonical(value: Variant) -> String:
	match typeof(value):
		TYPE_NIL:
			return "null"
		TYPE_BOOL:
			return "true" if bool(value) else "false"
		TYPE_INT:
			return str(int(value))
		TYPE_FLOAT:
			return "%.6f" % _q(float(value))
		TYPE_STRING, TYPE_STRING_NAME:
			return JSON.stringify(String(value))
		TYPE_VECTOR2:
			var v2 := value as Vector2
			return "v2(%.6f,%.6f)" % [_q(v2.x), _q(v2.y)]
		TYPE_VECTOR3:
			var v3 := value as Vector3
			return "v3(%.6f,%.6f,%.6f)" % [_q(v3.x), _q(v3.y), _q(v3.z)]
		TYPE_VECTOR2I:
			var v2i := value as Vector2i
			return "v2i(%d,%d)" % [v2i.x, v2i.y]
		TYPE_VECTOR3I:
			var v3i := value as Vector3i
			return "v3i(%d,%d,%d)" % [v3i.x, v3i.y, v3i.z]
		TYPE_RECT2I:
			var r2i := value as Rect2i
			return "r2i(%d,%d,%d,%d)" % [r2i.position.x, r2i.position.y, r2i.size.x, r2i.size.y]
		TYPE_RECT2:
			var rect := value as Rect2
			return "r2(%s,%s)" % [_canonical(rect.position), _canonical(rect.size)]
		TYPE_TRANSFORM2D:
			var t2 := value as Transform2D
			return "t2(%s,%s,%s)" % [_canonical(t2.x), _canonical(t2.y), _canonical(t2.origin)]
		TYPE_COLOR:
			var color := value as Color
			return "c(%.6f,%.6f,%.6f,%.6f)" % [_q(color.r), _q(color.g), _q(color.b), _q(color.a)]
		TYPE_QUATERNION:
			var q := value as Quaternion
			return "q(%.6f,%.6f,%.6f,%.6f)" % [_q(q.x), _q(q.y), _q(q.z), _q(q.w)]
		TYPE_BASIS:
			var basis := value as Basis
			return "basis(%s,%s,%s)" % [_canonical(basis.x), _canonical(basis.y), _canonical(basis.z)]
		TYPE_TRANSFORM3D:
			var transform := value as Transform3D
			return "t3(%s,%s)" % [_canonical(transform.basis), _canonical(transform.origin)]
		TYPE_ARRAY:
			var array := value as Array
			var pieces: Array[String] = []
			for item: Variant in array:
				pieces.append(_canonical(item))
			return "[" + ",".join(pieces) + "]"
		TYPE_DICTIONARY:
			var dictionary := value as Dictionary
			var keys: Array[String] = []
			var values_by_key: Dictionary = {}
			for raw_key: Variant in dictionary.keys():
				var key := String(raw_key)
				keys.append(key)
				values_by_key[key] = dictionary[raw_key]
			keys.sort()
			var pairs: Array[String] = []
			for key: String in keys:
				pairs.append(JSON.stringify(key) + ":" + _canonical(values_by_key[key]))
			return "{" + ",".join(pairs) + "}"
	return "unsupported"
