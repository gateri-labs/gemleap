class_name GateriStatBlock
extends RefCounted
## Final values of a table's stats under the modifier sets of every source. Pure: no nodes, no clock, no RNG. One
## block per entity.
##
## The formula runs in one fixed order, so the same records give the same bits whatever order they arrived in:
## records are walked sorted by (source text, op, value), and each operation sums or multiplies on its own.
##     flat  = sum of FLAT
##     pool  = sum of INCREASED - sum of REDUCED
##     prod  = product of MORE, then product of LESS
##     v     = (base + flat) * maxf(0.0, 1.0 + pool) * prod
##     v     = value of the last SET by (priority, source text, value)
##     final = clampf(v, floor, ceiling)
## No record at all gives (base + 0.0) * 1.0 * 1.0 = base exactly. The empty case is not short-circuited: it runs the
## same formula, so the identity is something the tests prove rather than something a branch asserts.
##
## Finals are cached and recomputed only for the stats a `set_source` / `clear_source` / `restore` touches, never per
## tick and never inside a read.

## Emitted after a change with the stats (text order) whose final differs in bits from before. A record that changes
## nothing (a factor of 1.0, a flat 0.0) emits nothing.
signal changed(ids: PackedStringArray)

const SNAPSHOT_VERSION := 1

var _table: GateriStatTable
## source text -> Array[GateriStatModifier] (private copies).
var _sources: Dictionary = {}
## stat id -> final.
var _finals: Dictionary = {}
## Why the last `set_source` / `restore` refused; "" after a success.
var last_refusal := ""


func _init(table: GateriStatTable) -> void:
	_table = table
	for text in table.ids():
		var stat_id := StringName(text)
		_finals[stat_id] = _evaluate(stat_id)


## The cached final. An unknown id is a bug in the caller: it reports and answers 0.0.
func final(stat_id: StringName) -> float:
	if _finals.has(stat_id):
		return _finals[stat_id]
	push_error("GateriStatBlock: unknown stat '%s'" % String(stat_id))
	return 0.0


func table() -> GateriStatTable:
	return _table


## Replaces the whole set of `source` in one step. Refuses (false, `last_refusal` says why, nothing changes) when any
## record is malformed, names a stat the table lacks, or carries another source. An empty list clears the source.
func set_source(source: StringName, records: Array[GateriStatModifier]) -> bool:
	var staged: Variant = _stage(source, records)
	if staged == null:
		return false
	last_refusal = ""
	_apply({String(source): staged} if not staged.is_empty() else {}, [String(source)], false)
	return true


## Replaces, in one step, every source whose text starts with `prefix` by the sources `rows` (GateriStatModifier snapshots)
## name; a source the rows do not name is cleared. This is how a whole layer (every source starting `gear:`, say)
## enters from saved plain data, never as a half-applied set. Refuses (false, `last_refusal` says
## why, nothing changes) when `rows` is not an array, a row is malformed, a source does not extend the prefix, or any
## source fails the checks of `set_source`. One `changed`, naming only the stats whose bits moved.
func replace_prefixed(prefix: String, rows: Variant) -> bool:
	if prefix.is_empty() or not (rows is Array):
		last_refusal = "records are not an array"
		return false
	var grouped: Dictionary = {}
	for row: Variant in rows:
		var record := GateriStatModifier.from_snapshot(row)
		if record == null:
			last_refusal = "record is malformed"
			return false
		var text := String(record.source)
		if not text.begins_with(prefix) or text.length() == prefix.length():
			last_refusal = "%s: the source does not extend '%s'" % [text, prefix]
			return false
		if not grouped.has(text):
			var group: Array[GateriStatModifier] = []
			grouped[text] = group
		grouped[text].append(record)
	var staged := {}
	for text: String in grouped:
		var stage: Variant = _stage(StringName(text), grouped[text])
		if stage == null:
			return false
		staged[text] = stage
	var touched: Array = []
	for text: String in _sources:
		if text.begins_with(prefix):
			touched.append(text)
	for text: String in staged:
		if not touched.has(text):
			touched.append(text)
	last_refusal = ""
	_apply(staged, touched, false)
	return true


func clear_source(source: StringName) -> bool:
	if not _sources.has(String(source)):
		return false
	_apply({}, [String(source)], false)
	return true


func has_source(source: StringName) -> bool:
	return _sources.has(String(source))


## Every source with at least one record, in text order.
func sources() -> PackedStringArray:
	var texts := PackedStringArray()
	for text: String in _sources:
		texts.append(text)
	texts.sort()
	return texts


## Canonical: sources in text order, each source's records in snapshot order, ids as Strings. Equal sets give
## equal bytes whatever order they were added in.
func snapshot() -> Dictionary:
	var by_source: Dictionary = {}
	for text in sources():
		var records: Array = (_sources[text] as Array).duplicate()
		records.sort_custom(GateriStatModifier.snapshot_before)
		var rows: Array = []
		for record: GateriStatModifier in records:
			rows.append(record.snapshot())
		by_source[text] = rows
	return {"version": SNAPSHOT_VERSION, "sources": by_source}


