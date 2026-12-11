## Builds the SpriteFrames and the TileSet from the generated sprite sheets in art/, and the SoundBank from the WAVs in
## audio/sfx/. Run it after the art and audio are generated and imported (tools/build.sh does both):
##   godot --headless --path . --script res://tools/art/legacy/build_resources.gd
##
## The frame lists and the tile layout below mirror the sheets written by tools/art/legacy/src/, so the two change together.
extends SceneTree

const TILE := 16
## Ground tiles sit at atlas index = neighbour mask (bit 1 top, 2 right, 4 bottom, 8 left), eight to a row.
const GROUND_ROWS := 2
## One-way platform tiles on row 2: single, left end, middle, right end, as [column, has left, has right].
const PLATFORMS: Array[Array] = [[0, false, false], [1, false, true], [2, true, true], [3, true, false]]
## Decoration tiles on row 3, no collision: tuft, flower, rock, bush, mushroom.
const DECOR_COUNT := 5
const TERRAIN_GROUND := 0
const TERRAIN_PLATFORM := 1
const SFX_DIR := "res://audio/sfx"

## sheet, cell size, then per animation: name, frames, fps, loops.
const SPRITES: Array[Dictionary] = [
	{"out": "res://game/player/player_frames.tres", "sheet": "res://art/player.png", "cell": Vector2i(16, 16), "columns": 5,
		"anims": [["idle", [0, 1], 2.0, true], ["run", [2, 3, 4, 5], 12.0, true], ["jump", [6], 1.0, false],
			["fall", [7], 1.0, false], ["land", [8], 10.0, false], ["hurt", [9], 1.0, false]]},
	{"out": "res://game/enemy/slime_frames.tres", "sheet": "res://art/slime.png", "cell": Vector2i(16, 16), "columns": 3,
		"anims": [["walk", [0, 1], 4.0, true], ["flat", [2], 1.0, false]]},
	{"out": "res://game/pickups/gem_frames.tres", "sheet": "res://art/gem.png", "cell": Vector2i(16, 16), "columns": 4,
		"anims": [["shine", [0, 0, 1, 2, 2, 3], 6.0, true]]},
	{"out": "res://game/checkpoint/checkpoint_frames.tres", "sheet": "res://art/checkpoint.png", "cell": Vector2i(16, 32),
		"columns": 3, "anims": [["idle", [0], 1.0, false], ["wave", [1, 2], 5.0, true]]},
	{"out": "res://game/goal/goal_frames.tres", "sheet": "res://art/goal.png", "cell": Vector2i(32, 32), "columns": 4,
		"anims": [["spin", [0, 1, 2, 3], 8.0, true]]},
]

var _failed: bool = false


func _init() -> void:
	for sprite: Dictionary in SPRITES:
		_build_frames(sprite)
	_build_tileset()
	_build_sound_bank()
	if _failed:
		quit(1)
		return
	print("build_resources: %d sprite frame sets, the tile set and the sound bank written" % SPRITES.size())
	quit(0)


func _build_frames(sprite: Dictionary) -> void:
	var sheet: Texture2D = load(sprite["sheet"])
	var cell: Vector2i = sprite["cell"]
	var frames := SpriteFrames.new()
	frames.remove_animation(&"default")
	for anim: Array in sprite["anims"]:
		var anim_name := StringName(anim[0])
		frames.add_animation(anim_name)
		frames.set_animation_speed(anim_name, anim[2])
		frames.set_animation_loop(anim_name, anim[3])
		for index: int in anim[1]:
			var region := AtlasTexture.new()
			region.atlas = sheet
			region.region = Rect2(Vector2((index % sprite["columns"]) * cell.x, (index / sprite["columns"]) * cell.y),
					Vector2(cell))
			frames.add_frame(anim_name, region)
	_save(frames, sprite["out"])


func _build_tileset() -> void:
	var tileset := TileSet.new()
	tileset.tile_size = Vector2i(TILE, TILE)
	tileset.add_terrain_set()
	tileset.set_terrain_set_mode(0, TileSet.TERRAIN_MODE_MATCH_SIDES)
	tileset.add_terrain(0)
	tileset.set_terrain_name(0, TERRAIN_GROUND, "Ground")
	tileset.set_terrain_color(0, TERRAIN_GROUND, Color("6e4430"))
	tileset.add_terrain(0)
	tileset.set_terrain_name(0, TERRAIN_PLATFORM, "Platform")
	tileset.set_terrain_color(0, TERRAIN_PLATFORM, Color("f5c45e"))

	var source := TileSetAtlasSource.new()
	source.texture = load("res://art/tiles.png")
	source.texture_region_size = Vector2i(TILE, TILE)
	tileset.add_source(source, 0)

	# No physics layer: the level's TerrainBody builds collision from the terrain of each cell.
	for mask in 8 * GROUND_ROWS:
		var data := _tile(source, Vector2i(mask % 8, mask >> 3))
		_set_terrain(data, TERRAIN_GROUND, mask & 1 != 0, mask & 2 != 0, mask & 4 != 0, mask & 8 != 0)

	for platform: Array in PLATFORMS:
		var data := _tile(source, Vector2i(platform[0], 2))
		_set_terrain(data, TERRAIN_PLATFORM, false, platform[2], false, platform[1])

	for column in DECOR_COUNT:
		_tile(source, Vector2i(column, 3))
	_save(tileset, "res://game/level/tileset.tres")


func _build_sound_bank() -> void:
	var bank := SoundBank.new()
	var files := DirAccess.get_files_at(SFX_DIR)
	files.sort()
	for file in files:
		if file.ends_with(".wav"):
			bank.sounds[StringName(file.get_basename())] = load(SFX_DIR.path_join(file))
	_save(bank, "res://game/audio/sounds.tres")


func _tile(source: TileSetAtlasSource, coords: Vector2i) -> TileData:
	source.create_tile(coords)
	return source.get_tile_data(coords, 0)


func _set_terrain(data: TileData, terrain: int, top: bool, right: bool, bottom: bool, left: bool) -> void:
	data.terrain_set = 0
	data.terrain = terrain
	data.set_terrain_peering_bit(TileSet.CELL_NEIGHBOR_TOP_SIDE, terrain if top else -1)
	data.set_terrain_peering_bit(TileSet.CELL_NEIGHBOR_RIGHT_SIDE, terrain if right else -1)
	data.set_terrain_peering_bit(TileSet.CELL_NEIGHBOR_BOTTOM_SIDE, terrain if bottom else -1)
	data.set_terrain_peering_bit(TileSet.CELL_NEIGHBOR_LEFT_SIDE, terrain if left else -1)


func _save(resource: Resource, path: String) -> void:
	var err := ResourceSaver.save(resource, path)
	if err != OK:
		printerr("build_resources: could not save %s (error %d)" % [path, err])
		_failed = true
