## Builds game/levels/level_N.tscn from the text maps in tools/levels/. Each level starts as a copy of the template
## game/level/level.tscn, gets its tiles painted through the TileSet's terrains (so edges and corners pick themselves) and its gems, enemies,
## checkpoints and goal placed as scene instances. Run it with tools/build.sh, or alone:
##   godot --headless --path . --script res://tools/build/build_levels.gd
##
## A level scene that already exists and differs from what the map would build is kept: it was most likely edited in
## the Godot editor, which is allowed, and a rebuild must not erase that work. Pass `-- --force` to regenerate it
## from its map anyway (tools/build.sh --force-levels).
##
## The map legend is in docs/LEVELS.md. A copy rather than an inherited scene, because only the editor can mark a
## scene as inheriting from another (Node.set_scene_inherited_state is not exposed to scripts).
extends SceneTree

const BASE_SCENE := "res://game/level/level.tscn"
const SOURCE_DIR := "res://tools/levels"
const OUT_DIR := "res://game/levels"
const TILE := 16
const TERRAIN_GROUND := 0
const TERRAIN_PLATFORM := 1
const DECOR_ROW := 3
## Map character to decoration tile column (tuft, flower, rock, bush, mushroom).
const DECOR: Dictionary[String, int] = {",": 0, "f": 1, "r": 2, "b": 3, "m": 4}
## Map character to the scene placed there, its node name prefix and whether it stands on the cell's floor.
const ENTITIES: Dictionary[String, Array] = {
	"*": ["res://game/pickups/gem.tscn", "Gem", false],
	"^": ["res://game/hazards/spikes.tscn", "Spikes", true],
	"s": ["res://game/enemy/slime.tscn", "Slime", true],
	"C": ["res://game/checkpoint/checkpoint.tscn", "Checkpoint", true],
	"G": ["res://game/goal/goal.tscn", "Goal", true],
}
## Share of open grass cells that get a tuft or a flower, chosen by the level's seed so a rebuild is identical.
const SPRINKLE := 0.22

var _failed: bool = false
var _force: bool = false


func _init() -> void:
	var files: PackedStringArray = DirAccess.get_files_at(SOURCE_DIR)
	files.sort()
	_force = OS.get_cmdline_user_args().has("--force")
	var built := 0
	for file_name: String in files:
		if file_name.ends_with(".txt"):
			_build(SOURCE_DIR.path_join(file_name), OUT_DIR.path_join(file_name.get_basename() + ".tscn"))
			built += 1
	if _failed:
		quit(1)
		return
	print("build_levels: built %d level(s)" % built)
	quit(0)


