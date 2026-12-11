class_name GateriWorkbenchTimeline
extends Control
## The timeline: planned spans per actor, observed spans over them once a run ends, and the lanes a host declares. It is drawn once
## per data change; the playhead is a child control that only moves, so a tick costs one position write and no redraw, and the
## hit regions are rebuilt when the data changes, never per draw. Lane values are appended per tick into typed arrays and the
## view takes them as they are, without a copy (a run never rebuilds them at its end).
##
## Clicking the ruler asks the transport to seek there (a deterministic reset and fast-forward): seeking is a replay control.
## Re-recording from a tick is a separate, Pro, panel.
##
## Zoom and scroll are views of the same data: Ctrl and the wheel zoom around the pointer, Shift and the wheel (or the scrollbar)
## scroll, and the buttons above zoom around the playhead or fit the whole run. The ruler picks a step that keeps its labels apart.

const RULER_H := 18.0
const LANE_H := 22.0
const LABEL_W := 96.0
const PAD := 6.0
const COLORS: Array[Color] = [Color(0.36, 0.55, 0.85), Color(0.85, 0.62, 0.25), Color(0.5, 0.78, 0.45), Color(0.75, 0.45, 0.8)]

var _wb: GateriWorkbench
var _playhead := ColorRect.new()
var _planned: Array[Dictionary] = []
var _observed: Array[Dictionary] = []
## With a take in hand (a recording, a loaded tape), the upper bar shows the take's own inputs, not the scenario's actions: a 6 s take
## drawn as its 1.5 s plan read as if most of it did nothing. The spans are read a slice of inputs per frame, so a long take never
## costs one frame its whole length (the frame that closes a take has a budget).
var _take: GateriScenarioTape
var _take_spans: Array[Dictionary] = []
var _take_cursor := 0
var _take_open: Dictionary = {}
var _take_done := false
const TAKE_INPUTS_PER_FRAME := 400
var _actors: Array[String] = []
var _duration_us := 1
## Host lane field to the string it reported on each tick (index = tick).
var _lane_values: Dictionary = {}
var _lane_specs: Array[Dictionary] = []
var _regions: Array[Dictionary] = []
var _redraws := 0
## 1 shows the whole run; 2 shows half of it, and so on. `_offset_us` is the gameplay time at the left edge of the lanes.
var _zoom := 1.0
var _offset_us := 0
var _scrollbar: HScrollBar
var _zoom_label: Label
## Ruler steps, from a tenth of a second to ten minutes: the smallest whose labels do not touch is drawn.
const RULER_STEPS_US: Array[int] = [100_000, 200_000, 500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 15_000_000, 30_000_000,
		60_000_000, 120_000_000, 300_000_000, 600_000_000]
## The closest zoom shows half a second across the lanes.
const MIN_VIEW_US := 500_000


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	var tab := _wb.get_node("%TimelineBox") as Control
	get_parent().remove_child(self)
	tab.add_child(self)
	_build_zoom_controls(tab)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	custom_minimum_size = Vector2(0, RULER_H + LANE_H * 2.0)
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	_playhead.color = Color(1.0, 0.85, 0.3, 0.9)
	_playhead.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_playhead.size = Vector2(2.0, 10.0)
	add_child(_playhead)
	_lane_specs.clear()
	if _wb.host != null:
		_lane_specs.assign(_wb.host.workbench_timeline_lanes())
	# A resize keeps the zoom: showing the scrollbar on a zoom resizes the timeline, and resetting there undid every zoom a frame later.
	resized.connect(_on_resized)
	_wb.document_changed.connect(_on_data_changed)
	_wb.runner.tick_advanced.connect(_on_tick)
	_wb.runner.state_changed.connect(_on_state)
	# A take ends by stopping the run, not by finishing it, and a replay or a load changes the tape in hand: each rebuilds the data
	# and the hit regions, so the segments and their tooltips never describe a run that is gone.
	_wb.tape_changed.connect(_rebuild)


## The number of full redraws so far: the contract that a running tick adds none.
func redraw_count() -> int:
	return _redraws


