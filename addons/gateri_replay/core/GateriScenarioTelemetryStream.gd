class_name GateriScenarioTelemetryStream
extends RefCounted
## Stream format 3 (the format notes): one pass's telemetry written as the run goes, with a hash
## of every hashed channel on every tick. Nothing of the pass is held beyond the block being filled.
##
## The file is a sequence of zstd frames. Skippable frames (magic `SKIPPABLE`, then the payload's length, both 32-bit
## little-endian) carry the stream header, one block header per block and a trailer; between them, one regular zstd
## frame per block holds that block's ticks as format 2 wrote them: one compact JSON element a line, `[`, `,` and `]`
## included. A plain zstd decoder skips the skippable frames, so it reads back format 2's text byte for byte.
##
## - Header: one JSON object (`stream_format`, the channel set, the scopes with their channel tables, the hash columns,
##   the block size, and what the caller adds: scenario and tape identities, tick rate, runtime).
## - Block header: one JSON line (`block`, `first`, `ticks`, `first_tick`, `raw`, `zstd`, `hash_raw`, `hash_zstd`),
##   then the zstd frame of the block's hash rows: one JSON array a tick, `[tick, semantic_state_hash, <one SHA-256 hex
##   a column, null where the channel is absent>]`. `raw` is what `decompress()` needs, `zstd` what to read.
## - Trailer: `{"end": true, "samples": n, "blocks": k, "error": ""}`. A stream without one is incomplete.
##
## A capture profile (`GateriScenarioCaptureProfile`, its detail of each channel in its scope's `details`) leaves some channels'
## text out on some ticks; their hashes are written on every tick all the same, so a tick's hash row is the same at every
## profile. The header names each column's detail (`profile`).
##
## The channel hash is SHA-256 of the channel's text as this stream writes it at full detail: the `"key":value` pieces of its paths in
## packet order joined by commas, its volatile paths written as `null` and the pieces of channels nested inside it left
## out. It is a function of the written text alone, so any reader recomputes it (the reference script).

const STREAM_FORMAT := 3
## zstd's skippable frame magic, the last of its sixteen (RFC 8878 3.1.2).
const SKIPPABLE := 0x184D2A5E
const BLOCK_TICKS := 64

var _file: FileAccess
var _path := ""
var _channels: Array[GateriScenarioTelemetryChannel] = []
var _columns: PackedInt32Array = []
var _root: Dictionary = {}
var _heads: Dictionary = {}
# Per channel, this tick's `"key":value` texts. An Array: a packed array read out of an Array with `as` is a copy.
var _pieces: Array = []
# The tick being written, as tokens joined once; the block's text so far as UTF-8 (a block of ticks is megabytes, and
# building it as one String copies it at every concatenation).
var _line := PackedStringArray()
var _block := PackedByteArray()
var _block_ticks := 0
var _rows := PackedStringArray()
var _first_tick := 0
var _scenario := ""
var _tick := 0
var _samples := 0
var _blocks := 0
var _error := ""
# Per channel, how its text is written (`WRITE_*`), N of `every_nth:<N>`, its last written text (`on_change`), and
# whether it and every channel inside it are written on every tick, so its text goes straight into the line.
var _write := PackedInt32Array()
var _nth := PackedInt32Array()
var _last_text := PackedStringArray()
var _direct: Array[bool] = []
var _no_node := {"k": {}, "c": -1, "v": false}

enum { WRITE_ALWAYS, WRITE_NTH, WRITE_ON_CHANGE, WRITE_NEVER }


