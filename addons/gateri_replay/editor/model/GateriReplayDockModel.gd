extends RefCounted
## The Scenarios dock's model: rows, a job queue that runs one child engine at a time, commands by id and the session on
## disk. No `Editor*` class, no scene tree, no await: the view calls `poll(now_msec)` every frame and redraws from `rows`
## when `rows_changed` names them. A row's state is the verdict reader's reading of a child's exit code and printed
## evidence; this class never judges a run itself.

signal rows_changed(ids: PackedInt32Array)
signal output_line(job_id: int, line: String, is_stderr: bool)
signal session_finished(summary: Dictionary)

const Reader := preload("res://addons/gateri_replay/editor/model/GateriReplayVerdictReader.gd")
const Job := preload("res://addons/gateri_replay/editor/model/GateriReplayJob.gd")
const Child := preload("res://addons/gateri_replay/editor/model/GateriReplayChildProcess.gd")
const Discovery := preload("res://addons/gateri_replay/editor/model/GateriReplayDiscovery.gd")
const SLOTS_PATH := "res://addons/gateri_replay/editor/GateriReplayDockSlots.gd"

const SESSION_VERSION := 1
const TIMEOUT_SETTING := "gateri_replay/editor/job_timeout_s"
const DEFAULT_TIMEOUT_S := 600
const DEFAULT_ENTRY := "res://addons/gateri_replay/cli/main.gd"
## The log lines a step keeps for the reader: the verdict lines and the last few of anything else.
const KEPT_TAIL := 20

## id -> row (a Dictionary, see `_new_row`).
var rows: Dictionary = {}
## Row ids in creation order; the view draws groups and sorts, so this is the stable tie-break.
var order: Array[int] = []
## Row ids the view has selected; `run_selected` reads them.
var selection := PackedInt32Array()
## The process id of the child started last, kept after it ends so a caller can check that it is gone.
var last_pid := -1
## Called with no arguments before a session starts: the view saves open scripts and scenes so the child reads what is on disk.
var before_session := Callable()

var _config := {}
var _next_row := 0
var _next_job := 0
var _next_session := 0
var _queue: Array = []
var _job: RefCounted
var _child: RefCounted
var _step_lines := PackedStringArray()
var _step_index := 0
var _step_started := 0
var _step_route := ""
var _log: FileAccess
var _now := 0
var _cancelled := false
var _session_active := false
var _session := {}
var _last_specs: Array = []
var _session_jobs: Array = []
var _steps_total := 0
var _steps_done := 0
var _session_started := 0


## Keys (all optional): `executable`, `project_path`, `entry_script`, `runs_root`, `timeout_ms`, `stamp` (a fixed session
## directory name, for tests).
func configure(config: Dictionary) -> void:
	var defaults := {
		"executable": OS.get_executable_path(),
		"project_path": ProjectSettings.globalize_path("res://"),
		"entry_script": DEFAULT_ENTRY,
		"runs_root": _default_runs_root(),
		"timeout_ms": int(ProjectSettings.get_setting(TIMEOUT_SETTING, DEFAULT_TIMEOUT_S)) * 1000,
		"stamp": "",
	}
	defaults.merge(config, true)
	_config = defaults


func runs_root() -> String:
	return String(_config["runs_root"])


func is_busy() -> bool:
	return _session_active


func row_of(id: int) -> Dictionary:
	return rows.get(id, {})


func children_of(id: int) -> Array[int]:
	var found: Array[int] = []
	for row_id: int in order:
		if int(rows[row_id]["parent"]) == id:
			found.append(row_id)
	return found


func set_selection(ids: PackedInt32Array) -> void:
	selection = ids


