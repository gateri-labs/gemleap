class_name GateriScenarioRecorder
extends RefCounted
## Records exactly what gameplay consumed, and derives a readable recipe from it.
##
## The recorder never listens to raw `_input` events. It observes the post-policy semantic intent
## at the moment the actor consumes it, after InputMap sampling, deadzone/response shaping,
## hold-versus-toggle accessibility resolution, mouse-look accumulation and queued-versus-physical
## source selection. An event swallowed by the tool's UI never reached gameplay and therefore
## correctly never appears on the tape.
##
## Two artifacts come out of one recording and are kept together:
##  - the exact tape: lossless, the evidence;
##  - the derived recipe: editable, regenerable, and never written back over the tape.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

var tape: GateriScenarioTape
var _adapters: Dictionary = {}
var _recording := false
var _last_channel_state: Dictionary = {}
var _sample_count := 0
## The ordinal of the first input this session recorded: a take that extends a tape starts after the tape's own inputs, which
## `derive_recipe` leaves to the tape.
var _first_input := 0


func sample_count() -> int:
	return _sample_count


func begin(
		adapters: Dictionary,
		content_hash: String,
		session_seed: int,
		initial_state: Dictionary,
		base_physics_ticks: int,
		scenario_uuid: String,
		scenario_content_hash: String,
		provenance: Dictionary,
		content_hashes: Dictionary = {},
) -> GateriScenarioTape:
	_adapters = adapters.duplicate()
	_last_channel_state.clear()
	_sample_count = 0
	_first_input = 0
	tape = GateriScenarioTape.create(content_hash, session_seed, initial_state, base_physics_ticks,
		GateriScenarioTape.KIND_RECORDED, content_hashes)
	# A take is tens of thousands of ticks: the tape keeps them as packed columns, so the take costs bytes a tick and closing it
	# expands nothing (the numbers are in GateriScenarioCompactEvents). The tick-by-tick channel states `derive_recipe` needs are
	# decoded from the tape when it is asked for, not kept beside it.
	tape.scenario_uuid = scenario_uuid
	tape.scenario_content_hash = scenario_content_hash
	tape.provenance = provenance.duplicate(true)
	tape.record_compactly()
	_recording = true
	return tape


## A take that extends `base` (a branch from a checkpoint) records onto it, after the inputs it already holds.
func adopt(base: GateriScenarioTape) -> void:
	tape = base
	_first_input = base.input_count()
	tape.record_compactly()


## Called once per authoritative tick per observed actor, from the actor's consumed-intent seam.
func record(actor_id: StringName, intent_snapshot: Dictionary, tick: int, gameplay_us: int, clock_segment_id: int, source_kind: StringName) -> void:
	if not _recording or tape == null:
		return
	tape.record_intent_snapshot(tick, actor_id, intent_snapshot, gameplay_us, clock_segment_id, source_kind)
	_sample_count += 1
	var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
	if adapter == null:
		return
	_last_channel_state[actor_id] = adapter.decode_intent_snapshot(intent_snapshot)


func record_clock_segment(tick: int, segment: Dictionary) -> PackedStringArray:
	if not _recording or tape == null:
		return PackedStringArray()
	return tape.record_clock_segment(tick, segment)


func record_checkpoint(tick: int, semantic_state: Dictionary) -> void:
	if _recording and tape != null:
		tape.record_checkpoint(tick, semantic_state)


## Stop is administrative. Channels still held keep their exact recorded shape and are marked
## `admin_closed`; the tape gains no release edge. Appending `heavy_released` here would fabricate
## a quick or charged heavy attack that the player never performed.
func stop_administratively(outcome: Dictionary = {}) -> GateriScenarioTape:
	if not _recording or tape == null:
		return tape
	_recording = false
	for actor_variant: Variant in _last_channel_state.keys():
		var actor_id := StringName(actor_variant)
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter == null:
			continue
		var profile := adapter.channel_profile()
		var state: Dictionary = _last_channel_state[actor_id]
		for channel_id: StringName in profile.channel_ids():
			if _channel_is_engaged(profile.kind_of(channel_id), state.get(channel_id, {}) as Dictionary):
				tape.mark_terminal_closure(actor_id, channel_id, Schema.CLOSURE_ADMIN)
	tape.outcome = outcome.duplicate(true)
	for adapter_variant: Variant in _adapters.values():
		(adapter_variant as GateriScenarioActorAdapter).administrative_reset()
	return tape


## Drops observation state without manufacturing a gameplay edge. The owning stage disposes the
## adapters themselves; the recorder only releases its references to them.
func dispose() -> void:
	_recording = false
	_adapters.clear()
	_last_channel_state.clear()
	tape = null


static func _channel_is_engaged(kind: int, value: Dictionary) -> bool:
	match kind:
		Schema.ChannelKind.PRESS_HOLD_RELEASE, Schema.ChannelKind.PRESS_HOLD:
			return bool(value.get("held", false))
		Schema.ChannelKind.LEVEL:
			return bool(value.get("level", false))
		Schema.ChannelKind.VECTOR2:
			# Both ends of a pair held can net to zero; the take still held them.
			return value.has("ends") or not (value.get("vector", Vector2.ZERO) as Vector2).is_zero_approx()
	return false


