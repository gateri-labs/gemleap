class_name GateriScenarioCompiler
extends RefCounted
## Turns an authored GateriScenarioDocument into a GateriScenarioProgram.
##
## The compiler owns input lifecycle policy: what a Tap means, when a Hold releases, which
## unmatched Down gets an AUTO-CLOSED release, and which authored blocks would fight over the
## same channel. It never decides gameplay legality — the production controller still does.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")


## `profiles` maps actor id -> GateriScenarioChannelProfile, supplied by whatever adapters will run the
## scenario. Compiling without profiles is allowed for offline document linting; channel identity
## then cannot be checked and is reported as a warning.
static func compile(document: GateriScenarioDocument, profiles: Dictionary = {}) -> GateriScenarioProgram:
	var program := GateriScenarioProgram.new()
	program.document_uuid = document.uuid
	program.content_hash = document.content_hash()
	program.profiles = profiles.duplicate()
	program.max_duration_us = int(round(document.max_duration_s() * 1_000_000.0))
	program.post_roll_us = int(round(document.post_roll_s() * 1_000_000.0))
	program.pre_roll_us = int(round(document.pre_roll_s() * 1_000_000.0))
	program.base_physics_ticks = document.base_physics_ticks()
	program.gameplay_scale = document.gameplay_scale()
	program.preserve_precision = bool(document.clock.get("preserve_precision", true))
	program.seed_value = document.seed_value

	program.errors.append_array(document.validate(profiles))

	for actor_id: StringName in document.actor_ids():
		program.actor_order.append(actor_id)
		var profile: GateriScenarioChannelProfile = profiles.get(actor_id, null)
		if profile == null and not document.blocks_for(actor_id).is_empty():
			program.warnings.append("Actor %s compiled without a channel profile; channel names were not verified." % String(actor_id))
		var compiled := _compile_track(document, actor_id, profile, program)
		program.blocks_by_actor[actor_id] = compiled

	if program.errors.is_empty():
		_verify_bounded(document, program)
	return program


static func _compile_track(
		document: GateriScenarioDocument,
		actor_id: StringName,
		profile: GateriScenarioChannelProfile,
		program: GateriScenarioProgram,
) -> Array:
	var compiled: Array = []
	var raw_blocks := document.blocks_for(actor_id)
	# Channel -> compiled `down` block still waiting for its `up`. This analysis is exact for the
	# down/up form, which is the one that can silently leak a held input into a restart or a loop.
	var open_downs: Dictionary = {}
	for index in raw_blocks.size():
		var raw := raw_blocks[index]
		if Schema.POINTER_BLOCKS.has(StringName(raw.get("kind", ""))):
			# A pointer block is a run of bounded `set_axis` segments; an invalid document lowers none, it is refused anyway.
			if program.errors.is_empty():
				compiled.append_array(_lower_pointer_block(raw, actor_id, index, profile))
			continue
		var block := _compile_block(raw, actor_id, index, profile)
		compiled.append(block)
		if block.disabled:
			continue
		match block.kind:
			Schema.ACTION_DOWN:
				if open_downs.has(block.channel):
					var previous := open_downs[block.channel] as GateriScenarioCompiledBlock
					program.errors.append(
						"%s: Button Down on channel %s conflicts with the still-open %s; a channel accepts one writer per tick."
						% [_label(block), String(block.channel), _label(previous)]
					)
				else:
					open_downs[block.channel] = block
			Schema.ACTION_UP:
				if not open_downs.has(block.channel):
					program.errors.append(
						"%s: Button Up on channel %s has no matching Button Down; an unpaired release cannot be represented."
						% [_label(block), String(block.channel)]
					)
				else:
					open_downs.erase(block.channel)
			Schema.ACTION_SET_AXIS:
				# Analog set is replacement, not a second writer: it supersedes whatever value the
				# channel currently carries, which is exactly how an analog stick behaves.
				pass
			Schema.ACTION_TAP, Schema.ACTION_HOLD, Schema.ACTION_HOLD_UNTIL:
				if open_downs.has(block.channel):
					var holder := open_downs[block.channel] as GateriScenarioCompiledBlock
					program.errors.append(
						"%s: %s on channel %s overlaps the still-open %s; close it with a Button Up first."
						% [_label(block), String(block.kind), String(block.channel), _label(holder)]
					)
			Schema.ACTION_END:
				break
	# An unmatched Down is legal authoring: it means "hold this until the recipe ends". The runner
	# closes it through a real gameplay release edge at normal closure and the editor shows it as
	# AUTO-CLOSED so nobody mistakes it for an intentional sustained input across a loop.
	for channel_variant: Variant in open_downs.keys():
		var block := open_downs[channel_variant] as GateriScenarioCompiledBlock
		if block.terminal_closure == Schema.CLOSURE_ADMIN:
			program.warnings.append(
				"%s: channel %s is a recorded TRUNCATED HOLD and will close administratively without a gameplay release."
				% [_label(block), String(block.channel)]
			)
		else:
			block.auto_closed = true
			program.warnings.append(
				"%s: channel %s stays open to the end of the scenario and will be AUTO-CLOSED with a normal gameplay release."
				% [_label(block), String(block.channel)]
			)
	return compiled