## Rebuilds the IDLE rows from the store, keeping every row that holds a result (it may be stale, and says so by being
## older than the files) and the rows of a running session.
func discover() -> void:
	var changed := PackedInt32Array()
	var scenarios := Discovery.scenarios()
	var wanted := {}
	for entry: Dictionary in scenarios:
		wanted["scenario|%s" % entry["path"]] = true
		var row := _find("scenario", String(entry["path"]))
		if row.is_empty():
			row = _add_row("scenario", String(entry["label"]), String(entry["path"]), String(entry["origin"]), -1)
			changed.append(int(row["id"]))
		if not String(entry["error"]).is_empty() and int(row["state"]) == Reader.State.IDLE:
			row["state"] = Reader.State.ERROR
			row["reason"] = String(entry["error"])
			changed.append(int(row["id"]))
	for entry: Dictionary in Discovery.tapes(scenarios, runs_root()):
		wanted["tape|%s" % entry["path"]] = true
		if _find("tape", String(entry["path"])).is_empty():
			changed.append(int(_add_row("tape", String(entry["label"]), String(entry["path"]), String(entry["origin"]), -1)["id"]))
	for id: int in order.duplicate():
		var row: Dictionary = rows[id]
		if int(row["parent"]) < 0 and int(row["state"]) == Reader.State.IDLE and not wanted.has("%s|%s" % [row["kind"], row["path"]]):
			_remove_row(id)
			changed.append(id)
	if not changed.is_empty():
		rows_changed.emit(changed)


func run_all() -> int:
	var specs: Array = []
	for id: int in order:
		if rows[id]["kind"] == "scenario" and int(rows[id]["parent"]) < 0:
			specs.append(_spec(Job.RUN_SCENARIO, String(rows[id]["path"])))
	return _start_session(specs)


func run_scenarios(paths: PackedStringArray) -> int:
	var specs: Array = []
	for path: String in _expand(paths):
		specs.append(_spec(Job.RUN_SCENARIO, path))
	return _start_session(specs)


func verify_tapes(paths: PackedStringArray) -> int:
	var specs: Array = []
	for path: String in paths:
		specs.append(_spec(Job.VERIFY_TAPE, path))
	return _start_session(specs)


## A job kind a Pro plugin registered in `GateriReplayDockSlots` (`&"job_kind"`): `request.subject` is its row's path.
func run_job_kind(kind: StringName, request: Dictionary) -> int:
	return _start_session([_spec(kind, String(request.get("subject", "")), request)])


func run_selected() -> int:
	var specs: Array = []
	for id: int in selection:
		var row := row_of(id)
		if row.is_empty() or int(row["parent"]) >= 0:
			continue
		if row["kind"] == "scenario":
			specs.append_array(_expand_specs(String(row["path"])))
		elif row["kind"] == "tape":
			specs.append(_spec(Job.VERIFY_TAPE, String(row["path"])))
	return _start_session(specs)


func rerun_last() -> int:
	return _start_session(_last_specs.duplicate(true))


func rerun_failed() -> int:
	var specs: Array = []
	for entry: Dictionary in _session_jobs:
		var row := row_of(int(entry["row_id"]))
		if not row.is_empty() and int(row["state"]) != Reader.State.PASSED:
			specs.append(entry["spec"])
	return _start_session(specs)


func execute(command_id: StringName) -> void:
	match command_id:
		&"run_all":
			run_all()
		&"run_selected":
			run_selected()
		&"rerun_last":
			rerun_last()
		&"rerun_failed":
			rerun_failed()
		&"stop":
			cancel()


## Kills the running child, drops the queue; every running and queued row becomes CANCELLED.
func cancel() -> void:
	if not _session_active:
		return
	_cancelled = true
	var changed := PackedInt32Array()
	for job: RefCounted in _queue:
		_mark_unfinished(job, Reader.State.CANCELLED, "cancelled", changed)
	_queue.clear()
	if _job != null:
		_mark_unfinished(_job, Reader.State.CANCELLED, "cancelled", changed)
	if _child != null:
		_child.kill()
	rows_changed.emit(changed)


## Pumps the running child and starts the next step or job. `now_msec` is the caller's clock (a frame's
## `Time.get_ticks_msec()`), so a timeout is testable.
func poll(now_msec: int) -> void:
	_now = now_msec
	if not _session_active:
		return
	if _child != null:
		for entry: Dictionary in _child.poll(now_msec):
			_take_line(String(entry["line"]), bool(entry["stderr"]))
		if _child.finished:
			_finish_step()
	if _child == null and _job == null:
		if _queue.is_empty():
			_end_session()
		else:
			_begin_job(_queue.pop_front())


