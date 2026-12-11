@tool
extends EditorPlugin
## The toolkit's editor shell. It registers the project settings the toolkit reads and adds the Scenarios dock (`editor/`): the
## runner is a node a caller adds, not an autoload (the format notes), and a headless run never loads an editor plugin, so a
## game that needs a value other than the default states it in `project.godot`, where the scripts read it. The dock starts
## nothing until it is asked; the editor folder is loaded here by path and by nothing else, so a build that leaves it out
## (see the start guide's export section) never reads it.

## Setting name -> its editor hint, for the settings whose value is not a plain string. Defaults are the scripts' own.
const _FILE_HINTS := {
	GateriScenarioReplayContract.EXTENSION_SETTING: "*.gd",
	GateriScenarioProof.HOST_SCENE_SETTING: "*.tscn,*.scn",
}

const _EDITOR := "res://addons/gateri_replay/editor/"
const _RERUN_SHORTCUT := "gateri_replay/rerun_last"
const _STOP_SHORTCUT := "gateri_replay/stop"

var _dock: EditorDock
## The dock's model, held beside it because the dock's script is loaded by path and has no class name to type it by.
var _model: RefCounted
var _menu: EditorContextMenuPlugin
var _button: Button
var _inspector: EditorInspectorPlugin
var _root_change_said := false


func _enter_tree() -> void:
	var defaults: Dictionary = {GateriScenarioReplayContract.EXTENSION_SETTING: ""}
	defaults.merge(GateriScenarioStore.SETTINGS)
	defaults.merge(GateriScenarioProof.SETTINGS)
	for setting: String in defaults:
		if not ProjectSettings.has_setting(setting):
			ProjectSettings.set_setting(setting, defaults[setting])
		ProjectSettings.set_initial_value(setting, defaults[setting])
		var info := {"name": setting, "type": TYPE_STRING}
		if _FILE_HINTS.has(setting):
			info["hint"] = PROPERTY_HINT_FILE
			info["hint_string"] = _FILE_HINTS[setting]
		ProjectSettings.add_property_info(info)
	_add_editor_parts()
	ProjectSettings.settings_changed.connect(_warn_when_store_root_changed)


## The store reads its four folders once per editor session (`GateriScenarioStore` keeps them as statics), so a folder changed in
## Project Settings does nothing until the editor restarts. Say so once, in the Output panel, instead of staying silent.
func _warn_when_store_root_changed() -> void:
	if _root_change_said:
		return
	var now := {
		"gateri_replay/store/builtin_root": GateriScenarioStore.BUILTIN_ROOT,
		"gateri_replay/store/project_root": GateriScenarioStore.PROJECT_ROOT,
		"gateri_replay/store/personal_root": GateriScenarioStore.PERSONAL_ROOT,
		"gateri_replay/store/scratch_root": GateriScenarioStore.PROJECT_SCRATCH_ROOT,
	}
	for setting: String in now:
		if String(ProjectSettings.get_setting(setting, GateriScenarioStore.SETTINGS[setting])) != now[setting]:
			_root_change_said = true
			push_warning("Gateri Replay: %s changed. The scenario folders are read when the editor starts, so restart the editor for the new folder to be used." % setting)
			return


