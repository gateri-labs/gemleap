extends SceneTree
## `-- <frame index.json> <stream>`: every row of the frame index carries the hashes of the same tick in the stream (a headless
## replay's), and the index holds as many rows as the stream. Exit 0 equal, 1 not, naming the first tick that differs.


func _initialize() -> void:
	var arguments := OS.get_cmdline_user_args()
	var index := JSON.parse_string(FileAccess.get_file_as_string(arguments[0])) as Dictionary
	var reader := GateriScenarioTelemetryReader.new()
	if not reader.open(arguments[1]):
		printerr("replay_index_check: %s" % reader.error)
		quit(1)
		return
	var rows: Array = index["rows"]
	if rows.size() != reader.rows.size() or PackedStringArray(index["columns"]) != PackedStringArray(reader.header["columns"]):
		printerr("replay_index_check: the index has %d rows and %d columns, the stream %d and %d" % [
			rows.size(), (index["columns"] as Array).size(), reader.rows.size(), (reader.header["columns"] as Array).size()])
		quit(1)
		return
	for at in rows.size():
		var row: Array = rows[at]
		var column: Array = reader.rows[at]
		if int(row[1]) != int(column[0]) or row.slice(2) != column.slice(1):
			printerr("replay_index_check: tick %d differs" % int(row[1]))
			quit(1)
			return
	print("INDEX_COLUMN_CHECK equal ticks=%d columns=%d" % [rows.size(), (index["columns"] as Array).size()])
	quit(0)