## `scopes`: `[{"scope": "runner" or an actor id, "channels": Array[GateriScenarioTelemetryChannel], "details":
## PackedStringArray, ...}]`, the runner's first; `details` (one `GateriScenarioCaptureProfile` detail a channel, every tick when
## absent) is how each channel's text is written, and every other key of a scope is copied into the header beside its
## channel table. `header` is the caller's part.
func open(path: String, header: Dictionary, scopes: Array) -> Error:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	_file = FileAccess.open(path, FileAccess.WRITE)
	if _file == null:
		return FileAccess.get_open_error()
	_path = path
	if header.get("scenario") is Dictionary:
		_scenario = String((header["scenario"] as Dictionary).get("name", ""))
	var described: Array[Dictionary] = []
	var columns := PackedStringArray()
	var actors := {}
	for scope_variant in scopes:
		var scope := scope_variant as Dictionary
		var name := String(scope["scope"])
		var root := _root if name == "runner" else {}
		var table: Array[Dictionary] = []
		var details: PackedStringArray = scope.get("details", PackedStringArray())
		var first := _channels.size()
		for channel: GateriScenarioTelemetryChannel in scope["channels"]:
			var index := _channels.size()
			_channels.append(channel)
			_plan_write(channel, details[index - first] if index - first < details.size() else GateriScenarioCaptureProfile.EVERY_TICK)
			table.append(channel.describe())
			_plan(root, channel, index)
			if channel.hashed:
				_columns.append(index)
				columns.append("%s:%s" % [name, String(channel.id)])
		if name != "runner":
			actors[name] = {"k": root, "c": -1, "v": false}
		_plan_direct(first)
		var entry := scope.duplicate()
		entry.erase("channels")
		entry.erase("details")
		entry["channels"] = table
		described.append(entry)
	_root["actors"] = {"k": actors, "c": -1, "v": false}
	var full_header := header.duplicate()
	full_header["stream_format"] = STREAM_FORMAT
	full_header["hash"] = "sha256"
	full_header["block_ticks"] = BLOCK_TICKS
	full_header["scopes"] = described
	full_header["columns"] = columns
	_skippable(JSON.stringify(full_header, "", false, true).to_utf8_buffer())
	_pieces.resize(_channels.size())
	return OK


func is_open() -> bool:
	return _file != null


func path() -> String:
	return _path


## The first problem the stream met ("" when none): a leaf that lies in no declared channel, or a failed write.
func error() -> String:
	return _error


## Writes one sample: its text now, so a value the game changes later cannot reach it.
func append(sample: Dictionary) -> void:
	if _file == null:
		return
	if _block_ticks == BLOCK_TICKS:
		_flush(false)
	for index in _pieces.size():
		_pieces[index] = []
	_tick = int(sample.get("tick", _samples))
	if _block_ticks == 0:
		_first_tick = _tick
	_line.clear()
	_line.append("[\n" if _samples == 0 else ",\n")
	_object(sample, _root, -1, "", _line)
	_block.append_array("".join(_line).to_utf8_buffer())
	_block_ticks += 1
	var row: Array = [sample.get("tick", _samples), sample.get("semantic_state_hash", null)]
	for index: int in _columns:
		var pieces: Array = _pieces[index]
		row.append(",".join(PackedStringArray(pieces)).sha256_text() if not pieces.is_empty() else null)
	_rows.append(JSON.stringify(row, "", false, true))
	_samples += 1


## Writes the last block and the trailer and closes the file. Returns `{samples, blocks, error}`.
func close() -> Dictionary:
	if _file == null:
		return {"samples": _samples, "blocks": _blocks, "error": _error}
	_flush(true)
	_skippable(JSON.stringify({"end": true, "samples": _samples, "blocks": _blocks, "error": _error}, "", false, true).to_utf8_buffer())
	if _file.get_error() != OK and _error == "":
		_error = "write failed (%s)" % error_string(_file.get_error())
	_file.close()
	_file = null
	return {"samples": _samples, "blocks": _blocks, "error": _error}


## The tick lines of a closed stream, as format 2 wrote them, and its header: `{header, lines, error}`. Checks each
## block's length; the hash columns are the Python reader's (`telemetry_io.py`).
static func read_lines(path: String) -> Dictionary:
	var result := {"header": {}, "lines": PackedStringArray(), "error": ""}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		result["error"] = "cannot open %s" % path
		return result
	var payload := _read_skippable(file)
	result["header"] = JSON.parse_string(payload.get_string_from_utf8()) if not payload.is_empty() else {}
	var lines := PackedStringArray()
	while true:
		payload = _read_skippable(file)
		if payload.is_empty():
			result["error"] = "%s ends without a trailer" % path
			break
		var cut := payload.find(10)
		var json := JSON.new()
		if json.parse(payload.slice(0, cut if cut >= 0 else payload.size()).get_string_from_utf8()) != OK or not json.data is Dictionary:
			result["error"] = "%s has an unreadable block header" % path
			break
		var block: Dictionary = json.data
		if block.has("end"):
			break
		var raw := file.get_buffer(int(block["zstd"])).decompress(int(block["raw"]), FileAccess.COMPRESSION_ZSTD)
		if raw.size() != int(block["raw"]):
			result["error"] = "%s block %d holds %d bytes, not %d" % [path, int(block["block"]), raw.size(), int(block["raw"])]
			break
		for line: String in raw.get_string_from_utf8().split("\n"):
			if line in ["[", "]", ",", "", "[]"]:
				continue
			lines.append(line.trim_suffix(","))
	result["lines"] = lines
	return result


