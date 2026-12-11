class_name GateriRecordedSampleIntegrity
extends RefCounted
## A recorded sample does not change after it is recorded (the format notes).
##
## The recorded stream shares objects with the live game: a game's slow tables are one object per source
## and the packet is built without deep copies, so a writer that held a sample and wrote it later
## would write what the game had changed it to. This keeps each sample's text as the runner takes it
## (`JSON.stringify`, the engine's own) and compares it with the line the stream wrote for it, so it also proves that
## the stream's composed text is exactly the engine's (`GateriScenarioTelemetryStream`). A change names the first tick and
## path that moved.
##
## Test-only: a proof run arms it when its environment says so (`GateriScenarioProof`, `<prefix>SAMPLE_INTEGRITY=1`)
## Nothing else arms it, and it only reads.

var _runner: GateriScenarioRunner
var _texts: PackedStringArray = []


## A watcher on `runner`'s current pass, or null when the run is not armed.
static func watch(runner: GateriScenarioRunner, armed: bool) -> GateriRecordedSampleIntegrity:
	return GateriRecordedSampleIntegrity.new(runner) if armed else null


func _init(runner: GateriScenarioRunner) -> void:
	_runner = runner
	_runner.tick_advanced.connect(_keep)


## "" when every line of the closed stream at `stream_path` is the text its sample had when it was taken, else the
## first changed sample's tick and path.
func first_change(stream_path: String) -> String:
	_runner.tick_advanced.disconnect(_keep)
	var read := GateriScenarioTelemetryStream.read_lines(stream_path)
	if String(read["error"]) != "":
		return "stream %s" % String(read["error"])
	var lines: PackedStringArray = read["lines"]
	if lines.size() != _texts.size():
		return "samples=%d lines=%d" % [_texts.size(), lines.size()]
	for index in lines.size():
		if lines[index] != _texts[index]:
			var kept := JSON.parse_string(_texts[index]) as Dictionary
			var written := JSON.parse_string(lines[index]) as Dictionary
			return "tick=%d path=%s" % [int(kept.get("tick", -1)), _dictionary_path(written, kept, "")]
	return ""


# The runner's sample of the tick that just ended, taken in the same physics frame as the stream wrote it.
func _keep(_tick: int, _gameplay_us: int) -> void:
	_texts.append(JSON.stringify(_runner.last_telemetry_sample(), "", false, true))


## The first path under which `held` and `kept` differ. Both are parsed from the stream's text, so a type the text
## cannot carry (an int read back as a float) is not a difference; a key one side lacks is a difference at that key.
static func _dictionary_path(held: Dictionary, kept: Dictionary, path: String) -> String:
	var keys: Array = held.keys()
	for key: String in kept.keys():
		if not held.has(key):
			keys.append(key)
	for key: String in keys:
		if JSON.stringify(held.get(key), "", false, true) != JSON.stringify(kept.get(key), "", false, true):
			var child := "%s.%s" % [path, key] if path != "" else key
			if held.get(key) is Dictionary and kept.get(key) is Dictionary:
				return _dictionary_path(held[key], kept[key], child)
			if held.get(key) is Array and kept.get(key) is Array:
				return _array_path(held[key], kept[key], child)
			return child
	return path


## As `_dictionary_path()`, for two arrays; arrays of different lengths differ as a whole.
static func _array_path(held: Array, kept: Array, path: String) -> String:
	if held.size() != kept.size():
		return path
	for index in held.size():
		if JSON.stringify(held[index], "", false, true) != JSON.stringify(kept[index], "", false, true):
			var child := "%s[%d]" % [path, index]
			if held[index] is Dictionary and kept[index] is Dictionary:
				return _dictionary_path(held[index], kept[index], child)
			if held[index] is Array and kept[index] is Array:
				return _array_path(held[index], kept[index], child)
			return child
	return path
