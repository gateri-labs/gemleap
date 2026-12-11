extends RefCounted
## One job of a session: what it runs, in order, and what each step needs from the one before. A job owns no process; the
## model starts a child for each step this hands out and reports the verdict back.

const Reader := preload("res://addons/gateri_replay/editor/model/GateriReplayVerdictReader.gd")

const RUN_SCENARIO := &"run_scenario"
const VERIFY_TAPE := &"verify_tape"

var id := 0
var kind: StringName = RUN_SCENARIO
## The scenario file (RUN_SCENARIO) or the tape file (VERIFY_TAPE), or whatever a registered job kind's request names.
var subject := ""
var directory := ""
var row_id := -1
var step_row_ids: Array[int] = []
## Steps of a registered (Pro) job kind, built once from its request: `{name, route, arguments, tick_rate, entry_script}`.
var fixed_steps: Array = []
var step_index := 0
var entry_script := ""
var project_path := ""
## The slug of the scenario a tape verifies, read from the tape when its step is built.
var scenario := ""

var _recorded_ticks := -1
var _recorded_hash := ""


static func slug_of(path: String) -> String:
	var name := path.get_file()
	for suffix: String in [".scenario.json", ".tape.json", ".json"]:
		if name.ends_with(suffix):
			return name.trim_suffix(suffix)
	return name.get_basename()


## The names of the steps the job will run, known at creation so the progress bar counts them all.
func step_names() -> PackedStringArray:
	if not fixed_steps.is_empty():
		var names := PackedStringArray()
		for step: Dictionary in fixed_steps:
			names.append(String(step.get("name", "step")))
		return names
	return PackedStringArray(["record", "replay"]) if kind == RUN_SCENARIO else PackedStringArray(["replay"])


## The next step to run, or `{}` when the job has ended. A step whose preconditions failed ends the job with `{ended: state,
## reason}` and no child. `previous` is the finished step's verdict (`{}` before the first).
func next_step(previous: Dictionary) -> Dictionary:
	if not fixed_steps.is_empty():
		if not previous.is_empty() and int(previous["state"]) != Reader.State.PASSED:
			return {}
		if step_index >= fixed_steps.size():
			return {}
		var fixed: Dictionary = fixed_steps[step_index]
		step_index += 1
		return fixed.duplicate()
	if kind == RUN_SCENARIO:
		return _next_scenario_step(previous)
	return _next_tape_step(previous)


func _next_scenario_step(previous: Dictionary) -> Dictionary:
	if step_index == 0:
		step_index = 1
		return {"name": "record", "route": "run", "tick_rate": int(ProjectSettings.get_setting("physics/common/physics_ticks_per_second", 60)),
				"arguments": GateriScenarioVerify.record_route(subject, directory)}
	if step_index == 1 and int(previous["state"]) == Reader.State.PASSED:
		step_index = 2
		_recorded_ticks = int(previous["ticks"])
		_recorded_hash = String(previous["hash"])
		var tape_path := directory.path_join("tape.json")
		var loaded := GateriScenarioStore.new().load_tape(tape_path)
		var tape := loaded.get("tape", null) as GateriScenarioTape
		var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
		if tape == null or not errors.is_empty():
			return {"ended": Reader.State.FAILED, "reason": "the recording's tape is not readable: %s" % (errors[0] if not errors.is_empty() else tape_path)}
		var tick_rate := int(tape.replay_header().get("tick_rate", 0))
		if tick_rate <= 0:
			return {"ended": Reader.State.FAILED, "reason": "the recording's tape records no tick rate"}
		return {"name": "replay", "route": "replay", "tick_rate": tick_rate,
				"arguments": GateriScenarioVerify.replay_route(tape_path, subject, _recorded_ticks, _recorded_hash)}
	return {}


func _next_tape_step(_previous: Dictionary) -> Dictionary:
	if step_index > 0:
		return {}
	step_index = 1
	var loaded := GateriScenarioStore.new().load_tape(subject)
	var tape := loaded.get("tape", null) as GateriScenarioTape
	var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	if tape == null or not errors.is_empty():
		return {"ended": Reader.State.REFUSED, "reason": "%s is not a readable tape: %s" % [subject, errors[0] if not errors.is_empty() else "no tape object"]}
	var tick_rate := int(tape.replay_header().get("tick_rate", 0))
	if tick_rate <= 0:
		return {"ended": Reader.State.REFUSED, "reason": "%s records no tick rate, so no replay can be started at it" % subject}
	scenario = tape.scenario_uuid
	if scenario.is_empty():
		return {"ended": Reader.State.REFUSED, "reason": "%s names no scenario" % subject}
	return {"name": "replay", "route": "replay", "tick_rate": tick_rate, "arguments": GateriScenarioVerify.replay_route(subject, scenario, -1, "")}