func summary() -> Dictionary:
	var counts := {}
	for id: int in order:
		var row: Dictionary = rows[id]
		if int(row["parent"]) < 0:
			var name := Reader.state_name(int(row["state"]))
			counts[name] = int(counts.get(name, 0)) + 1
	return {"session": int(_session.get("id", -1)), "counts": counts, "steps_total": _steps_total, "steps_done": _steps_done,
			"elapsed_ms": (_now if _session_active else int(_session.get("ended_msec", _now))) - _session_started}


## The exact command a row's child ran (or would run), for a terminal.
func command_line(id: int) -> String:
	var row := row_of(id)
	if row.is_empty():
		return ""
	if not String(row["command"]).is_empty():
		return String(row["command"])
	var arguments: Array = []
	var tick_rate := int(ProjectSettings.get_setting("physics/common/physics_ticks_per_second", 60))
	if row["kind"] == "scenario":
		arguments = GateriScenarioVerify.record_route(String(row["path"]), runs_root().path_join("<session>/<n>-%s" % Job.slug_of(String(row["path"]))))
	elif row["kind"] == "tape":
		arguments = GateriScenarioVerify.replay_route(String(row["path"]), "<scenario>", -1, "")
	else:
		return ""
	return _quote_command(GateriScenarioVerify.child_arguments(String(_config["entry_script"]), tick_rate, arguments, String(_config["project_path"])), String(_config["executable"]))


func save_session(path: String) -> Error:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var saved: Array = []
	for id: int in order:
		var row: Dictionary = rows[id].duplicate(true)
		row["state"] = Reader.state_name(int(row["state"]))
		saved.append(row)
	var document := {"version": SESSION_VERSION, "next_row": _next_row, "rows": saved, "specs": _last_specs}
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(document, "\t"))
	return OK


func load_session(path: String) -> Error:
	if not FileAccess.file_exists(path):
		return ERR_FILE_NOT_FOUND
	var document: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not document is Dictionary or int((document as Dictionary).get("version", 0)) != SESSION_VERSION:
		return ERR_FILE_CORRUPT
	rows.clear()
	order.clear()
	for saved: Dictionary in (document as Dictionary).get("rows", []):
		var row := saved.duplicate(true)
		var state := Reader.state_from_name(String(row.get("state", "ERROR")))
		if state == Reader.State.QUEUED or state == Reader.State.RUNNING:
			state = Reader.State.ERROR
			row["reason"] = "interrupted: the editor closed while this was running"
		row["state"] = state
		for key: String in ["id", "parent", "elapsed_ms", "exit_code"]:
			row[key] = int(row.get(key, -1))
		rows[int(row["id"])] = row
		order.append(int(row["id"]))
	_next_row = int((document as Dictionary).get("next_row", order.size()))
	_last_specs = (document as Dictionary).get("specs", [])
	rows_changed.emit(PackedInt32Array(order))
	return OK


# --- sessions and jobs ---------------------------------------------------------------------------------------------------

func _spec(kind: StringName, subject: String, request := {}) -> Dictionary:
	return {"kind": String(kind), "subject": subject, "request": request}


func _expand(paths: PackedStringArray) -> PackedStringArray:
	var expanded := PackedStringArray()
	for path: String in paths:
		for spec: Dictionary in _expand_specs(path):
			expanded.append(String(spec["subject"]))
	return expanded


## A directory expands to the scenarios under it, sorted by path text; anything else is one scenario.
func _expand_specs(path: String) -> Array:
	var specs: Array = []
	if DirAccess.dir_exists_absolute(path):
		var under := PackedStringArray()
		for entry: Dictionary in Discovery.scenarios():
			if String(entry["path"]).begins_with(path.trim_suffix("/") + "/"):
				under.append(String(entry["path"]))
		under.sort()
		for member: String in under:
			specs.append(_spec(Job.RUN_SCENARIO, member))
	else:
		specs.append(_spec(Job.RUN_SCENARIO, path))
	return specs


