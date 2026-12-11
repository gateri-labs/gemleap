class_name GateriWorkbenchHostSeams
extends Node
## The workbench's reads of the host's optional authoring seams: the inspection camera (`workbench_inspect`), the debug overlay
## switches (`workbench_overlays`, `workbench_set_overlay`), and the stage preset and actor template pickers
## (`workbench_stage_presets`, `workbench_actor_templates`). Each control exists only when the host answers its seam, so a host
## that answers none gets no extra control. None of it runs during a take: the pointer belongs to the game then.
##
## Inspection: on a camera the host marks `inspect`, outside a take, drag the game view to orbit, drag with the middle button
## (or shift) to pan, turn the wheel to zoom, double-click to focus. Overlays keep their switch across a rebuilt world. The two
## pickers edit the open document, which is rebuilt and recompiled like any change, and are saved with the library's Save.

const OVERLAY_PREFIX := "Overlay: "

var _wb: GateriWorkbench
var _overlays: Dictionary = {}
var _panel: VBoxContainer
var _stage_picker: OptionButton
var _template_picker: OptionButton
var _add_button: Button
var _templates: Array[Dictionary] = []
var _presets: Array[StringName] = []


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	if _wb.host == null:
		return
	for id: StringName in _wb.host.workbench_overlays():
		_wb.add_panel(&"view_menu", {"id": _overlay_item(id), "label": OVERLAY_PREFIX + String(id), "checkable": true,
				"callable": func(on: bool) -> void: set_overlay(on, id)})
		_overlays[id] = false
	var view := _wb.view_container()
	if view.mouse_filter == Control.MOUSE_FILTER_IGNORE:
		view.mouse_filter = Control.MOUSE_FILTER_STOP
	view.gui_input.connect(_on_view_input)
	_build_panel()
	_wb.document_changed.connect(_on_document_changed)


func _overlay_item(id: StringName) -> StringName:
	return StringName("overlay_" + String(id))


## Switches the overlay `id` on the host and remembers it for the next world.
func set_overlay(on: bool, id: StringName) -> void:
	if not _overlays.has(id):
		return
	_overlays[id] = on
	_wb.set_view_item_checked(_overlay_item(id), on)
	_wb.host.workbench_set_overlay(id, on)


func overlay_is_on(id: StringName) -> bool:
	return bool(_overlays.get(id, false))


## True when a drag on the view moves an inspection camera: the shown camera is one the host marks `inspect`, and no take is live.
func inspecting() -> bool:
	if _wb.host == null or _wb.recording.is_recording() or _wb.recording.is_counting_down():
		return false
	var shown := _wb.transport.current_camera()
	for camera: Dictionary in _wb.host.workbench_cameras():
		if StringName(String(camera.get("id", ""))) == shown:
			return bool(camera.get("inspect", false))
	return false


## One inspection move (`orbit`, `pan`, `zoom` or `focus`) on the host's inspection camera. Returns false when none is shown.
func inspect(op: StringName, amount: Vector2) -> bool:
	if not inspecting():
		return false
	_wb.host.workbench_inspect(op, amount)
	return true


## Gives the open document the stage preset `id` (options kept) and rebuilds the world. Returns false when it cannot.
func set_stage_preset(id: StringName) -> bool:
	if _wb.document == null or not _presets.has(id) or _wb.recording.is_recording():
		return false
	if StringName(String(_wb.document.stage.get("preset", ""))) == id:
		return true
	_wb.document.stage["preset"] = String(id)
	_wb.document.touch_modified()
	_wb.set_document(_wb.document, _wb.document_path)
	_wb.report("Stage preset %s. Save to keep it." % id)
	return true


