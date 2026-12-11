class_name GateriScenarioDocument
extends RefCounted
## Versioned, validated, portable scenario recipe.
##
## The document is pure data. It never carries a script, a Callable, an Object, or a free-form
## resource path, so loading an imported scenario cannot execute anything. Everything the runner
## needs is an identifier the project resolves through its own catalogs.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")
const Replay := preload("res://addons/gateri_replay/core/GateriScenarioReplayContract.gd")

## Fields that participate in the content signature. Name, description, tags and timestamps are
## deliberately excluded: renaming a scenario must not invalidate a recorded tape.
const CONTENT_FIELDS: Array[String] = [
	"runner_version", "stage", "clock", "seed", "limits", "loadout", "input_policy",
	"actors", "tracks", "cameras", "expectations",
]

const EXACTNESS_EXACT := "exact"
const EXACTNESS_BEST_EFFORT := "best_effort"

var schema_version := Schema.DOCUMENT_SCHEMA_VERSION
var uuid := ""
var name := "Untitled Scenario"
var description := ""
var tags: Array[String] = []
var origin: StringName = Schema.ORIGIN_PERSONAL
var source_uuid := ""
var created_utc := ""
var modified_utc := ""
var runner_version := Schema.BASE_RUNNER_VERSION

var stage: Dictionary = {"preset": Schema.DEFAULT_STAGE_PRESET, "options": {}}
var clock: Dictionary = {"base_physics_ticks": 60, "gameplay_scale": 1.0, "preserve_precision": true}
var seed_value := 424242
var limits: Dictionary = {
	"max_duration_s": Schema.DEFAULT_MAX_DURATION_S,
	"pre_roll_s": Schema.DEFAULT_PRE_ROLL_S,
	"post_roll_s": Schema.DEFAULT_POST_ROLL_S,
}
var loadout: Dictionary = {}
var input_policy: Dictionary = {}
var actors: Array[Dictionary] = []
var tracks: Array[Dictionary] = []
var cameras: Dictionary = {"default": "three_quarter"}
var expectations: Array[Dictionary] = []
## `"exact"` (the default, and not written) or `"best_effort"`: a replay of this scenario that differs from its tape ends in
## `REPLAY_INEXACT` (exit 5) naming the first tick and the field count, instead of failing. Not content: a tape recorded under
## either stays valid, because exactness is how a replay is judged, not what it plays.
var exactness := EXACTNESS_EXACT
var _deserialization_errors := PackedStringArray()


static func create(display_name := "Untitled Scenario") -> GateriScenarioDocument:
	var document := GateriScenarioDocument.new()
	document.uuid = Schema.new_uuid()
	document.name = display_name
	document.created_utc = Time.get_datetime_string_from_system(true, true)
	document.modified_utc = document.created_utc
	return document


static func from_dictionary(raw: Dictionary) -> GateriScenarioDocument:
	var document := GateriScenarioDocument.new()
	document.schema_version = _read_json_integer(raw.get("schema_version", 0), "schema_version", 0, document._deserialization_errors)
	document.uuid = String(raw.get("uuid", ""))
	document.name = String(raw.get("name", "Untitled Scenario"))
	document.description = String(raw.get("description", ""))
	document.tags.assign(_string_array(raw.get("tags", [])))
	document.origin = StringName(raw.get("origin", Schema.ORIGIN_PERSONAL))
	document.source_uuid = String(raw.get("source_uuid", ""))
	document.created_utc = String(raw.get("created_utc", ""))
	document.modified_utc = String(raw.get("modified_utc", ""))
	document.runner_version = _read_json_integer(
		raw.get("runner_version", Schema.BASE_RUNNER_VERSION),
		"runner_version",
		Schema.BASE_RUNNER_VERSION,
		document._deserialization_errors,
	)
	# A missing stage, clock or limits takes its default; a missing cameras stays {} (62 shipped documents omit it).
	document.stage = _dictionary(raw.get("stage"), {"preset": Schema.DEFAULT_STAGE_PRESET, "options": {}})
	document.clock = _dictionary(raw.get("clock"), {"base_physics_ticks": 60, "gameplay_scale": 1.0, "preserve_precision": true})
	# Godot's JSON parser represents ordinary JSON numbers as floats. Restore only mathematically
	# integral values to int; a hand-edited 59.5 Hz value remains a validation error rather than
	# being silently truncated to a different scenario.
	if document.clock.has("base_physics_ticks"):
		var raw_ticks: Variant = document.clock["base_physics_ticks"]
		if _is_integral_json_number(raw_ticks):
			document.clock["base_physics_ticks"] = int(raw_ticks)
	document.seed_value = _read_json_integer(raw.get("seed", 424242), "seed", 424242, document._deserialization_errors)
	document.limits = _dictionary(raw.get("limits"), {
		"max_duration_s": Schema.DEFAULT_MAX_DURATION_S,
		"pre_roll_s": Schema.DEFAULT_PRE_ROLL_S,
		"post_roll_s": Schema.DEFAULT_POST_ROLL_S,
	})
	document.loadout = _dictionary(raw.get("loadout", {}), {})
	document.input_policy = _dictionary(raw.get("input_policy", {}), {})
	document.actors.assign(_dictionary_array(raw.get("actors", [])))
	document.tracks.assign(_dictionary_array(raw.get("tracks", [])))
	document.cameras = _dictionary(raw.get("cameras", {}), {"default": "three_quarter"})
	document.expectations.assign(_dictionary_array(raw.get("expectations", [])))
	var raw_exactness: Variant = raw.get("exactness", EXACTNESS_EXACT)
	document.exactness = String(raw_exactness) if raw_exactness is String else "?"
	return document


