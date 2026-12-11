extends RefCounted
## Reads one child's verdict: `(route, exit code, lines, output directory) -> {state, reason, divergence, ticks, hash}`.
##
## Static and pure apart from reading a recording's `result.json`. It never computes a verdict: the state is a function of
## the child's exit code, its printed verdict line and, for a recording, its result file. Missing, unreadable or
## contradicting evidence is a red state; only `PASSED` is green. The table is `docs/EXIT_CODES.md` ("Printed lines").

enum State { IDLE, QUEUED, RUNNING, PASSED, DIVERGED, FAILED, REFUSED, FOREIGN_DOMAIN, STATE_LEAK, ERROR, CANCELLED }

## A job takes its worst step's state in this order, first match wins.
const WORST_FIRST: Array[int] = [State.ERROR, State.STATE_LEAK, State.FOREIGN_DOMAIN, State.REFUSED, State.FAILED,
		State.DIVERGED, State.CANCELLED, State.PASSED]

const RUN_LINE := "^SCENARIO_RUN (completed|failed) ticks=(\\d+) exact=(true|false) output=(.+)$"
const REPLAY_LINE := "^SCENARIO_COLD_REPLAY (completed|failed) ticks=(\\d+) checkpoints=(\\d+) exact=(true|false) tape=(.+)$"
const DIVERGE_LINE := "^SCENARIO_COLD_REPLAY diverged at tick (\\d+) \\((.+?): expected (.*), got (.*)\\)\\.$"
const REFUSED_LINE := "^SCENARIO_(COLD_REPLAY|RUN|VERIFY) refused: (.*)$"

static var _regexes := {}


static func state_name(state: int) -> String:
	return String(State.keys()[state])


static func state_from_name(state_name_text: String) -> int:
	var at := State.keys().find(state_name_text)
	return at if at >= 0 else State.ERROR


## `route` is "run" (a recording) or "replay". `lines` are the child's printed lines, stdout and stderr, in the order read.
## `cancelled` is the model's own flag: a killed child's exit code says nothing.
static func read(route: String, exit_code: int, lines: PackedStringArray, output_dir: String, cancelled := false) -> Dictionary:
	var verdict := {"state": State.ERROR, "reason": "", "divergence": {}, "ticks": -1, "hash": ""}
	if cancelled:
		verdict["state"] = State.CANCELLED
		verdict["reason"] = "cancelled"
		return verdict
	var diverge := _first_match(DIVERGE_LINE, lines)
	match exit_code:
		0:
			return _read_exit_zero(route, lines, output_dir, diverge, verdict)
		1:
			if diverge != null:
				verdict["state"] = State.DIVERGED
				verdict["divergence"] = _divergence(diverge)
				verdict["reason"] = "diverged at tick %d (%s)" % [int(verdict["divergence"]["tick"]), verdict["divergence"]["field"]]
			else:
				verdict["state"] = State.FAILED
				verdict["reason"] = _last_line(lines, "failed (no message printed)")
		2:
			var refused := _first_match(REFUSED_LINE, lines)
			verdict["state"] = State.REFUSED
			verdict["reason"] = String(refused.get_string(2)) if refused != null else "refused (no reason printed)"
		3:
			verdict["state"] = State.FOREIGN_DOMAIN
			verdict["reason"] = _line_naming("FOREIGN_DOMAIN", lines, "foreign domain")
		4:
			verdict["state"] = State.STATE_LEAK
			verdict["reason"] = _line_naming("leak", lines, "state leak")
		_:
			verdict["reason"] = "exit %d" % exit_code
	return verdict


static func _read_exit_zero(route: String, lines: PackedStringArray, output_dir: String, diverge: RegExMatch, verdict: Dictionary) -> Dictionary:
	verdict["state"] = State.ERROR
	if route == "run":
		var completed := _first_match(RUN_LINE, lines)
		if completed == null or completed.get_string(1) != "completed":
			verdict["reason"] = "exit 0 without a passing verdict: no `SCENARIO_RUN completed` line"
			return verdict
		var expectation := GateriScenarioVerify.recording_expectation(output_dir)
		if not String(expectation["error"]).is_empty():
			verdict["reason"] = "exit 0 without a passing verdict: %s" % expectation["error"]
			return verdict
		if _result_status(output_dir) != "completed":
			verdict["reason"] = "exit 0 without a passing verdict: result.json does not say the run completed"
			return verdict
		verdict["state"] = State.PASSED
		verdict["ticks"] = int(expectation["ticks"])
		verdict["hash"] = String(expectation["hash"])
		return verdict
	var replayed := _first_match(REPLAY_LINE, lines)
	if diverge != null:
		verdict["reason"] = "exit 0 without a passing verdict: a divergence line was printed"
	elif replayed == null:
		verdict["reason"] = "exit 0 without a passing verdict: no `SCENARIO_COLD_REPLAY` line"
	elif replayed.get_string(1) != "completed" or replayed.get_string(4) != "true":
		verdict["reason"] = "exit 0 without a passing verdict: the replay line says %s exact=%s" % [replayed.get_string(1), replayed.get_string(4)]
	else:
		verdict["state"] = State.PASSED
		verdict["ticks"] = int(replayed.get_string(2))
	return verdict


static func _result_status(output_dir: String) -> String:
	var written: Variant = JSON.parse_string(FileAccess.get_file_as_string(output_dir.path_join("result.json")))
	var result: Variant = written.get("result", null) if written is Dictionary else null
	return String((result as Dictionary).get("status", "")) if result is Dictionary else ""


static func _divergence(found: RegExMatch) -> Dictionary:
	return {"tick": int(found.get_string(1)), "field": found.get_string(2), "expected": found.get_string(3), "actual": found.get_string(4)}


static func _first_match(pattern: String, lines: PackedStringArray) -> RegExMatch:
	if not _regexes.has(pattern):
		var compiled := RegEx.new()
		compiled.compile(pattern)
		_regexes[pattern] = compiled
	var regex: RegEx = _regexes[pattern]
	for line: String in lines:
		var found := regex.search(line.strip_edges())
		if found != null:
			return found
	return null


static func _last_line(lines: PackedStringArray, fallback: String) -> String:
	for at: int in range(lines.size() - 1, -1, -1):
		var line := lines[at].strip_edges()
		if not line.is_empty():
			return line
	return fallback


static func _line_naming(needle: String, lines: PackedStringArray, fallback: String) -> String:
	for line: String in lines:
		if line.contains(needle):
			return line.strip_edges()
	return fallback
