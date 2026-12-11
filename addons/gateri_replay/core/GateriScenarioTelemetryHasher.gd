class_name GateriScenarioTelemetryHasher
extends RefCounted
## Recomputes a stream format 3 tick's hash row from its text (the format notes).
##
## The writer (`GateriScenarioTelemetryStream`) composes each channel's text while it writes the tick; a reader has only the
## text, and a channel's hash is over the text as written (`"key":value` pieces in packet order, joined by commas, a
## volatile leaf as `null`, the pieces of channels nested inside it left out), so this walks the line's bytes and never
## parses and re-serialises a value: `JSON.parse_string()` turns `5` into `5.0`, and the hash would move. It is
## the reference script's `Hasher` in GDScript, built from the same header.
##
## `plan()` reads the header's scopes once; `row()` gives `{"row": [tick, semantic_state_hash, <hash or null a column>],
## "facts": {...}, "error": ""}` for one line. `facts` holds, for each table channel, `[its parent was on the tick, its
## value was written, its serial]`. A leaf that lies in no declared channel gives an `error` and an empty row.

const QUOTE := 34
const COMMA := 44
const OPEN_BRACE := 123
const CLOSE_BRACE := 125
const OPEN_BRACKET := 91
const CLOSE_BRACKET := 93
const BACKSLASH := 92

## The header's channels in plan order: each channel's description plus `scope` and `always` (its text is written on
## every tick under the stream's capture profile).
var channels: Array[Dictionary] = []
## Channel index of each hash column, and the column names (`scope:channel`), in column order.
var columns := PackedInt32Array()
var names := PackedStringArray()

var _top := {"k": {}, "c": -1, "v": false, "t": []}
var _bytes := PackedByteArray()
var _pieces: Array = []
var _facts := {}
var _tick := 0
var _semantic := ""
var _has_semantic := false
var _error := ""
var _hasher := HashingContext.new()


## Builds the plan from a stream header. Returns "" or what is wrong with it.
func plan(header: Dictionary) -> String:
	var details: Dictionary = {}
	if header.get("profile") is Dictionary:
		details = (header["profile"] as Dictionary).get("details", {})
	var actors := _make_node()
	for scope_entry: Dictionary in header.get("scopes", []):
		var scope := String(scope_entry["scope"])
		var holder := _top if scope == "runner" else _make_node()
		var root: Dictionary = holder["k"]
		for channel: Dictionary in scope_entry["channels"]:
			var index := channels.size()
			var detail := String(details.get("%s:%s" % [scope, channel["id"]], "every_tick"))
			var table := String(channel["kind"]) == "table"
			var entry := channel.duplicate()
			entry["scope"] = scope
			entry["always"] = detail == "every_tick" or (detail == "on_change" and table)
			channels.append(entry)
			for path: String in channel["paths"]:
				_node(root, path)["c"] = index
				if table:
					_node(root, path + "_serial")["c"] = index
					var parent := path.rsplit(".", true, 1)[0] if "." in path else ""
					((_node(root, parent) if parent != "" else holder)["t"] as Array).append(index)
			for path: String in channel.get("volatile", []):
				_node(root, path)["v"] = true
			if channel["hashed"]:
				columns.append(index)
				names.append("%s:%s" % [scope, channel["id"]])
		if scope != "runner":
			(actors["k"] as Dictionary)[scope] = holder
	(_top["k"] as Dictionary)["actors"] = actors
	if header.has("columns") and header["columns"] != null and PackedStringArray(header["columns"]) != names:
		return "header columns %s disagree with its channel table %s" % [header["columns"], names]
	return ""


## The packet path a channel's refusals name: its first path under its scope's prefix.
func packet_path(channel: Dictionary) -> String:
	var prefix := "" if channel["scope"] == "runner" else "actors.%s." % channel["scope"]
	return prefix + String((channel["paths"] as Array)[0])


func row(line: String) -> Dictionary:
	_bytes = line.to_utf8_buffer()
	_pieces = []
	_pieces.resize(channels.size())
	for index in channels.size():
		_pieces[index] = PackedByteArray()
	_facts = {}
	_tick = 0
	_semantic = ""
	_has_semantic = false
	_error = ""
	var sink := PackedByteArray()
	var end := _object(0, _top, -1, "", sink, true)
	if _error == "" and end != _bytes.size():
		_error = "trailing text after the sample"
	if _error != "":
		return {"row": [], "facts": {}, "error": _error}
	var out: Array = [_tick, _semantic if _has_semantic else null]
	for index: int in columns:
		var joined: PackedByteArray = _pieces[index]
		if joined.is_empty():
			out.append(null)
			continue
		_hasher.start(HashingContext.HASH_SHA256)
		_hasher.update(joined)
		out.append(_hasher.finish().hex_encode())
	return {"row": out, "facts": _facts, "error": ""}


static func _make_node() -> Dictionary:
	return {"k": {}, "c": -1, "v": false, "t": []}


static func _node(root: Dictionary, path: String) -> Dictionary:
	var children := root
	var node: Dictionary = {}
	for step: String in path.split("."):
		if not children.has(step):
			children[step] = _make_node()
		node = children[step]
		children = node["k"]
	return node


