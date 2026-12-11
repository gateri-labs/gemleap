class_name GateriScenarioVideoVerb
extends RefCounted
## `replay <tape> --video=<path> [--camera=<id>]` (the format notes): the cold replay again, in a child
## engine started with `--write-movie <path> --fixed-fps <the tape's tick rate>`. Movie mode is a launch flag, so it cannot
## be turned on inside this process, and a child keeps the footage out of the proof. The child runs the same `replay`
## route (`GateriScenarioProof`), streams its telemetry beside the movie and writes the frame index (`GateriScenarioFrameIndex`); this
## process checks what the child left and exits with the child's code, which is the replay judge's:
##   0 the replay matched its tape; 1 it diverged (the index marks the first divergent tick) or left no sound footage;
##   2 the verb is refused (see below), or the child refused to replay.
## Refused before any child starts: no tape or video, a movie rate (`--movie-fps=<n>`) that is not the tape's tick rate, a
## movie that is not `.avi` or `.png`, and on Linux neither `xvfb-run` nor a display (a child needs a renderer).
## On Linux the child runs on its own invisible display (`xvfb-run`) even when DISPLAY or WAYLAND_DISPLAY is set, because a
## set display (WSLg sets one) is not consent to open a window; `--visible` opens the child on the host display instead.
## `--engine-arg=` passes the engine flags the child needs, one token each.
## Options: `--visible`, `--scenario=<id>` (default: the tape's scenario), `--camera=<id>`, `--movie-fps=<n>`, `--engine-arg=<flag>`,
## `--expect-ticks=<n>`, `--expect-hash=<hash>` as the headless replay takes them, `--stamp=off` (no stamp on the picture:
## the host may restyle it, `GateriScenarioHost.footage_stamp()`) and `--footage-note=<res://script>` (`GateriScenarioFootageNote`).

const EXIT_DIVERGED := 1
const EXIT_REFUSED := 2
const CLI_SCRIPT := "res://addons/gateri_replay/cli/main.gd"
const PASS_THROUGH := ["--expect-ticks=", "--expect-hash=", "--stamp=", "--footage-note="]


## True when `arguments` (the replay route's) ask for a rendered replay.
static func wants(arguments: PackedStringArray) -> bool:
	for argument: String in arguments:
		if argument.begins_with("--video="):
			return true
	return false


static func run(arguments: PackedStringArray) -> int:
	var options := _parse(arguments)
	var refusal := String(options.get("refusal", ""))
	var tape: GateriScenarioTape = null
	if refusal == "":
		var loaded := GateriScenarioStore.new().load_tape(String(options["tape"]))
		tape = loaded.get("tape", null) as GateriScenarioTape
		var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
		if tape == null or not errors.is_empty():
			refusal = "Cannot read the tape %s: %s" % [String(options["tape"]), errors[0] if not errors.is_empty() else "no tape object"]
	if refusal == "":
		refusal = _rate_refusal(options, tape)
	if refusal != "":
		printerr("SCENARIO_VIDEO refused: %s" % refusal)
		return EXIT_REFUSED
	var video := _absolute(String(options["video"]))
	var index_path := GateriScenarioFrameIndex.path_for(video)
	var child := _child_arguments(options, tape, video, index_path)
	var output: Array = []
	var launcher := OS.get_executable_path()
	if _uses_virtual_display(options):
		child = _virtual_display_arguments(launcher, child)
		launcher = "xvfb-run"
	var code := OS.execute(launcher, child, output, true)
	for chunk: String in output:
		print(chunk.strip_edges(false, true))
	if code < 0:
		printerr("SCENARIO_VIDEO failed: the child engine did not start (%d)." % code)
		return EXIT_DIVERGED
	var unsound := _footage_problem(video, index_path, "".join(PackedStringArray(output)))
	if unsound != "" and code == 0:
		printerr("SCENARIO_VIDEO failed: %s" % unsound)
		return EXIT_DIVERGED
	_report(code, video, index_path, unsound)
	return code


static func _parse(arguments: PackedStringArray) -> Dictionary:
	var options: Dictionary = {"engine": PackedStringArray(), "child": PackedStringArray()}
	for argument: String in arguments:
		var value := argument.split("=", true, 1)[1] if argument.contains("=") else ""
		if argument.begins_with("--video="):
			options["video"] = value
		elif argument == "--visible":
			options["visible"] = true
		elif argument.begins_with("--camera="):
			options["camera"] = value
		elif argument.begins_with("--scenario="):
			options["scenario"] = value
		elif argument.begins_with("--movie-fps="):
			options["movie_fps"] = int(value)
		elif argument.begins_with("--engine-arg="):
			# The engine takes the first `--fixed-fps` it is given, which is this verb's, so a second would be ignored silently.
			if value in ["--fixed-fps", "--write-movie"]:
				options["refusal"] = "%s is the verb's: --video sets the movie, and the movie's rate is the tape's." % value
			_append(options, "engine", value)
		elif PASS_THROUGH.any(func(prefix: String) -> bool: return argument.begins_with(prefix)):
			_append(options, "child", argument)
		elif not argument.begins_with("--") and not options.has("tape"):
			options["tape"] = argument
		else:
			options["refusal"] = "Unrecognised argument: %s" % argument
	if not options.has("refusal") and not (options.has("tape") and options.has("video")):
		options["refusal"] = "usage: replay <tape.json> --video=<out.avi> [--camera=<id>] [--scenario=<id>]"
	return options