func _build(source: String, out: String) -> void:
	var header: Dictionary[String, String] = {}
	var rows := PackedStringArray()
	var in_map := false
	for line: String in FileAccess.get_file_as_string(source).split("\n"):
		if in_map:
			rows.append(line)
		elif line == "map":
			in_map = true
		elif not line.strip_edges().is_empty():
			header[line.get_slice(" ", 0)] = line.substr(line.find(" ") + 1)
	var width := 0
	for row: String in rows:
		width = maxi(width, row.length())
	while not rows.is_empty() and rows[rows.size() - 1].strip_edges().is_empty():
		rows.remove_at(rows.size() - 1)

	var base: PackedScene = load(BASE_SCENE)
	var level := base.instantiate(PackedScene.GEN_EDIT_STATE_MAIN) as Level
	level.title = header.get("title", source.get_file().get_basename())
	level.rng_seed = int(header.get("seed", "1"))
	var terrain := level.get_node("Terrain") as TileMapLayer
	var decor := level.get_node("Decor") as TileMapLayer
	var entities := level.get_node("Entities") as Node2D
	var player := level.get_node("Player") as Node2D

	var ground: Array[Vector2i] = []
	var platforms: Array[Vector2i] = []
	var counts: Dictionary[String, int] = {}
	var placed_player := false
	# Column by column, so entity numbers run left to right and the names sort in the order the player meets them.
	for x in width:
		for y in rows.size():
			var c := rows[y][x] if x < rows[y].length() else " "
			var cell := Vector2i(x, y)
			if c == "#":
				ground.append(cell)
			elif c == "=":
				platforms.append(cell)
			elif DECOR.has(c):
				decor.set_cell(cell, 0, Vector2i(DECOR[c], DECOR_ROW))
			elif c == "P":
				player.position = _floor_point(cell)
				placed_player = true
			elif ENTITIES.has(c):
				_place(entities, ENTITIES[c], cell, counts, level)
			elif c != " " and c != ".":
				printerr("build_levels: %s: unknown map character '%s' at %d,%d" % [source, c, x, y])
				_failed = true
	# A platform touching the ground would let a body rest on two shapes at once; see TerrainBody for why that matters.
	for cell: Vector2i in platforms:
		for side: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
			if ground.has(cell + side):
				printerr("build_levels: %s: platform at %d,%d touches the ground" % [source, cell.x, cell.y])
				_failed = true
	if not placed_player:
		printerr("build_levels: %s has no P" % source)
		_failed = true
	terrain.set_cells_terrain_connect(ground, 0, TERRAIN_GROUND)
	terrain.set_cells_terrain_connect(platforms, 0, TERRAIN_PLATFORM)
	_sprinkle(rows, width, decor, level.rng_seed)

	var packed := PackedScene.new()
	var err := packed.pack(level)
	var draft := "res://tmp".path_join(out.get_file())
	if err == OK:
		err = ResourceSaver.save(packed, draft)
	if err != OK:
		printerr("build_levels: could not save %s (error %d)" % [out, err])
		_failed = true
	elif not FileAccess.file_exists(out) or _normalized(draft) != _normalized(out):
		if FileAccess.file_exists(out) and not _force:
			print("build_levels: kept %s, it differs from its map (edited in the editor?); --force rebuilds it" % out)
			level.free()
			return
		DirAccess.copy_absolute(ProjectSettings.globalize_path(draft), ProjectSettings.globalize_path(out))
		print("build_levels: updated %s" % out)
	level.free()


## The scene text without the ids the engine draws at random on every save, so an unchanged level is not rewritten.
func _normalized(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var ids := RegEx.create_from_string("(unique_id=\\d+|id=\"[^\"]*\"|ExtResource\\(\"[^\"]*\"\\))")
	return ids.sub(FileAccess.get_file_as_string(path), "", true)


func _place(parent: Node2D, spec: Array, cell: Vector2i, counts: Dictionary[String, int], owner_node: Node) -> void:
	var scene: PackedScene = load(spec[0])
	# The instance edit state lets pack() store only what differs from the entity's own scene.
	var node := scene.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE) as Node2D
	var prefix: String = spec[1]
	counts[prefix] = counts.get(prefix, 0) + 1
	node.name = "%s%02d" % [prefix, counts[prefix]] if prefix != "Goal" else prefix
	node.position = _floor_point(cell) if spec[2] else Vector2(cell * TILE) + Vector2(TILE, TILE) / 2.0
	parent.add_child(node)
	node.owner = owner_node


func _floor_point(cell: Vector2i) -> Vector2:
	return Vector2(cell.x * TILE + TILE / 2.0, (cell.y + 1) * TILE)


## Tufts and flowers on open grass, so the hand-placed decoration only has to mark the special spots.
func _sprinkle(rows: PackedStringArray, width: int, decor: TileMapLayer, rng_seed: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = rng_seed
	for y in range(1, rows.size()):
		for x in width:
			var here := rows[y - 1][x] if x < rows[y - 1].length() else " "
			var below := rows[y][x] if x < rows[y].length() else " "
			if here == " " and below == "#" and decor.get_cell_source_id(Vector2i(x, y - 1)) == -1:
				if rng.randf() < SPRINKLE:
					decor.set_cell(Vector2i(x, y - 1), 0, Vector2i(rng.randi_range(0, 1), DECOR_ROW))
