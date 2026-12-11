## Turns the text pixel maps in tools/art/legacy/src/ and the palette in tools/art/legacy/palette.txt into the PNGs in art/.
##
## Run it with tools/build.sh, or alone:
##   godot --headless --path . --script res://tools/art/legacy/generate_art.gd [-- --preview] [--src=res://dir]
##
## With --preview it also writes each PNG at 4x into tmp/art_preview/, for looking at the art up close.
## Every pixel in the game comes from text in this repository, so a change to the art is a readable diff and anyone can
## regenerate it with nothing but Godot. The source format is described in docs/ART.md.
extends SceneTree

const PALETTE_PATH := "res://tools/art/legacy/palette.txt"
const DEFAULT_SOURCE_DIR := "res://tools/art/legacy/src"
const TRANSPARENT := "."
const GLYPH_INK := "#"

var _palette: Dictionary[String, Color] = {}
var _maps: Dictionary[String, PackedStringArray] = {}
var _written: int = 0
var _errors: PackedStringArray = PackedStringArray()
var _preview: bool = false
var _source_dir: String = DEFAULT_SOURCE_DIR


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	_preview = args.has("--preview")
	for arg: String in args:
		if arg.begins_with("--src="):
			_source_dir = arg.trim_prefix("--src=")  # lets tests/art_generator_check.sh feed it a broken map
	_load_palette()
	var files: PackedStringArray = DirAccess.get_files_at(_source_dir)
	files.sort()
	for file_name: String in files:
		if file_name.ends_with(".txt"):
			_run_file(_source_dir.path_join(file_name))
	if not _errors.is_empty():
		for message: String in _errors:
			printerr("generate_art: ", message)
		quit(1)
		return
	print("generate_art: wrote %d png(s) from %d map(s)" % [_written, _maps.size()])
	quit(0)


func _load_palette() -> void:
	var text := FileAccess.get_file_as_string(PALETTE_PATH)
	for line: String in text.split("\n"):
		var parts := line.strip_edges().split(" ", false)
		if parts.size() < 2 or parts[0].begins_with("#"):
			continue
		_palette[parts[0]] = Color.html(parts[1])


func _run_file(path: String) -> void:
	var lines := FileAccess.get_file_as_string(path).split("\n")
	var i := 0
	while i < lines.size():
		var line := lines[i].strip_edges()
		i += 1
		if line.is_empty() or line.begins_with("//"):
			continue
		var words := line.split(" ", false)
		var where := "%s:%d" % [path.get_file(), i]
		match words[0]:
			"map":
				var rows := PackedStringArray()
				while i < lines.size() and not lines[i].strip_edges().is_empty():
					rows.append(lines[i].strip_edges())
					i += 1
				_add_map(words[1], rows, where)
			"glyphs":
				i = _read_glyphs(lines, i, int(words[1]), int(words[2]), where)
			"frame":
				_frame(words, where)
			"terrain16":
				_terrain16(words, where)
			"sky":
				_sky(words)
			"ridge":
				_ridge(words, where)
			"sheet":
				_sheet(words, where)
			"fontsheet":
				_fontsheet(words, where)
			_:
				_errors.append("%s: unknown command '%s'" % [where, words[0]])


func _add_map(map_name: String, rows: PackedStringArray, where: String) -> void:
	if rows.is_empty():
		_errors.append("%s: map '%s' has no rows" % [where, map_name])
		return
	for row: String in rows:
		if row.length() != rows[0].length():
			_errors.append("%s: map '%s' has rows of different widths" % [where, map_name])
			return
	_maps[map_name] = rows


func _get_map(map_name: String, where: String) -> PackedStringArray:
	if map_name.begins_with("canvas:"):
		var size := map_name.trim_prefix("canvas:").split("x")
		return _blank(int(size[0]), int(size[1]))
	if not _maps.has(map_name):
		_errors.append("%s: no map named '%s'" % [where, map_name])
		return _blank(1, 1)
	return _maps[map_name].duplicate()


func _blank(width: int, height: int) -> PackedStringArray:
	var rows := PackedStringArray()
	for y in height:
		rows.append(TRANSPARENT.repeat(width))
	return rows


