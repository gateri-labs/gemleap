@tool
extends EditorInspectorPlugin
## A "Replay UI target" row at the top of a Control's inspector: set the id a scenario recipe names (a P3 named target), see
## at once whether it is a valid name and whether another control in the edited scene carries it. The id is node metadata
## (`GateriReplayUiTargets.META`), changed through the editor's undo history. It decides nothing about a replay: the
## game's host still answers `ui_target_rect(id)`.

const Targets := preload("res://addons/gateri_replay/editor/model/GateriReplayUiTargets.gd")

var undo_redo: EditorUndoRedoManager


func _can_handle(object: Object) -> bool:
	return object is Control


func _parse_begin(object: Object) -> void:
	var node := object as Control
	var box := VBoxContainer.new()
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "Replay UI target"
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.tooltip_text = "The name a scenario recipe uses to click, drag or scroll this control. Unique in the scene; letters, digits, _ and -."
	var field := LineEdit.new()
	field.text = Targets.id_of(node)
	field.placeholder_text = "none"
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.clear_button_enabled = true
	row.add_child(label)
	row.add_child(field)
	var note := Label.new()
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(row)
	box.add_child(note)
	_show_status(node, note, field.text)
	field.text_submitted.connect(func(text: String) -> void: _commit(node, field, note, text))
	field.focus_exited.connect(func() -> void: _commit(node, field, note, field.text))
	add_custom_control(box)


func _commit(node: Control, field: LineEdit, note: Label, text: String) -> void:
	text = text.strip_edges()
	if not is_instance_valid(node) or text == Targets.id_of(node):
		return
	if not Targets.problem_with(text).is_empty():
		_show_status(node, note, text)
		return
	if undo_redo != null:
		undo_redo.create_action("Set replay UI target", UndoRedo.MERGE_DISABLE, node)
		undo_redo.add_do_method(self, &"_apply", node, text)
		undo_redo.add_undo_method(self, &"_apply", node, Targets.id_of(node))
		undo_redo.commit_action()
	else:
		_apply(node, text)
	field.text = text
	_show_status(node, note, text)


func _apply(node: Control, id: String) -> void:
	if not is_instance_valid(node):
		return
	if id.is_empty():
		node.remove_meta(Targets.META)
	else:
		node.set_meta(Targets.META, id)
	node.notify_property_list_changed()


func _show_status(node: Control, note: Label, id: String) -> void:
	var result := Targets.status(EditorInterface.get_edited_scene_root(), node, id)
	note.text = String(result["text"])
	var theme := EditorInterface.get_editor_theme()
	var colour_name: String = {"ok": "success_color", "warn": "warning_color", "error": "error_color"}[result["level"]]
	note.add_theme_color_override("font_color", theme.get_color(colour_name, "Editor"))