## Adds `text` to the list `key` of `options`: a packed array read out of a Dictionary is a copy, so it is written back.
static func _append(options: Dictionary, key: String, text: String) -> void:
	var list: PackedStringArray = options[key]
	list.append(text)
	options[key] = list


static func _rate_refusal(options: Dictionary, tape: GateriScenarioTape) -> String:
	var rate := int((tape.clock_segments[0] as Dictionary).get("physics_ticks_per_second", 0)) if not tape.clock_segments.is_empty() else 0
	if options.has("movie_fps") and int(options["movie_fps"]) != rate:
		return "the movie rate %d is not the tape's tick rate %d: a movie frame is one tick only when they agree." % [int(options["movie_fps"]), rate]
	var video := String(options["video"])
	if video.get_extension() not in ["avi", "png"]:
		return "%s is not an .avi or a .png sequence, the formats the engine's writer makes." % video
	if OS.get_name() == "Linux" and not _uses_virtual_display(options) and OS.get_environment("DISPLAY").is_empty() \
			and OS.get_environment("WAYLAND_DISPLAY").is_empty():
		return "the child engine needs a display: install xvfb-run for an invisible one, or set a display and pass --visible."
	return ""


## True when the child runs on its own invisible display: Linux, `--visible` not given, and `xvfb-run` installed.
static func _uses_virtual_display(options: Dictionary) -> bool:
	if OS.get_name() != "Linux" or bool(options.get("visible", false)):
		return false
	return OS.execute("sh", ["-c", "command -v xvfb-run"], [], true) == 0


## The `xvfb-run` argument list that starts `engine` with `child` on a fresh X display. The child is told to use X11 and the
## dummy audio driver unless `--engine-arg=` already chose a display driver, because WAYLAND_DISPLAY, when set, would
## otherwise send it to the host compositor.
static func _virtual_display_arguments(engine: String, child: PackedStringArray) -> PackedStringArray:
	var arguments := PackedStringArray(["-a", "-s", "-screen 0 1280x720x24", engine])
	var at := child.find("--script")
	var head := child.slice(0, at)
	if not "--display-driver" in head:
		head.append_array(PackedStringArray(["--display-driver", "x11"]))
	if not "--audio-driver" in head:
		head.append_array(PackedStringArray(["--audio-driver", "Dummy"]))
	arguments.append_array(head)
	arguments.append_array(child.slice(at))
	return arguments


static func _child_arguments(options: Dictionary, tape: GateriScenarioTape, video: String, index_path: String) -> PackedStringArray:
	var rate := int((tape.clock_segments[0] as Dictionary).get("physics_ticks_per_second", 0))
	var scenario := String(options.get("scenario", tape.scenario_uuid))
	var child := PackedStringArray(["--path", _project_directory(), "--write-movie", video, "--fixed-fps", str(rate)])
	child.append_array(options["engine"] as PackedStringArray)
	child.append_array(PackedStringArray(["--script", CLI_SCRIPT, "--", "replay", "--replay-tape=%s" % _absolute(String(options["tape"])),
		"--scenario=%s" % scenario, "--telemetry=%s" % GateriScenarioFrameIndex.stream_path_for(video), "--frame-index=%s" % index_path]))
	if options.has("camera"):
		child.append("--camera=%s" % String(options["camera"]))
	child.append_array(options["child"] as PackedStringArray)
	return child


## "" or what is wrong with the footage the child left: a missing movie or index, an index whose counts do not close, or a
## frame count the engine's writer did not report.
static func _footage_problem(video: String, index_path: String, log: String) -> String:
	if video.get_extension() == "avi" and (not FileAccess.file_exists(video) or FileAccess.get_file_as_bytes(video).is_empty()):
		return "the child left no movie at %s." % video
	var index := _read_index(index_path)
	if index.is_empty():
		return "the child left no frame index at %s." % index_path
	var problem := GateriScenarioFrameIndex.refusal(index)
	if problem != "":
		return problem
	var written := RegEx.create_from_string("(\\d+) frames at (\\d+) FPS").search(log)
	if written != null and int(written.get_string(1)) != int(index["frames"]):
		return "the engine's writer reports %s frames and the index %d." % [written.get_string(1), int(index["frames"])]
	return ""


static func _report(code: int, video: String, index_path: String, unsound: String) -> void:
	var index := _read_index(index_path)
	print("SCENARIO_VIDEO %s video=%s index=%s frames=%d ticks=%d first_divergent_tick=%d%s" % [
		"completed" if code == 0 else "failed", video, index_path, int(index.get("frames", -1)), int(index.get("ticks", -1)),
		int(index.get("first_divergent_tick", -1)), " (%s)" % unsound if unsound != "" else "",
	])


## The frame index at `path`, or `{}` when there is none or it is not an object.
static func _read_index(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed := JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed as Dictionary if parsed is Dictionary else {}


static func _absolute(path: String) -> String:
	return GateriScenarioPaths.absolute(path)


## The project's directory: the addon's folder is `<project>/addons/<name>/cli`, three levels below it.
static func _project_directory() -> String:
	return ProjectSettings.globalize_path(CLI_SCRIPT).get_base_dir().path_join("../../..").simplify_path()
