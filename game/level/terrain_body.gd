## The level's solid ground and one-way platforms as physics shapes, built from the Terrain tile layer when the level
## loads. The tile layer stays the one place a level's shape is drawn; this node only turns it into collision.
##
## Why not the TileMapLayer's own collision: it cuts the ground into many convex pieces, and a body touching two pieces
## at once is pushed out of them in an order that follows the physics broadphase's history, not the game state
## (docs/ENGINE_NOTES.md). A run restored from a snapshot could then drift by a fraction of a pixel. Here all the ground
## is one ConcavePolygonShape2D, whose own lookup order is fixed when it is built, and each platform run is one shape
## that never touches the ground (build_levels.gd refuses a map where it would).
##
## The scene keeps one empty ground shape (the `Ground` child) so the editor shows a body that has a shape; build()
## replaces its shape with the real outline when the level loads, and the platform shapes follow it.
class_name TerrainBody
extends StaticBody2D

const GROUND := 0
const PLATFORM := 1
## Platforms are solid in their top pixels only, and only from above.
const PLATFORM_THICKNESS := 4.0

@onready var _ground: CollisionShape2D = $Ground



func build(layer: TileMapLayer) -> void:
	var size := Vector2(layer.tile_set.tile_size)
	var ground: Dictionary[Vector2i, bool] = {}
	var platforms: Array[Vector2i] = []
	var cells := layer.get_used_cells()
	cells.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x))
	for cell: Vector2i in cells:
		var terrain := layer.get_cell_tile_data(cell).terrain
		if terrain == GROUND:
			ground[cell] = true
		elif terrain == PLATFORM:
			platforms.append(cell)

	var shape := ConcavePolygonShape2D.new()
	shape.segments = _outline(ground, size)
	_ground.shape = shape
	# Platform cells arrive sorted by row then column, so each run is a stretch of neighbours on one row.
	var run_start := 0
	for i in platforms.size() + 1:
		if i < platforms.size() and i > run_start and platforms[i] == platforms[i - 1] + Vector2i.RIGHT:
			continue
		if i > run_start:
			var first := platforms[run_start]
			var length := i - run_start
			var plank := RectangleShape2D.new()
			plank.size = Vector2(length * size.x, PLATFORM_THICKNESS)
			_add_shape(plank, Vector2(first) * size + Vector2(length * size.x, PLATFORM_THICKNESS) / 2.0, true)
		run_start = i


## Every cell side that faces open space, joined into the longest straight segments.
func _outline(ground: Dictionary[Vector2i, bool], size: Vector2) -> PackedVector2Array:
	var segments := PackedVector2Array()
	for side: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
		var horizontal := side.y != 0
		# Group the open sides by the line they lie on, then join neighbours along it.
		var lines: Dictionary[int, Array] = {}
		for cell: Vector2i in ground:
			if ground.has(cell + side):
				continue
			var line := cell.y + maxi(side.y, 0) if horizontal else cell.x + maxi(side.x, 0)
			if not lines.has(line):
				lines[line] = []
			lines[line].append(cell.x if horizontal else cell.y)
		var keys: Array[int] = []
		keys.assign(lines.keys())
		keys.sort()
		for line: int in keys:
			var steps: Array = lines[line]
			steps.sort()
			var start: int = steps[0]
			for i in steps.size():
				if i + 1 < steps.size() and steps[i + 1] == steps[i] + 1:
					continue
				var end: int = steps[i] + 1
				if horizontal:
					segments.append(Vector2(start * size.x, line * size.y))
					segments.append(Vector2(end * size.x, line * size.y))
				else:
					segments.append(Vector2(line * size.x, start * size.y))
					segments.append(Vector2(line * size.x, end * size.y))
				if i + 1 < steps.size():
					start = steps[i + 1]
	return segments


func _add_shape(shape: Shape2D, at: Vector2, one_way: bool) -> void:
	var holder := CollisionShape2D.new()
	holder.shape = shape
	holder.position = at
	holder.one_way_collision = one_way
	add_child(holder)
