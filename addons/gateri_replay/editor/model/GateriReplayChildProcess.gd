extends RefCounted
## One child engine: started with `OS.execute_with_pipe` so its own stdout and stderr are read while it runs, killed on
## request, and bounded by a wall-clock timeout. It never awaits; the model calls `poll(now_msec)` every frame.

var pid := -1
var exit_code := -1
var killed := false
var timed_out := false
var finished := false
var start_error := OK

var _stdio: FileAccess
var _stderr: FileAccess
var _started_msec := 0
var _timeout_msec := 0
var _out_tail := PackedByteArray()
var _err_tail := PackedByteArray()


## Starts the child. A failure to start is `start_error` and a finished child (exit code -1).
func start(executable: String, arguments: PackedStringArray, now_msec: int, timeout_msec: int) -> Error:
	_started_msec = now_msec
	_timeout_msec = timeout_msec
	var started := OS.execute_with_pipe(executable, arguments, false)
	if started.is_empty():
		start_error = ERR_CANT_CREATE
		finished = true
		return start_error
	pid = int(started["pid"])
	_stdio = started["stdio"]
	_stderr = started["stderr"]
	return OK


## Reads what both pipes hold now and ends the child when it has exited or is out of time. Returns the new complete
## lines as `{line, stderr}` dictionaries; a partial last line waits for its newline (or the end).
func poll(now_msec: int) -> Array[Dictionary]:
	var lines: Array[Dictionary] = []
	if finished:
		return lines
	_drain(_stdio, _out_tail, false, lines)
	_drain(_stderr, _err_tail, true, lines)
	if killed:
		lines.append_array(settle())
	elif not OS.is_process_running(pid):
		_end(lines)
	elif _timeout_msec > 0 and now_msec - _started_msec > _timeout_msec:
		timed_out = true
		kill()
	return lines


## Ends the child and everything it started that shares its process (the dock only starts leaf routes).
func kill() -> void:
	if pid > 0 and not killed and OS.is_process_running(pid):
		OS.kill(pid)
		killed = true


## After `kill()`: ends the read side and returns the last lines. `poll` calls it.
func settle() -> Array[Dictionary]:
	var lines: Array[Dictionary] = []
	if finished:
		return lines
	# `OS.kill` waits for the process it ended, so a killed child is gone here and asking the engine about its id is an error.
	_drain(_stdio, _out_tail, false, lines)
	_drain(_stderr, _err_tail, true, lines)
	_end(lines)
	return lines


func _end(lines: Array[Dictionary]) -> void:
	_drain(_stdio, _out_tail, false, lines)
	_drain(_stderr, _err_tail, true, lines)
	for entry: Array in [[_out_tail, false], [_err_tail, true]]:
		var tail: PackedByteArray = entry[0]
		if not tail.is_empty():
			lines.append({"line": tail.get_string_from_utf8(), "stderr": entry[1]})
			tail.clear()
	# A killed child's code says nothing, and the engine has no code to give for a process it ended by signal.
	exit_code = -1 if killed or pid <= 0 else OS.get_process_exit_code(pid)
	finished = true
	_stdio = null
	_stderr = null


static func _drain(pipe: FileAccess, tail: PackedByteArray, is_stderr: bool, lines: Array[Dictionary]) -> void:
	if pipe == null:
		return
	while true:
		var chunk := pipe.get_buffer(4096)
		if chunk.is_empty():
			break
		tail.append_array(chunk)
		var newline := tail.find(10)
		while newline >= 0:
			lines.append({"line": tail.slice(0, newline).get_string_from_utf8().trim_suffix("\r"), "stderr": is_stderr})
			var rest := tail.slice(newline + 1)
			tail.clear()
			tail.append_array(rest)
			newline = tail.find(10)
		if chunk.size() < 4096:
			break