func _start_session(specs: Array) -> int:
	if _session_active or specs.is_empty():
		return -1
	if before_session.is_valid():
		before_session.call()
	_last_specs = specs.duplicate(true)
	_session_jobs.clear()
	_session = {"id": _next_session, "ended_msec": 0}
	_next_session += 1
	_steps_total = 0
	_steps_done = 0
	_session_started = _now
	_cancelled = false
	var session_dir := _session_directory()
	DirAccess.make_dir_recursive_absolute(runs_root())
	var gdignore := runs_root().path_join(".gdignore")
	if not FileAccess.file_exists(gdignore):
		FileAccess.open(gdignore, FileAccess.WRITE).close()
	var changed := PackedInt32Array()
	for index: int in specs.size():
		var spec: Dictionary = specs[index]
		var job: RefCounted = Job.new()
		job.id = _next_job
		_next_job += 1
		job.kind = StringName(String(spec["kind"]))
		job.subject = String(spec["subject"])
		job.directory = session_dir.path_join("%d-%s" % [index, Job.slug_of(job.subject)])
		job.project_path = String(_config["project_path"])
		job.entry_script = String(_config["entry_script"])
		var request: Dictionary = spec["request"]
		if job.kind != Job.RUN_SCENARIO and job.kind != Job.VERIFY_TAPE:
			if not _build_registered(job, request):
				continue
		var row_kind := "tape" if job.kind == Job.VERIFY_TAPE else "scenario"
		var row := _find(row_kind, job.subject)
		if row.is_empty():
			var in_runs: bool = String(job.subject).begins_with(runs_root())
			row = _add_row(row_kind, _run_label(job.subject) if in_runs else job.subject.get_file(), job.subject, "run" if in_runs else "project", -1)
		job.row_id = int(row["id"])
		_clear_children(job.row_id, changed)
		_set_state(row, Reader.State.QUEUED, "", changed)
		row["output_dir"] = job.directory
		row["elapsed_ms"] = 0
		for step_name: String in job.step_names():
			var step := _add_row("step", step_name, job.subject, String(row["origin"]), job.row_id)
			step["state"] = Reader.State.QUEUED
			job.step_row_ids.append(int(step["id"]))
			changed.append(int(step["id"]))
			_steps_total += 1
		_queue.append(job)
		_session_jobs.append({"row_id": job.row_id, "spec": spec})
	if _queue.is_empty():
		return -1
	_session_active = true
	rows_changed.emit(changed)
	return int(_session["id"])


func _build_registered(job: RefCounted, request: Dictionary) -> bool:
	var slots: RefCounted = load(SLOTS_PATH).instance()
	for entry: Dictionary in slots.entries(&"job_kind"):
		if StringName(entry["id"]) == job.kind:
			job.fixed_steps = (entry["build"] as Callable).call(request, job.directory)
			if entry.has("entry_script"):
				job.entry_script = String(entry["entry_script"])
			return not job.fixed_steps.is_empty()
	return false


func _session_directory() -> String:
	var stamp := String(_config["stamp"])
	if stamp.is_empty():
		stamp = Time.get_datetime_string_from_system(true).replace(":", "-")
		var candidate := stamp
		var suffix := 1
		while DirAccess.dir_exists_absolute(runs_root().path_join(candidate)):
			suffix += 1
			candidate = "%s-%d" % [stamp, suffix]
		stamp = candidate
	_session["stamp"] = stamp
	return runs_root().path_join(stamp)


func _begin_job(job: RefCounted) -> void:
	_job = job
	var changed := PackedInt32Array()
	var row: Dictionary = rows[job.row_id]
	_set_state(row, Reader.State.RUNNING, "", changed)
	row["_started"] = _now
	rows_changed.emit(changed)
	DirAccess.make_dir_recursive_absolute(job.directory)
	_advance({})


