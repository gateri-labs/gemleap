## The canonical-resave check: every tracked scene and Resource, loaded and saved by the engine, must come back as the
## same text, so a person's next editor save adds no churn to a diff. Run through tests/resave.sh.
## The engine's ext_resource ids and their order are not stable between saves, so both sides are compared with each
## id replaced by the path it names and the ext_resource lines sorted.
## A headless save writes no uid, while the editor writes one into the file header and every ext_resource, so uid
## attributes are left out of the comparison (engine facts: "A save outside the editor writes no uid").
## With `--write` it saves in place instead; prefer the editor (tools/mcp-editor.sh) for the real resave.
extends SceneTree

const SCRATCH := "res://tmp/resave"


func _init() -> void:
	var write := false
	var files: PackedStringArray = []
	for arg: String in OS.get_cmdline_user_args():
		if arg == "--write":
			write = true
		else:
			files.append(arg)
	var failures := 0
	for path: String in files:
		var resource := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
		if resource == null:
			print("RESAVE load failed: ", path)
			failures += 1
			continue
		var target := path
		if not write:
			target = SCRATCH.path_join(path.trim_prefix("res://"))
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(target.get_base_dir()))
		if ResourceSaver.save(resource, target) != OK:
			print("RESAVE save failed: ", path)
			failures += 1
		elif not write and _normalised(target) != _normalised(path):
			print("RESAVE not canonical: ", path)
			failures += 1
	print("RESAVE checked %d files, %d problems" % [files.size(), failures])
	quit(1 if failures > 0 else 0)


func _normalised(path: String) -> String:
	var text := RegEx.create_from_string(' uid="uid://[^"]*"').sub(FileAccess.get_file_as_string(path), "", true)
	var id_pattern := RegEx.create_from_string('\\[ext_resource [^\\n]*?path="([^"]+)"[^\\n]* id="([^"]+)"\\]')
	var paths_by_id := {}
	for found in id_pattern.search_all(text):
		paths_by_id[found.get_string(2)] = found.get_string(1)
	var lines: PackedStringArray = []
	var resources: PackedStringArray = []
	for line in text.split("\n"):
		if line.begins_with("[ext_resource "):
			resources.append(id_pattern.sub(line, '[ext_resource path="$1"]'))
			continue
		lines.append(line)
	resources.sort()
	var body := "\n".join(lines)
	for id: String in paths_by_id:
		body = body.replace('ExtResource("%s")' % id, 'ExtResource("%s")' % paths_by_id[id])
	return "\n".join(resources) + "\n" + body