static func _read_skippable(file: FileAccess) -> PackedByteArray:
	if file.get_position() + 8 > file.get_length() or file.get_32() != SKIPPABLE:
		return PackedByteArray()
	return file.get_buffer(file.get_32())


func _skippable(payload: PackedByteArray) -> void:
	_file.store_32(SKIPPABLE)
	_file.store_32(payload.size())
	_file.store_buffer(payload)


# Format 2's text is `[`, the ticks joined by `,` and a line break, then `]`; each block holds its share of it (each
# tick carries its own leading `[` or `,`), so the frames decompress, in order, to that text.
func _flush(last: bool) -> void:
	if last:
		_block.append_array(("\n]" if _samples > 0 else "[]").to_utf8_buffer())
	var packed := _block.compress(FileAccess.COMPRESSION_ZSTD)
	var rows := "\n".join(_rows).to_utf8_buffer()
	var packed_rows := rows.compress(FileAccess.COMPRESSION_ZSTD) if not rows.is_empty() else PackedByteArray()
	var block := {
		"block": _blocks, "first": _samples - _block_ticks, "ticks": _block_ticks, "first_tick": _first_tick,
		"raw": _block.size(), "zstd": packed.size(), "hash_raw": rows.size(), "hash_zstd": packed_rows.size(),
	}
	var payload := (JSON.stringify(block, "", false, true) + "\n").to_utf8_buffer()
	payload.append_array(packed_rows)
	_skippable(payload)
	_file.store_buffer(packed)
	_blocks += 1
	_block = PackedByteArray()
	_block_ticks = 0
	_rows.clear()


# A node of the composer's plan: `k` its children by key, `c` the channel that starts there (-1: none), `v` true on a
# volatile leaf. A table channel also owns its `<key>_serial` sibling.
func _plan(root: Dictionary, channel: GateriScenarioTelemetryChannel, index: int) -> void:
	for path: String in channel.owned_paths():
		_node(root, path)["c"] = index
		if channel.kind == GateriScenarioTelemetryChannel.Kind.TABLE:
			_node(root, path + "_serial")["c"] = index
	for path: String in channel.volatile:
		_node(root, path)["v"] = true


static func _node(root: Dictionary, path: String) -> Dictionary:
	var children := root
	var node: Dictionary = {}
	for step: String in path.split("."):
		if not children.has(step):
			children[step] = {"k": {}, "c": -1, "v": false}
		node = children[step]
		children = node["k"]
	return node


# Writes `object`'s text into `_line` exactly as `JSON.stringify(object, "", false, true)` writes it (core/io/json.cpp,
# `_stringify`: `{`, each `"key":value` in insertion order joined by `,`, `}`), member by member so that each channel's
# text is collected on the way: `hashed` receives the text `owner`'s hash reads (volatile leaves as `null`, nested
# channels left out, each of which collects its own). A member outside every channel where no channel owns the object is
# an error.
func _object(object: Dictionary, children: Dictionary, owner: int, where: String, hashed: PackedStringArray) -> void:
	_line.append("{")
	if owner >= 0:
		hashed.append("{")
	var written_any := false
	var hashed_any := false
	for key in object:
		var name := String(key)
		var head: String = _heads.get(name, "")
		if head == "":
			head = JSON.stringify(name) + ":"
			_heads[name] = head
		var known := children.has(name)
		var node: Dictionary = children[name] if known else _no_node
		var channel: int = node["c"]
		if channel >= 0 and not _direct[channel]:
			written_any = _held(object, name, head, node, channel, where, written_any) or written_any
			continue
		if written_any:
			_line.append(",")
		written_any = true
		if not known:
			var piece := head + JSON.stringify(object[key], "", false, true)
			_line.append(piece)
			if owner >= 0:
				if hashed_any:
					hashed.append(",")
				hashed_any = true
				hashed.append(piece)
			elif _error == "":
				_error = _unowned(where + name)
				push_error("GateriScenarioTelemetryStream: " + _error)
			continue
		if channel >= 0:
			_line.append(head)
			var own := PackedStringArray([head])
			_member(object, name, node, channel, where + name + ".", own)
			if _channels[channel].hashed:
				(_pieces[channel] as Array).append("".join(own))
			continue
		if node["v"]:
			_line.append(head + JSON.stringify(object[key], "", false, true))
			if owner >= 0:
				if hashed_any:
					hashed.append(",")
				hashed_any = true
				hashed.append(head + "null")
			continue
		_line.append(head)
		if owner >= 0:
			if hashed_any:
				hashed.append(",")
			hashed_any = true
			hashed.append(head)
		_member(object, name, node, owner, where + name + ".", hashed)
	_line.append("}")
	if owner >= 0:
		hashed.append("}")