## Hands the child the job's next step, or ends the job.
func _advance(previous: Dictionary) -> void:
	var step: Dictionary = _job.next_step(previous)
	if step.is_empty():
		_end_job("")
		return
	if step.has("ended"):
		_end_job(String(step["reason"]), int(step["ended"]))
		return
	# The job counts a step as taken when it hands it out, so the step it just returned is the one before the count.
	var step_row: Dictionary = rows[_job.step_row_ids[_job.step_index - 1]]
	var tick_rate := int(step["tick_rate"])
	var arguments := GateriScenarioVerify.child_arguments(String(step.get("entry_script", _job.entry_script)), tick_rate,
			step["arguments"], _job.project_path)
	var changed := PackedInt32Array()
	_set_state(step_row, Reader.State.RUNNING, "", changed)
	step_row["command"] = _quote_command(arguments, String(_config["executable"]))
	step_row["output_dir"] = _job.directory
	step_row["log_path"] = _job.directory.path_join("%s.log" % step["name"])
	_step_index = _job.step_row_ids.find(int(step_row["id"]))
	_step_started = _now
	_step_lines = PackedStringArray()
	_log = FileAccess.open(String(step_row["log_path"]), FileAccess.WRITE)
	_step_route = String(step["route"])
	_child = Child.new()
	if _child.start(String(_config["executable"]), arguments, _now, int(_config["timeout_ms"])) != OK:
		_finish_step()
	else:
		last_pid = int(_child.pid)
	rows_changed.emit(changed)


func _take_line(line: String, is_stderr: bool) -> void:
	if _log != null:
		_log.store_line(line)
	if line.begins_with("SCENARIO_") or line.contains("FOREIGN_DOMAIN") or line.to_lower().contains("leak"):
		_step_lines.append(line)
	elif is_stderr or not line.is_empty():
		_step_lines.append(line)
		if _step_lines.size() > KEPT_TAIL * 4:
			var keep := PackedStringArray()
			for kept: String in _step_lines:
				if kept.begins_with("SCENARIO_") or kept.contains("FOREIGN_DOMAIN"):
					keep.append(kept)
			keep.append_array(_step_lines.slice(_step_lines.size() - KEPT_TAIL))
			_step_lines = keep
	output_line.emit(_job.id if _job != null else -1, line, is_stderr)


func _finish_step() -> void:
	var step_row: Dictionary = rows[_job.step_row_ids[_step_index]]
	var exit_code := int(_child.exit_code)
	var verdict: Dictionary
	if _cancelled:
		verdict = Reader.read(_step_route, exit_code, _step_lines, _job.directory, true)
	elif _child.timed_out:
		verdict = {"state": Reader.State.ERROR, "reason": "timed out after %d s" % (int(_config["timeout_ms"]) / 1000), "divergence": {}, "ticks": -1, "hash": ""}
	elif _child.start_error != OK:
		verdict = {"state": Reader.State.ERROR, "reason": "the child engine could not be started", "divergence": {}, "ticks": -1, "hash": ""}
	else:
		verdict = Reader.read(_step_route, exit_code, _step_lines, _job.directory)
	_child = null
	if _log != null:
		_log.close()
		_log = null
	var changed := PackedInt32Array()
	_set_state(step_row, int(verdict["state"]), String(verdict["reason"]), changed)
	step_row["exit_code"] = exit_code
	step_row["elapsed_ms"] = _now - _step_started
	_steps_done += 1
	if not (verdict["divergence"] as Dictionary).is_empty():
		var found: Dictionary = verdict["divergence"]
		step_row["divergence"] = found
		var detail := _add_row("divergence", "tick %d  %s  expected %s got %s" % [found["tick"], found["field"], found["expected"], found["actual"]],
				String(step_row["path"]), String(step_row["origin"]), int(step_row["id"]))
		detail["state"] = Reader.State.DIVERGED
		detail["divergence"] = found
		detail["log_path"] = step_row["log_path"]
		detail["output_dir"] = step_row["output_dir"]
		changed.append(int(detail["id"]))
	rows_changed.emit(changed)
	if _cancelled:
		_end_job("")
		return
	_advance(verdict)


func _end_job(reason: String, forced := -1) -> void:
	var changed := PackedInt32Array()
	var row: Dictionary = rows[_job.row_id]
	var worst := forced
	var states: Array[int] = []
	for step_id: int in _job.step_row_ids:
		var step_row: Dictionary = rows[step_id]
		if int(step_row["state"]) == Reader.State.QUEUED:
			if forced >= 0:
				_set_state(step_row, forced, reason, changed)
			else:
				_set_state(step_row, Reader.State.IDLE, "not run", changed)
		states.append(int(step_row["state"]))
	if forced < 0:
		worst = _worst(states)
	if reason.is_empty() and worst != Reader.State.PASSED:
		reason = _first_reason(_job.step_row_ids)
	_set_state(row, worst, reason, changed)
	row["elapsed_ms"] = _now - int(row.get("_started", _now))
	row["output_dir"] = _job.directory
	_job = null
	rows_changed.emit(changed)