## A document dictionary of an older schema, upgraded to the current one: schema 2 only adds blocks, so the upgrade is the
## version number. Nothing loads through this by itself, because `content_hash()` covers `schema_version` and an upgrade is a
## different scenario to every tape bound to the old hash: a caller upgrades a document when its author wants the new blocks,
## and records the scenario again. A version this build does not know is returned as it came, for `validate()` to refuse.
static func migrate(raw: Dictionary) -> Dictionary:
	var upgraded := raw.duplicate(true)
	var version: Variant = upgraded.get("schema_version", 0)
	if _is_integral_json_number(version) and int(version) >= Schema.MIN_SUPPORTED_DOCUMENT_VERSION and int(version) < Schema.DOCUMENT_SCHEMA_VERSION:
		upgraded["schema_version"] = Schema.DOCUMENT_SCHEMA_VERSION
	return upgraded


func to_dictionary() -> Dictionary:
	var written := _content_dictionary()
	# Written only when it is not the default, so a document that never says it serialises as it always did.
	if exactness != EXACTNESS_EXACT:
		written["exactness"] = exactness
	return written


func is_best_effort() -> bool:
	return exactness == EXACTNESS_BEST_EFFORT


func _content_dictionary() -> Dictionary:
	return {
		"schema_version": schema_version,
		"uuid": uuid,
		"name": name,
		"description": description,
		"tags": tags.duplicate(),
		"origin": String(origin),
		"source_uuid": source_uuid,
		"created_utc": created_utc,
		"modified_utc": modified_utc,
		"runner_version": runner_version,
		"stage": stage.duplicate(true),
		"clock": clock.duplicate(true),
		"seed": seed_value,
		"limits": limits.duplicate(true),
		"loadout": loadout.duplicate(true),
		"input_policy": input_policy.duplicate(true),
		"actors": actors.duplicate(true),
		"tracks": tracks.duplicate(true),
		"cameras": cameras.duplicate(true),
		"expectations": expectations.duplicate(true),
	}


func duplicate_document(new_name := "") -> GateriScenarioDocument:
	var copy := GateriScenarioDocument.from_dictionary(to_dictionary())
	copy.uuid = Schema.new_uuid()
	copy.source_uuid = uuid
	copy.origin = Schema.ORIGIN_PERSONAL
	copy.name = new_name if not new_name.is_empty() else "%s (copy)" % name
	copy.created_utc = Time.get_datetime_string_from_system(true, true)
	copy.modified_utc = copy.created_utc
	# Block ids identify spans in the timeline and in recorded outcomes, so a duplicate must not
	# share them with its source. Reusing them makes two documents' observed spans indistinguishable.
	copy.regenerate_block_ids()
	return copy


func regenerate_block_ids() -> void:
	var rebuilt: Array[Dictionary] = []
	for track: Dictionary in tracks:
		var next := track.duplicate(true)
		var blocks: Array = next.get("blocks", []) as Array
		for index in blocks.size():
			var block := (blocks[index] as Dictionary).duplicate(true)
			block["id"] = Schema.new_uuid()
			blocks[index] = block
		next["blocks"] = blocks
		rebuilt.append(next)
	tracks.assign(rebuilt)


