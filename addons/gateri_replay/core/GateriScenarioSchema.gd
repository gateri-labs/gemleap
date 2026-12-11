class_name GateriScenarioSchema
extends RefCounted
## Engine-agnostic vocabulary for deterministic gameplay scenarios.
##
## This file deliberately knows nothing about any game class, combat or animation.
## It defines the document/action/channel vocabulary and its validation rules so the same
## authoring, compilation and replay layer can survive a rewrite of the combat systems: a new
## actor only has to publish a channel profile and an adapter.

## Bumped when the on-disk scenario document format changes semantically. 2 adds the `point`, `click`, `drag` and `scroll`
## blocks and the UI targets they name; a schema 1 document is still read, and runs, exactly as it did.
const DOCUMENT_SCHEMA_VERSION := 2
## The document schema a document needs when it holds one of the pointer blocks (`POINTER_BLOCKS`); an older one is refused.
const POINTER_BLOCKS_SCHEMA_VERSION := 2
## Oldest document generation `migrate()` can still upgrade.
const MIN_SUPPORTED_DOCUMENT_VERSION := 1
## Bumped when the compiled/runtime contract changes in a way old documents cannot express. 2 adds the `POINTER` channel kind.
const RUNNER_VERSION := 2
## What a document that uses nothing newer than the first runner says (and the value a document that omits the field
## takes), so a document written before the pointer channel keeps its content hash.
const BASE_RUNNER_VERSION := 1
## The runner version a document needs when one of its blocks sets a pointer channel; an older reader refuses it.
const POINTER_RUNNER_VERSION := 2

## Semantic classes an input channel can belong to. The compiler owns lifecycle per class; the
## adapter owns the projection onto whatever the game's intent structure happens to be.
enum ChannelKind {
	## One authoritative tick of "pressed". Dash, lock, magic, ultimate.
	PULSE,
	## Press edge, sustained held level, explicit release edge. Light, heavy.
	PRESS_HOLD_RELEASE,
	## Press edge plus sustained held level; release is the falling edge of `held`. Guard, jump.
	PRESS_HOLD,
	## Sustained boolean with no edges. Sprint.
	LEVEL,
	## Sustained analog vector that returns to an explicit neutral. Move, look.
	VECTOR2,
	## A pointer: position in the gameplay viewport, held buttons, wheel notches, relative motion. Replayed as real mouse
	## events pushed into the game viewport. Its value is `GateriPointerValue`'s.
	POINTER,
}

const CHANNEL_KIND_NAMES := {
	ChannelKind.PULSE: &"pulse",
	ChannelKind.PRESS_HOLD_RELEASE: &"press_hold_release",
	ChannelKind.PRESS_HOLD: &"press_hold",
	ChannelKind.LEVEL: &"level",
	ChannelKind.VECTOR2: &"vector2",
	ChannelKind.POINTER: &"pointer",
}

## Action block kinds. Deliberately small: this is a recipe vocabulary, not a language.
const ACTION_TAP := &"tap"
const ACTION_HOLD := &"hold"
const ACTION_HOLD_UNTIL := &"hold_until"
const ACTION_DOWN := &"down"
const ACTION_UP := &"up"
## Analog channels have no press/release semantics, so they are *set* rather than pressed. A
## bounded `set_axis` returns to explicit neutral; an open-ended one is replaced by the next
## `set_axis` on the same channel, or auto-closed to neutral at scenario end.
const ACTION_SET_AXIS := &"set_axis"
const ACTION_WAIT := &"wait"
const ACTION_WAIT_FOR := &"wait_for"
const ACTION_COMMAND := &"command"
## The pointer blocks (document schema 2). Each is lowered by the compiler to a run of bounded `set_axis` segments on one
## pointer channel; a block that names a UI target waits one tick first, so the layout it points into has settled.
## `point` puts the cursor somewhere, `click` presses and releases a button there (twice for a double click), `drag` presses
## at one place, sweeps to another and releases, `scroll` turns the wheel there.
const ACTION_POINT := &"point"
const ACTION_CLICK := &"click"
const ACTION_DRAG := &"drag"
const ACTION_SCROLL := &"scroll"
const ACTION_BOOKMARK := &"bookmark"
const ACTION_END := &"end"

const ACTION_KINDS: Array[StringName] = [
	ACTION_TAP, ACTION_HOLD, ACTION_HOLD_UNTIL, ACTION_DOWN, ACTION_UP, ACTION_SET_AXIS,
	ACTION_WAIT, ACTION_WAIT_FOR, ACTION_COMMAND, ACTION_BOOKMARK, ACTION_END,
	ACTION_POINT, ACTION_CLICK, ACTION_DRAG, ACTION_SCROLL,
]