## Transactional like `set_source`: a malformed snapshot changes nothing. Replaces every source.
func restore(data: Variant) -> bool:
	var staged := {}
	if not (data is Dictionary) or (data as Dictionary).size() != 2 or not (data as Dictionary).has("version") \
			or not (data as Dictionary).has("sources"):
		last_refusal = "snapshot is malformed"
		return false
	var fields: Dictionary = data
	if not (fields["version"] is int) or int(fields["version"]) != SNAPSHOT_VERSION or not (fields["sources"] is Dictionary):
		last_refusal = "snapshot version or sources are not recognised"
		return false
	var by_source: Dictionary = fields["sources"]
	for text: Variant in by_source:
		if not (text is String) or String(text).is_empty() or not (by_source[text] is Array):
			last_refusal = "snapshot source is malformed"
			return false
		var records: Array[GateriStatModifier] = []
		for row: Variant in by_source[text]:
			var record := GateriStatModifier.from_snapshot(row)
			if record == null:
				last_refusal = "snapshot record is malformed"
				return false
			records.append(record)
		var stage: Variant = _stage(StringName(text), records)
		if stage == null:
			return false
		if not stage.is_empty():
			staged[String(text)] = stage
	last_refusal = ""
	var touched: Array = []
	for text: String in _sources:
		touched.append(text)
	for text: String in staged:
		if not touched.has(text):
			touched.append(text)
	_apply(staged, touched, true)
	return true


## SHA-256 (hex) of the canonical snapshot's bytes: equal across processes and across the order records arrived in.
func fingerprint() -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(var_to_bytes(snapshot()))
	return context.finish().hex_encode()


## True when two floats have the same 64 bits (so -0.0 differs from 0.0 and NaN equals itself).
static func same_bits(left: float, right: float) -> bool:
	# Equal and not zero means the same bits (only 0.0 and -0.0 compare equal with different bits, and NaN never compares equal). This is the answer on
	# nearly every call, several of them every tick, and it allocates nothing.
	if left == right and left != 0.0:
		return true
	return PackedFloat64Array([left]).to_byte_array() == PackedFloat64Array([right]).to_byte_array()


## Validates all of `records` and returns private copies, or null with `last_refusal` set.
func _stage(source: StringName, records: Array[GateriStatModifier]) -> Variant:
	if String(source).is_empty():
		last_refusal = "source id is empty"
		return null
	var copies: Array[GateriStatModifier] = []
	for record in records:
		if record == null:
			last_refusal = "record is null"
			return null
		var problem := record.problem()
		if not problem.is_empty():
			last_refusal = "%s: %s" % [String(source), problem]
			return null
		if not _table.has(record.stat):
			last_refusal = "%s: unknown stat '%s'" % [String(source), String(record.stat)]
			return null
		if record.source != source:
			last_refusal = "%s: record carries source '%s'" % [String(source), String(record.source)]
			return null
		copies.append(record.copy())
	return copies


## Swaps in `incoming` for every source in `touched_sources` (all of `_sources` when `replace_all`), recomputes the
## stats the swap touched and emits `changed` for those whose bits moved.
func _apply(incoming: Dictionary, touched_sources: Array, replace_all: bool) -> void:
	var touched := {}
	for text: String in touched_sources:
		if _sources.has(text):
			for record: GateriStatModifier in _sources[text]:
				touched[record.stat] = true
	for text: String in incoming:
		for record: GateriStatModifier in incoming[text]:
			touched[record.stat] = true
	if replace_all:
		_sources.clear()
	for text: String in touched_sources:
		_sources.erase(text)
	for text: String in incoming:
		_sources[text] = incoming[text]
	var moved := PackedStringArray()
	for stat_id: StringName in touched:
		var after := _evaluate(stat_id)
		if not same_bits(after, _finals[stat_id]):
			moved.append(String(stat_id))
		_finals[stat_id] = after
	if moved.is_empty():
		return
	moved.sort()
	changed.emit(moved)


func _evaluate(stat_id: StringName) -> float:
	var records: Array[GateriStatModifier] = []
	for text in sources():
		for record: GateriStatModifier in _sources[text]:
			if record.stat == stat_id:
				records.append(record)
	records.sort_custom(GateriStatModifier.evaluation_before)
	var flat := 0.0
	for record in records:
		if record.op == GateriStatModifier.Op.FLAT:
			flat += record.value
	var pool := 0.0
	for record in records:
		if record.op == GateriStatModifier.Op.INCREASED:
			pool += record.value
	for record in records:
		if record.op == GateriStatModifier.Op.REDUCED:
			pool -= record.value
	var product := 1.0
	for record in records:
		if record.op == GateriStatModifier.Op.MORE:
			product *= record.value
	for record in records:
		if record.op == GateriStatModifier.Op.LESS:
			product *= record.value
	var value := (_table.base_of(stat_id) + flat) * maxf(0.0, 1.0 + pool) * product
	var ordered: Array[GateriStatModifier] = []
	for record in records:
		if record.op == GateriStatModifier.Op.SET:
			ordered.append(record)
	ordered.sort_custom(GateriStatModifier.ordered_before)
	for record in ordered:
		value = record.value
	return clampf(value, _table.floor_of(stat_id), _table.ceiling_of(stat_id))
