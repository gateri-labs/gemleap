class_name GateriScenarioJudgePolicy
extends Resource
## What a judge leaves out of a comparison and how it compares (the format notes): the prefixes to
## ignore, the "only" list, epsilon, `added=ignore`, the baseline policy and how many fields to report. It is the options
## of the reference script as a Resource, so a game keeps its policy in a file.
##
## What is never compared is declared once, by the channels, and the stream header carries it (2.6.1): the volatile paths
## and the channels that are not hashed (bookkeeping) on both sides, and under the baseline policy the channels declared
## outside it. `declare()` reads those lists from the headers; nothing here names a game's field.

## Prefixes added to what the headers declare: a path, a path prefix, a last segment, or a dotted tail.
@export var ignore: PackedStringArray = []
## Compare only these dotted path prefixes: how a gameplay divergence is told from the presentation riding in the sample.
@export var only: PackedStringArray = []
## Floats closer than this are equal.
@export var epsilon := 1e-6
## Drop every leaf that exists on one side only, and count the distinct paths dropped.
@export var added_ignore := false
## The baseline policy: also leave out the channels a header declares outside it (a run judged against a label recorded in
## another process).
@export var baseline := false
## How many differing fields a report lists.
@export var max_fields := 12
## Report one nominated tick instead of the first divergent one; -1 for the first divergence.
@export var at_tick := -1

var _declared := PackedStringArray()
var _ignored_cache := {}


## Reads the paths the headers leave out of every judge: each channel that is not hashed (and, under `baseline`, each that
## is outside it) as its owned paths, and every channel's volatile paths, with the scope's prefix.
func declare(headers: Array[Dictionary]) -> void:
	var paths := PackedStringArray()
	for header: Dictionary in headers:
		for scope_entry: Dictionary in header.get("scopes", []):
			var scope := String(scope_entry["scope"])
			var prefix := "" if scope == "runner" else "actors.%s." % scope
			for channel: Dictionary in scope_entry["channels"]:
				if not channel["hashed"] or (baseline and not channel.get("baseline", true)):
					for owned: String in channel["paths"]:
						paths.append(prefix + owned)
				for volatile: String in channel.get("volatile", []):
					paths.append(prefix + volatile)
	paths.append_array(ignore)
	_declared = PackedStringArray()
	for path in paths:
		if not _declared.has(path):
			_declared.append(path)
	_ignored_cache = {}


## True for a path the policy excludes: named in full (or as a prefix), by its last segment, or by a dotted tail
## (`foot_lock.support.id` matches that field wherever it is nested).
func is_ignored(path: String) -> bool:
	if _ignored_cache.has(path):
		return _ignored_cache[path]
	var leaf := path.rsplit(".", true, 1)[-1]
	var found := false
	for skip in _declared:
		if skip == leaf or path == skip or path.begins_with(skip + ".") or ("." in skip and path.ends_with("." + skip)):
			found = true
			break
	_ignored_cache[path] = found
	return found


## True when `path` is on, or on the way to, one of the requested subtrees (or none were requested).
func is_selected(path: String) -> bool:
	if only.is_empty() or path == "":
		return true
	for want in only:
		if path.begins_with(want) or want.begins_with(path):
			return true
	return false


## Reads `--epsilon=`, `--fields=`, `--ignore=`, `--only=`, `--at-tick=`, `--added=report|ignore` and `--policy=baseline`
## from `arguments`. `{"policy": GateriScenarioJudgePolicy, "rest": PackedStringArray, "error": String}`: `rest` holds what is not
## an option (the runs), and `error` is "" or the first option refused.
static func from_arguments(arguments: PackedStringArray) -> Dictionary:
	var policy := GateriScenarioJudgePolicy.new()
	var rest := PackedStringArray()
	for argument in arguments:
		if not argument.begins_with("--"):
			rest.append(argument)
			continue
		var name := argument.get_slice("=", 0)
		var value := argument.substr(name.length() + 1)
		match name:
			"--epsilon":
				policy.epsilon = value.to_float()
			"--fields":
				policy.max_fields = value.to_int()
			"--ignore":
				policy.ignore = _parts(value)
			"--only":
				policy.only = _parts(value)
			"--at-tick":
				policy.at_tick = value.to_int()
			"--policy":
				if value != "baseline":
					return {"policy": policy, "rest": rest, "error": "Unknown --policy: %s (baseline)" % value}
				policy.baseline = true
			"--added":
				if value != "report" and value != "ignore":
					return {"policy": policy, "rest": rest, "error": "Unknown --added mode: %s (report|ignore)" % value}
				policy.added_ignore = value == "ignore"
			_:
				return {"policy": policy, "rest": rest, "error": "Unknown option: %s" % argument}
	return {"policy": policy, "rest": rest, "error": ""}


static func _parts(value: String) -> PackedStringArray:
	var parts := PackedStringArray()
	for part in value.split(","):
		if part != "":
			parts.append(part)
	return parts