## Lossless run grouping of the recorded per-tick channel states into an editable track.
##
## Every semantic edge in the tape becomes one block, positioned by an explicit `wait`. Channels
## still engaged at the end become `TRUNCATED HOLD (admin closed)` markers rather than releases,
## so converting one into a normal gameplay release stays an explicit user decision.
func derive_recipe(template: GateriScenarioDocument, include_look := false) -> Dictionary:
	var document := GateriScenarioDocument.from_dictionary(template.to_dictionary())
	document.uuid = Schema.new_uuid()
	document.source_uuid = template.uuid
	document.origin = Schema.ORIGIN_RECORDED
	# Re-recording an already-recorded scenario used to stack the suffix, producing names and file
	# names like "... (recorded) (recorded)". One marker is the fact; repeating it is noise.
	document.name = template.name if template.name.ends_with(" (recorded)") else "%s (recorded)" % template.name
	document.created_utc = Time.get_datetime_string_from_system(true, true)
	document.modified_utc = document.created_utc
	# Packed arrays are value types: accumulate in a local and store once.
	var warnings := PackedStringArray()
	var report := {"actors": {}, "include_look": include_look}
	var rebuilt_tracks: Array[Dictionary] = []
	var samples_by_actor := _samples_by_actor()
	for actor_variant: Variant in samples_by_actor.keys():
		var actor_id := StringName(actor_variant)
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter == null:
			continue
		var derivation := _derive_track(actor_id, adapter, include_look, samples_by_actor[actor_id] as Array)
		rebuilt_tracks.append({"actor": String(actor_id), "blocks": derivation["blocks"]})
		report["actors"][String(actor_id)] = derivation["stats"]
		warnings.append_array(derivation["warnings"] as PackedStringArray)
	for track: Dictionary in document.tracks:
		var actor_id_2 := StringName(track.get("actor", ""))
		if not samples_by_actor.has(actor_id_2):
			rebuilt_tracks.append(track.duplicate(true))
	document.tracks.assign(rebuilt_tracks)
	var span_s := 0.0
	if tape != null:
		span_s = tape.gameplay_duration_us() / 1_000_000.0
	document.limits["max_duration_s"] = clampf(span_s + 4.0, 1.0, Schema.MAX_SCENARIO_DURATION_S)
	if not include_look:
		warnings.append(
			"Camera look was not derived into the recipe; it is high-frequency mouse accumulation. The exact tape retains it."
		)
	report["warnings"] = warnings
	report["document"] = document
	return report


## What each actor consumed, tick by tick, as `{tick, gameplay_us, state}` with the state the adapter decodes from the recorded
## snapshot: read back from the tape, so a take never holds a second copy of its own inputs.
func _samples_by_actor() -> Dictionary:
	var by_actor: Dictionary = {}
	if tape == null:
		return by_actor
	for ordinal in range(_first_input, tape.input_count()):
		var entry := tape.input_at(ordinal)
		var actor_id := StringName(entry.get("actor_id", ""))
		var adapter := _adapters.get(actor_id, null) as GateriScenarioActorAdapter
		if adapter == null:
			continue
		var per_actor: Array = by_actor.get(actor_id, [])
		per_actor.append({
			"tick": int(entry.get("tick", 0)),
			"gameplay_us": int((entry.get("metadata", {}) as Dictionary).get("gameplay_us", 0)),
			"state": adapter.decode_intent_snapshot(entry.get("intent", {}) as Dictionary),
		})
		by_actor[actor_id] = per_actor
	return by_actor