# The text of the object at `i` (its `{`), appended to `out` as the composer writes it: `{`, the members that belong to
# `owner`'s hash joined by commas, `}`. Members that start a channel go to that channel's pieces and not to `out`.
# Returns the index after the object's `}`, or -1 with `_error` set.
func _object(i: int, holder: Dictionary, owner: int, where: String, out: PackedByteArray, top: bool = false) -> int:
	var b := _bytes
	var n := b.size()
	if i >= n or b[i] != OPEN_BRACE:
		_error = "expected an object at %s" % (where if where != "" else "the sample")
		return -1
	for table: int in holder["t"]:
		_fact(table)[0] = true
	var children: Dictionary = holder["k"]
	var j := i + 1
	out.append(OPEN_BRACE)
	if j < n and b[j] == CLOSE_BRACE:
		out.append(CLOSE_BRACE)
		return j + 1
	var members := 0
	var end := j
	while true:
		if j >= n or b[j] != QUOTE:
			_error = "malformed object at %s" % where
			return -1
		var close := _string_close(b, j + 1)
		if close < 0 or close + 1 >= n:
			_error = "unterminated key at %s" % where
			return -1
		var key := _key_of(b, j + 1, close)
		var head := b.slice(j, close + 2)
		var start := close + 2
		var node: Dictionary = children.get(key, {})
		var member_text := PackedByteArray()
		if node.is_empty():
			if owner < 0:
				_error = "telemetry path %s%s lies in no declared channel" % [where, key]
				return -1
			end = _skip(b, start)
			member_text = b.slice(j, end)
		elif int(node["c"]) >= 0:
			var index := int(node["c"])
			var channel := channels[index]
			var piece := PackedByteArray()
			if not (node["k"] as Dictionary).is_empty() and start < n and b[start] == OPEN_BRACE:
				piece.append_array(head)
				end = _object(start, node, index, where + key + ".", piece)
				if end < 0:
					return -1
			else:
				end = _skip(b, start)
				if end < 0:
					_error = "unterminated value at %s%s" % [where, key]
					return -1
				piece = b.slice(j, end)
				if top:
					_top_value(key, b.slice(start, end))
				if channel["kind"] == "table":
					var fact := _fact(index)
					if key == String((channel["paths"] as Array)[0]).rsplit(".", true, 1)[-1] + "_serial":
						fact[2] = int(b.slice(start, end).get_string_from_utf8())
					else:
						fact[1] = true
			if channel["hashed"]:
				var joined: PackedByteArray = _pieces[index]
				if not joined.is_empty():
					joined.append(COMMA)
				joined.append_array(piece)
				_pieces[index] = joined
		elif node["v"]:
			end = _skip(b, start)
			member_text = head.duplicate()
			member_text.append_array("null".to_utf8_buffer())
		else:
			# An empty object holds no leaf, so it needs no channel (an actor with none in the recorded set).
			if start < n and b[start] == OPEN_BRACE and (not (node["k"] as Dictionary).is_empty() or (start + 1 < n and b[start + 1] == CLOSE_BRACE)):
				var inner := PackedByteArray()
				end = _object(start, node, owner, where + key + ".", inner)
				if end < 0:
					return -1
				member_text = head.duplicate()
				member_text.append_array(inner)
			else:
				if owner < 0:
					_error = "telemetry path %s%s lies in no declared channel" % [where, key]
					return -1
				end = _skip(b, start)
				member_text = head.duplicate()
				member_text.append_array(b.slice(start, end))
		if end < 0 or end >= n:
			_error = "unterminated value at %s%s" % [where, key]
			return -1
		if not member_text.is_empty():
			if members > 0:
				out.append(COMMA)
			members += 1
			out.append_array(member_text)
		if b[end] == CLOSE_BRACE:
			break
		if b[end] != COMMA:
			_error = "malformed object at %s%s" % [where, key]
			return -1
		j = end + 1
	out.append(CLOSE_BRACE)
	return end + 1


func _fact(index: int) -> Array:
	if not _facts.has(index):
		_facts[index] = [false, false, null]
	return _facts[index]


func _top_value(key: String, text: PackedByteArray) -> void:
	if key == "tick":
		_tick = int(text.get_string_from_utf8())
	elif key == "semantic_state_hash":
		var json := JSON.new()
		if json.parse(text.get_string_from_utf8()) == OK and json.data is String:
			_semantic = json.data
			_has_semantic = true


# The index of the quote that closes the string whose first character is at `i`, or -1.
static func _string_close(b: PackedByteArray, i: int) -> int:
	var n := b.size()
	while i < n:
		var c := b[i]
		if c == BACKSLASH:
			i += 2
		elif c == QUOTE:
			return i
		else:
			i += 1
	return -1


static func _key_of(b: PackedByteArray, from: int, close: int) -> String:
	var raw := b.slice(from, close)
	if raw.find(BACKSLASH) < 0:
		return raw.get_string_from_utf8()
	var json := JSON.new()
	if json.parse('"%s"' % raw.get_string_from_utf8()) == OK and json.data is String:
		return json.data
	return raw.get_string_from_utf8()


# The index after the JSON value that starts at `i`: a string, an object or array (strings inside it skipped, so a
# bracket in one does not count), or a number or literal up to the next `,`, `}` or `]`. -1 when the text ends first.
static func _skip(b: PackedByteArray, i: int) -> int:
	var n := b.size()
	if i >= n:
		return -1
	var c := b[i]
	if c == QUOTE:
		var close := _string_close(b, i + 1)
		return close + 1 if close >= 0 else -1
	if c == OPEN_BRACE or c == OPEN_BRACKET:
		var depth := 0
		while i < n:
			c = b[i]
			if c == QUOTE:
				i += 1
				while i < n:
					c = b[i]
					if c == BACKSLASH:
						i += 2
					elif c == QUOTE:
						break
					else:
						i += 1
			elif c == OPEN_BRACE or c == OPEN_BRACKET:
				depth += 1
			elif c == CLOSE_BRACE or c == CLOSE_BRACKET:
				depth -= 1
				if depth == 0:
					return i + 1
			i += 1
		return -1
	while i < n:
		c = b[i]
		if c == COMMA or c == CLOSE_BRACE or c == CLOSE_BRACKET:
			break
		i += 1
	return i
