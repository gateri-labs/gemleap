class_name GateriWorkbenchVerify
extends Node
## Verify on stop: the tape in hand is replayed in a fresh child engine that ran nothing else (the `verify` route's own
## builders, `GateriScenarioVerify`), and the answer is a plain report that names the first divergent tick and field. The verdict
## never rests on the process that recorded the take. The child runs on a thread, so the window stays live while it works.

signal finished(report: Dictionary)

const ENTRY_SCRIPT := "res://addons/gateri_replay/cli/main.gd"
const SCRATCH_FILE := "verify.tape.json"
const VerdictReader := preload("res://addons/gateri_replay/editor/model/GateriReplayVerdictReader.gd")

var _wb: GateriWorkbench
var _thread: Thread


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	_wb.commands.register(&"verify", "Verify", "verify", "Check that the tape matches 100%.\nThe tape replays in a separate copy of the game, started fresh,\nso nothing left over in this window can make a bad tape look good.", verify_tape_in_hand)
	_wb.commands.bind_button(_wb.get_node("%VerifyTape") as Button, &"verify")
	_wb.transport.refresh()


func is_running() -> bool:
	return _thread != null


## Starts the fresh-process replay of the tape in hand. `finished` carries `{verified, exit_code, divergence, output}`.
func verify_tape_in_hand() -> void:
	if _thread != null:
		return
	var tape := _wb.tape
	if tape == null:
		_wb.report("No tape to verify: record one or load one first.", true)
		return
	var scenario := tape.scenario_uuid
	if scenario.is_empty() or _wb.store.resolve(scenario).is_empty():
		_wb.report("The scenario of this tape is not in the library, so a fresh process cannot open it: save the scenario first.", true)
		return
	var path := GateriScenarioStore.PROJECT_SCRATCH_ROOT.path_join(SCRATCH_FILE)
	var errors := _wb.store.write_tape(tape, path)
	if not errors.is_empty():
		_wb.report("The tape could not be written for verification: %s" % errors[0], true)
		return
	var tick_rate := int(tape.replay_header().get("tick_rate", Engine.physics_ticks_per_second))
	var arguments := GateriScenarioVerify.child_arguments(ENTRY_SCRIPT, tick_rate,
			GateriScenarioVerify.replay_route(ProjectSettings.globalize_path(path), scenario, -1, ""),
			ProjectSettings.globalize_path("res://"))
	_wb.report("Verifying...")
	_wb.commands.set_enabled(&"verify", false, "A verification is running.")
	_thread = Thread.new()
	_thread.start(_run_child.bind(arguments))


func _run_child(arguments: PackedStringArray) -> void:
	var lines: Array = []
	var exit_code := OS.execute(OS.get_executable_path(), arguments, lines, true)
	_done.call_deferred(exit_code, "".join(lines))


func _done(exit_code: int, output: String) -> void:
	_thread.wait_to_finish()
	_thread = null
	var divergence := first_divergence(output)
	# The same reader the dock uses: a child that exits 0 without printing its verdict judged nothing.
	var verdict := verdict_of(exit_code, output)
	var verified := int(verdict["state"]) == VerdictReader.State.PASSED
	var report := {"verified": verified, "exit_code": exit_code, "divergence": divergence, "output": output}
	if verified:
		_wb.report("Verify passed: matches 100%.")
	elif exit_code == 0:
		_wb.report("The fresh process exited 0 but printed no verdict, so nothing was verified: %s" % String(verdict["reason"]), true)
	elif not divergence.is_empty():
		_wb.report("Verify failed: differs at tick %d (%s)." % [int(divergence["tick"]), String(divergence["field"])], true)
	else:
		_wb.report("Verify failed: the check exited with code %d." % exit_code, true)
	_wb.transport.refresh()
	finished.emit(report)


## What a child's exit code and printed lines amount to, by the dock's own reader: only a printed passing verdict is verified.
static func verdict_of(exit_code: int, output: String) -> Dictionary:
	return VerdictReader.read("replay", exit_code, output.split("\n"), "")


## `{tick, field}` of the first `diverged at tick N (field: ...)` line a child printed, or an empty dictionary.
static func first_divergence(output: String) -> Dictionary:
	var pattern := RegEx.create_from_string("diverged at tick ([0-9]+) \\(([^:)]+)")
	var found := pattern.search(output)
	return {} if found == null else {"tick": int(found.get_string(1)), "field": found.get_string(2)}
