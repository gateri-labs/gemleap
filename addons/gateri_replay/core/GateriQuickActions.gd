class_name GateriQuickActions
extends RefCounted
## Quick actions as a JSON file a person edits by hand: the buttons an editing panel offers for adding a step to a scenario.
## The file is the user-facing surface; each entry becomes a plain `Dictionary` (`label`, `hint`, `block`), which is what
## `GateriScenarioHost.workbench_quick_actions()` returns.
##
##     {
##       "actions": [
##         {"label": "Jump", "hint": "Press jump for a tenth of a second", "block": {"kind": "press", "channel": "jump", "duration_s": 0.1}}
##       ]
##     }
##
## With no file, a host's default list is generated from the actor's own channels and commands (`generated`), so a bare host
## still has a palette and "Save quick actions as JSON" writes it out as the starting file; once the file exists it replaces the list.
##
## `label` is required text; `hint` is optional text; `block` is required and is copied into the timeline as written, so it holds
## whatever your scenario documents hold for a block (the scenario format is in docs/FORMATS.md). Loading is fail-closed: a
## file with one bad entry loads nothing, and the error names the line where that entry starts. Nothing here reads the game.

const DEFAULT_PATH := "res://gateri_replay/quick_actions.json"
const ENTRY_KEYS: PackedStringArray = ["label", "hint", "block"]


## `{actions: Array[Dictionary], errors: PackedStringArray}`. A missing file is not an error (it holds no actions); an
## unreadable or invalid one holds the errors and no actions.
static func load_file(path: String = DEFAULT_PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"actions": [] as Array[Dictionary], "errors": PackedStringArray()}
	return parse(FileAccess.get_file_as_string(path), path)


static func parse(text: String, source := "quick actions") -> Dictionary:
	var actions: Array[Dictionary] = []
	var errors := PackedStringArray()
	var json := JSON.new()
	if json.parse(text) != OK:
		errors.append("%s line %d: not valid JSON (%s)." % [source, json.get_error_line(), json.get_error_message()])
		return {"actions": actions, "errors": errors}
	var root: Variant = json.data
	if not root is Dictionary or not (root as Dictionary).get("actions", null) is Array:
		errors.append("%s line 1: the file must be an object with an \"actions\" array." % source)
		return {"actions": actions, "errors": errors}
	var lines := _entry_lines(text)
	var entries := (root as Dictionary)["actions"] as Array
	for index in entries.size():
		var line: int = lines[index] if index < lines.size() else 1
		var problem := _entry_problem(entries[index])
		if not problem.is_empty():
			errors.append("%s line %d: entry %d %s" % [source, line, index + 1, problem])
	if not errors.is_empty():
		return {"actions": actions, "errors": errors}
	for entry: Dictionary in entries:
		actions.append({"label": String(entry["label"]), "hint": String(entry.get("hint", "")), "block": (entry["block"] as Dictionary).duplicate(true)})
	return {"actions": actions, "errors": errors}


