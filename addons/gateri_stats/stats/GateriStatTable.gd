class_name GateriStatTable
extends Resource
## The rows a `GateriStatBlock` evaluates against: per stat id, its base, floor and ceiling. A table is data, authored
## in the inspector or built once with `add()`; the block never edits it.
##
## Lookups go through an index built from `rows`. Rows added with `add()` keep it current. If code edits `rows` in
## place (replacing an element), call `invalidate()`. A row that is unusable (`GateriStatRow.problem()`) or repeats an
## earlier id is ignored by every lookup and named by `problems()`.

@export var rows: Array[GateriStatRow] = []

var _index: Dictionary = {}
var _indexed_count := -1


## False (and nothing added) for a duplicate id, a non-finite number or a base outside [floor, ceiling].
func add(stat_id: StringName, base: float, floor_value: float, ceiling_value: float) -> bool:
	var row := GateriStatRow.make(stat_id, base, floor_value, ceiling_value)
	if not row.problem().is_empty() or has(stat_id):
		return false
	rows.append(row)
	invalidate()
	return true


## Drops the lookup index after `rows` was edited in place.
func invalidate() -> void:
	_indexed_count = -1


func has(stat_id: StringName) -> bool:
	_ensure_index()
	return _index.has(stat_id)


func base_of(stat_id: StringName) -> float:
	var row := _row(stat_id)
	return row.base if row != null else 0.0


func floor_of(stat_id: StringName) -> float:
	var row := _row(stat_id)
	return row.floor_value if row != null else 0.0


func ceiling_of(stat_id: StringName) -> float:
	var row := _row(stat_id)
	return row.ceiling_value if row != null else 0.0


## Every usable id, in text order.
func ids() -> PackedStringArray:
	_ensure_index()
	var texts := PackedStringArray()
	for stat_id: StringName in _index:
		texts.append(String(stat_id))
	texts.sort()
	return texts


## One line per row that a lookup ignores; empty when the table is sound.
func problems() -> PackedStringArray:
	var found := PackedStringArray()
	var seen := {}
	for row in rows:
		if row == null:
			found.append("a row is null")
			continue
		var text := row.problem()
		if text.is_empty() and seen.has(row.id):
			text = "%s: duplicate id" % String(row.id)
		if not text.is_empty():
			found.append(text)
		seen[row.id] = true
	return found


func _row(stat_id: StringName) -> GateriStatRow:
	_ensure_index()
	return _index.get(stat_id)


func _ensure_index() -> void:
	if _indexed_count == rows.size():
		return
	_index.clear()
	for row in rows:
		if row != null and row.problem().is_empty() and not _index.has(row.id):
			_index[row.id] = row
	_indexed_count = rows.size()
