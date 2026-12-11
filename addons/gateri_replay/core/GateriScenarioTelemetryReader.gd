class_name GateriScenarioTelemetryReader
extends RefCounted
## Reads stream format 3 (the format notes): the GDScript twin of the reference script,
## so a user of the addon needs Godot and nothing else. The writer is `GateriScenarioTelemetryStream`.
##
## `open()` reads the header, each block's header and its hash rows, and the trailer, and skips every block's text: the
## judge walks the hash columns first and opens one block (2.8). `read_block()` decompresses one block and, with `verify`,
## refuses it as the Python reader does:
##
## - the block's decompressed length is its header's `raw`;
## - each tick's hash row equals the hashes recomputed from its text (`GateriScenarioTelemetryHasher`);
## - each table channel's `<key>_serial` is on every tick where its parent is, and moves whenever the table is written.
##
## A refusal stops the read and sets `error` to `TELEMETRY_STREAM scenario=<name> tick=<tick> path=<path> <message>`, the
## scenario, tick and path of the first disagreement; nothing is returned past it. A block read alone checks the serials
## inside itself and against the block before it only when that block was read just before (`verify_all()` reads in order).

const SKIPPABLE := 0x184D2A5E

var header := {}
var scenario := ""
## "" or the first refusal.
var error := ""
## Every tick's hash row, `[tick, semantic_state_hash, <hash or null a hashed channel>]`, in tick order.
var rows: Array = []
## Each block's header (`block`, `first`, `ticks`, `first_tick`, `raw`, `zstd`) and `frame_at`, where its text frame starts.
var blocks: Array[Dictionary] = []

var _path := ""
var _file: FileAccess
var _hasher: GateriScenarioTelemetryHasher
var _serials := {}
var _serial_block := -2
var _serials_known := false


## Opens `path` (a stream file). Returns false with `error` set when it is not a complete stream format 3.
func open(path: String) -> bool:
	_path = path
	_file = FileAccess.open(path, FileAccess.READ)
	if _file == null:
		return _refuse(path.get_base_dir().get_file(), "-", "header", "cannot open %s" % path)
	var payload := _skippable()
	var json := JSON.new()
	if payload.is_empty() or json.parse(payload.get_string_from_utf8()) != OK or not json.data is Dictionary:
		return _refuse(path.get_base_dir().get_file(), "-", "header", "%s is not a format 3 stream" % path)
	header = json.data
	scenario = String((header.get("scenario", {}) as Dictionary).get("name", "")) if header.get("scenario") is Dictionary else ""
	if scenario == "":
		scenario = path.get_base_dir().get_file()
	if int(header.get("stream_format", 0)) != 3:
		return _refuse(scenario, "-", "header", "%s is not a format 3 stream" % path)
	_hasher = GateriScenarioTelemetryHasher.new()
	var problem := _hasher.plan(header)
	if problem != "":
		return _refuse(scenario, "-", "header", problem)
	while true:
		payload = _skippable()
		if payload.is_empty():
			return _refuse(scenario, str(rows.size()), "trailer", "the stream ends without a trailer")
		var cut := payload.find(10)
		var head := JSON.new()
		if head.parse(payload.slice(0, cut if cut >= 0 else payload.size()).get_string_from_utf8()) != OK or not head.data is Dictionary:
			return _refuse(scenario, str(rows.size()), "block header", "is unreadable")
		var block: Dictionary = head.data
		if block.get("end", false):
			if int(block.get("samples", -1)) != rows.size():
				return _refuse(scenario, str(rows.size()), "trailer", "trailer counts %s samples" % block.get("samples"))
			return true
		var block_rows := _rows_of(payload.slice(cut + 1) if cut >= 0 else PackedByteArray(), block)
		if error != "":
			return false
		if block_rows.size() != int(block["ticks"]):
			return _refuse(scenario, str(block.get("first_tick")), "block %s" % block.get("block"),
				"holds %d hash rows, its header says %s" % [block_rows.size(), block["ticks"]])
		block["frame_at"] = _file.get_position()
		blocks.append(block)
		rows.append_array(block_rows)
		_file.seek(_file.get_position() + int(block["zstd"]))
	return false


## The block that holds sample `index`, or -1.
func block_of(index: int) -> int:
	for position in blocks.size():
		var first := int(blocks[position]["first"])
		if index >= first and index < first + int(blocks[position]["ticks"]):
			return position
	return -1


