class_name GateriScenarioProgram
extends RefCounted
## Compiled, runner-ready form of a GateriScenarioDocument.
##
## A program is inert data: it holds compiled blocks, the channel profiles they were checked
## against, and the diagnostics produced while compiling. The runner owns execution.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

var document_uuid := ""
var content_hash := ""
var actor_order: Array[StringName] = []
var blocks_by_actor: Dictionary = {}
var profiles: Dictionary = {}
var errors := PackedStringArray()
var warnings := PackedStringArray()
var max_duration_us := 0
var post_roll_us := 0
var pre_roll_us := 0
var base_physics_ticks := 60
var gameplay_scale := 1.0
var preserve_precision := true
var seed_value := 0


func is_valid() -> bool:
	return errors.is_empty()


func blocks_for(actor_id: StringName) -> Array:
	return blocks_by_actor.get(actor_id, []) as Array


## Nominal planned span for every block, in gameplay microseconds relative to scenario start.
## Gated blocks report their timeout as the planned end and are flagged `gated` so the timeline
## can draw them with an unknown/dashed end until a run resolves them.
func planned_spans() -> Array[Dictionary]:
	var spans: Array[Dictionary] = []
	for actor_id: StringName in actor_order:
		var cursor_us := 0
		for block_variant: Variant in blocks_for(actor_id):
			var block := block_variant as GateriScenarioCompiledBlock
			if block.disabled:
				continue
			var duration := block.nominal_duration_us()
			spans.append({
				"block_id": block.id,
				"actor": String(actor_id),
				"kind": String(block.kind),
				"channel": String(block.channel),
				"label": block.label,
				"start_us": cursor_us,
				"end_us": cursor_us + duration,
				"gated": block.is_gated(),
				"parallel": block.parallel,
				"auto_closed": block.auto_closed,
			})
			if not block.parallel and not block.is_instantaneous():
				cursor_us += duration
	return spans


## Longest nominal track, used for editor display and for sizing the timeline before a run.
func planned_duration_us() -> int:
	var longest := 0
	for span: Dictionary in planned_spans():
		longest = maxi(longest, int(span.get("end_us", 0)))
	return longest + post_roll_us
