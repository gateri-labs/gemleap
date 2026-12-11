class_name GateriPointerValue
extends RefCounted
## The value of a `POINTER` channel for one tick, in the gameplay viewport's logical pixels, and the one place that reads,
## checks and shapes it. The same dictionary is what a recipe authors, what the runner hands the adapter, and what a tape
## stores, so every key and type here is part of the format (docs/FORMATS.md).
##
##     position   Vector2   whole logical pixels; absent means "the cursor stays where it is" (a cursor never teleports home)
##     buttons    int       the held mask (`MOUSE_BUTTON_MASK_*`), left, right, middle and the two side buttons
##     wheel      Vector2   notches this tick (x horizontal, y vertical; positive y is up), whole numbers
##     relative   Vector2   the motion delta this tick, for a captured mouse
##     double     int       the buttons whose press this tick is a double click (a mask)
##     edges      Array     `{"button": int, "pressed": bool}` in order, only when more than one transition fell in one tick
##
## Only `Vector2` and `int` appear, which the replay contract accepts. The tick a transition happens on is the tick the
## value changes; nothing here reads a clock.

const KEY_POSITION := &"position"
const KEY_BUTTONS := &"buttons"
const KEY_WHEEL := &"wheel"
const KEY_RELATIVE := &"relative"
const KEY_DOUBLE := &"double"
const KEY_EDGES := &"edges"

## The held-mask bits a pointer may carry: left, right, middle, the two side buttons.
const VALID_BUTTON_MASK := 391
const MAX_COORDINATE := 16384.0
const MAX_WHEEL_NOTCHES := 64
const MAX_EDGES := 16
## The `MouseButton` indices that can be held, in ascending order, which is the order a mask change is replayed in.
const HELD_BUTTONS: Array[int] = [1, 2, 3, 8, 9]


## What nobody wrote: no button held, no wheel, no motion, and no position (the cursor stays).
static func neutral() -> Dictionary:
	return {
		KEY_BUTTONS: 0,
		KEY_WHEEL: Vector2.ZERO,
		KEY_RELATIVE: Vector2.ZERO,
		KEY_DOUBLE: 0,
		KEY_EDGES: [],
	}


## The mask bit of a `MouseButton` index (`MOUSE_BUTTON_LEFT` is bit 0).
static func mask_of(button_index: int) -> int:
	return 1 << (button_index - 1)


static func snap(position: Vector2) -> Vector2:
	return Vector2(roundf(position.x), roundf(position.y))


