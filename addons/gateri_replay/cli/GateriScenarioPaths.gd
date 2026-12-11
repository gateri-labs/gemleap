class_name GateriScenarioPaths
extends RefCounted
## Where a path the user typed points. Godot starts a `--path` project with its working directory set to the project, so a
## relative path means the same file to the parent engine and to a child engine started with the same `--path`, whatever
## directory the shell was in. The shell's `PWD` is never read: it names the shell's directory, which neither engine uses,
## and Windows does not set it.

## `path` as an absolute path: absolute stays, relative is taken from this process's working directory.
static func absolute(path: String) -> String:
	if not path.is_relative_path():
		return path
	var here := DirAccess.open(".")
	var base := here.get_current_dir() if here != null else ProjectSettings.globalize_path("res://")
	return base.path_join(path).simplify_path()