## One authored `point`, `click`, `drag` or `scroll` block as the segments `GateriPointerBlocks.lower()` describes, each a
## bounded `set_axis` on the block's pointer channel. A segment that names a UI target is resolved to pixels by the runner
## when it opens; the segment before it waits one tick, so the layout it points into has settled.
static func _lower_pointer_block(raw: Dictionary, actor_id: StringName, index: int, profile: GateriScenarioChannelProfile) -> Array[GateriScenarioCompiledBlock]:
	var kind := StringName(raw.get("kind", ""))
	var label := String(raw.get("label", ""))
	if label.is_empty():
		label = default_label(raw)
	var segments: Array[GateriScenarioCompiledBlock] = []
	var parts := GateriPointerBlocks.lower(raw, kind)
	for part_index in parts.size():
		var part := parts[part_index]
		var block := GateriScenarioCompiledBlock.new()
		block.id = "%s.%d.%s" % [String(raw.get("id", "")), part_index, String(part["suffix"])]
		block.source_id = String(raw.get("id", ""))
		block.source_kind = kind
		block.actor_id = actor_id
		block.index = index
		block.kind = Schema.ACTION_SET_AXIS
		block.label = "%s: %s" % [label, String(part["suffix"])]
		block.disabled = bool(raw.get("disabled", false))
		block.channel = StringName(raw.get("channel", ""))
		block.channel_kind = profile.kind_of(block.channel) if profile != null and profile.has_channel(block.channel) else -1
		block.duration_us = int(part["duration_us"])
		block.self_closing = true
		block.sweep = bool(part["sweep"])
		block.pointer = (part["pointer"] as Dictionary).duplicate(true)
		var anchor := part["anchor"] as Dictionary
		if not block.sweep and not anchor.is_empty() and String(anchor.get("target", "")).is_empty():
			block.pointer[GateriPointerValue.KEY_POSITION] = GateriPointerValue.snap(anchor["position"] as Vector2)
		elif not anchor.is_empty():
			block.anchor = anchor.duplicate(true)
			block.anchor_to = (part["anchor_to"] as Dictionary).duplicate(true)
		segments.append(block)
	return segments


static func _compile_block(raw: Dictionary, actor_id: StringName, index: int, profile: GateriScenarioChannelProfile) -> GateriScenarioCompiledBlock:
	var block := GateriScenarioCompiledBlock.new()
	block.id = String(raw.get("id", ""))
	block.actor_id = actor_id
	block.index = index
	block.kind = StringName(raw.get("kind", ""))
	block.label = String(raw.get("label", ""))
	if block.label.is_empty():
		block.label = default_label(raw)
	block.disabled = bool(raw.get("disabled", false))
	block.parallel = bool(raw.get("parallel", false))
	block.channel = StringName(raw.get("channel", ""))
	block.channel_kind = profile.kind_of(block.channel) if profile != null and profile.has_channel(block.channel) else -1
	if raw.has("vector"):
		var vector_raw: Variant = raw["vector"]
		if vector_raw is Array and (vector_raw as Array).size() == 2:
			block.vector = Vector2(float((vector_raw as Array)[0]), float((vector_raw as Array)[1]))
	if raw.get("pointer", null) is Dictionary:
		block.pointer = GateriPointerValue.from_authored(raw["pointer"] as Dictionary)
	block.command = StringName(raw.get("command", ""))
	block.params = (raw.get("params", {}) as Dictionary).duplicate(true) if raw.get("params", null) is Dictionary else {}
	block.bookmark = StringName(raw.get("bookmark", ""))
	block.terminal_closure = StringName(raw.get("terminal_closure", ""))
	block.condition = (raw.get("condition", {}) as Dictionary).duplicate(true) if raw.get("condition", null) is Dictionary else {}
	block.on_timeout = StringName(raw.get("on_timeout", Schema.ON_TIMEOUT_FAIL))
	block.timeout_us = int(round(clampf(float(raw.get("timeout_s", Schema.DEFAULT_GATE_TIMEOUT_S)), 0.0, Schema.MAX_GATE_TIMEOUT_S) * 1_000_000.0))

	match block.kind:
		Schema.ACTION_TAP:
			block.self_closing = true
			# A pulse channel's tap is exactly one authoritative tick; a held-capable channel gets a
			# visible, editable default that resembles a human tap and stays below the charged-heavy
			# threshold. Both emit exactly one press edge and exactly one release edge.
			if block.channel_kind == Schema.ChannelKind.PULSE:
				block.single_tick = true
				block.duration_us = 0
			else:
				var default_tap := profile.tap_duration_for(block.channel) if profile != null else Schema.DEFAULT_TAP_DURATION_S
				var seconds := float(raw.get("duration_s", default_tap))
				block.duration_us = int(round(clampf(seconds, 0.0, Schema.MAX_DURATION_S) * 1_000_000.0))
				if block.duration_us <= 0:
					block.single_tick = true
		Schema.ACTION_HOLD:
			block.self_closing = true
			block.duration_us = int(round(clampf(float(raw.get("duration_s", 0.0)), 0.0, Schema.MAX_DURATION_S) * 1_000_000.0))
		Schema.ACTION_HOLD_UNTIL:
			block.self_closing = true
			block.duration_us = -1
		Schema.ACTION_SET_AXIS:
			block.self_closing = raw.has("duration_s")
			block.duration_us = int(round(clampf(float(raw.get("duration_s", 0.0)), 0.0, Schema.MAX_DURATION_S) * 1_000_000.0)) if raw.has("duration_s") else -1
		Schema.ACTION_WAIT:
			block.duration_us = int(round(clampf(float(raw.get("duration_s", 0.0)), 0.0, Schema.MAX_DURATION_S) * 1_000_000.0))
		Schema.ACTION_WAIT_FOR:
			block.duration_us = -1
		_:
			block.duration_us = 0
	return block


