class_name GateriScenarioVerify
extends RefCounted
## The `verify` route of the command line: the proof a tape holds, judged in a process that has run nothing else.
##
##     verify <tape.json> [--scenario=<id>]
##         replays the tape in a fresh child engine and judges it by its checkpoints (the `replay` route), so the verdict
##         never rests on a process that also recorded it. The scenario is the tape's own unless one is named.
##     verify --scenario=<id> [--output=<directory>]
##         records the scenario in one child engine (`run`) and replays the tape it wrote in a second, expecting the
##         recording's tick count and final state hash.
##
## Add `--best-effort` (or write `exactness: best_effort` in the scenario) for a game that is not fully repeatable: a replay
## that differs prints `SCENARIO_VERIFY inexact` after the child's `REPLAY_INEXACT first_tick=<n> fields=<k>` line and returns 5.
## Both print one `SCENARIO_VERIFY` line and return 0 when every checkpoint is equal, 1 when the replay differs or a
## child failed (the child's own divergence line, naming the first tick and field, is printed before it), and 2 when
## the arguments or the tape are refused before any child starts. Each child is this engine binary, started headless at
## the tape's tick rate (`--fixed-fps` is an engine flag a script cannot read back, so the verb restates it).

const REPLAY_ROUTE := "replay"
const RUN_ROUTE := "run"


## `arguments` are the words after `verify`; `entry_script` is the command line script the children run.
static func run(arguments: PackedStringArray, entry_script: String) -> int:
	var tape_path := ""
	var scenario := ""
	var output := ""
	var best_effort := false
	for argument: String in arguments:
		if argument == "--best-effort":
			best_effort = true
		elif argument.begins_with("--scenario="):
			scenario = argument.trim_prefix("--scenario=")
		elif argument.begins_with("--output="):
			output = argument.trim_prefix("--output=")
		elif argument.begins_with("--") or not tape_path.is_empty():
			return _refuse("unrecognised argument %s." % argument)
		else:
			tape_path = argument
	if tape_path.is_empty() == scenario.is_empty():
		return _refuse("name a tape to verify, or a scenario to record and verify (not both).")
	if not tape_path.is_empty():
		if not output.is_empty():
			return _refuse("--output belongs to the record form, `verify --scenario=<id>`.")
		return _verify_tape(tape_path, scenario, entry_script, -1, "", best_effort)
	return _record_then_verify(scenario, output, entry_script, best_effort)


static func _record_then_verify(scenario: String, output: String, entry_script: String, best_effort := false) -> int:
	if output.is_empty():
		var root_setting := "gateri_replay/proof/artifact_root"
		var root := String(ProjectSettings.get_setting(root_setting, GateriScenarioProof.SETTINGS[root_setting]))
		DirAccess.make_dir_recursive_absolute(root)
		GateriScenarioProof.hide_from_editor(root)
		output = ProjectSettings.globalize_path(root).path_join("verify/%s" % scenario.get_file().get_basename())
	DirAccess.make_dir_recursive_absolute(output)
	var recorded := _child(entry_script, int(ProjectSettings.get_setting("physics/common/physics_ticks_per_second", 60)),
			record_route(scenario, output))
	# The child refused its arguments before building a world (an unknown scenario name): a refusal, not a failed recording.
	if int(recorded["exit_code"]) == 2:
		printerr(String(recorded["output"]).strip_edges())
		return _refuse("the recording child refused its arguments (scenario %s)." % scenario)
	if int(recorded["exit_code"]) != 0:
		return _finish("failed", "recording exited %d" % int(recorded["exit_code"]), scenario, recorded)
	var expectation := recording_expectation(output)
	if not String(expectation["error"]).is_empty():
		return _finish("failed", String(expectation["error"]), scenario, recorded)
	return _verify_tape(output.path_join("tape.json"), scenario, entry_script, int(expectation["ticks"]), String(expectation["hash"]), best_effort)