## One block's tick lines, as format 2 wrote them (no `[`, `]` or trailing `,`); empty with `error` set on a refusal.
func read_block(position: int, verify: bool = true) -> PackedStringArray:
	var none := PackedStringArray()
	if position < 0 or position >= blocks.size():
		_refuse(scenario, "-", "block %d" % position, "is not in the stream")
		return none
	var block := blocks[position]
	var first_tick := str(block.get("first_tick"))
	_file.seek(int(block["frame_at"]))
	var frame := _file.get_buffer(int(block["zstd"]))
	var raw := frame.decompress(int(block["raw"]), FileAccess.COMPRESSION_ZSTD) if not frame.is_empty() else PackedByteArray()
	if raw.size() != int(block["raw"]):
		# A zstd frame longer than its header says does not decompress into the smaller buffer; size it up to say how long.
		var actual := frame.decompress(int(block["raw"]) * 4 + 65536, FileAccess.COMPRESSION_ZSTD)
		_refuse(scenario, first_tick, "block %s" % block["block"],
			"holds %d bytes, its header says %d" % [actual.size() if not actual.is_empty() else raw.size(), int(block["raw"])])
		return none
	var lines := PackedStringArray()
	for line: String in raw.get_string_from_utf8().split("\n"):
		if line in ["[", "]", ",", "", "[]"]:
			continue
		lines.append(line.trim_suffix(","))
	if lines.size() != int(block["ticks"]):
		_refuse(scenario, first_tick, "block %s" % block["block"], "holds %d ticks, its header says %s" % [lines.size(), block["ticks"]])
		return none
	if verify:
		_serials_known = position == 0 or _serial_block == position - 1
		if position == 0 or not _serials_known:
			_serials = {}
		for offset in lines.size():
			if not _check(lines[offset], rows[int(block["first"]) + offset]):
				_serial_block = -2
				return none
		_serial_block = position
	return lines


## Reads and verifies every block in order: the Python reader's `verify`. True when the whole stream holds.
func verify_all() -> bool:
	for position in blocks.size():
		if read_block(position, true).is_empty() and int(blocks[position]["ticks"]) > 0:
			return false
	return true


func _refuse(scenario_name: String, tick: String, path: String, message: String) -> bool:
	if error == "":
		error = "TELEMETRY_STREAM scenario=%s tick=%s path=%s %s" % [scenario_name, tick, path, message]
	return false


func _skippable() -> PackedByteArray:
	if _file.get_position() + 8 > _file.get_length() or _file.get_32() != SKIPPABLE:
		return PackedByteArray()
	var size := _file.get_32()
	if _file.get_position() + size > _file.get_length():
		return PackedByteArray()
	return _file.get_buffer(size)


# One block's hash rows from the frame in its header payload: one JSON array a tick, one line each.
func _rows_of(packed: PackedByteArray, block: Dictionary) -> Array:
	if packed.is_empty():
		return []
	var text := packed.decompress(int(block["hash_raw"]), FileAccess.COMPRESSION_ZSTD).get_string_from_utf8()
	var json := JSON.new()
	if json.parse("[" + ",".join(text.split("\n")) + "]") != OK or not json.data is Array:
		_refuse(scenario, str(block.get("first_tick")), "block %s" % block.get("block"), "has unreadable hash rows")
		return []
	return json.data


# One tick: its hash row against the row recomputed from its text, then its tables' serials.
func _check(line: String, row: Array) -> bool:
	var computed := _hasher.row(line)
	if String(computed["error"]) != "":
		return _refuse(scenario, str(row[0]) if not row.is_empty() else "?", "sample", String(computed["error"]))
	var fresh: Array = computed["row"]
	var tick := str(int(fresh[0]))
	if int(row[0]) != int(fresh[0]) or fresh[1] != row[1]:
		return _refuse(scenario, tick, "semantic_state_hash", "hash row %s, text %s" % [[row[0], row[1]], [fresh[0], fresh[1]]])
	for position in _hasher.names.size():
		if fresh[position + 2] != row[position + 2]:
			var channel := _hasher.channels[_hasher.columns[position]]
			if fresh[position + 2] == null and not channel["always"]:
				continue  # its text is not written on this tick (the profile), so its hash is taken as written
			return _refuse(scenario, tick, _hasher.packet_path(channel), "hash column %s disagrees with its text" % _hasher.names[position])
	var facts: Dictionary = computed["facts"]
	for index: int in facts:
		var fact: Array = facts[index]
		var channel := _hasher.channels[index]
		var path := _hasher.packet_path(channel)
		if fact[0] and fact[2] == null and channel["always"]:
			return _refuse(scenario, tick, path + "_serial", "missing serial")
		if fact[2] == null:
			continue
		var serial := int(fact[2])
		var last: int = _serials.get(index, 0 if _serials_known else -1)
		if last >= 0 and (serial < last or (fact[1] and serial <= last)):
			return _refuse(scenario, tick, path + "_serial", "serial %s after %s%s" % [serial, last, " on a write" if fact[1] else ""])
		_serials[index] = serial
	return true