static func default_label(raw: Dictionary) -> String:
	var kind := StringName(raw.get("kind", ""))
	var channel := String(raw.get("channel", ""))
	match kind:
		Schema.ACTION_POINT, Schema.ACTION_CLICK, Schema.ACTION_SCROLL:
			return "%s %s" % [String(kind).capitalize(), _where_label(raw, "")]
		Schema.ACTION_DRAG:
			return "Drag %s to %s" % [_where_label(raw, "from_"), _where_label(raw, "to_")]
		Schema.ACTION_TAP:
			return "Tap %s" % channel
		Schema.ACTION_HOLD:
			return "Hold %s %.2fs" % [channel, float(raw.get("duration_s", 0.0))]
		Schema.ACTION_HOLD_UNTIL:
			return "Hold %s until %s" % [channel, String((raw.get("condition", {}) as Dictionary).get("type", "?"))]
		Schema.ACTION_DOWN:
			return "Down %s" % channel
		Schema.ACTION_UP:
			return "Up %s" % channel
		Schema.ACTION_SET_AXIS:
			if raw.has("pointer"):
				var pointer_raw: Variant = raw["pointer"]
				var pointer_position: Variant = (pointer_raw as Dictionary).get("position", null) if pointer_raw is Dictionary else null
				if pointer_position is Array and (pointer_position as Array).size() == 2:
					return "Point %s (%d, %d)" % [channel, int(roundf(float((pointer_position as Array)[0]))), int(roundf(float((pointer_position as Array)[1])))]
				return "Set %s pointer" % channel
			var axis: Variant = raw.get("vector", [0.0, 0.0])
			var pair: Array = axis as Array if axis is Array else [0.0, 0.0]
			return "Set %s (%.2f, %.2f)" % [channel, float(pair[0]), float(pair[1])]
		Schema.ACTION_WAIT:
			return "Wait %.2fs" % float(raw.get("duration_s", 0.0))
		Schema.ACTION_WAIT_FOR:
			return "Wait for %s" % String((raw.get("condition", {}) as Dictionary).get("type", "?"))
		Schema.ACTION_COMMAND:
			return "Command %s" % String(raw.get("command", ""))
		Schema.ACTION_BOOKMARK:
			return "Bookmark %s" % String(raw.get("bookmark", ""))
		Schema.ACTION_END:
			return "End"
	return String(kind)


## Where a pointer block points, for its label: a target's name or a fixed position.
static func _where_label(raw: Dictionary, prefix: String) -> String:
	if raw.has(prefix + "target"):
		return String(raw[prefix + "target"])
	var position: Variant = raw.get(prefix + "position", null)
	if position is Array and (position as Array).size() == 2:
		return "(%d, %d)" % [int(roundf(float((position as Array)[0]))), int(roundf(float((position as Array)[1])))]
	return "?"


## Every scenario terminates. This proves the nominal worst case (all gates timing out) fits the
## document's hard duration limit, so a wrongly authored gate is a validation failure rather than
## a run that has to be killed.
static func _verify_bounded(document: GateriScenarioDocument, program: GateriScenarioProgram) -> void:
	for actor_id: StringName in program.actor_order:
		var nominal_us := 0
		for block_variant: Variant in program.blocks_for(actor_id):
			var block := block_variant as GateriScenarioCompiledBlock
			if block.disabled or block.parallel or block.is_instantaneous():
				continue
			nominal_us += block.nominal_duration_us()
		var budget := program.max_duration_us - program.post_roll_us
		if nominal_us > budget:
			program.errors.append(
				"Actor %s can nominally run %.2f s (every gate timing out) but the scenario limit leaves %.2f s; raise max_duration_s or shorten the track."
				% [String(actor_id), nominal_us / 1_000_000.0, maxf(0.0, budget / 1_000_000.0)]
			)


static func _label(block: GateriScenarioCompiledBlock) -> String:
	return "%s block %d (%s)" % [String(block.actor_id), block.index, block.label]