## Stable signature over gameplay-relevant content only. Recorded tapes bind to this, so renaming
## or retagging a scenario keeps its evidence valid while any semantic edit invalidates it.
func content_hash() -> String:
	var payload: Dictionary = {}
	var full := to_dictionary()
	for field: String in CONTENT_FIELDS:
		payload[field] = full.get(field, null)
	# A block's `id` is an editor handle, not scenario content.
	#
	# Two documents with identical steps describe identical gameplay whatever their block ids say,
	# and a tape is bound to this hash. Including the ids meant regenerating the built-in library —
	# to add one new scenario, say — minted fresh ids for every block of every other scenario and
	# silently invalidated every tape recorded against them. Ordering is still content: the blocks
	# stay in their authored sequence, only the opaque handle is dropped.
	payload["tracks"] = _tracks_without_block_ids(full.get("tracks", []))
	payload["schema_version"] = schema_version
	return Replay.state_hash(_semantic(payload))


static func _tracks_without_block_ids(tracks_value: Variant) -> Array:
	var result: Array = []
	if not tracks_value is Array:
		return result
	for track_variant: Variant in tracks_value as Array:
		if not track_variant is Dictionary:
			result.append(track_variant)
			continue
		var track := (track_variant as Dictionary).duplicate(true)
		var blocks: Array = []
		for block_variant: Variant in (track.get("blocks", []) as Array):
			if block_variant is Dictionary:
				var block := (block_variant as Dictionary).duplicate(true)
				block.erase("id")
				blocks.append(block)
			else:
				blocks.append(block_variant)
		track["blocks"] = blocks
		result.append(track)
	return result


func track_for(actor_id: StringName) -> Dictionary:
	for track: Dictionary in tracks:
		if StringName(track.get("actor", "")) == actor_id:
			return track
	return {}


func blocks_for(actor_id: StringName) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var track := track_for(actor_id)
	for block_variant: Variant in (track.get("blocks", []) as Array):
		result.append(block_variant as Dictionary)
	return result


func actor_ids() -> Array[StringName]:
	var ids: Array[StringName] = []
	for actor: Dictionary in actors:
		ids.append(StringName(actor.get("id", "")))
	return ids


func actor_config(actor_id: StringName) -> Dictionary:
	for actor: Dictionary in actors:
		if StringName(actor.get("id", "")) == actor_id:
			return actor.duplicate(true)
	return {}


func max_duration_s() -> float:
	return clampf(float(limits.get("max_duration_s", Schema.DEFAULT_MAX_DURATION_S)), 0.1, Schema.MAX_SCENARIO_DURATION_S)


func post_roll_s() -> float:
	return clampf(float(limits.get("post_roll_s", Schema.DEFAULT_POST_ROLL_S)), 0.0, Schema.MAX_ROLL_S)


func pre_roll_s() -> float:
	return clampf(float(limits.get("pre_roll_s", Schema.DEFAULT_PRE_ROLL_S)), 0.0, Schema.MAX_ROLL_S)


func gameplay_scale() -> float:
	return clampf(float(clock.get("gameplay_scale", 1.0)), 0.05, 4.0)


func base_physics_ticks() -> int:
	return clampi(int(clock.get("base_physics_ticks", 60)), 1, 1000)


func touch_modified() -> void:
	modified_utc = Time.get_datetime_string_from_system(true, true)