## Draws `part` over `base` with its top-left at (ox, oy). Transparent pixels of the part leave the base showing.
## A drawn pixel that lands outside `base` is an error, never a silent clip: that is how a sprite lost its legs.
func _overlay(base: PackedStringArray, part: PackedStringArray, ox: int, oy: int, where: String) -> PackedStringArray:
	for y in part.size():
		var ty := oy + y
		var in_rows := ty >= 0 and ty < base.size()
		var row := base[ty] if in_rows else ""
		for x in part[y].length():
			var tx := ox + x
			var c := part[y][x]
			if c == TRANSPARENT:
				continue
			if not in_rows or tx < 0 or tx >= row.length():
				_errors.append("%s: part row %d, column %d draws at (%d, %d), outside the %dx%d map it is placed on" % [
					where, y, x, tx, ty, base[0].length(), base.size()])
				return base
			row[tx] = c
		if in_rows:
			base[ty] = row
	return base


## frame NAME SOURCE [+PART@X,Y] [swap:AB,CD] [flip] [shift:DX,DY]
func _frame(words: PackedStringArray, where: String) -> void:
	var rows := _get_map(words[2], where)
	for op: String in words.slice(3):
		if op.begins_with("+"):
			var at := op.substr(1).split("@")
			var xy := at[1].split(",")
			rows = _overlay(rows, _get_map(at[0], where), int(xy[0]), int(xy[1]), where)
		elif op.begins_with("swap:"):
			var pairs := op.trim_prefix("swap:").split(",")
			for y in rows.size():
				var row := rows[y]
				for x in row.length():
					for pair: String in pairs:
						if row[x] == pair[0]:
							row[x] = pair[1]
							break
				rows[y] = row
		elif op == "flip":
			for y in rows.size():
				rows[y] = rows[y].reverse()
		elif op.begins_with("shift:"):
			var d := op.trim_prefix("shift:").split(",")
			var moved := _blank(rows[0].length(), rows.size())
			rows = _overlay(moved, rows, int(d[0]), int(d[1]), where)
		else:
			_errors.append("%s: unknown frame op '%s'" % [where, op])
	_maps[words[1]] = rows


## terrain16 PREFIX FILL TOP LEFT RIGHT BOTTOM: makes PREFIX_0 .. PREFIX_15, one tile per set of same-terrain
## neighbours (bit 1 top, 2 right, 4 bottom, 8 left). An edge is drawn where that neighbour is missing.
func _terrain16(words: PackedStringArray, where: String) -> void:
	var fill := _get_map(words[2], where)
	var top := _get_map(words[3], where)
	var left := _get_map(words[4], where)
	var right := _get_map(words[5], where)
	var bottom := _get_map(words[6], where)
	var width := fill[0].length()
	var height := fill.size()
	for mask in 16:
		var rows := fill.duplicate()
		if mask & 8 == 0:
			rows = _overlay(rows, left, 0, 0, where)
		if mask & 2 == 0:
			rows = _overlay(rows, right, width - right[0].length(), 0, where)
		if mask & 4 == 0:
			rows = _overlay(rows, bottom, 0, height - bottom.size(), where)
		if mask & 1 == 0:
			rows = _overlay(rows, top, 0, 0, where)
		_maps["%s_%d" % [words[1], mask]] = rows


