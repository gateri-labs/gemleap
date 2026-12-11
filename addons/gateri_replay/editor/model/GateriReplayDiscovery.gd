extends RefCounted
## What the dock lists: the scenarios under the store's roots, the tapes beside them, and the tapes of earlier dock runs. Static
## and read-only; a scenario that does not parse is listed with its error, never hidden.

const RUN_LIMIT := 30


## The store's roots as project settings, in its listing order: `[[setting, origin]]`.
const ROOTS := [["gateri_replay/store/builtin_root", "builtin"], ["gateri_replay/store/project_root", "project"],
		["gateri_replay/store/personal_root", "personal"]]


## `[{path, origin, label, error}]`: every scenario file under the store's roots, in the store's listing order (builtin, project,
## personal; a root's files by path text). The roots are read from the project settings here, not from `GateriScenarioStore`'s
## static variables: a script without `@tool` does not run its static initialisers in the editor, so inside the editor those
## are empty. A file that does not parse is listed with its error.
static func scenarios() -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var roots: Array[String] = []
	for pair: Array in ROOTS:
		roots.append(String(ProjectSettings.get_setting(pair[0], GateriScenarioStore.SETTINGS[pair[0]])).trim_suffix("/"))
	for at: int in ROOTS.size():
		var files := PackedStringArray()
		_scan(roots[at], roots, files)
		files.sort()
		for path: String in files:
			found.append(_describe(path, String(ROOTS[at][1])))
	return found


static func _scan(directory: String, roots: Array[String], files: PackedStringArray) -> void:
	if not DirAccess.dir_exists_absolute(directory):
		return
	for name: String in DirAccess.get_files_at(directory):
		if name.ends_with(".%s" % GateriScenarioStore.FILE_EXTENSION):
			files.append("%s/%s" % [directory, name])
	for name: String in DirAccess.get_directories_at(directory):
		var child := "%s/%s" % [directory, name]
		# Dot-directories hold recovery drafts; another declared root nested here is listed once, under its own origin.
		if not name.begins_with(".") and not roots.has(child):
			_scan(child, roots, files)


static func _describe(path: String, origin: String) -> Dictionary:
	var entry := {"path": path, "origin": origin, "label": path.get_file().trim_suffix(".scenario.json"), "error": ""}
	var read := GateriJsonText.parse(FileAccess.get_file_as_string(path))
	var parsed: Variant = read["value"]
	if not parsed is Dictionary:
		entry["error"] = "not a JSON object" if String(read["error"]).is_empty() else "not JSON: %s" % read["error"]
		return entry
	entry["label"] = String((parsed as Dictionary).get("name", entry["label"]))
	var errors := GateriScenarioDocument.from_dictionary(parsed as Dictionary).validate()
	if not errors.is_empty():
		entry["error"] = errors[0]
	return entry


## `[{path, origin, label}]`: a tape named `<slug>.tape.json` beside a scenario, then the newest tapes under `runs_root`
## (`<runs_root>/<session>/<n>-<slug>/tape.json`), sorted by path text so the order never depends on the file system.
static func tapes(scenario_rows: Array[Dictionary], runs_root: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for row: Dictionary in scenario_rows:
		var path := String(row["path"])
		var beside := path.get_base_dir().path_join("%s.tape.json" % path.get_file().trim_suffix(".scenario.json"))
		if FileAccess.file_exists(beside):
			found.append({"path": beside, "origin": String(row["origin"]), "label": beside.get_file()})
	var runs: Array[Dictionary] = []
	for session: String in _sorted_directories(runs_root):
		for job: String in _sorted_directories(runs_root.path_join(session)):
			var tape := runs_root.path_join(session).path_join(job).path_join("tape.json")
			if FileAccess.file_exists(tape):
				runs.append({"path": tape, "origin": "run", "label": "%s/%s" % [session, job]})
	runs.reverse()
	found.append_array(runs.slice(0, RUN_LIMIT))
	return found


static func _sorted_directories(path: String) -> PackedStringArray:
	var names := PackedStringArray()
	if not DirAccess.dir_exists_absolute(path):
		return names
	for name: String in DirAccess.get_directories_at(path):
		if not name.begins_with("."):
			names.append(name)
	names.sort()
	return names