## Structural validation. `profiles` maps actor id -> GateriScenarioChannelProfile so channel names can
## be checked against the adapter that will actually consume them; pass an empty dictionary to
## validate only the parts that do not depend on a live project binding.
func validate(profiles: Dictionary = {}) -> PackedStringArray:
	var errors := _deserialization_errors.duplicate()
	if exactness != EXACTNESS_EXACT and exactness != EXACTNESS_BEST_EFFORT:
		errors.append("Scenario exactness %s is not \"exact\" or \"best_effort\"." % JSON.stringify(exactness))
	if schema_version < Schema.MIN_SUPPORTED_DOCUMENT_VERSION or schema_version > Schema.DOCUMENT_SCHEMA_VERSION:
		errors.append("Scenario schema version %d is not supported by this runner (supports %d..%d)." % [
			schema_version, Schema.MIN_SUPPORTED_DOCUMENT_VERSION, Schema.DOCUMENT_SCHEMA_VERSION,
		])
	if runner_version > Schema.RUNNER_VERSION:
		errors.append("Scenario requires runner version %d; this build provides %d." % [runner_version, Schema.RUNNER_VERSION])
	if not Schema.is_uuid(uuid):
		errors.append("Scenario uuid %s is not a UUID (hexadecimal digits grouped 8-4-4-4-12); give the document one, such as GateriScenarioSchema.new_uuid() returns." % JSON.stringify(uuid))
	if not source_uuid.is_empty() and not Schema.is_uuid(source_uuid):
		errors.append("Scenario source_uuid %s is not a UUID; it names the document this one was copied from, so copy that uuid or leave it out." % JSON.stringify(source_uuid))
	if name.strip_edges().is_empty():
		errors.append("Scenario name is required.")
	if name.length() > 120:
		errors.append("Scenario name exceeds 120 characters.")
	if not Schema.ORIGINS.has(origin):
		errors.append("Scenario origin %s is unsupported." % String(origin))
	for tag: String in tags:
		if not Schema.is_identifier(tag):
			errors.append("Scenario tag %s is not a valid identifier." % tag)

	_validate_stage(errors)
	_validate_clock(errors)
	_validate_limits(errors)
	_validate_loadout(errors)
	if typeof(seed_value) != TYPE_INT:
		errors.append("Scenario seed must be an integer.")

	var seen_actor_ids: Dictionary = {}
	if actors.is_empty():
		errors.append("Scenario must declare at least one actor.")
	for index in actors.size():
		_validate_actor(actors[index], index, seen_actor_ids, errors)

	var seen_track_actors: Dictionary = {}
	for index in tracks.size():
		var track := tracks[index]
		var actor_id := StringName(track.get("actor", ""))
		if not seen_actor_ids.has(actor_id):
			errors.append("Track %d references unknown actor %s." % [index, String(actor_id)])
			continue
		if seen_track_actors.has(actor_id):
			errors.append("Actor %s has more than one track; merge them into one ordered track." % String(actor_id))
			continue
		seen_track_actors[actor_id] = true
		var profile: GateriScenarioChannelProfile = profiles.get(actor_id, null)
		_validate_blocks(track, actor_id, profile, errors)

	for index in expectations.size():
		var expectation := expectations[index]
		if not Schema.is_identifier(expectation.get("id", "")):
			errors.append("Expectation %d needs an identifier id." % index)
		var condition: Variant = expectation.get("condition", null)
		if condition is Dictionary:
			errors.append_array(_validate_condition(condition as Dictionary, "expectation %d" % index))
		else:
			errors.append("Expectation %d needs a condition dictionary." % index)

	# Semantic-value validation is the last line of defence against a hand-edited or hostile file
	# smuggling an Object/Callable/NodePath into what must remain inert data.
	for error: String in Replay.validate_semantic_value(_semantic(to_dictionary())):
		errors.append("Scenario document: %s" % error)
	return errors


static func _read_json_integer(value: Variant, field: String, fallback: int, errors: PackedStringArray) -> int:
	if _is_integral_json_number(value):
		return int(value)
	errors.append("Scenario %s must be an integer." % field)
	return fallback