## The blocks that drive a pointer channel and are lowered by the compiler.
const POINTER_BLOCKS: Array[StringName] = [ACTION_POINT, ACTION_CLICK, ACTION_DRAG, ACTION_SCROLL]

## How long a pointer block holds a button, and how long a drag sweeps, when the block says nothing.
const DEFAULT_CLICK_HOLD_S := 0.05
const DEFAULT_DRAG_SWEEP_S := 0.25
## A bounded segment this long lasts exactly one tick: closure is judged before the tick's own time is added to it.
const ONE_TICK_US := 1

## Blocks that open (and may later close) an input channel.
const CHANNEL_OPENING_ACTIONS: Array[StringName] = [ACTION_TAP, ACTION_HOLD, ACTION_HOLD_UNTIL, ACTION_DOWN, ACTION_SET_AXIS]

## A human tap that still has to look like a tap. Below the current charged-heavy threshold and
## above one tick at every supported clock profile.
const DEFAULT_TAP_DURATION_S := 0.10
## The stage a scenario document gets when it names none.
const DEFAULT_STAGE_PRESET := "neutral_studio"
const MAX_DURATION_S := 120.0
## Every event gate is bounded. An unbounded `hold_until` is a document error, not a hang.
const DEFAULT_GATE_TIMEOUT_S := 3.0
const MAX_GATE_TIMEOUT_S := 60.0
## Hard ceiling every scenario carries, so a broken gate cannot run forever.
const DEFAULT_MAX_DURATION_S := 30.0
const MAX_SCENARIO_DURATION_S := 300.0
## Neutral gameplay tail appended after the last block closes, so recovery/blend-out is visible.
const DEFAULT_POST_ROLL_S := 0.60
const DEFAULT_PRE_ROLL_S := 0.35
const MAX_ROLL_S := 5.0

## Timeout policies for event gates.
const ON_TIMEOUT_FAIL := &"fail"
const ON_TIMEOUT_CONTINUE := &"continue"
const ON_TIMEOUT_POLICIES: Array[StringName] = [ON_TIMEOUT_FAIL, ON_TIMEOUT_CONTINUE]

## How a channel span ended. Recorded on observed spans and shown in the editor.
const CLOSURE_GAMEPLAY := &"gameplay_release"
const CLOSURE_AUTO := &"auto_closed"
const CLOSURE_ADMIN := &"admin_closed"

## Condition vocabulary. Everything resolves against an adapter-published observation dictionary,
## so no condition type needs to name a project class.
const CONDITION_STATE := &"state"
const CONDITION_EVENT := &"event"
const CONDITION_DISPLACEMENT := &"displacement"
const CONDITION_ELAPSED := &"elapsed"
const CONDITION_TYPES: Array[StringName] = [CONDITION_STATE, CONDITION_EVENT, CONDITION_DISPLACEMENT, CONDITION_ELAPSED]

const OP_EQ := &"eq"
const OP_NE := &"ne"
const OP_LT := &"lt"
const OP_LTE := &"lte"
const OP_GT := &"gt"
const OP_GTE := &"gte"
const OP_TRUTHY := &"truthy"
const OP_FALSY := &"falsy"
const COMPARISON_OPS: Array[StringName] = [OP_EQ, OP_NE, OP_LT, OP_LTE, OP_GT, OP_GTE, OP_TRUTHY, OP_FALSY]

## Behaviour modes for non-player actors. Exactness decreases down the list.
const BEHAVIOR_INERT := &"inert"
const BEHAVIOR_REACTIVE := &"reactive"
const BEHAVIOR_SCRIPTED := &"scripted"
const BEHAVIOR_AUTONOMOUS := &"autonomous"
const BEHAVIOR_MODES: Array[StringName] = [BEHAVIOR_INERT, BEHAVIOR_REACTIVE, BEHAVIOR_SCRIPTED, BEHAVIOR_AUTONOMOUS]

## Provenance of a scenario document.
const ORIGIN_BUILTIN := &"builtin"
const ORIGIN_PROJECT := &"project"
const ORIGIN_PERSONAL := &"personal"
const ORIGIN_RECORDED := &"recorded"
const ORIGIN_GENERATED := &"generated"
const ORIGINS: Array[StringName] = [ORIGIN_BUILTIN, ORIGIN_PROJECT, ORIGIN_PERSONAL, ORIGIN_RECORDED, ORIGIN_GENERATED]


static func channel_kind_name(kind: int) -> StringName:
	return StringName(CHANNEL_KIND_NAMES.get(kind, &"unknown"))


