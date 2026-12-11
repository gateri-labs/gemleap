class_name GateriScenarioJudge
extends RefCounted
## The first-divergence judge (the format notes): the reference script in GDScript,
## reading stream format 3 (`GateriScenarioTelemetryReader`). It names the first tick and field where two passes differ, or says
## they do not:
##
## 1. walk the two hash columns (and the semantic hash) to the first tick whose rows differ, which opens no tick text;
## 2. open that tick's block on both sides (verified: a block that disagrees with its own hashes stops the judge) and walk
##    the fields in text order, applying `GateriScenarioJudgePolicy`;
## 3. a tick whose hashes differ but whose fields do not (a float inside epsilon, a reordered key) is not a divergence:
##    the walk goes on to the next tick whose hashes differ;
## 4. report the tick, the field, both values, and exit with the documented code (0 none, 1 diverged, 2 refused).
##
## Below `full` the text of a pass is partial, and the judge has the hash columns alone: it says `SAME_HASH` or
## `HASH_MOVED tick=T channel=C` (the reference script), and the field-level answer comes from a rerun at
## `full`. Two streams whose hash columns differ in kind (a channel one has and the other lacks) cannot be skipped by
## hash, so every tick is walked, as the Python judge walks every tick.
##
## The output lines are the Python judge's, so a gate that reads them can move to this one without a change. Numbers are
## floats here (`JSON.parse_string()` reads every number as one): an integer above 2^53 loses its low bits, which is why
## the judge reports the field and the Python judge stays the gate until they agree.

const EXIT_SAME := 0
const EXIT_DIVERGED := 1
const EXIT_REFUSED := 2

var policy := GateriScenarioJudgePolicy.new()

var _fields: Array[Dictionary] = []
var _added := {}
# The block last read from each reader, by the reader's instance id: `{"position": int, "lines": PackedStringArray}`.
var _blocks := {}


## The streams a judge reads for `path`: a run directory's `telemetry.json.zst`, or the file itself.
static func stream_of(path: String, name: String = "telemetry.json") -> String:
	var base := path.path_join(name) if DirAccess.dir_exists_absolute(path) else path
	for candidate in [base, base + ".zst", base.trim_suffix(".json") + ".json.zst"]:
		if FileAccess.file_exists(candidate):
			return candidate
	return base


## Compares two passes: `{"code": int, "lines": PackedStringArray, "errors": PackedStringArray, "tick": int, "fields":
## Array[Dictionary]}`. `lines` is what the judge prints, `errors` what it prints to stderr; `tick` is -1 and `fields` empty
## when nothing diverged.
func judge(left_path: String, right_path: String) -> Dictionary:
	_fields = []
	_added = {}
	_blocks = {}
	var left := GateriScenarioTelemetryReader.new()
	var right := GateriScenarioTelemetryReader.new()
	for pair: Array in [[left, left_path], [right, right_path]]:
		var reader: GateriScenarioTelemetryReader = pair[0]
		if not FileAccess.file_exists(String(pair[1])):
			return _result(EXIT_REFUSED, [], ["REPLAY_DIVERGENCE missing %s" % pair[1]])
		if not reader.open(String(pair[1])):
			return _result(EXIT_REFUSED, ["REPLAY_DIVERGENCE unreadable: %s" % reader.error])
	policy.declare([left.header, right.header])
	if not _is_full(left.header) or not _is_full(right.header):
		return _hash_verdict(left, right)
	return _walk_streams(left, right)


## The command line of the `judge` route: `<run> [<run>] [options]` as the reference script takes them. One run
## compares its recording with its exact replay. Prints the result and returns the exit code.
static func run(arguments: PackedStringArray) -> int:
	var parsed := GateriScenarioJudgePolicy.from_arguments(arguments)
	var rest: PackedStringArray = parsed["rest"]
	if String(parsed["error"]) != "" or rest.is_empty() or rest.size() > 2:
		printerr(String(parsed["error"]) if String(parsed["error"]) != "" else "judge <run> [<run>] [--epsilon=E] [--fields=N] [--ignore=P,..] [--only=P,..] [--at-tick=N] [--added=report|ignore] [--policy=baseline]")
		return EXIT_REFUSED
	var instance := GateriScenarioJudge.new()
	instance.policy = parsed["policy"]
	var right := stream_of(rest[1]) if rest.size() == 2 else stream_of(rest[0], "telemetry_exact_replay.json")
	var verdict := instance.judge(stream_of(rest[0]), right)
	for line in verdict["lines"]:
		print(line)
	for line in verdict["errors"]:
		printerr(line)
	return int(verdict["code"])