static func _verify_tape(tape_path: String, scenario: String, entry_script: String, expect_ticks: int, expect_hash: String, best_effort := false) -> int:
	var loaded := GateriScenarioStore.new().load_tape(tape_path)
	var tape := loaded.get("tape", null) as GateriScenarioTape
	var load_errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	if tape == null or not load_errors.is_empty():
		return _refuse("%s is not a readable tape: %s" % [tape_path, load_errors[0] if not load_errors.is_empty() else "no tape object"])
	var tick_rate := int(tape.replay_header().get("tick_rate", 0))
	if tick_rate <= 0:
		return _refuse("%s records no tick rate, so no replay can be started at it." % tape_path)
	if scenario.is_empty():
		scenario = tape.scenario_uuid
	if scenario.is_empty():
		return _refuse("%s names no scenario; give one with --scenario=<id>." % tape_path)
	var replayed := _child(entry_script, tick_rate, replay_route(tape_path, scenario, expect_ticks, expect_hash, best_effort))
	var exit_code := int(replayed["exit_code"])
	if exit_code == GateriScenarioRunVerdict.EXIT_INEXACT:
		return _finish("inexact", "", tape_path, replayed)
	return _finish("verified" if exit_code == 0 else "failed", "" if exit_code == 0 else "replay exited %d" % exit_code, tape_path, replayed)


## The route words of the recording child, `run`, for a scenario written under `output`.
static func record_route(scenario: String, output: String) -> Array:
	return [RUN_ROUTE, "--scenario=%s" % scenario, "--output=%s" % output]


## The route words of the replay child; the expectations are named only when given (`expect_ticks` below zero, an empty hash).
static func replay_route(tape_path: String, scenario: String, expect_ticks: int, expect_hash: String, best_effort := false) -> Array:
	var arguments := [REPLAY_ROUTE, "--replay-tape=%s" % tape_path, "--scenario=%s" % scenario]
	if expect_ticks >= 0:
		arguments.append("--expect-ticks=%d" % expect_ticks)
	if not expect_hash.is_empty():
		arguments.append("--expect-hash=%s" % expect_hash)
	if best_effort:
		arguments.append("--best-effort")
	return arguments


## What a recording under `output` says the replay must reproduce: `{ticks, hash, error}`. A recording that wrote no readable
## `result.json` with a result object has an `error` and no expectation.
static func recording_expectation(output: String) -> Dictionary:
	var text := FileAccess.get_file_as_string(output.path_join("result.json"))
	var written: Variant = GateriJsonText.parse(text)["value"] if not text.is_empty() else null
	var result: Variant = written.get("result", null) if written is Dictionary else null
	if not result is Dictionary:
		return {"ticks": -1, "hash": "", "error": "the recording wrote no result.json under %s" % output}
	return {"ticks": int((result as Dictionary).get("ticks", -1)), "hash": String((result as Dictionary).get("final_state_hash", "")), "error": ""}


## The arguments of a child engine: headless at `tick_rate`, opening `project_path` (empty: the project this process opened,
## its `--path`, or its working directory when it was given none), running `entry_script` with `route_arguments` after `--`.
static func child_arguments(entry_script: String, tick_rate: int, route_arguments: Array, project_path: String = "") -> PackedStringArray:
	var arguments := PackedStringArray(["--headless", "--fixed-fps", str(tick_rate)])
	if project_path.is_empty():
		var own_arguments := OS.get_cmdline_args()
		var path_at := own_arguments.find("--path")
		if path_at >= 0 and path_at + 1 < own_arguments.size():
			project_path = own_arguments[path_at + 1]
	if not project_path.is_empty():
		arguments.append_array(PackedStringArray(["--path", project_path]))
	arguments.append_array(PackedStringArray(["--script", entry_script, "--"]))
	arguments.append_array(PackedStringArray(route_arguments))
	return arguments


static func _child(entry_script: String, tick_rate: int, route_arguments: Array) -> Dictionary:
	var arguments := child_arguments(entry_script, tick_rate, route_arguments)
	var lines: Array = []
	var exit_code := OS.execute(OS.get_executable_path(), arguments, lines, true)
	return {"exit_code": exit_code, "output": "".join(lines)}


static func _finish(status: String, reason: String, subject: String, child: Dictionary) -> int:
	var report := String(child["output"]).strip_edges()
	if status != "verified" and status != "inexact" and not report.is_empty():
		printerr(report)
	elif not report.is_empty():
		print(report)
	var line := "SCENARIO_VERIFY %s %s" % [status, subject]
	if not reason.is_empty():
		line += " (%s)" % reason
	if status == "verified":
		print(line)
		return 0
	if status == "inexact":
		print(line)
		return GateriScenarioRunVerdict.EXIT_INEXACT
	printerr(line)
	return 1


static func _refuse(reason: String) -> int:
	printerr("SCENARIO_VERIFY refused: %s" % reason)
	return 2