## Adds the actor template `template_id` to the open document with a fresh actor id, an empty track, and rebuilds the world.
## Returns the new actor's id, or "" when the template is unknown or the document is not editable now.
func add_actor(template_id: StringName) -> String:
	if _wb.document == null or _wb.recording.is_recording():
		return ""
	for template: Dictionary in _templates:
		if StringName(String(template.get("id", ""))) != template_id:
			continue
		var actor_id := add_template_to(_wb.document, template)
		_wb.document.touch_modified()
		_wb.set_document(_wb.document, _wb.document_path)
		_wb.report("Added actor %s. Save to keep it." % actor_id)
		return actor_id
	return ""


## Appends `template.actor` to `document` under a free id (`template.id`, then `_2`, `_3`, ...) with an empty track. Returns the id.
static func add_template_to(document: GateriScenarioDocument, template: Dictionary) -> String:
	var base := String(template.get("id", "actor"))
	var taken: Array[String] = []
	for existing: StringName in document.actor_ids():
		taken.append(String(existing))
	var actor_id := base
	var suffix := 2
	while taken.has(actor_id):
		actor_id = "%s_%d" % [base, suffix]
		suffix += 1
	var actor := (template.get("actor", {}) as Dictionary).duplicate(true)
	actor["id"] = actor_id
	document.actors.append(actor)
	document.tracks.append({"actor": actor_id, "blocks": []})
	return actor_id


func _build_panel() -> void:
	_presets.assign(_wb.host.workbench_stage_presets())
	_templates.assign(_wb.host.workbench_actor_templates())
	if _presets.is_empty() and _templates.is_empty():
		return
	_panel = VBoxContainer.new()
	if not _presets.is_empty():
		_stage_picker = OptionButton.new()
		_stage_picker.tooltip_text = "The stage the open scenario is built on."
		for id: StringName in _presets:
			_stage_picker.add_item("Stage: %s" % id)
		_stage_picker.selected = -1
		_stage_picker.item_selected.connect(func(index: int) -> void: set_stage_preset(_presets[index]))
		_panel.add_child(_stage_picker)
	if not _templates.is_empty():
		var row := HBoxContainer.new()
		_template_picker = OptionButton.new()
		_template_picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		for template: Dictionary in _templates:
			_template_picker.add_item(String(template.get("label", template.get("id", ""))))
			_template_picker.set_item_metadata(_template_picker.item_count - 1, String(template.get("id", "")))
		row.add_child(_template_picker)
		_add_button = Button.new()
		_add_button.text = "Add actor"
		_add_button.pressed.connect(func() -> void: add_actor(StringName(String(_template_picker.get_item_metadata(_template_picker.selected)))))
		row.add_child(_add_button)
		_panel.add_child(row)
	_wb.add_panel(&"left", _panel)
	_refresh_panel()


func _refresh_panel() -> void:
	if _panel == null:
		return
	var editable := _wb.document != null
	if _stage_picker != null:
		_stage_picker.disabled = not editable
		var shown := StringName(String(_wb.document.stage.get("preset", ""))) if editable else &""
		_stage_picker.selected = _presets.find(shown)
	if _add_button != null:
		_add_button.disabled = not editable


func _on_document_changed() -> void:
	# The world was built again, so it starts with every overlay off: switch back on the ones the operator chose.
	for id: StringName in _overlays:
		if bool(_overlays[id]):
			_wb.host.workbench_set_overlay(id, true)
	_refresh_panel()


func _on_view_input(event: InputEvent) -> void:
	if not inspecting():
		return
	if event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_MIDDLE) != 0 or ((motion.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0 and motion.shift_pressed):
			inspect(&"pan", motion.relative)
		elif (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) != 0:
			inspect(&"orbit", motion.relative)
		else:
			return
	elif event is InputEventMouseButton and (event as InputEventMouseButton).pressed:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_WHEEL_UP:
			inspect(&"zoom", Vector2(0.0, -1.0))
		elif button.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			inspect(&"zoom", Vector2(0.0, 1.0))
		elif button.button_index == MOUSE_BUTTON_LEFT and button.double_click:
			inspect(&"focus", Vector2.ZERO)
		else:
			return
	else:
		return
	_wb.view_container().accept_event()