func _result(code: int, lines: Array, errors: Array = []) -> Dictionary:
	return {"code": code, "lines": PackedStringArray(lines), "errors": PackedStringArray(errors), "tick": -1, "fields": []}


static func _is_full(header: Dictionary) -> bool:
	return not header.get("profile") is Dictionary or bool((header["profile"] as Dictionary).get("full", false))


# --------------------------------------------------------------------------------------------- hash columns alone


func _hash_verdict(left: GateriScenarioTelemetryReader, right: GateriScenarioTelemetryReader) -> Dictionary:
	var refusal := _incompatible(left.header, right.header)
	if refusal != "":
		return _result(EXIT_REFUSED, ["REFUSED %s" % refusal])
	var columns := _columns(left.header)
	var count := mini(left.rows.size(), right.rows.size())
	var semantic_moved := false
	var first_tick := -1
	var first_channel := ""
	for index in count:
		var a: Array = left.rows[index]
		var b: Array = right.rows[index]
		if a.slice(0, 2) != b.slice(0, 2):
			semantic_moved = true
		if first_tick >= 0 or a == b:
			continue
		for position in columns.size():
			if a[position + 2] != b[position + 2] and (bool(columns[position]["baseline"]) or not policy.baseline):
				first_tick = int(a[0])
				first_channel = String(columns[position]["name"])
				break
		if first_tick < 0 and a.slice(0, 2) != b.slice(0, 2):
			first_tick = int(a[0])
			first_channel = "semantic_state_hash"
	if first_tick < 0 and left.rows.size() != right.rows.size():
		first_tick = count
		first_channel = "ticks(%d against %d)" % [left.rows.size(), right.rows.size()]
	if first_tick < 0:
		var same := _result(EXIT_SAME, ["SAME_HASH ticks=%d" % right.rows.size()])
		return same
	var moved := _result(EXIT_DIVERGED, ["HASH_MOVED tick=%d channel=%s semantic=%s" % [first_tick, first_channel, "moved" if semantic_moved else "same"]])
	moved["tick"] = first_tick
	return moved


# What makes two headers incomparable by hash alone ("" when they compare): `behavior-hash-judge.py compatible`.
func _incompatible(base: Dictionary, run: Dictionary) -> String:
	for pair: Array in [["the label", base], ["the run", run]]:
		var header: Dictionary = pair[1]
		if int(header.get("stream_format", 0)) != 3 or not header.get("columns"):
			return "%s has no hash column" % pair[0]
		if header.get("hash") != "sha256":
			return "%s hashes with %s, not sha256" % [pair[0], header.get("hash")]
	if not _is_full(base):
		return "the label is not full detail"
	var off := PackedStringArray()
	if run.get("profile") is Dictionary:
		var details: Dictionary = (run["profile"] as Dictionary).get("details", {})
		for key: String in details:
			if details[key] == "off":
				off.append(key)
	off.sort()
	if not off.is_empty():
		return "the run has channels off (%s): it makes no identity claim, so it cannot say SAME_HASH" % ", ".join(off)
	var base_scopes := _scopes(base)
	var run_scopes := _scopes(run)
	var base_names := PackedStringArray(base_scopes.keys())
	var run_names := PackedStringArray(run_scopes.keys())
	base_names.sort()
	run_names.sort()
	if base_names != run_names:
		return "the scopes differ: %s against %s" % [base_names, run_names]
	for name in base_names:
		var a: Array = base_scopes[name]
		var b: Array = run_scopes[name]
		if a[0] != b[0]:
			return "packet schema of %s: %s against %s" % [name, a[0], b[0]]
		if a[1] != b[1]:
			return "channel table of %s differs" % name
	if base.get("runtime") != run.get("runtime"):
		return "runtime fingerprint: %s against %s" % [base.get("runtime"), run.get("runtime")]
	return ""


