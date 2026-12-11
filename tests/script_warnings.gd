extends SceneTree
## Loads every script of the game, the replay host and the tests: a script that does not compile fails the check (the engine also prints a `SCRIPT ERROR` line, which replay.sh greps). The project
## settings (project.godot, [debug]) turn the warnings this game keeps at zero into script errors, so a new integer division,
## a shadowed base-class member or an unused variable fails here and not silently in the editor's debugger. Exit 0 when all load.


func _initialize() -> void:
	var bad := 0
	var count := 0
	for top in ["res://game", "res://replay", "res://tests", "res://tools"]:
		for path in _scripts(top):
			count += 1
			var script := load(path) as GDScript
			if script == null or not script.can_instantiate():
				bad += 1
				printerr("script_warnings: %s did not compile" % path)
	print("SCRIPT_WARNINGS scripts=%d failed=%d" % [count, bad])
	quit(0 if bad == 0 and count > 0 else 1)


func _scripts(folder: String) -> PackedStringArray:
	var found := PackedStringArray()
	for file in DirAccess.get_files_at(folder):
		if file.ends_with(".gd"):
			found.append(folder.path_join(file))
	for sub in DirAccess.get_directories_at(folder):
		found.append_array(_scripts(folder.path_join(sub)))
	return found