func _derive_track(actor_id: StringName, adapter: GateriScenarioActorAdapter, include_look: bool, samples: Array) -> Dictionary:
	var profile := adapter.channel_profile()
	var warnings := PackedStringArray()
	var edges: Array[Dictionary] = []
	var previous: Dictionary = profile.neutral_state()
	var truncated: Array[String] = []
	for sample_variant: Variant in samples:
		var sample := sample_variant as Dictionary
		var tick := int(sample["tick"])
		var state: Dictionary = sample["state"]
		for channel_id: StringName in profile.channel_ids():
			var kind := profile.kind_of(channel_id)
			if kind == Schema.ChannelKind.VECTOR2 and String(channel_id) == "look" and not include_look:
				continue
			var now: Dictionary = state.get(channel_id, {}) as Dictionary
			var before: Dictionary = previous.get(channel_id, {}) as Dictionary
			match kind:
				Schema.ChannelKind.PULSE:
					if bool(now.get("pulse", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_TAP, "channel": channel_id})
				Schema.ChannelKind.PRESS_HOLD_RELEASE:
					if bool(now.get("pressed", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_DOWN, "channel": channel_id})
					if bool(now.get("released", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_UP, "channel": channel_id})
				Schema.ChannelKind.PRESS_HOLD:
					if bool(now.get("held", false)) and not bool(before.get("held", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_DOWN, "channel": channel_id})
					elif not bool(now.get("held", false)) and bool(before.get("held", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_UP, "channel": channel_id})
				Schema.ChannelKind.LEVEL:
					if bool(now.get("level", false)) and not bool(before.get("level", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_DOWN, "channel": channel_id})
					elif not bool(now.get("level", false)) and bool(before.get("level", false)):
						edges.append({"tick": tick, "kind": Schema.ACTION_UP, "channel": channel_id})
				Schema.ChannelKind.VECTOR2:
					var current_vector := _quantize(now.get("vector", Vector2.ZERO) as Vector2)
					var previous_vector := _quantize(before.get("vector", Vector2.ZERO) as Vector2)
					if not current_vector.is_equal_approx(previous_vector):
						edges.append({"tick": tick, "kind": Schema.ACTION_SET_AXIS, "channel": channel_id, "vector": current_vector})
		previous = state

	var tick_us := _tick_us_for(samples)
	var blocks: Array[Dictionary] = []
	var cursor_tick := 0
	var open_channels: Dictionary = {}
	for edge: Dictionary in edges:
		var edge_tick := int(edge["tick"])
		if edge_tick > cursor_tick:
			blocks.append(_wait_block((edge_tick - cursor_tick) * tick_us / 1_000_000.0))
			cursor_tick = edge_tick
		var kind := StringName(edge["kind"])
		var channel := StringName(edge["channel"])
		match kind:
			Schema.ACTION_TAP:
				blocks.append(_block(Schema.ACTION_TAP, {"channel": String(channel)}))
				cursor_tick += 1
			Schema.ACTION_DOWN:
				var down_block := _block(Schema.ACTION_DOWN, {"channel": String(channel)})
				blocks.append(down_block)
				open_channels[channel] = down_block
			Schema.ACTION_UP:
				blocks.append(_block(Schema.ACTION_UP, {"channel": String(channel)}))
				open_channels.erase(channel)
			Schema.ACTION_SET_AXIS:
				var vector := edge["vector"] as Vector2
				blocks.append(_block(Schema.ACTION_SET_AXIS, {"channel": String(channel), "vector": [vector.x, vector.y]}))
				if vector.is_zero_approx():
					open_channels.erase(channel)
				else:
					open_channels[channel] = true
	for channel_variant: Variant in open_channels.keys():
		truncated.append(String(channel_variant))
		# A held button remembers its down block; a held direction (set_axis) has no block to mark, so the marker below carries it.
		var open_block: Variant = open_channels[channel_variant]
		if open_block is Dictionary:
			(open_block as Dictionary)["terminal_closure"] = String(Schema.CLOSURE_ADMIN)
		warnings.append(
			"%s channel %s was still engaged when recording stopped: it is preserved as TRUNCATED HOLD (admin closed), not as a gameplay release."
			% [String(actor_id), String(channel_variant)]
		)
		# The derived recipe records the truncation explicitly and leaves the endpoint open. The
		# runner's normal end-of-scenario auto-closure will produce a real release only when the
		# user deliberately converts it.
		blocks.append(_truncation_marker(StringName(channel_variant)))
	return {
		"blocks": blocks,
		"warnings": warnings,
		"stats": {
			"ticks": samples.size(),
			"edges": edges.size(),
			"blocks": blocks.size(),
			"truncated_channels": truncated,
		},
	}


## Readable two-decimal axis values that are still legal scenario content.
##
## Snapping the components independently can lengthen the vector: a normalised diagonal
## (0.7071, 0.7071) snaps to (0.71, 0.71), whose length is 1.00409, and `GateriScenarioDocument`
## rejects any `set_axis` above 1.0. That is why saving a recording containing a diagonal
## stick/WASD input failed with "vector magnitude may not exceed 1.0". Rescale rather than
## re-snap, so the direction the operator actually gave is preserved exactly.
static func _quantize(value: Vector2) -> Vector2:
	var snapped_value := Vector2(snappedf(value.x, 0.01), snappedf(value.y, 0.01))
	var length := snapped_value.length()
	if length > 1.0:
		snapped_value /= length
	return snapped_value


static func _tick_us_for(samples: Array) -> int:
	if samples.size() < 2:
		return 16667
	var first := samples[0] as Dictionary
	var second := samples[1] as Dictionary
	var delta := int(second["gameplay_us"]) - int(first["gameplay_us"])
	return delta if delta > 0 else 16667


static func _block(kind: StringName, fields: Dictionary) -> Dictionary:
	var block := {"id": Schema.new_uuid(), "kind": String(kind)}
	for key: Variant in fields.keys():
		block[String(key)] = fields[key]
	return block


static func _wait_block(seconds: float) -> Dictionary:
	return _block(Schema.ACTION_WAIT, {"duration_s": maxf(0.0001, seconds)})


static func _truncation_marker(channel: StringName) -> Dictionary:
	return _block(Schema.ACTION_BOOKMARK, {
		"bookmark": "truncated_hold_%s" % String(channel),
		"label": "TRUNCATED HOLD (admin closed, %s)" % String(channel),
		"note": "Recording stopped while this channel was held. Replace this marker with a Button Up to convert it into a normal gameplay release.",
	})
