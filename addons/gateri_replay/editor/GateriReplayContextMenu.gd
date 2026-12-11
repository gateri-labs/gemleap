@tool
extends EditorContextMenuPlugin
## The FileSystem dock's context menu: "Run scenario" for a scenario file or a folder holding one, "Verify tape" for a tape.

const Discovery := preload("res://addons/gateri_replay/editor/model/GateriReplayDiscovery.gd")

var dock: EditorDock
var model: RefCounted


func _popup_menu(paths: PackedStringArray) -> void:
	if not _scenarios_in(paths).is_empty():
		add_context_menu_item("Run scenario", _run_scenarios)
	if not _tapes_in(paths).is_empty():
		add_context_menu_item("Verify tape", _verify_tapes)


func _run_scenarios(paths: PackedStringArray) -> void:
	_start(model.run_scenarios(_scenarios_in(paths)))


func _verify_tapes(paths: PackedStringArray) -> void:
	_start(model.verify_tapes(_tapes_in(paths)))


func _start(session_id: int) -> void:
	if session_id < 0:
		var said := "A scenario run is already in progress." if model.is_busy() else "The selection holds no scenario or tape to run."
		EditorInterface.get_editor_toaster().push_toast(said, EditorToaster.SEVERITY_WARNING)
		return
	dock.make_visible()


static func _scenarios_in(paths: PackedStringArray) -> PackedStringArray:
	var found := PackedStringArray()
	for path: String in paths:
		if path.ends_with(".scenario.json"):
			found.append(path)
		elif DirAccess.dir_exists_absolute(path):
			for entry: Dictionary in Discovery.scenarios():
				if String(entry["path"]).begins_with(path.trim_suffix("/") + "/"):
					found.append(path)
					break
	return found


static func _tapes_in(paths: PackedStringArray) -> PackedStringArray:
	var found := PackedStringArray()
	for path: String in paths:
		if path.ends_with("tape.json"):
			found.append(path)
	return found
