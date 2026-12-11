class_name GateriScriptErrorWatch
extends Logger
## Counts the script errors the engine reports while a proof runs. A host hook that fails (a call on null, a bad cast) is an
## engine script error: the hook returns nothing and the run goes on, so a world that never built still "completes" and replays
## exactly. The proof reads this before it calls a run completed.

var _mutex := Mutex.new()
var _errors := PackedStringArray()


func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
	if error_type != Logger.ERROR_TYPE_SCRIPT:
		return
	_mutex.lock()
	_errors.append("%s (%s:%d in %s)" % [rationale if not rationale.is_empty() else code, file, line, function])
	_mutex.unlock()


func count() -> int:
	_mutex.lock()
	var found := _errors.size()
	_mutex.unlock()
	return found


## "N script error(s) ..., the first: <text>" or "" when none were raised.
func summary() -> String:
	_mutex.lock()
	var text := "" if _errors.is_empty() else "%d script error%s raised by the game's own scripts, the first: %s" % [_errors.size(), "" if _errors.size() == 1 else "s", _errors[0]]
	_mutex.unlock()
	return text