static func _scopes(header: Dictionary) -> Dictionary:
	var scopes := {}
	for scope_entry: Dictionary in header.get("scopes", []):
		scopes[String(scope_entry["scope"])] = [scope_entry.get("packet_schema"), scope_entry["channels"]]
	return scopes


# Each hash column of `header`, in column order: its name and whether the baseline policy compares it.
static func _columns(header: Dictionary) -> Array[Dictionary]:
	var columns: Array[Dictionary] = []
	for scope_entry: Dictionary in header.get("scopes", []):
		for channel: Dictionary in scope_entry["channels"]:
			if channel["hashed"]:
				columns.append({"name": "%s:%s" % [scope_entry["scope"], channel["id"]], "baseline": channel.get("baseline", true)})
	return columns


# --------------------------------------------------------------------------------------------- field by field


func _walk_streams(left: GateriScenarioTelemetryReader, right: GateriScenarioTelemetryReader) -> Dictionary:
	var skip_by_hash: bool = left.header.get("columns") == right.header.get("columns")
	var columns := _columns(left.header)
	var count := mini(left.rows.size(), right.rows.size())
	for index in count:
		var a: Array = left.rows[index]
		var b: Array = right.rows[index]
		if int(a[0]) != int(b[0]):
			return _result(EXIT_DIVERGED, ["REPLAY_DIVERGENCE tick stream misaligned at sample %d" % (index + 1)])
		if policy.at_tick >= 0:
			if int(a[0]) != policy.at_tick:
				continue
		elif skip_by_hash and not _moved(a, b, columns):
			continue
		var tick_left := _tick_at(left, index)
		var tick_right := _tick_at(right, index)
		if left.error != "" or right.error != "":
			return _result(EXIT_REFUSED, ["REPLAY_DIVERGENCE unreadable: %s" % (left.error if left.error != "" else right.error)])
		_fields = []
		_walk_dicts(tick_left, tick_right, "")
		if _fields.is_empty():
			if policy.at_tick >= 0:
				return _result(EXIT_SAME, ["REPLAY_DIVERGENCE none at tick=%d epsilon=%s%s" % [policy.at_tick, _g(policy.epsilon), _added_text()]])
			continue
		return _diverged(int(a[0]))
	if left.rows.size() != right.rows.size():
		return _result(EXIT_DIVERGED, ["REPLAY_DIVERGENCE streams differ in length after %d samples (%s ran out first)" % [
			count, "replay" if right.rows.size() < left.rows.size() else "recording"]])
	if policy.at_tick >= 0:
		return _result(EXIT_REFUSED, ["REPLAY_DIVERGENCE tick %d is not present in %d samples" % [policy.at_tick, count]])
	return _result(EXIT_SAME, ["REPLAY_DIVERGENCE none ticks=%d epsilon=%s%s" % [count, _g(policy.epsilon), _added_text()]])


# Whether two ticks' hash rows differ in the tick, the semantic hash or a hash column the policy compares.
func _moved(a: Array, b: Array, columns: Array[Dictionary]) -> bool:
	if a.slice(0, 2) != b.slice(0, 2):
		return true
	for position in columns.size():
		if a[position + 2] != b[position + 2] and (bool(columns[position]["baseline"]) or not policy.baseline):
			return true
	return false


# Sample `index`'s text, parsed. The block it lies in is read once and kept until another block is wanted.
func _tick_at(reader: GateriScenarioTelemetryReader, index: int) -> Dictionary:
	var position := reader.block_of(index)
	if position < 0:
		return {}
	var held: Dictionary = _blocks.get(reader.get_instance_id(), {"position": -1, "lines": PackedStringArray()})
	if int(held["position"]) != position:
		held = {"position": position, "lines": reader.read_block(position, true)}
		_blocks[reader.get_instance_id()] = held
	var lines: PackedStringArray = held["lines"]
	if lines.is_empty():
		return {}
	var json := JSON.new()
	if json.parse(lines[index - int(reader.blocks[position]["first"])]) != OK or not json.data is Dictionary:
		return {}
	return json.data


