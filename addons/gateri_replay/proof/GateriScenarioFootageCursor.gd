class_name GateriScenarioFootageCursor
extends Control
## The cursor glyph a replay's footage draws (`GateriScenarioReplayFootage`): an arrow whose tip is the pointer's position in the
## movie's canvas, white at rest and filled red while a button is held, so a click is visible in a clip without the tape. Footage
## only: it is a Control that ignores input and nothing reads it back.

const ARROW: Array[Vector2] = [Vector2(0, 0), Vector2(0, 17), Vector2(4.5, 13), Vector2(8, 20), Vector2(11, 18.5), Vector2(7.5, 12), Vector2(13, 12)]
const REST := Color(1, 1, 1)
const HELD := Color(1, 0.25, 0.2)

var _held := false
var _scale := 1.0


func place(tip: Vector2, held: bool, scale_factor: float) -> void:
	position = tip
	_held = held
	_scale = scale_factor
	queue_redraw()


func _draw() -> void:
	var points := PackedVector2Array()
	for point in ARROW:
		points.append(point * _scale)
	draw_colored_polygon(points, HELD if _held else REST)
	draw_polyline(points + PackedVector2Array([points[0]]), Color.BLACK, maxf(1.0, _scale))