## The errors of an authored `pointer` object (the JSON a recipe holds): every key optional, numbers finite and bounded.
static func authored_errors(raw: Variant, label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	if not raw is Dictionary:
		errors.append("%s: pointer must be an object." % label)
		return errors
	var value := raw as Dictionary
	for key: Variant in value.keys():
		if not String(key) in ["position", "buttons", "wheel", "relative", "double", "edges"]:
			errors.append("%s: pointer has no field %s; the fields are position, buttons, wheel, relative, double and edges." % [label, JSON.stringify(String(key))])
	for key: String in ["position", "wheel", "relative"]:
		if value.has(key) and _pair_of(value[key]).is_empty():
			errors.append("%s: pointer %s must be two finite numbers." % [label, key])
	if value.has("position") and not _pair_of(value["position"]).is_empty():
		var position := _pair_of(value["position"])
		if absf(position[0]) > MAX_COORDINATE or absf(position[1]) > MAX_COORDINATE:
			errors.append("%s: pointer position must lie within %d pixels of the origin." % [label, int(MAX_COORDINATE)])
	if value.has("wheel") and not _pair_of(value["wheel"]).is_empty():
		var wheel := _pair_of(value["wheel"])
		if wheel[0] != roundf(wheel[0]) or wheel[1] != roundf(wheel[1]) or absf(wheel[0]) > MAX_WHEEL_NOTCHES or absf(wheel[1]) > MAX_WHEEL_NOTCHES:
			errors.append("%s: pointer wheel counts whole notches, %d at most a tick." % [label, MAX_WHEEL_NOTCHES])
	if value.has("relative") and not _pair_of(value["relative"]).is_empty():
		var relative := _pair_of(value["relative"])
		if absf(relative[0]) > MAX_COORDINATE or absf(relative[1]) > MAX_COORDINATE:
			errors.append("%s: pointer relative motion must lie within %d pixels." % [label, int(MAX_COORDINATE)])
	for key: String in ["buttons", "double"]:
		if value.has(key):
			var mask: Variant = value[key]
			if not _is_integral(mask) or (int(mask) & ~VALID_BUTTON_MASK) != 0 or int(mask) < 0:
				errors.append("%s: pointer %s is a mask of buttons 1 (left), 2 (right), 4 (middle), 128 and 256 (side buttons); %s is not one." % [label, key, JSON.stringify(mask)])
	if value.has("edges"):
		var edges: Variant = value["edges"]
		if not edges is Array or (edges as Array).size() > MAX_EDGES:
			errors.append("%s: pointer edges must be a list of at most %d transitions." % [label, MAX_EDGES])
		else:
			for edge_variant: Variant in edges as Array:
				if not edge_variant is Dictionary or not _is_integral((edge_variant as Dictionary).get("button", null)) \
						or not HELD_BUTTONS.has(int((edge_variant as Dictionary)["button"])) \
						or typeof((edge_variant as Dictionary).get("pressed", null)) != TYPE_BOOL:
					errors.append("%s: each pointer edge is {\"button\": 1, 2, 3, 8 or 9, \"pressed\": true or false}." % label)
					break
	return errors


## The authored `pointer` object as a runtime value: arrays become `Vector2`, numbers become `int`, the position is
## snapped to whole pixels. A key the author left out stays out (a position that is absent leaves the cursor where it is).
static func from_authored(raw: Dictionary) -> Dictionary:
	var value := {}
	if raw.has("position"):
		value[KEY_POSITION] = snap(_vector_of(raw["position"]))
	value[KEY_BUTTONS] = int(raw.get("buttons", 0))
	value[KEY_WHEEL] = _vector_of(raw.get("wheel", [0, 0]))
	value[KEY_RELATIVE] = _vector_of(raw.get("relative", [0, 0]))
	value[KEY_DOUBLE] = int(raw.get("double", 0))
	value[KEY_EDGES] = _edges_of(raw.get("edges", []))
	return value


## The value of a block's `authored` pointer for one tick. On the block's first tick it is the whole value; afterwards the
## cursor stays put and the held mask holds, while wheel notches, relative motion, a double click and the in-tick edges,
## which belong to one tick, are zero. Past its end (`active` false) it is neutral.
static func for_tick(authored: Dictionary, first_tick: bool, active: bool) -> Dictionary:
	if not active:
		return neutral()
	var value := neutral()
	if authored.has(KEY_POSITION):
		value[KEY_POSITION] = authored[KEY_POSITION]
	value[KEY_BUTTONS] = int(authored.get(KEY_BUTTONS, 0))
	if first_tick:
		value[KEY_WHEEL] = authored.get(KEY_WHEEL, Vector2.ZERO)
		value[KEY_RELATIVE] = authored.get(KEY_RELATIVE, Vector2.ZERO)
		value[KEY_DOUBLE] = int(authored.get(KEY_DOUBLE, 0))
		value[KEY_EDGES] = (authored.get(KEY_EDGES, []) as Array).duplicate(true)
	return value


## Any state a tape or a caller hands over, as the one shape the adapter reads: a tape read back from disk may hold a
## number where a vector or an integer was written, and a missing key is the neutral one. Never returns a key `neutral()`
## and `position` do not define.
static func read(raw: Dictionary) -> Dictionary:
	var value := neutral()
	if raw.has(KEY_POSITION):
		value[KEY_POSITION] = snap(_vector_of(raw[KEY_POSITION]))
	value[KEY_BUTTONS] = int(raw.get(KEY_BUTTONS, 0)) & VALID_BUTTON_MASK
	value[KEY_WHEEL] = _vector_of(raw.get(KEY_WHEEL, Vector2.ZERO))
	value[KEY_RELATIVE] = _vector_of(raw.get(KEY_RELATIVE, Vector2.ZERO))
	value[KEY_DOUBLE] = int(raw.get(KEY_DOUBLE, 0)) & VALID_BUTTON_MASK
	value[KEY_EDGES] = _edges_of(raw.get(KEY_EDGES, []))
	return value


static func _pair_of(raw: Variant) -> PackedFloat64Array:
	if not raw is Array or (raw as Array).size() != 2:
		return PackedFloat64Array()
	for item: Variant in raw as Array:
		if typeof(item) != TYPE_INT and typeof(item) != TYPE_FLOAT:
			return PackedFloat64Array()
		if typeof(item) == TYPE_FLOAT and not is_finite(float(item)):
			return PackedFloat64Array()
	return PackedFloat64Array([float((raw as Array)[0]), float((raw as Array)[1])])


static func _vector_of(raw: Variant) -> Vector2:
	match typeof(raw):
		TYPE_VECTOR2:
			return raw as Vector2
		TYPE_ARRAY:
			var pair := raw as Array
			if pair.size() == 2:
				return Vector2(float(pair[0]), float(pair[1]))
	return Vector2.ZERO


static func _edges_of(raw: Variant) -> Array:
	var edges: Array = []
	if raw is Array:
		for edge_variant: Variant in raw as Array:
			if edge_variant is Dictionary:
				var edge := edge_variant as Dictionary
				edges.append({"button": int(edge.get("button", 0)), "pressed": bool(edge.get("pressed", false))})
	return edges


static func _is_integral(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	return typeof(value) == TYPE_FLOAT and is_finite(float(value)) and float(value) == floorf(float(value))