## The palette for an actor that has no file: from its channel profile in channel id text order, for a button channel "Tap" and
## "Hold 0.5 s" (a pulse channel is one tick, so only "Tap"), for a vector channel four 0.5 s spans, and then "Run <command>" for each
## declared command in text order. The toolkit names no game: every word comes from the labels and ids the actor declared. A pointer
## channel has no default entry, because a position means something only in the game's own window.
static func generated(profile: GateriScenarioChannelProfile, command_ids: Array[StringName] = []) -> Array[Dictionary]:
	var actions: Array[Dictionary] = []
	if profile != null:
		var channels := profile.channel_ids()
		channels.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
		for channel: StringName in channels:
			var label := profile.label_of(channel)
			match profile.kind_of(channel):
				GateriScenarioSchema.ChannelKind.PULSE:
					actions.append(_entry("Tap %s" % label, "Press %s for one tick" % label, {"kind": "tap", "channel": String(channel)}))
				GateriScenarioSchema.ChannelKind.PRESS_HOLD_RELEASE, GateriScenarioSchema.ChannelKind.PRESS_HOLD, GateriScenarioSchema.ChannelKind.LEVEL:
					actions.append(_entry("Tap %s" % label, "Press and release %s" % label, {"kind": "tap", "channel": String(channel)}))
					actions.append(_entry("Hold %s 0.5 s" % label, "Hold %s for half a second" % label, {"kind": "hold", "channel": String(channel), "duration_s": 0.5}))
				GateriScenarioSchema.ChannelKind.VECTOR2:
					for span: Array in [["up", Vector2(0.0, -1.0)], ["down", Vector2(0.0, 1.0)], ["left", Vector2(-1.0, 0.0)], ["right", Vector2(1.0, 0.0)]]:
						var vector := span[1] as Vector2
						actions.append(_entry("%s %s 0.5 s" % [label, span[0]], "Push %s %s for half a second" % [label, span[0]],
								{"kind": "set_axis", "channel": String(channel), "vector": [vector.x, vector.y], "duration_s": 0.5}))
	var commands := command_ids.duplicate()
	commands.sort_custom(func(a: StringName, b: StringName) -> bool: return String(a) < String(b))
	for command: StringName in commands:
		actions.append(_entry("Run %s" % String(command), "Run the actor's %s command" % String(command), {"kind": "command", "command": String(command), "params": {}}))
	return actions


static func _entry(label: String, hint: String, block: Dictionary) -> Dictionary:
	return {"label": label, "hint": hint, "block": block}


## The file text for `actions`, one entry per line so the line of a bad entry is easy to find by eye.
static func to_json(actions: Array[Dictionary]) -> String:
	var lines := PackedStringArray()
	for action: Dictionary in actions:
		lines.append("    " + JSON.stringify({"label": String(action.get("label", "")), "hint": String(action.get("hint", "")), "block": action.get("block", {})}))
	return "{\n  \"actions\": [\n" + ",\n".join(lines) + ("\n" if not lines.is_empty() else "") + "  ]\n}\n"


## Writes `actions` to `path` (the folder is made). The errors, empty when it wrote.
static func save(actions: Array[Dictionary], path: String = DEFAULT_PATH) -> PackedStringArray:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return PackedStringArray(["Could not write %s: %s" % [path, error_string(FileAccess.get_open_error())]])
	file.store_string(to_json(actions))
	return PackedStringArray()


static func _entry_problem(entry: Variant) -> String:
	if not entry is Dictionary:
		return "is not an object."
	var fields := entry as Dictionary
	for key: Variant in fields.keys():
		if not ENTRY_KEYS.has(String(key)):
			return "has an unknown key \"%s\" (allowed: label, hint, block)." % String(key)
	if not fields.get("label", null) is String or String(fields["label"]).strip_edges().is_empty():
		return "needs a non-empty text \"label\"."
	if fields.has("hint") and not fields["hint"] is String:
		return "has a \"hint\" that is not text."
	if not fields.get("block", null) is Dictionary or (fields["block"] as Dictionary).is_empty():
		return "needs a \"block\" object."
	return ""


## The 1-based line each top-level entry of the "actions" array starts on: the `{` that opens it at array depth 1.
static func _entry_lines(text: String) -> PackedInt32Array:
	var found := PackedInt32Array()
	var line := 1
	var depth := 0
	var in_string := false
	var escaped := false
	var array_depth := -1
	for index in text.length():
		var character := text[index]
		if character == "\n":
			line += 1
		if in_string:
			if escaped:
				escaped = false
			elif character == "\\":
				escaped = true
			elif character == "\"":
				in_string = false
			continue
		match character:
			"\"":
				in_string = true
			"{", "[":
				if character == "{" and array_depth >= 0 and depth == array_depth + 1:
					found.append(line)
				if character == "[" and array_depth < 0 and depth == 1:
					array_depth = depth
				depth += 1
			"}", "]":
				depth -= 1
	return found
