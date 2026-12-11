class_name GateriScenarioViewport
extends RefCounted
## The size of the gameplay viewport a take was made at, and the one rule for sizing a replay or a recipe run.
##
## A game that reads its viewport (an aim cone from the camera aspect, pointer positions, screen-space layout) gives a different
## result at another size, so the size is part of what a recording is. A take writes it into `provenance.viewport` as `[w, h]`; a
## recipe derived from a take keeps it as the stage option `viewport`. A run sizes its viewport from the tape, else the document,
## else the host's declared `viewport_size()`. Two sources that name different sizes are refused by name, never averaged.

const OPTION := "viewport"
const PROVENANCE_KEY := "viewport"
const MAX_SIDE := 16384


## The size `value` names (`[w, h]` of whole numbers from 1 to `MAX_SIDE`), or `Vector2i.ZERO` when it names none.
static func parse(value: Variant) -> Vector2i:
	if not value is Array or (value as Array).size() != 2:
		return Vector2i.ZERO
	var list := value as Array
	for entry: Variant in list:
		if not entry is int and not (entry is float and is_equal_approx(float(entry), roundf(float(entry)))):
			return Vector2i.ZERO
	var size := Vector2i(int(list[0]), int(list[1]))
	return size if size.x >= 1 and size.y >= 1 and size.x <= MAX_SIDE and size.y <= MAX_SIDE else Vector2i.ZERO


static func of_tape(tape: GateriScenarioTape) -> Vector2i:
	return parse(tape.provenance.get(PROVENANCE_KEY, null)) if tape != null else Vector2i.ZERO


static func of_document(document: GateriScenarioDocument) -> Vector2i:
	return parse(_options(document).get(OPTION, null)) if document != null else Vector2i.ZERO


## Writes `size` into a tape's provenance.
static func stamp(provenance: Dictionary, size: Vector2i) -> Dictionary:
	provenance[PROVENANCE_KEY] = [size.x, size.y]
	return provenance


## Writes `size` into a document as the stage option a recipe run is sized by.
static func set_document_size(document: GateriScenarioDocument, size: Vector2i) -> void:
	var options := _options(document)
	options[OPTION] = [size.x, size.y]
	document.stage["options"] = options


## "" or why `document` and `tape` (either may be null) name a size that cannot be honoured: one that is present and not a
## size, or two that differ.
static func refusal(document: GateriScenarioDocument, tape: GateriScenarioTape) -> String:
	if tape != null and tape.provenance.has(PROVENANCE_KEY) and of_tape(tape) == Vector2i.ZERO:
		return "The tape's viewport %s is not a size ([width, height], 1 to %d)." % [JSON.stringify(tape.provenance[PROVENANCE_KEY]), MAX_SIDE]
	if document != null and _options(document).has(OPTION) and of_document(document) == Vector2i.ZERO:
		return "The scenario's stage option %s %s is not a size ([width, height], 1 to %d)." % [OPTION, JSON.stringify(_options(document)[OPTION]), MAX_SIDE]
	var from_tape := of_tape(tape)
	var from_document := of_document(document)
	if from_tape != Vector2i.ZERO and from_document != Vector2i.ZERO and from_tape != from_document:
		return "The tape was recorded at %dx%d and the scenario is set to %dx%d. Replay it on the size it was recorded at." % [
				from_tape.x, from_tape.y, from_document.x, from_document.y]
	return ""


## The size a run uses: the tape's, else the document's, else `host_size`. Call `refusal()` first.
static func resolve(document: GateriScenarioDocument, tape: GateriScenarioTape, host_size: Vector2i) -> Vector2i:
	var from_tape := of_tape(tape)
	if from_tape != Vector2i.ZERO:
		return from_tape
	var from_document := of_document(document)
	return from_document if from_document != Vector2i.ZERO else host_size


static func _options(document: GateriScenarioDocument) -> Dictionary:
	var options: Variant = document.stage.get("options", {})
	return (options as Dictionary) if options is Dictionary else {}