func set_observed(spans: Array) -> void:
	_observed.clear()
	for span: Variant in spans:
		_observed.append(span as Dictionary)
		# A run that went on past the plan widens the timeline, so its bar is never cut at the right edge.
		_duration_us = maxi(_duration_us, int((span as Dictionary).get("end_us", 0)))
	_refresh_zoom_controls()
	queue_redraw()


func clear_observed() -> void:
	_observed.clear()
	_refresh_zoom_controls()
	queue_redraw()


## How many hover segments the last draw built (planned and observed), and the rectangle of one, for a contract to point at.
func segment_count() -> int:
	return _regions.size()


func segment_rect(index: int) -> Rect2:
	return _regions[index]["rect"] as Rect2


func playhead_x() -> float:
	return _playhead.position.x


func _on_data_changed() -> void:
	_zoom = 1.0
	_offset_us = 0
	_rebuild()
	_move_playhead(0)


func _on_resized() -> void:
	_rebuild()


func _build_zoom_controls(tab: Control) -> void:
	var bar := HBoxContainer.new()
	bar.name = "TimelineZoom"
	for entry: Array in [["-", "Zoom out (Ctrl and the mouse wheel over the timeline)", zoom_by.bind(1.0 / 1.5)],
			["+", "Zoom in (Ctrl and the mouse wheel over the timeline)", zoom_by.bind(1.5)],
			["Fit", "Show the whole run", fit]]:
		var button := Button.new()
		button.text = String(entry[0])
		button.tooltip_text = String(entry[1])
		button.flat = true
		button.focus_mode = Control.FOCUS_NONE
		button.pressed.connect(entry[2] as Callable)
		bar.add_child(button)
	_zoom_label = Label.new()
	_zoom_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.55))
	_zoom_label.tooltip_text = "Shift and the mouse wheel scroll the timeline."
	_zoom_label.mouse_filter = Control.MOUSE_FILTER_PASS
	bar.add_child(_zoom_label)
	tab.add_child(bar)
	tab.move_child(bar, get_index())
	_scrollbar = HScrollBar.new()
	_scrollbar.name = "TimelineScroll"
	_scrollbar.visible = false
	_scrollbar.value_changed.connect(func(value: float) -> void: _scroll_to(int(value)))
	tab.add_child(_scrollbar)
	tab.move_child(_scrollbar, get_index() + 1)
	_refresh_zoom_controls()


## Zooms by `factor` around the playhead when it is in view, otherwise around the middle of the view.
func zoom_by(factor: float, anchor_us := -1) -> void:
	if anchor_us < 0:
		var playhead_us := _wb.runner.current_gameplay_us() if _wb.runner != null else 0
		anchor_us = playhead_us if playhead_us >= _offset_us and playhead_us <= _offset_us + view_us() else _offset_us + view_us() / 2
	var anchor_fraction := float(anchor_us - _offset_us) / float(maxi(1, view_us()))
	_zoom = clampf(_zoom * factor, 1.0, maxf(1.0, float(_duration_us) / float(MIN_VIEW_US)))
	_offset_us = int(anchor_us - anchor_fraction * view_us())
	_scroll_to(_offset_us)


func fit() -> void:
	_zoom = 1.0
	_scroll_to(0)


func zoom() -> float:
	return _zoom


## The gameplay time the lanes show from left edge to right edge.
func view_us() -> int:
	return maxi(1, int(float(_duration_us) / _zoom))


func _scroll_to(offset_us: int) -> void:
	_offset_us = clampi(offset_us, 0, maxi(0, _duration_us - view_us()))
	_refresh_zoom_controls()
	queue_redraw()
	_move_playhead(_wb.runner.current_gameplay_us() if _wb.runner != null else 0)