func _end_session() -> void:
	_session_active = false
	_cancelled = false
	_session["ended_msec"] = _now
	session_finished.emit(summary())


func _worst(states: Array[int]) -> int:
	var ran: Array[int] = []
	for state: int in states:
		if state != Reader.State.IDLE:
			ran.append(state)
	if ran.is_empty():
		return Reader.State.ERROR
	for candidate: int in Reader.WORST_FIRST:
		if ran.has(candidate):
			return candidate
	return Reader.State.ERROR


func _first_reason(step_ids: Array[int]) -> String:
	for step_id: int in step_ids:
		if int(rows[step_id]["state"]) not in [Reader.State.PASSED, Reader.State.IDLE, Reader.State.QUEUED]:
			return String(rows[step_id]["reason"])
	return ""


func _mark_unfinished(job: RefCounted, state: int, reason: String, changed: PackedInt32Array) -> void:
	var top: Dictionary = rows[job.row_id]
	_set_state(top, state, reason, changed)
	for step_id: int in job.step_row_ids:
		var step_row: Dictionary = rows[step_id]
		if int(step_row["state"]) in [Reader.State.QUEUED, Reader.State.RUNNING]:
			_set_state(step_row, state, reason, changed)


# --- rows ------------------------------------------------------------------------------------------------------------------

func _add_row(kind: String, label: String, path: String, origin: String, parent: int) -> Dictionary:
	var row := {"id": _next_row, "parent": parent, "kind": kind, "label": label, "path": path, "origin": origin,
			"state": Reader.State.IDLE, "reason": "", "elapsed_ms": 0, "exit_code": -1, "output_dir": "", "log_path": "",
			"command": "", "divergence": {}}
	rows[_next_row] = row
	order.append(_next_row)
	_next_row += 1
	return row


func _find(kind: String, path: String) -> Dictionary:
	for id: int in order:
		var row: Dictionary = rows[id]
		if int(row["parent"]) < 0 and row["kind"] == kind and row["path"] == path:
			return row
	return {}


func _remove_row(id: int) -> void:
	for child_id: int in children_of(id):
		_remove_row(child_id)
	rows.erase(id)
	order.erase(id)


func _clear_children(id: int, changed: PackedInt32Array) -> void:
	for child_id: int in children_of(id):
		_remove_row(child_id)
		changed.append(child_id)


func _set_state(row: Dictionary, state: int, reason: String, changed: PackedInt32Array) -> void:
	row["state"] = state
	row["reason"] = reason
	changed.append(int(row["id"]))


## A tape a run wrote is named by its session and job directories, since every one of them is called `tape.json`.
func _run_label(path: String) -> String:
	var job_dir := path.get_base_dir()
	return "%s/%s" % [job_dir.get_base_dir().get_file(), job_dir.get_file()] if path.get_file() == "tape.json" else path.get_file()


static func _default_runs_root() -> String:
	var setting := "gateri_replay/proof/artifact_root"
	var root := String(ProjectSettings.get_setting(setting, GateriScenarioProof.SETTINGS[setting]))
	return ProjectSettings.globalize_path(root).path_join("editor")


static func _quote_command(arguments: PackedStringArray, executable := "") -> String:
	var words := PackedStringArray()
	if not executable.is_empty():
		words.append(executable)
	words.append_array(arguments)
	var quoted := PackedStringArray()
	for word: String in words:
		quoted.append(_quote_word(word, OS.get_name()))
	return " ".join(quoted)


## One word for the shell of `os_name`: cmd and PowerShell take double quotes ; POSIX shells
## take single quotes.
static func _quote_word(word: String, os_name: String) -> String:
	if not (word.contains(" ") or word.contains("'") or word.contains("\"")):
		return word
	if os_name == "Windows":
		return '"%s"' % word.replace('"', '\\"')
	return "'%s'" % word.replace("'", "'\\''")