## sky NAME W H C:ROWS,C:ROWS,...: horizontal bands that blend into each other over BLEND_ROWS rows of ordered dither (a wide, gradual step, never one hard stripe).
func _sky(words: PackedStringArray) -> void:
	const BAYER: Array[int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
	const BLEND_ROWS := 36
	var width := int(words[2])
	var height := int(words[3])
	var colours := PackedStringArray()
	var edges := PackedInt32Array()
	var total := 0
	for band: String in words[4].split(","):
		colours.append(band.get_slice(":", 0))
		total += int(band.get_slice(":", 1))
		edges.append(total)
	var rows := PackedStringArray()
	for y in height:
		var band := 0
		while band < edges.size() - 1 and y >= edges[band]:
			band += 1
		var row := colours[band].repeat(width)
		# Near the next band's edge, a growing share of pixels already takes the next colour.
		var into_next := y - (edges[band] - BLEND_ROWS >> 1)
		if band < colours.size() - 1 and into_next >= 0:
			for x in width:
				if BAYER[(y % 4) * 4 + x % 4] < floori((into_next + 1) * 16.0 / (BLEND_ROWS + 1)):
					row[x] = colours[band + 1]
		var from_previous := (edges[band - 1] + BLEND_ROWS >> 1) - y if band > 0 else -1
		if from_previous > 0:
			for x in width:
				if BAYER[(y % 4) * 4 + x % 4] < floori(from_previous * 16.0 / (BLEND_ROWS + 1)):
					row[x] = colours[band - 1]
		rows.append(row)
	_maps[words[1]] = rows


## ridge NAME W H SEED BASE AMP CHAR CAP [PART COUNT]: a silhouette that repeats seamlessly across W, for parallax.
## Whole-number harmonics of W make the left and right edges meet. Optional PART maps are stood on the crest.
func _ridge(words: PackedStringArray, where: String) -> void:
	var width := int(words[2])
	var height := int(words[3])
	var rng := RandomNumberGenerator.new()
	rng.seed = int(words[4])
	var base := float(words[5])
	var amp := float(words[6])
	var body := words[7]
	var cap := words[8]
	var phases: Array[float] = [rng.randf() * TAU, rng.randf() * TAU, rng.randf() * TAU]
	var crest := PackedInt32Array()
	for x in width:
		var t := float(x) / width * TAU
		var wave := 0.55 * sin(t * 2.0 + phases[0]) + 0.3 * sin(t * 5.0 + phases[1]) + 0.15 * sin(t * 11.0 + phases[2])
		crest.append(int(round(height - base - amp * wave)))
	var rows := _blank(width, height)
	for y in height:
		var row := rows[y]
		for x in width:
			if y > crest[x]:
				row[x] = body
			elif y == crest[x]:
				row[x] = cap
		rows[y] = row
	if words.size() > 10:
		var part := _get_map(words[9], where)
		for n in int(words[10]):
			var x := rng.randi_range(0, width - part[0].length())
			var foot := crest[x + part[0].length() >> 1]
			rows = _overlay(rows, part, x, foot - part.size() + 2, where)
	_maps[words[1]] = rows


## sheet PATH CELL_W CELL_H COLUMNS NAME...: packs maps into a grid, each at the top-left of its cell.
func _sheet(words: PackedStringArray, where: String) -> void:
	var cell := Vector2i(int(words[2]), int(words[3]))
	var columns := int(words[4])
	var names := words.slice(5)
	var rows_count := ceili(float(names.size()) / columns)
	var image := Image.create_empty(cell.x * columns, cell.y * rows_count, false, Image.FORMAT_RGBA8)
	for n in names.size():
		_paint(image, _get_map(names[n], where), Vector2i(n % columns, floori(n / float(columns))) * cell, where)
	_save(image, words[1])


func _paint(image: Image, rows: PackedStringArray, origin: Vector2i, where: String) -> void:
	for y in rows.size():
		for x in rows[y].length():
			var c := rows[y][x]
			if c == TRANSPARENT:
				continue
			if c == GLYPH_INK:
				image.set_pixel(origin.x + x, origin.y + y, Color.WHITE)
			elif _palette.has(c):
				image.set_pixel(origin.x + x, origin.y + y, _palette[c])
			else:
				_errors.append("%s: colour '%s' is not in the palette" % [where, c])
				return


## glyphs W H, then blocks of a "[C]" header and H rows of W pixels, closed by "end".
func _read_glyphs(lines: PackedStringArray, start: int, width: int, height: int, where: String) -> int:
	var i := start
	while i < lines.size():
		var header := lines[i].strip_edges()
		i += 1
		if header == "end":
			return i
		if header.is_empty():
			continue
		if not (header.begins_with("[") and header.ends_with("]") and header.length() == 3):
			_errors.append("%s: bad glyph header '%s'" % [where, header])
			return lines.size()
		var rows := PackedStringArray()
		for r in height:
			rows.append(lines[i + r].strip_edges().rpad(width, "."))
		i += height
		_maps["glyph_%d" % header.unicode_at(1)] = rows
	return i


## fontsheet PATH CELL_W CELL_H COLUMNS RANGE...: RANGE is FROM-TO, or FROM-TO>GLYPH to draw that range with the glyphs
## starting at code GLYPH (lowercase letters reuse the capitals). The cell order matches the importer's
## character_ranges, which docs/ART.md lists.
func _fontsheet(words: PackedStringArray, where: String) -> void:
	var names := PackedStringArray()
	for spec: String in words.slice(5):
		var source := spec.split(">")
		var span := source[0].split("-")
		var first := int(span[0])
		var drawn_from := int(source[1]) if source.size() > 1 else first
		for code in range(first, int(span[1]) + 1):
			names.append("glyph_%d" % (drawn_from + code - first))
	_sheet(PackedStringArray(["sheet", words[1], words[2], words[3], words[4]]) + names, where)


func _save(image: Image, res_path: String) -> void:
	var err := image.save_png(res_path)
	if err != OK:
		_errors.append("could not write %s (error %d)" % [res_path, err])
		return
	_written += 1
	if _preview:
		DirAccess.make_dir_recursive_absolute("res://tmp/art_preview")
		var big := image.duplicate() as Image
		big.resize(image.get_width() * 4, image.get_height() * 4, Image.INTERPOLATE_NEAREST)
		big.save_png("res://tmp/art_preview".path_join(res_path.get_file()))