func _exit_tree() -> void:
	if ProjectSettings.settings_changed.is_connected(_warn_when_store_root_changed):
		ProjectSettings.settings_changed.disconnect(_warn_when_store_root_changed)
	if _dock != null:
		_model.call("cancel")
		remove_dock(_dock)
		# free(), not queue_free(): remove_dock has already taken it out of the tree. Left in the delete queue, the dock is destroyed
		# at the end of a headless `--export-pack` and the process dies (exit 134, Godot 4.7.2; bisected: add_dock plus queue_free).
		# Engine source (4.7.2-stable): EditorDockManager::remove_dock (editor/docks/editor_dock_manager.cpp) only detaches the dock
		# (_move_dock to null, erase from all_docks); it never frees it, so the dock is ours to free. A scripted node that outlives the
		# GDScript language at exit dies in ~GDScriptInstance (modules/gdscript/gdscript.cpp), which locks that language's mutex.
		# The deciding fact is the bisect above. The same exit-time path is what GdUnit4's folder trips (a script object kept in Engine
		# metadata is freed after the GDScript language: modules/gdscript/register_types.cpp:186 deletes the language, main/main.cpp:5395
		# deletes the engine, and ~GDScriptInstance locks the language's mutex at modules/gdscript/gdscript.cpp:2067).
		_dock.free()
		_dock = null
		_model = null
	if _menu != null:
		remove_context_menu_plugin(_menu)
		_menu = null
	if _button != null:
		remove_control_from_container(CONTAINER_TOOLBAR, _button)
		_button.queue_free()
		_button = null
	if _inspector != null:
		remove_inspector_plugin(_inspector)
		_inspector = null
	# Only Basic's own entries leave; a companion's stay until it is disabled itself. The registry goes once it is empty.
	var slots: RefCounted = load(_EDITOR + "GateriReplayDockSlots.gd").instance()
	var record: GDScript = load(_EDITOR + "GateriReplayRecord.gd")
	slots.unregister(&"toolbar", record.SLOT_ID)
	slots.unregister(&"workbench", record.WORKBENCH_ID)
	if slots.is_empty():
		Engine.remove_meta("gateri_replay_dock_slots")
	var settings := EditorInterface.get_editor_settings()
	for name: String in [_RERUN_SHORTCUT, _STOP_SHORTCUT]:
		if settings.has_shortcut(name):
			settings.remove_shortcut(name)


func _shortcut_input(event: InputEvent) -> void:
	if _dock == null or not event.is_pressed() or event.is_echo():
		return
	var settings := EditorInterface.get_editor_settings()
	if settings.is_shortcut(_RERUN_SHORTCUT, event):
		_model.call("execute", &"rerun_last")
		get_viewport().set_input_as_handled()
	elif settings.is_shortcut(_STOP_SHORTCUT, event):
		_model.call("execute", &"stop")
		get_viewport().set_input_as_handled()


func _add_editor_parts() -> void:
	_register_shortcut(_RERUN_SHORTCUT, KEY_F5)
	_register_shortcut(_STOP_SHORTCUT, KEY_F8)
	_dock = (load(_EDITOR + "GateriReplayDock.gd") as GDScript).new()
	_model = _dock.get("model")
	add_dock(_dock)
	_menu = (load(_EDITOR + "GateriReplayContextMenu.gd") as GDScript).new()
	_menu.dock = _dock
	_menu.model = _model
	add_context_menu_plugin(EditorContextMenuPlugin.CONTEXT_SLOT_FILESYSTEM, _menu)
	var record: GDScript = load(_EDITOR + "GateriReplayRecord.gd")
	var slots: RefCounted = (load(_EDITOR + "GateriReplayDockSlots.gd") as GDScript).call("instance")
	slots.register(&"toolbar", record.SLOT_ID, record.call("entry"))
	slots.register(&"workbench", record.WORKBENCH_ID, record.call("workbench_entry"))
	_inspector = (load(_EDITOR + "GateriReplayUiTargetInspector.gd") as GDScript).new()
	_inspector.undo_redo = get_undo_redo()
	add_inspector_plugin(_inspector)
	_button = Button.new()
	_button.text = "Re-run scenarios"
	_button.flat = true
	_button.tooltip_text = "Run the last Scenarios dock session again"
	_button.pressed.connect(_model.call.bind("execute", &"rerun_last"))
	add_control_to_container(CONTAINER_TOOLBAR, _button)


## Alt+Shift+<key>: GdUnit4 holds Alt+F5 to Alt+F8 and the engine's own run keys are plain F5 to F8, so the shift keeps these free.
func _register_shortcut(name: String, key: Key) -> void:
	var settings := EditorInterface.get_editor_settings()
	if settings.has_shortcut(name):
		return
	var event := InputEventKey.new()
	event.keycode = key
	event.alt_pressed = true
	event.shift_pressed = true
	var shortcut := Shortcut.new()
	shortcut.events = [event]
	settings.add_shortcut(name, shortcut)
	for other: String in settings.get_shortcut_list():
		if other != name and settings.is_shortcut(other, event):
			push_warning("gateri_replay: the shortcut %s collides with %s" % [name, other])