## Neutral state for one channel. This is the explicit baseline the compiler starts from; it must
## never be inherited from a game-side constructor default (a game's own input class
## still defaults true for historical QA compatibility, which would silently sprint every scenario).
static func neutral_channel_value(kind: int) -> Dictionary:
	match kind:
		ChannelKind.PULSE:
			return {"pulse": false}
		ChannelKind.PRESS_HOLD_RELEASE:
			return {"pressed": false, "held": false, "released": false}
		ChannelKind.PRESS_HOLD:
			return {"pressed": false, "held": false}
		ChannelKind.LEVEL:
			return {"level": false}
		ChannelKind.VECTOR2:
			return {"vector": Vector2.ZERO}
		ChannelKind.POINTER:
			return GateriPointerValue.neutral()
	return {}


static func is_finite_number(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) != TYPE_FLOAT:
		return false
	return is_finite(float(value))


## UUID-shaped identifier. Scenario identity must survive rename/copy, so it is generated once and then carried, never
## derived from the file name. The bytes come from the operating system, not the global `randi()` stream: a game that seeds
## that stream must see the same sequence whether or not the toolkit made an identifier in between.
static func new_uuid() -> String:
	var bytes := Crypto.new().generate_random_bytes(16)
	bytes[6] = (bytes[6] & 0x0f) | 0x40
	bytes[8] = (bytes[8] & 0x3f) | 0x80
	var hex := bytes.hex_encode()
	return "%s-%s-%s-%s-%s" % [hex.substr(0, 8), hex.substr(8, 4), hex.substr(12, 4), hex.substr(16, 4), hex.substr(20, 12)]


static func is_uuid(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING and typeof(value) != TYPE_STRING_NAME:
		return false
	var text := String(value)
	if text.length() != 36:
		return false
	for index in text.length():
		var code := text.unicode_at(index)
		if index in [8, 13, 18, 23]:
			if code != 45:
				return false
			continue
		var digit := code >= 48 and code <= 57
		var lower := code >= 97 and code <= 102
		var upper := code >= 65 and code <= 70
		if not digit and not lower and not upper:
			return false
	return true


## Identifier rule for actor ids, channel ids, tags and command ids. Scenario files are data:
## nothing here may become a path, a script reference or a resource lookup.
## Why `block_id` cannot name the block at `index` of a track, or "" when it can (and it is then recorded in `seen_ids`). A
## block id is the editor's handle on the block and nothing else reads its form (`GateriScenarioDocument.content_hash()` leaves
## it out), so a UUID or an identifier does, unique in its track.
static func block_id_error(block_id: String, block: Dictionary, index: int, seen_ids: Dictionary) -> String:
	if block_id.is_empty():
		return "block has no id; give every block an id unique in its track, such as \"%s\"" % _example_block_id(block, index)
	if not is_uuid(block_id) and not is_identifier(block_id):
		return "block id %s is neither a UUID nor an identifier (letters, digits and underscores, at most 64), such as \"%s\"" % [
			JSON.stringify(block_id), _example_block_id(block, index),
		]
	if seen_ids.has(block_id):
		return "block id %s is used twice in this track; every block id must be unique in its track" % block_id
	seen_ids[block_id] = true
	return ""


## An identifier a message can suggest for a block: its kind, its channel and its position, as in `set_axis_move_0`.
static func _example_block_id(block: Dictionary, index: int) -> String:
	var parts := PackedStringArray()
	for key: String in ["kind", "channel"]:
		if is_identifier(block.get(key, "")):
			parts.append(String(block[key]))
	parts.append(str(index))
	var example := "_".join(parts) if parts.size() > 1 else "block_%d" % index
	return example if is_identifier(example) else "block_%d" % index


static func is_identifier(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING and typeof(value) != TYPE_STRING_NAME:
		return false
	var text := String(value)
	if text.is_empty() or text.length() > 64:
		return false
	for index in text.length():
		var code := text.unicode_at(index)
		var digit := code >= 48 and code <= 57
		var lower := code >= 97 and code <= 122
		var upper := code >= 65 and code <= 90
		var joiner := code == 95 or code == 45
		if not (digit or lower or upper or joiner):
			return false
	return true


## Observation paths are dotted identifier chains such as `combat.phase`. They address the
## adapter's own observation dictionary and can never escape into the filesystem or ClassDB.
static func is_observation_path(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING and typeof(value) != TYPE_STRING_NAME:
		return false
	var text := String(value)
	if text.is_empty() or text.length() > 160:
		return false
	for segment: String in text.split("."):
		if not is_identifier(segment):
			return false
	return true