func _refresh_zoom_controls() -> void:
	if _scrollbar == null:
		return
	_scrollbar.visible = _zoom > 1.0001
	_scrollbar.max_value = _duration_us
	_scrollbar.page = view_us()
	_scrollbar.step = maxf(1.0, view_us() / 100.0)
	_scrollbar.set_value_no_signal(_offset_us)
	_zoom_label.visible = _wb.document != null
	# The zoom row only means something with a scenario open.
	_zoom_label.get_parent().visible = _wb.document != null
	var step := 100_000 if _duration_us < 10_000_000 else 1_000_000
	_zoom_label.text = "Showing all %s" % _time_text(_duration_us, _duration_us, step) if _zoom <= 1.0001 \
			else "Showing %s of %s" % [_time_text(view_us(), _duration_us, step), _time_text(_duration_us, _duration_us, step)]
	# Say what the bars are: the take's inputs or the actions, and what the last run did once something ran.
	var upper := "the take's inputs" if _take != null else "the actions"
	if not _observed.is_empty():
		_zoom_label.text += "   ·   upper bar: %s, lower bar: what the last run did" % upper
	elif _take != null:
		_zoom_label.text += "   ·   the bars are the take's inputs"


## Reads the planned spans again and draws them; the playhead stays where it is (a finished run leaves it at its end).
func _rebuild() -> void:
	var take: GateriScenarioTape = _wb.transport.playable_take() if _wb.transport != null else null
	if take != _take:
		_read_take(take)
	_planned.clear()
	_actors.clear()
	_duration_us = 1
	if _wb.program != null and _wb.program.is_valid():
		_planned = _wb.program.planned_spans()
		_duration_us = maxi(1, _wb.program.planned_duration_us())
		for actor_id: StringName in _wb.program.actor_order:
			_actors.append(String(actor_id))
	_duration_us = maxi(_duration_us, _take_duration_us())
	# A take's inputs get a row per actor and channel ("player move", "player jump"), so a jump held while moving is not hidden
	# under the move bar.
	if _take != null and not _take_spans.is_empty():
		_actors.clear()
		for span: Dictionary in _take_spans:
			if not _actors.has(String(span["row"])):
				_actors.append(String(span["row"]))
	custom_minimum_size.y = RULER_H + LANE_H * maxi(2, _actors.size() + _lane_specs.size())
	_scroll_to(_offset_us)


## The take whose inputs the timeline has read in full, or null while it shows the actions (or is still reading).
func shown_take() -> GateriScenarioTape:
	return _take if _take != null and _take_done else null


func take_span_count() -> int:
	return _take_spans.size()


func _read_take(take: GateriScenarioTape) -> void:
	_take = take
	_take_spans.clear()
	_take_open.clear()
	_take_cursor = 0
	_take_done = false
	set_process(false)
	if take == null:
		return
	# Not in the frame that hands the take over: the first read of a fresh tape builds its input index, and the frame that
	# closes a take has its own budget. The reading starts two frames later.
	await get_tree().process_frame
	await get_tree().process_frame
	if _take == take and is_inside_tree():
		set_process(true)


func _process(_delta: float) -> void:
	if _take == null or _wb == null or _wb.runner == null:
		set_process(false)
		return
	# A slice of inputs and at most a millisecond a frame: reading a long take must never cost a frame its budget.
	var started_us := Time.get_ticks_usec()
	var last := mini(_take.input_count(), _take_cursor + TAKE_INPUTS_PER_FRAME)
	while _take_cursor < last and Time.get_ticks_usec() - started_us < 1000:
		var event := _take.input_at(_take_cursor)
		_take_cursor += 1
		# input_at gives the event flat (actor_id, intent, metadata); a raw tape event nests them under payload.
		var payload := event.get("payload", event) as Dictionary
		var actor := String(payload.get("actor_id", ""))
		var at_us := int((payload.get("metadata", {}) as Dictionary).get("gameplay_us", 0))
		var intent := payload.get("intent", {}) as Dictionary
		for channel: Variant in intent:
			_take_value(actor, String(channel), take_value_text(intent[channel]), at_us)
	if _take_cursor < _take.input_count():
		return
	var end_us := _take.gameplay_duration_us()
	for key: String in _take_open.keys():
		var open := _take_open[key] as Dictionary
		_take_value(String(open["actor"]), String(open["channel"]), "", end_us)
	set_process(false)
	_take_done = true
	_rebuild()
	_refresh_zoom_controls()
	queue_redraw()


