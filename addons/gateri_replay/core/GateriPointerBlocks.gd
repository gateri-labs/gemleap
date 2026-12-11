class_name GateriPointerBlocks
extends RefCounted
## The `point`, `click`, `drag` and `scroll` blocks (document schema 2): what a document may say, and what the compiler
## lowers each block to. A block is a recipe, not a trace: it names *where* (a UI target a host answers for, or a fixed
## position) and the runner resolves that to pixels when the block runs, so a recipe survives a layout change while the
## generated tape, which stores the resolved pixels, does not (docs/design/POINTER_AND_UI_INPUT.md).
##
## Where a block points, in the viewport's logical pixels, is one of:
##
##     "target": "play_button", "offset": [0, 4]       the centre of the host's rect for that name, moved by the offset
##     "position": [160, 90]                           a fixed position
##
## `drag` says the same for its two ends with `from_` and `to_` in front of each key (`from_target`, `to_position`, ...).
## A name is an identifier, never a node path: a document holds no path into a scene. The host answers
## `GateriScenarioHost.ui_target_rect(name)`.
##
##     point   {target|position, offset?, duration_s?}      the cursor goes there and stays `duration_s` (default one tick)
##     click   {target|position, offset?, button?, count?, hold_s?}   press and release; count 2 is a double click
##     drag    {from_*, to_*, button?, duration_s?, hold_s?}  press at `from`, sweep to `to` in `duration_s`, wait `hold_s`, release
##     scroll  {target|position, offset?, wheel: [h, v]}     notches this one tick (positive v is up)
##
## Every block goes on a pointer channel (`"channel"`), is sequential (never `parallel`), and a block that names a target
## waits one tick before it acts: a control a block before it built this tick has no layout until the next frame (E7).

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")
const Value := preload("res://addons/gateri_replay/core/GateriPointerValue.gd")

const SUFFIX_SETTLE := "settle"
const SUFFIX_PRESS := "press"
const SUFFIX_SWEEP := "sweep"
const SUFFIX_DWELL := "dwell"
const SUFFIX_RELEASE := "release"
const SUFFIX_MOVE := "move"
const SUFFIX_WHEEL := "wheel"

const MAX_CLICK_COUNT := 2
## Whole notches a scroll block may turn in its tick; the value's own limit.
const MAX_NOTCHES := 64