static func _is_integral_json_number(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	return typeof(value) == TYPE_FLOAT and is_finite(float(value)) and is_equal_approx(float(value), round(float(value)))


func _validate_stage(errors: PackedStringArray) -> void:
	if not Schema.is_identifier(stage.get("preset", "")):
		errors.append("Scenario stage preset %s is not an identifier (letters, digits and underscores), such as \"%s\"; leave \"stage\" out for that default." % [JSON.stringify(stage.get("preset")), Schema.DEFAULT_STAGE_PRESET])
	var options: Variant = stage.get("options", {})
	if not options is Dictionary:
		errors.append("Scenario stage options must be a dictionary.")
		return
	for key: Variant in (options as Dictionary).keys():
		if not Schema.is_identifier(key):
			errors.append("Scenario stage option key %s is not an identifier." % str(key))


func _validate_clock(errors: PackedStringArray) -> void:
	var ticks: Variant = clock.get("base_physics_ticks", 60)
	if typeof(ticks) != TYPE_INT or int(ticks) < 1 or int(ticks) > 1000:
		errors.append("Scenario clock base_physics_ticks must be an integer inside [1, 1000].")
	var scale: Variant = clock.get("gameplay_scale", 1.0)
	if not Schema.is_finite_number(scale) or float(scale) < 0.05 or float(scale) > 4.0:
		errors.append("Scenario clock gameplay_scale must be finite and inside [0.05, 4.0].")
	if clock.has("preserve_precision") and typeof(clock["preserve_precision"]) != TYPE_BOOL:
		errors.append("Scenario clock preserve_precision must be boolean.")


func _validate_limits(errors: PackedStringArray) -> void:
	for key: String in ["max_duration_s", "pre_roll_s", "post_roll_s"]:
		if not limits.has(key):
			continue
		if not Schema.is_finite_number(limits[key]) or float(limits[key]) < 0.0:
			errors.append("Scenario limit %s must be a finite nonnegative number." % key)
	if float(limits.get("max_duration_s", Schema.DEFAULT_MAX_DURATION_S)) > Schema.MAX_SCENARIO_DURATION_S:
		errors.append("Scenario max_duration_s exceeds the %.0f s hard ceiling." % Schema.MAX_SCENARIO_DURATION_S)
	if float(limits.get("max_duration_s", Schema.DEFAULT_MAX_DURATION_S)) <= 0.0:
		errors.append("Scenario max_duration_s must be positive; every scenario is bounded.")


## The loadout is the game's: the document holds its keys to identifiers and the replay extension script refuses the rest.
func _validate_loadout(errors: PackedStringArray) -> void:
	for key: Variant in loadout.keys():
		if not Schema.is_identifier(key):
			errors.append("Loadout key %s is not an identifier." % str(key))
	errors.append_array(Replay.loadout_errors(loadout))


func _validate_actor(actor: Dictionary, index: int, seen: Dictionary, errors: PackedStringArray) -> void:
	var actor_id := StringName(actor.get("id", ""))
	if not Schema.is_identifier(actor_id):
		errors.append("Actor %d needs an identifier id." % index)
		return
	if seen.has(actor_id):
		errors.append("Actor id %s is declared more than once." % String(actor_id))
		return
	seen[actor_id] = true
	# A role is the game's vocabulary (`Replay.actor_roles()`); an actor without one takes the host's default.
	if actor.has("role"):
		var roles := Replay.actor_roles()
		if not Schema.is_identifier(actor["role"]) or (not roles.is_empty() and not roles.has(StringName(actor["role"]))):
			errors.append("Actor %s has unsupported role %s." % [String(actor_id), str(actor["role"])])
	if not Schema.is_identifier(actor.get("actor_kind", "player")):
		errors.append("Actor %s needs an identifier actor_kind." % String(actor_id))
	var behavior := StringName(actor.get("behavior", Schema.BEHAVIOR_SCRIPTED))
	if not Schema.BEHAVIOR_MODES.has(behavior):
		errors.append("Actor %s has unsupported behavior %s." % [String(actor_id), String(behavior)])
	if behavior == Schema.BEHAVIOR_AUTONOMOUS and not bool(actor.get("accept_inexact_autonomy", false)):
		errors.append("Actor %s requests autonomous behavior; exact replay cannot be claimed without accept_inexact_autonomy." % String(actor_id))
	var transform: Variant = actor.get("transform", {})
	if transform is Dictionary:
		errors.append_array(_validate_transform(transform as Dictionary, String(actor_id)))
	else:
		errors.append("Actor %s transform must be a dictionary." % String(actor_id))
	for numeric_key: String in ["health", "yaw_deg"]:
		if actor.has(numeric_key) and not Schema.is_finite_number(actor[numeric_key]):
			errors.append("Actor %s field %s must be a finite number." % [String(actor_id), numeric_key])
	if actor.has("target") and not String(actor.get("target", "")).is_empty() and not Schema.is_identifier(actor.get("target", "")):
		errors.append("Actor %s target must be an actor identifier." % String(actor_id))
	if actor.has("team") and not Schema.is_identifier(actor.get("team", "player")):
		errors.append("Actor %s team must be an identifier." % String(actor_id))


func _validate_transform(transform: Dictionary, actor_label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	var position: Variant = transform.get("position", [0.0, 0.0, 0.0])
	if position is Array and (position as Array).size() == 3:
		for component: Variant in position as Array:
			if not Schema.is_finite_number(component):
				errors.append("Actor %s position contains a non-finite component." % actor_label)
				break
	else:
		errors.append("Actor %s position must be a 3-element array." % actor_label)
	if transform.has("yaw_deg") and not Schema.is_finite_number(transform["yaw_deg"]):
		errors.append("Actor %s yaw_deg must be a finite number." % actor_label)
	return errors


func _validate_blocks(track: Dictionary, actor_id: StringName, profile: GateriScenarioChannelProfile, errors: PackedStringArray) -> void:
	var blocks_variant: Variant = track.get("blocks", [])
	if not blocks_variant is Array:
		errors.append("Track for %s must contain a blocks array." % String(actor_id))
		return
	var seen_ids: Dictionary = {}
	var blocks := blocks_variant as Array
	for index in blocks.size():
		var block_variant: Variant = blocks[index]
		if not block_variant is Dictionary:
			errors.append("%s block %d is not a dictionary." % [String(actor_id), index])
			continue
		var block := block_variant as Dictionary
		var label := _block_label(block, actor_id, index)
		var id_error := Schema.block_id_error(String(block.get("id", "")), block, index, seen_ids)
		if not id_error.is_empty():
			errors.append("%s: %s." % [label, id_error])
		var kind := StringName(block.get("kind", ""))
		if not Schema.ACTION_KINDS.has(kind):
			errors.append("%s: unsupported action kind %s; the kinds are %s." % [label, JSON.stringify(String(kind)), ", ".join(PackedStringArray(Schema.ACTION_KINDS))])
			continue
		if block.has("parallel") and typeof(block["parallel"]) != TYPE_BOOL:
			errors.append("%s: parallel must be boolean." % label)
		if block.has("disabled") and typeof(block["disabled"]) != TYPE_BOOL:
			errors.append("%s: disabled must be boolean." % label)
		if block.has("terminal_closure"):
			if kind != Schema.ACTION_DOWN or StringName(block["terminal_closure"]) != Schema.CLOSURE_ADMIN:
				errors.append("%s: terminal_closure is only valid as admin_closed on a recorded Button Down." % label)
		_validate_block_kind(block, kind, label, profile, errors)


func _validate_block_kind(block: Dictionary, kind: StringName, label: String, profile: GateriScenarioChannelProfile, errors: PackedStringArray) -> void:
	if Schema.POINTER_BLOCKS.has(kind):
		_validate_pointer_block(block, kind, label, profile, errors)
		return
	var needs_channel := Schema.CHANNEL_OPENING_ACTIONS.has(kind) or kind == Schema.ACTION_UP
	if needs_channel:
		var channel := StringName(block.get("channel", ""))
		if not Schema.is_identifier(channel):
			errors.append("%s: %s requires a channel identifier." % [label, String(kind)])
		elif profile != null and not profile.has_channel(channel):
			errors.append("%s: channel %s is not offered by this actor's adapter, which offers %s." % [label, String(channel), ", ".join(PackedStringArray(profile.channel_ids())) if not profile.is_empty() else "no channels"])
		elif profile != null and block.has("vector"):
			if profile.kind_of(channel) != Schema.ChannelKind.VECTOR2:
				errors.append("%s: channel %s does not accept a vector value." % [label, String(channel)])
		if profile != null and profile.has_channel(channel) and profile.kind_of(channel) == Schema.ChannelKind.POINTER and kind != Schema.ACTION_SET_AXIS:
			errors.append("%s: channel %s is a pointer channel, which is set with set_axis (a pointer object), not %s." % [label, String(channel), String(kind)])
		if block.has("vector"):
			var vector: Variant = block["vector"]
			if not (vector is Array and (vector as Array).size() == 2 and Schema.is_finite_number((vector as Array)[0]) and Schema.is_finite_number((vector as Array)[1])):
				errors.append("%s: vector must be a 2-element finite array." % label)
			elif Vector2(float((vector as Array)[0]), float((vector as Array)[1])).length() > 1.0001:
				errors.append("%s: vector magnitude may not exceed 1.0." % label)
		if profile != null and kind == Schema.ACTION_TAP:
			var tap_channel := StringName(block.get("channel", ""))
			if profile.has_channel(tap_channel) and profile.kind_of(tap_channel) == Schema.ChannelKind.PULSE and block.has("duration_s"):
				errors.append("%s: a pulse channel tap occupies exactly one authoritative tick and takes no duration." % label)

	match kind:
		Schema.ACTION_HOLD, Schema.ACTION_WAIT:
			if not Schema.is_finite_number(block.get("duration_s", null)):
				errors.append("%s: %s requires a finite duration_s." % [label, String(kind)])
			elif float(block["duration_s"]) <= 0.0 or float(block["duration_s"]) > Schema.MAX_DURATION_S:
				errors.append("%s: duration_s must be inside (0, %.0f]." % [label, Schema.MAX_DURATION_S])
		Schema.ACTION_TAP:
			if block.has("duration_s"):
				if not Schema.is_finite_number(block["duration_s"]) or float(block["duration_s"]) <= 0.0 or float(block["duration_s"]) > Schema.MAX_DURATION_S:
					errors.append("%s: tap duration_s must be inside (0, %.0f]." % [label, Schema.MAX_DURATION_S])
		Schema.ACTION_HOLD_UNTIL, Schema.ACTION_WAIT_FOR:
			var condition: Variant = block.get("condition", null)
			if condition is Dictionary:
				errors.append_array(_validate_condition(condition as Dictionary, label))
			else:
				errors.append("%s: %s requires a condition dictionary." % [label, String(kind)])
			# Every event gate is bounded. This is the rule that makes a broken condition a clear
			# failure instead of a scenario that never ends.
			if not Schema.is_finite_number(block.get("timeout_s", null)):
				errors.append("%s: event-gated blocks require a finite timeout_s." % label)
			elif float(block["timeout_s"]) <= 0.0 or float(block["timeout_s"]) > Schema.MAX_GATE_TIMEOUT_S:
				errors.append("%s: timeout_s must be inside (0, %.0f]." % [label, Schema.MAX_GATE_TIMEOUT_S])
			if block.has("on_timeout") and not Schema.ON_TIMEOUT_POLICIES.has(StringName(block["on_timeout"])):
				errors.append("%s: on_timeout must be one of fail/continue." % label)
		Schema.ACTION_SET_AXIS:
			var axis_channel := StringName(block.get("channel", ""))
			var axis_kind: int = profile.kind_of(axis_channel) if profile != null and profile.has_channel(axis_channel) else -1
			var is_pointer := axis_kind == Schema.ChannelKind.POINTER or (axis_kind < 0 and block.has("pointer"))
			if axis_kind >= 0 and axis_kind != Schema.ChannelKind.VECTOR2 and axis_kind != Schema.ChannelKind.POINTER:
				errors.append("%s: set_axis only applies to analog vector and pointer channels." % label)
			if is_pointer:
				if block.has("vector"):
					errors.append("%s: a pointer channel takes a pointer object, not a vector." % label)
				if not block.has("pointer"):
					errors.append("%s: set_axis on a pointer channel requires a pointer object." % label)
				else:
					errors.append_array(GateriPointerValue.authored_errors(block["pointer"], label))
				if runner_version < Schema.POINTER_RUNNER_VERSION:
					errors.append("%s: a pointer block needs runner_version %d or newer, and this scenario says %d." % [label, Schema.POINTER_RUNNER_VERSION, runner_version])
			else:
				if block.has("pointer"):
					errors.append("%s: only a pointer channel takes a pointer object." % label)
				if not block.has("vector"):
					errors.append("%s: set_axis requires a vector." % label)
			if block.has("duration_s"):
				if not Schema.is_finite_number(block["duration_s"]) or float(block["duration_s"]) <= 0.0 or float(block["duration_s"]) > Schema.MAX_DURATION_S:
					errors.append("%s: set_axis duration_s must be inside (0, %.0f]." % [label, Schema.MAX_DURATION_S])
		Schema.ACTION_COMMAND:
			if not Schema.is_identifier(block.get("command", "")):
				errors.append("%s: command requires an identifier command id." % label)
			var params: Variant = block.get("params", {})
			if params is Dictionary:
				for key: Variant in (params as Dictionary).keys():
					if not Schema.is_identifier(key):
						errors.append("%s: command param key %s is not an identifier." % [label, str(key)])
			else:
				errors.append("%s: command params must be a dictionary." % label)
		Schema.ACTION_BOOKMARK:
			if not Schema.is_identifier(block.get("bookmark", "")):
				errors.append("%s: bookmark requires an identifier name." % label)


## A `point`, `click`, `drag` or `scroll` block (`GateriPointerBlocks`): it needs document schema 2 and a pointer channel.
func _validate_pointer_block(block: Dictionary, kind: StringName, label: String, profile: GateriScenarioChannelProfile, errors: PackedStringArray) -> void:
	if schema_version < Schema.POINTER_BLOCKS_SCHEMA_VERSION:
		errors.append("%s: a %s block needs document schema %d or newer, and this scenario says %d; GateriScenarioDocument.migrate() upgrades it." % [
			label, String(kind), Schema.POINTER_BLOCKS_SCHEMA_VERSION, schema_version,
		])
	if runner_version < Schema.POINTER_RUNNER_VERSION:
		errors.append("%s: a %s block needs runner_version %d or newer, and this scenario says %d." % [label, String(kind), Schema.POINTER_RUNNER_VERSION, runner_version])
	var channel := StringName(block.get("channel", ""))
	if not Schema.is_identifier(channel):
		errors.append("%s: %s requires a channel identifier." % [label, String(kind)])
	elif profile != null and not profile.has_channel(channel):
		errors.append("%s: channel %s is not offered by this actor's adapter, which offers %s." % [label, String(channel), ", ".join(PackedStringArray(profile.channel_ids())) if not profile.is_empty() else "no channels"])
	elif profile != null and profile.kind_of(channel) != Schema.ChannelKind.POINTER:
		errors.append("%s: channel %s is not a pointer channel; a %s block drives one." % [label, String(channel), String(kind)])
	errors.append_array(GateriPointerBlocks.errors_of(block, kind, label))


func _validate_condition(condition: Dictionary, label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	var type := StringName(condition.get("type", ""))
	if not Schema.CONDITION_TYPES.has(type):
		errors.append("%s: unsupported condition type %s." % [label, String(type)])
		return errors
	match type:
		Schema.CONDITION_STATE:
			if not Schema.is_observation_path(condition.get("path", "")):
				errors.append("%s: condition path must be a dotted identifier path." % label)
			var op := StringName(condition.get("op", Schema.OP_EQ))
			if not Schema.COMPARISON_OPS.has(op):
				errors.append("%s: condition op %s is unsupported." % [label, String(op)])
			if op not in [Schema.OP_TRUTHY, Schema.OP_FALSY] and not condition.has("value"):
				errors.append("%s: condition requires a value for op %s." % [label, String(op)])
			if condition.has("value"):
				var value: Variant = condition["value"]
				if typeof(value) not in [TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING, TYPE_STRING_NAME]:
					errors.append("%s: condition value must be a scalar." % label)
				elif typeof(value) == TYPE_FLOAT and not is_finite(float(value)):
					errors.append("%s: condition value must be finite." % label)
		Schema.CONDITION_EVENT:
			if not Schema.is_identifier(condition.get("event", "")):
				errors.append("%s: event condition requires an identifier event name." % label)
		Schema.CONDITION_DISPLACEMENT:
			if not Schema.is_finite_number(condition.get("min_m", null)) or float(condition.get("min_m", -1.0)) <= 0.0:
				errors.append("%s: displacement condition requires a positive finite min_m." % label)
		Schema.CONDITION_ELAPSED:
			if not Schema.is_finite_number(condition.get("seconds", null)) or float(condition.get("seconds", -1.0)) <= 0.0:
				errors.append("%s: elapsed condition requires a positive finite seconds." % label)
	return errors


func _block_label(block: Dictionary, actor_id: StringName, index: int) -> String:
	var display := String(block.get("label", ""))
	if display.is_empty():
		display = String(block.get("kind", "block"))
	return "%s block %d (%s)" % [String(actor_id), index, display]


## Converts JSON-friendly arrays to the semantic types the shared validator/hasher understands and
## strips anything the format does not allow. Any non-semantic leaf survives as-is so the semantic
## validator can name it in a readable error rather than crashing here.
static func _semantic(value: Variant) -> Variant:
	match typeof(value):
		TYPE_INT:
			# A document's persistent form is JSON, which has a single number type, so Godot's
			# parser hands every number back as a float. `_canonical` renders the two differently
			# ("1" against "1.000000"), which made `content_hash()` change the instant a document
			# was reloaded from disk. A tape is bound to that hash and the workbench always loads
			# from disk, so every tape recorded against a scenario carrying integer content (the
			# a game's loadout snapshots) was silently orphaned, and the library regenerator kept
			# rewriting those files because their hashes could never match. Hash numbers the way
			# the storage format stores them.
			return float(value)
		TYPE_ARRAY:
			var out: Array = []
			for item: Variant in value as Array:
				out.append(_semantic(item))
			return out
		TYPE_DICTIONARY:
			var out_dict: Dictionary = {}
			for key: Variant in (value as Dictionary).keys():
				out_dict[String(key)] = _semantic((value as Dictionary)[key])
			return out_dict
		TYPE_PACKED_STRING_ARRAY:
			var strings: Array = []
			for item: String in value as PackedStringArray:
				strings.append(item)
			return strings
	return value


static func _string_array(value: Variant) -> Array[String]:
	var result: Array[String] = []
	if value is Array:
		for item: Variant in value as Array:
			if typeof(item) in [TYPE_STRING, TYPE_STRING_NAME]:
				result.append(String(item))
	return result


static func _dictionary_array(value: Variant) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if value is Array:
		for item: Variant in value as Array:
			if item is Dictionary:
				result.append((item as Dictionary).duplicate(true))
	return result


static func _dictionary(value: Variant, fallback: Dictionary) -> Dictionary:
	if value is Dictionary:
		return (value as Dictionary).duplicate(true)
	return fallback.duplicate(true)
