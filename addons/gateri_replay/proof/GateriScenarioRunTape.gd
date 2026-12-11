class_name GateriScenarioRunTape
extends RefCounted
## The tape a finished recipe run generates: the run's clock segments, external events and observed input in tick order,
## its checkpoints and its outcome, bound to the host's content. It carries its own uuid and, when the run descends from a
## recording, that recording's uuid, so evidence never loses its lineage.


## The generated tape of `runner`'s finished recipe pass of `document` on `host`, whose result is `result`; null
## `source_tape` when the run descends from no recording. Every event a tape refuses is appended to `errors`.
static func generate(runner: GateriScenarioRunner, host: GateriScenarioHost, document: GateriScenarioDocument, result: Dictionary,
		source_tape: GateriScenarioTape, errors: PackedStringArray, viewport_size := Vector2i.ZERO) -> GateriScenarioTape:
	var tape := GateriScenarioTape.create(
		host.content_hash(),
		document.seed_value,
		runner.initial_semantic_state(),
		Engine.physics_ticks_per_second,
		GateriScenarioTape.KIND_GENERATED,
		host.rules_domains(document),
	)
	tape.scenario_uuid = document.uuid
	tape.scenario_content_hash = document.content_hash()
	tape.source_tape_uuid = source_tape.uuid if source_tape != null else ""
	tape.provenance = GateriScenarioViewport.stamp(host.tape_provenance(document), viewport_size if viewport_size != Vector2i.ZERO else host.viewport_size())
	var generated_events: Array[Dictionary] = []
	for segment: Dictionary in (result.get("clock_segments", []) as Array):
		generated_events.append({"tick": int(segment.get("start_tick", 0)), "priority": 0, "kind": "clock", "segment": segment})
	for external_entry: Dictionary in runner.external_trace():
		generated_events.append({"tick": int(external_entry.get("tick", 0)), "priority": 1, "kind": "external", "entry": external_entry})
	for input_entry: Dictionary in runner.input_trace():
		generated_events.append({"tick": int(input_entry.get("tick", 0)), "priority": 2, "kind": "input", "entry": input_entry})
	generated_events.sort_custom(_event_less)
	for generated_event: Dictionary in generated_events:
		var event_errors := PackedStringArray()
		match String(generated_event.get("kind", "")):
			"clock":
				var segment := generated_event.get("segment", {}) as Dictionary
				event_errors = tape.record_clock_segment(int(generated_event.get("tick", 0)), segment)
			"external":
				var external_entry := generated_event.get("entry", {}) as Dictionary
				event_errors = tape.record_external(
					int(external_entry.get("tick", 0)),
					StringName(external_entry.get("event_type", "")),
					external_entry.get("payload", {}) as Dictionary,
				)
			"input":
				var input_entry := generated_event.get("entry", {}) as Dictionary
				event_errors = tape.record_intent_snapshot(
					int(input_entry.get("tick", 0)),
					StringName(input_entry.get("actor_id", "")),
					input_entry.get("intent", {}) as Dictionary,
					int(input_entry.get("gameplay_us", 0)),
					int(input_entry.get("clock_segment", 0)),
					StringName(input_entry.get("source_kind", "generated")),
				)
		if not event_errors.is_empty():
			errors.append("Generated tape event failed closed: %s" % event_errors[0])
	for checkpoint: Dictionary in (result.get("checkpoints", []) as Array):
		tape.record_checkpoint(int(checkpoint.get("tick", 0)), checkpoint.get("state", {}) as Dictionary)
	tape.outcome = {
		"status": result.get("status", ""),
		"ticks": result.get("ticks", 0),
		"gameplay_us": result.get("gameplay_us", 0),
	}
	return tape


## Tick order; at one tick a clock segment, then external events, then input, as the runner applied them.
static func _event_less(left: Dictionary, right: Dictionary) -> bool:
	var left_tick := int(left.get("tick", 0))
	var right_tick := int(right.get("tick", 0))
	if left_tick != right_tick:
		return left_tick < right_tick
	return int(left.get("priority", 0)) < int(right.get("priority", 0))