func _take_value(actor: String, channel: String, text: String, at_us: int) -> void:
	var key := actor + "/" + channel
	var open := _take_open.get(key, {}) as Dictionary
	if String(open.get("text", "")) == text:
		return
	if not open.is_empty():
		var label := "%s %s" % [channel, open["text"]]
		_take_spans.append({"actor": actor, "row": "%s %s" % [actor, channel], "channel": channel, "label": label, "kind": label, "start_us": open["start_us"],
				"end_us": maxi(at_us, int(open["start_us"]) + 1)})
		_take_open.erase(key)
	if not text.is_empty():
		_take_open[key] = {"actor": actor, "channel": channel, "text": text, "start_us": at_us}


## A channel's value in a take as a word, or "" when it is at rest: "right", "up left", "hold", "tap", "on", "0.50".
static func take_value_text(value: Variant) -> String:
	if value is Dictionary:
		var entry := value as Dictionary
		if entry.has("vector"):
			var vector := entry["vector"] as Vector2
			var words := PackedStringArray()
			if vector.y < -0.3:
				words.append("up")
			elif vector.y > 0.3:
				words.append("down")
			if vector.x < -0.3:
				words.append("left")
			elif vector.x > 0.3:
				words.append("right")
			return " ".join(words)
		if bool(entry.get("held", false)):
			return "hold"
		if bool(entry.get("pressed", false)):
			return "tap"
		return ""
	if value is bool:
		return "on" if value else ""
	if value is int or value is float:
		return "" if is_zero_approx(float(value)) else "%.2f" % float(value)
	return ""


## How long the take Play or the running replay plays: a take longer than the actions widens the timeline to its length.
func _take_duration_us() -> int:
	if _wb.transport == null:
		return 0
	var longest := 0
	var take := _wb.transport.playable_take()
	if take != null:
		longest = take.gameplay_duration_us()
	var exact := _wb.transport.exact_tape()
	if exact != null and _wb.runner != null and _wb.runner.mode == GateriScenarioRunner.Mode.EXACT_TAPE:
		longest = maxi(longest, exact.gameplay_duration_us())
	return longest


func _on_state(state: int) -> void:
	if state == GateriScenarioRunner.State.RUNNING and _wb.runner.current_tick() == 0:
		if _take_duration_us() > _duration_us:
			_rebuild()
		_lane_values.clear()
		for spec: Dictionary in _lane_specs:
			_lane_values[String(spec.get("field", ""))] = PackedStringArray()
	elif state != GateriScenarioRunner.State.RUNNING:
		queue_redraw()


func _on_tick(_tick: int, gameplay_us: int) -> void:
	if not _lane_specs.is_empty():
		var sample := _wb.runner.last_telemetry_sample()
		for spec: Dictionary in _lane_specs:
			var field := String(spec.get("field", ""))
			if not _lane_values.has(field):
				_lane_values[field] = PackedStringArray()
			(_lane_values[field] as PackedStringArray).append(lane_value(sample, field))
	_move_playhead(gameplay_us)


## A lane's string for one tick. `field` is a key of the sample, or a path through it with `/` between the steps, which is how an
## actor's state is reached: the sample holds every actor's values under `actors`, so `actors/player/animation` is the player's
## animation. A step that is missing, or a value that is not a plain value, is an empty string, which draws nothing.
static func lane_value(sample: Dictionary, field: String) -> String:
	if sample.has(field):
		return str(sample[field])
	var node: Variant = sample
	for step: String in field.split("/", false):
		if not (node is Dictionary) or not (node as Dictionary).has(step):
			return ""
		node = (node as Dictionary)[step]
	return "" if node is Dictionary or node is Array or node == null else str(node)


## Zoomed in, a run that reaches the right edge pages the view on, so the playhead never leaves it while it plays.
func _move_playhead(gameplay_us: int) -> void:
	var us := clampi(gameplay_us, 0, _duration_us)
	if _zoom > 1.0001 and _wb.runner != null and _wb.runner.state == GateriScenarioRunner.State.RUNNING \
			and (us > _offset_us + view_us() or us < _offset_us):
		_scroll_to(us - view_us() / 10)
		return
	var x := _x_of(us)
	_playhead.position = Vector2(x, 0.0)
	_playhead.size = Vector2(2.0, maxf(10.0, size.y))
	_playhead.visible = _wb.document != null and x >= LABEL_W + PAD - 1.0 and x <= size.x - PAD + 1.0