# A channel member the profile does not write on every tick: its text is built all the same, for its hash, and joins
# the line only when `_writes()` says so this tick. Returns whether it was written.
func _held(object: Dictionary, name: String, head: String, node: Dictionary, channel: int, where: String, after: bool) -> bool:
	var line := _line
	_line = PackedStringArray()
	var own := PackedStringArray([head])
	_member(object, name, node, channel, where + name + ".", own)
	var text := "".join(_line)
	_line = line
	line = PackedStringArray()
	if _channels[channel].hashed:
		(_pieces[channel] as Array).append("".join(own))
	if not _writes(channel, text):
		return false
	if after:
		_line.append(",")
	_line.append(head)
	_line.append(text)
	return true


func _writes(channel: int, text: String) -> bool:
	match _write[channel]:
		WRITE_ALWAYS:
			return true
		WRITE_NTH:
			return _tick % _nth[channel] == 0
		WRITE_ON_CHANGE:
			if text == _last_text[channel]:
				return false
			_last_text[channel] = text
			return true
	return false


func _plan_write(channel: GateriScenarioTelemetryChannel, detail: String) -> void:
	var mode := WRITE_NEVER
	if detail == GateriScenarioCaptureProfile.EVERY_TICK or (detail == GateriScenarioCaptureProfile.ON_CHANGE and channel.kind == GateriScenarioTelemetryChannel.Kind.TABLE):
		mode = WRITE_ALWAYS
	elif detail == GateriScenarioCaptureProfile.ON_CHANGE:
		mode = WRITE_ON_CHANGE
	elif detail.begins_with(GateriScenarioCaptureProfile.EVERY_NTH + ":"):
		mode = WRITE_NTH
	_write.append(mode)
	_nth.append(maxi(1, int(detail.get_slice(":", 1))) if mode == WRITE_NTH else 1)
	_last_text.append("")
	_direct.append(mode == WRITE_ALWAYS)


# A channel goes straight into the line only when every channel of its scope inside it does too.
func _plan_direct(first: int) -> void:
	for index in range(first, _channels.size()):
		for inner in range(first, _channels.size()):
			if inner != index and not _direct[inner] and _inside(_channels[inner], _channels[index]):
				_direct[index] = false


static func _inside(inner: GateriScenarioTelemetryChannel, outer: GateriScenarioTelemetryChannel) -> bool:
	for path: String in inner.owned_paths():
		for prefix: String in outer.owned_paths():
			if path.begins_with(prefix + "."):
				return true
	return false


func _unowned(where: String) -> String:
	return "scenario=%s tick=%d path=%s lies in no declared channel" % [_scenario, _tick, where]


# `object[name]`'s text, written and hashed. A String finds a StringName key (the format notes). An
# empty object holds no leaf, so it needs no channel: an actor whose recorded set has none of its channels writes `{}`.
func _member(object: Dictionary, name: String, node: Dictionary, owner: int, where: String, hashed: PackedStringArray) -> void:
	if object[name] is Dictionary and (not (node["k"] as Dictionary).is_empty() or (object[name] as Dictionary).is_empty()):
		_object(object[name], node["k"], owner, where, hashed)
		return
	var text := JSON.stringify(object[name], "", false, true)
	_line.append(text)
	if owner >= 0:
		hashed.append(text)
	elif _error == "":
		_error = _unowned(where.trim_suffix("."))
		push_error("GateriScenarioTelemetryStream: " + _error)