func _diverged(tick: int) -> Dictionary:
	var lines := PackedStringArray(["REPLAY_DIVERGENCE first_tick=%d fields=%d epsilon=%s%s" % [tick, _fields.size(), _g(policy.epsilon), _added_text()]])
	for index in mini(_fields.size(), policy.max_fields):
		var field := _fields[index]
		lines.append("  %s\n    recorded=%s\n    replayed=%s" % [
			field["path"], JSON.stringify(field["expected"], "", false, true), JSON.stringify(field["actual"], "", false, true)])
	if _fields.size() > policy.max_fields:
		lines.append("  ... %d more fields" % (_fields.size() - policy.max_fields))
	var verdict := _result(EXIT_DIVERGED, lines)
	verdict["tick"] = tick
	verdict["fields"] = _fields.duplicate()
	return verdict


func _added_text() -> String:
	return " added=%d" % _added.size() if not _added.is_empty() else ""


# Python's `%g` of an epsilon: `1e-06`, not `0.000001`, and `5`, not `5.0`.
static func _g(value: float) -> String:
	if value == 0.0 or (absf(value) >= 0.0001 and absf(value) < 1000000.0):
		return String.num(value).trim_suffix(".0")
	var exponent := floori(log(absf(value)) / log(10.0))
	return "%se%s%02d" % [String.num(value / pow(10.0, exponent)).trim_suffix(".0"), "-" if exponent < 0 else "+", absi(exponent)]


# The differences between two dictionaries, in text order: every key of `expected`, then the keys only `actual` has.
func _walk_dicts(expected: Dictionary, actual: Dictionary, prefix: String) -> void:
	for key: String in expected:
		var path := key if prefix == "" else "%s.%s" % [prefix, key]
		if actual.has(key):
			_walk_pair([expected[key], actual[key]], path)
		elif policy.is_selected(path) and not policy.is_ignored(path):
			_one_sided(path, [expected[key], "<missing>"])
	for key: String in actual:
		var path := key if prefix == "" else "%s.%s" % [prefix, key]
		if not expected.has(key) and policy.is_selected(path) and not policy.is_ignored(path):
			_one_sided(path, ["<missing>", actual[key]])


func _walk_arrays(expected: Array, actual: Array, prefix: String) -> void:
	if expected.size() != actual.size():
		_fields.append({"path": prefix, "expected": "<%d items>" % expected.size(), "actual": "<%d items>" % actual.size()})
		return
	for position in expected.size():
		_walk_pair([expected[position], actual[position]], "%s[%d]" % [prefix, position])


# `pair` is `[expected, actual]`: JSON values of any type, carried in an Array so that no variable has to be a Variant. Values
# of different types differ, and are never put to `==`: GDScript raises on a float against a String, and a walk that raised
# would report agreement.
func _walk_pair(pair: Array, path: String) -> void:
	var same_type := typeof(pair[0]) == typeof(pair[1])
	# An equal subtree can yield nothing under any epsilon, ignore or only list.
	if same_type and pair[0] == pair[1]:
		return
	if path != "" and (policy.is_ignored(path) or not policy.is_selected(path)):
		return
	if pair[0] is Dictionary and pair[1] is Dictionary:
		_walk_dicts(pair[0] as Dictionary, pair[1] as Dictionary, path)
	elif pair[0] is Array and pair[1] is Array:
		_walk_arrays(pair[0] as Array, pair[1] as Array, path)
	elif same_type and typeof(pair[0]) == TYPE_FLOAT and absf(float(pair[0]) - float(pair[1])) <= policy.epsilon:
		return
	else:
		_fields.append({"path": path, "expected": pair[0], "actual": pair[1]})


func _one_sided(path: String, pair: Array) -> void:
	if policy.added_ignore:
		_added[path] = true
	else:
		_fields.append({"path": path, "expected": pair[0], "actual": pair[1]})