func _lanes_width() -> float:
	return maxf(1.0, size.x - LABEL_W - PAD * 2.0)


func _x_of(us: int) -> float:
	return LABEL_W + PAD + _lanes_width() * float(us - _offset_us) / float(view_us())


func _us_at(x: float) -> int:
	return _offset_us + int((x - LABEL_W - PAD) / _lanes_width() * float(view_us()))


## A ruler or zoom label: tenths below a whole-second step, seconds below a minute, minutes and seconds past one.
static func _time_text(us: int, duration_us: int, step_us := 1_000_000) -> String:
	if step_us < 1_000_000:
		if duration_us < 60_000_000:
			return "%.1fs" % (us / 1_000_000.0)
		var tenths := int(round(us / 100_000.0))
		return "%d:%02d.%d" % [tenths / 600, (tenths / 10) % 60, tenths % 10]
	var seconds := int(round(us / 1_000_000.0))
	if duration_us < 60_000_000:
		return "%ds" % seconds
	return "%d:%02d" % [seconds / 60, seconds % 60]


func _draw() -> void:
	_redraws += 1
	_regions.clear()
	var font := get_theme_default_font()
	var font_size := get_theme_default_font_size()
	var background := Color(0.09, 0.1, 0.12)
	draw_rect(Rect2(Vector2.ZERO, size), background)
	# Nothing open: an empty panel, not a ruler at 0.0s with a playhead on it.
	if _wb == null or _wb.document == null:
		return
	var widest := font.get_string_size(_time_text(_duration_us, _duration_us, 100_000), HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size - 3).x
	var step_us: int = RULER_STEPS_US[-1]
	for candidate: int in RULER_STEPS_US:
		if _lanes_width() * float(candidate) / float(view_us()) >= widest + 14.0:
			step_us = candidate
			break
	var mark := (_offset_us / step_us) * step_us
	while mark <= mini(_duration_us, _offset_us + view_us()):
		var x := _x_of(mark)
		if x >= LABEL_W + PAD - 0.5:
			draw_line(Vector2(x, RULER_H - 4.0), Vector2(x, size.y), Color(1, 1, 1, 0.08))
			var text := _time_text(mark, _duration_us, step_us)
			# A label that would run past the right edge is left out rather than cut.
			if x + 2.0 + font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size - 3).x <= size.x - PAD:
				draw_string(font, Vector2(x + 2.0, RULER_H - 6.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size - 3)
		mark += step_us
	var row := 0
	for actor: String in _actors:
		var y := RULER_H + LANE_H * row
		for span: Dictionary in (_take_spans if _take != null else _planned):
			if String(span.get("row", span.get("actor", ""))) != actor:
				continue
			_draw_span(span, y, int(span.get("start_us", 0)), int(span.get("end_us", 0)), 2.0, LANE_H * 0.5 - 2.0, false)
		for span: Dictionary in _observed:
			if String(span.get("actor", "")) == actor:
				_draw_span(span, y + LANE_H * 0.5, int(span.get("start_us", 0)), int(span.get("end_us", 0)), 0.0, LANE_H * 0.5 - 2.0, true)
		row += 1
	for spec_index: int in _lane_specs.size():
		var spec := _lane_specs[spec_index]
		var y := RULER_H + LANE_H * row
		_draw_lane(String(spec.get("field", "")), spec.get("color", COLORS[spec_index % COLORS.size()]) as Color, y)
		row += 1
	# The names column stays put while the lanes scroll under it.
	draw_rect(Rect2(0.0, 0.0, LABEL_W + PAD, size.y), background)
	draw_rect(Rect2(size.x - PAD, 0.0, PAD, size.y), background)
	row = 0
	for actor: String in _actors:
		draw_string(font, Vector2(PAD, RULER_H + LANE_H * row + LANE_H - 7.0), actor, HORIZONTAL_ALIGNMENT_LEFT, LABEL_W - PAD, font_size - 1)
		row += 1
	for spec: Dictionary in _lane_specs:
		draw_string(font, Vector2(PAD, RULER_H + LANE_H * row + LANE_H - 7.0), String(spec.get("label", "")), HORIZONTAL_ALIGNMENT_LEFT, LABEL_W - PAD, font_size - 1)
		row += 1


func _draw_span(span: Dictionary, y: float, start_us: int, end_us: int, top: float, height: float, observed: bool) -> void:
	var left := _x_of(start_us)
	var rect := Rect2(left, y + top, maxf(2.0, _x_of(end_us) - left), height)
	var lanes := Rect2(LABEL_W + PAD, 0.0, _lanes_width(), size.y)
	if not rect.intersects(lanes):
		return
	var color := COLORS[absi(String(span.get("channel", span.get("kind", ""))).hash()) % COLORS.size()]
	draw_rect(rect, color if observed else color.darkened(0.35))
	if bool(span.get("gated", false)):
		draw_rect(rect, Color(1, 1, 1, 0.5), false, 1.0)
	_regions.append({"rect": rect.intersection(lanes), "text": segment_text(span, observed), "observed": observed})


## The tooltip of one segment: "Tap jump, 1.50 to 1.60 s (0.10 s), flags: jump". Planned and observed spans read the same way; an observed
## one says so. A gated block's end is its timeout, so it says that instead of a length.
static func segment_text(span: Dictionary, observed := false) -> String:
	var start_us := int(span.get("start_us", 0))
	var end_us := int(span.get("end_us", 0))
	var flags := PackedStringArray()
	for flag: String in ["gated", "parallel", "auto_closed"]:
		if bool(span.get(flag, false)):
			flags.append(flag)
	var kind := String(span.get("kind", ""))
	if not kind.is_empty() and not flags.has(kind) and kind != String(span.get("label", "")):
		flags.insert(0, kind)
	var text := "%s, %.2f to %.2f s (%.2f s)" % [String(span.get("label", kind)), start_us / 1_000_000.0, end_us / 1_000_000.0, (end_us - start_us) / 1_000_000.0]
	if observed:
		text += ", observed"
	return text + (", flags: " + ", ".join(flags) if not flags.is_empty() else "")


func _draw_lane(field: String, color: Color, y: float) -> void:
	var values: PackedStringArray = _lane_values.get(field, PackedStringArray())
	if values.is_empty():
		return
	var tick_us := maxi(1, _wb.runner.current_gameplay_us() / maxi(1, values.size()))
	var run_start := 0
	for index: int in range(1, values.size() + 1):
		if index < values.size() and values[index] == values[run_start]:
			continue
		if not values[run_start].is_empty():
			var left := _x_of(run_start * tick_us)
			draw_rect(Rect2(left, y + 2.0, maxf(1.0, _x_of(index * tick_us) - left), LANE_H - 4.0), color.darkened(0.2))
		run_start = index


func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton and (event as InputEventMouseButton).pressed):
		return
	var button := event as InputEventMouseButton
	var at := button.position
	match button.button_index:
		MOUSE_BUTTON_LEFT:
			if at.x >= LABEL_W + PAD and at.y <= RULER_H:
				_wb.transport.scrub(clampi(_us_at(at.x), 0, _duration_us))
		MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
			# A plain wheel is left to the scroll container, which scrolls the lanes up and down.
			var forward := button.button_index == MOUSE_BUTTON_WHEEL_UP
			if button.ctrl_pressed or button.meta_pressed:
				zoom_by(1.25 if forward else 1.0 / 1.25, clampi(_us_at(at.x), 0, _duration_us) if at.x >= LABEL_W + PAD else -1)
				accept_event()
			elif button.shift_pressed:
				_scroll_to(_offset_us + (-1 if forward else 1) * view_us() / 10)
				accept_event()
		MOUSE_BUTTON_WHEEL_LEFT, MOUSE_BUTTON_WHEEL_RIGHT:
			_scroll_to(_offset_us + (-1 if button.button_index == MOUSE_BUTTON_WHEEL_LEFT else 1) * view_us() / 10)
			accept_event()


func _get_tooltip(at_position: Vector2) -> String:
	for region: Dictionary in _regions:
		if (region["rect"] as Rect2).has_point(at_position):
			return String(region["text"])
	return ""
