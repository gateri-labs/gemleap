extends RefCounted
## The Record toolbar button: opens the workbench as a game run, the way Play Scene opens a scene, so the run has the
## editor's output, error list and stop button. It is a Basic entry in the dock's own `toolbar` slot; the workbench
## picks the host from the project's `gateri_replay/host_scene` setting and records through the same door as the command line.

const SLOT_ID := &"basic_record"
const WORKBENCH_ID := &"basic_workbench"
const WORKBENCH_SCENE := "res://addons/gateri_replay/workbench/GateriWorkbench.tscn"


## The `toolbar` slot entry. `command` is called with the dock's model.
static func workbench_entry() -> Dictionary:
	return {"scene": WORKBENCH_SCENE, "priority": 0}


## The two keys are project settings (`gateri_replay/workbench/key_record` and `key_stop`), so the text names the keys this project
## uses and not the defaults. It is read when the dock is built; a changed setting shows after the plugin is turned off and on.
static func tooltip() -> String:
	var record := int(ProjectSettings.get_setting(GateriWorkbenchCustody.SETTING_KEY_RECORD, KEY_F4))
	var stop := int(ProjectSettings.get_setting(GateriWorkbenchCustody.SETTING_KEY_STOP, KEY_ESCAPE))
	return "Opens the workbench in a game window. Record with %s, stop with %s; the editor keeps F5 to F10." % [OS.get_keycode_string(record), OS.get_keycode_string(stop)]


static func entry() -> Dictionary:
	return {"text": "Record", "tooltip": tooltip(), "command": Callable(load("res://addons/gateri_replay/editor/GateriReplayRecord.gd"), "open_workbench")}


## Saves what is open (the game reads files on disk), then plays the workbench. False when the scene is missing.
static func open_workbench(model: RefCounted = null) -> bool:
	var scene: String = (load("res://addons/gateri_replay/editor/GateriReplayDockSlots.gd") as GDScript).call("instance").workbench_scene()
	if scene.is_empty():
		scene = WORKBENCH_SCENE
	if not ResourceLoader.exists(scene):
		EditorInterface.get_editor_toaster().push_toast("The workbench scene %s is missing." % scene, EditorToaster.SEVERITY_ERROR)
		return false
	if model != null and (model.get("before_session") as Callable).is_valid():
		(model.get("before_session") as Callable).call()
	# The workbench is a tool window with its own minimum size. The editor's embedded game pane is smaller and ignores it, which
	# clips the Library and header, and a plugin cannot tell the editor to play unembedded for one run. So it runs as its own
	# process and window, started from the editor's binary on this project, like the command line's `workbench` verb.
	var pid := OS.create_process(OS.get_executable_path(), ["--path", ProjectSettings.globalize_path("res://"), scene])
	if pid < 0:
		EditorInterface.play_custom_scene(scene)
	return true