## The problems of one block of a pointer kind, "" when none; `label` heads each message.
static func errors_of(block: Dictionary, kind: StringName, label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	if bool(block.get("parallel", false)):
		errors.append("%s: a %s block is sequential; it cannot be parallel, because it holds the cursor for its ticks." % [label, String(kind)])
	for key: String in ["vector", "pointer"]:
		if block.has(key):
			errors.append("%s: a %s block takes no %s; set_axis takes a pointer object." % [label, String(kind), key])
	if kind == Schema.ACTION_DRAG:
		errors.append_array(_anchor_errors(block, "from_", label))
		errors.append_array(_anchor_errors(block, "to_", label))
		errors.append_array(_positive_seconds(block, "duration_s", label))
		errors.append_array(_positive_seconds(block, "hold_s", label))
	else:
		errors.append_array(_anchor_errors(block, "", label))
	if kind in [Schema.ACTION_CLICK, Schema.ACTION_DRAG]:
		if block.has("button"):
			var button: Variant = block["button"]
			if not (typeof(button) == TYPE_INT or typeof(button) == TYPE_FLOAT) or float(button) != floorf(float(button)) \
					or not Value.HELD_BUTTONS.has(int(button)):
				errors.append("%s: button is 1 (left), 2 (right), 3 (middle), 8 or 9 (side buttons); %s is not one." % [label, JSON.stringify(button)])
	if kind == Schema.ACTION_CLICK:
		errors.append_array(_positive_seconds(block, "hold_s", label))
		if block.has("count"):
			var count: Variant = block["count"]
			if not (typeof(count) == TYPE_INT or typeof(count) == TYPE_FLOAT) or float(count) != floorf(float(count)) \
					or int(count) < 1 or int(count) > MAX_CLICK_COUNT:
				errors.append("%s: count is 1 (a click) or 2 (a double click); %s is not one." % [label, JSON.stringify(count)])
	if kind == Schema.ACTION_POINT:
		errors.append_array(_positive_seconds(block, "duration_s", label))
	if kind == Schema.ACTION_SCROLL:
		var pair := _pair(block.get("wheel", null))
		if pair.is_empty():
			errors.append("%s: scroll needs wheel, two whole numbers of notches such as [0, -3]." % label)
		else:
			if pair[0] != roundf(pair[0]) or pair[1] != roundf(pair[1]) or absf(pair[0]) > MAX_NOTCHES or absf(pair[1]) > MAX_NOTCHES:
				errors.append("%s: wheel counts whole notches, %d at most." % [label, MAX_NOTCHES])
			elif pair[0] == 0.0 and pair[1] == 0.0:
				errors.append("%s: a scroll of no notches does nothing." % label)
	elif block.has("wheel"):
		errors.append("%s: only a scroll block takes wheel." % label)
	return errors


## The segments a block lowers to, in order: each a bounded `set_axis` the runner runs on one tick or more.
## `{"suffix": String, "pointer": Dictionary (a `GateriPointerValue` without its position), "anchor": Dictionary or {},
## "anchor_to": Dictionary or {} (a sweep's far end), "sweep": bool, "duration_us": int}`.
## An anchor is `{"target": StringName ("" for a fixed position), "offset": Vector2, "position": Vector2}`.
static func lower(raw: Dictionary, kind: StringName) -> Array[Dictionary]:
	var segments: Array[Dictionary] = []
	var button := int(raw.get("button", 1))
	var mask := Value.mask_of(button)
	if kind == Schema.ACTION_DRAG:
		var from := _anchor(raw, "from_")
		var to := _anchor(raw, "to_")
		if _has_target(from) or _has_target(to):
			segments.append(_settle())
		segments.append(_segment(SUFFIX_PRESS, {"buttons": mask}, from, {}, false, Schema.ONE_TICK_US))
		segments.append(_segment(SUFFIX_SWEEP, {"buttons": mask}, from, to, true, _seconds_us(raw.get("duration_s", Schema.DEFAULT_DRAG_SWEEP_S))))
		if raw.has("hold_s"):
			segments.append(_segment(SUFFIX_DWELL, {"buttons": mask}, to, {}, false, _seconds_us(raw["hold_s"])))
		segments.append(_segment(SUFFIX_RELEASE, {}, to, {}, false, Schema.ONE_TICK_US))
		return segments
	var anchor := _anchor(raw, "")
	if _has_target(anchor):
		segments.append(_settle())
	match kind:
		Schema.ACTION_POINT:
			var stay: Variant = raw.get("duration_s", null)
			segments.append(_segment(SUFFIX_MOVE, {}, anchor, {}, false, _seconds_us(stay) if stay != null else Schema.ONE_TICK_US))
		Schema.ACTION_CLICK:
			for index in int(raw.get("count", 1)):
				segments.append(_segment(SUFFIX_PRESS, {"buttons": mask, "double": mask if index > 0 else 0}, anchor, {}, false,
						_seconds_us(raw.get("hold_s", Schema.DEFAULT_CLICK_HOLD_S))))
				segments.append(_segment(SUFFIX_RELEASE, {}, anchor, {}, false, Schema.ONE_TICK_US))
		Schema.ACTION_SCROLL:
			segments.append(_segment(SUFFIX_WHEEL, {"wheel": raw.get("wheel", [0, 0])}, anchor, {}, false, Schema.ONE_TICK_US))
	return segments


## Where `anchor` is, in viewport pixels, resolved through `rect_of` (a Callable from a target name to a `Rect2`). A fixed
## position needs no host. With `bounds` (the game viewport's logical rect) a position outside it is an error: a click there
## reaches no control and would pass as a run that did nothing. Returns `{"ok": bool, "position": Vector2, "error": String}`.
static func resolve(anchor: Dictionary, rect_of: Callable, bounds := Rect2()) -> Dictionary:
	if not _has_target(anchor):
		return _inside(Value.snap(anchor.get("position", Vector2.ZERO) as Vector2), "A fixed pointer position", bounds)
	var target := StringName(anchor["target"])
	if not rect_of.is_valid():
		return {"ok": false, "position": Vector2.ZERO, "error": "UI target %s: the host answers no ui_target_rect(); override it on the host scene's root." % String(target)}
	var rect: Rect2 = rect_of.call(target)
	if not rect.has_area():
		return {"ok": false, "position": Vector2.ZERO, "error": "UI target %s: the host gave no rect for it (not built yet, hidden, or a name the host does not know); ui_target_rect() answers a Rect2 with an area" % String(target)}
	return _inside(Value.snap(rect.get_center() + (anchor.get("offset", Vector2.ZERO) as Vector2)), "UI target %s" % String(target), bounds)


static func _inside(position: Vector2, what: String, bounds: Rect2) -> Dictionary:
	if bounds.has_area() and not bounds.has_point(position):
		return {"ok": false, "position": Vector2.ZERO, "error": "%s resolves to (%d, %d), outside the %dx%d game viewport, so the click would reach nothing; ui_target_rect() answers the control's rect in the game viewport's pixels" % [what, position.x, position.y, bounds.size.x, bounds.size.y]}
	return {"ok": true, "position": position, "error": ""}


static func _settle() -> Dictionary:
	return _segment(SUFFIX_SETTLE, {}, {}, {}, false, Schema.ONE_TICK_US)


static func _segment(suffix: String, pointer: Dictionary, anchor: Dictionary, anchor_to: Dictionary, sweep: bool, duration_us: int) -> Dictionary:
	return {
		"suffix": suffix,
		"pointer": Value.from_authored(pointer),
		"anchor": anchor,
		"anchor_to": anchor_to,
		"sweep": sweep,
		"duration_us": maxi(Schema.ONE_TICK_US, duration_us),
	}


static func _has_target(anchor: Dictionary) -> bool:
	return not anchor.is_empty() and String(anchor.get("target", "")) != ""


static func _seconds_us(seconds: Variant) -> int:
	return int(round(clampf(float(seconds), 0.0, Schema.MAX_DURATION_S) * 1_000_000.0))


static func _anchor(raw: Dictionary, prefix: String) -> Dictionary:
	var target := String(raw.get(prefix + "target", ""))
	var offset := _vector(raw.get(prefix + "offset", [0, 0]))
	return {
		"target": target,
		"offset": offset,
		"position": _vector(raw.get(prefix + "position", [0, 0])),
	}


static func _anchor_errors(block: Dictionary, prefix: String, label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	var has_target := block.has(prefix + "target")
	var has_position := block.has(prefix + "position")
	if has_target == has_position:
		errors.append("%s: say where with %starget (a UI target name) or %sposition ([x, y]), one of them." % [label, prefix, prefix])
		return errors
	if has_target and not Schema.is_identifier(block[prefix + "target"]):
		errors.append("%s: %starget %s is not an identifier (letters, digits, underscore and hyphen, at most 64); a document names a target, never a node path." % [label, prefix, JSON.stringify(block[prefix + "target"])])
	if has_position:
		var position := _pair(block[prefix + "position"])
		if position.is_empty():
			errors.append("%s: %sposition must be two finite numbers." % [label, prefix])
		elif absf(position[0]) > Value.MAX_COORDINATE or absf(position[1]) > Value.MAX_COORDINATE:
			errors.append("%s: %sposition must lie within %d pixels of the origin." % [label, prefix, int(Value.MAX_COORDINATE)])
	if block.has(prefix + "offset"):
		var offset := _pair(block[prefix + "offset"])
		if has_position:
			errors.append("%s: %soffset moves a target's centre; a fixed position needs none." % [label, prefix])
		elif offset.is_empty() or absf(offset[0]) > Value.MAX_COORDINATE or absf(offset[1]) > Value.MAX_COORDINATE:
			errors.append("%s: %soffset must be two finite numbers within %d pixels." % [label, prefix, int(Value.MAX_COORDINATE)])
	return errors


static func _positive_seconds(block: Dictionary, key: String, label: String) -> PackedStringArray:
	var errors := PackedStringArray()
	if block.has(key) and (not Schema.is_finite_number(block[key]) or float(block[key]) <= 0.0 or float(block[key]) > Schema.MAX_DURATION_S):
		errors.append("%s: %s must be inside (0, %.0f]." % [label, key, Schema.MAX_DURATION_S])
	return errors


static func _vector(raw: Variant) -> Vector2:
	var pair := _pair(raw)
	return Vector2(pair[0], pair[1]) if not pair.is_empty() else Vector2.ZERO


static func _pair(raw: Variant) -> PackedFloat64Array:
	if not raw is Array or (raw as Array).size() != 2:
		return PackedFloat64Array()
	for item: Variant in raw as Array:
		if not Schema.is_finite_number(item):
			return PackedFloat64Array()
	return PackedFloat64Array([float((raw as Array)[0]), float((raw as Array)[1])])
