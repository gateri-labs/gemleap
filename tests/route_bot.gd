## Plays a level the way a person would, from a list of cues: hold right, and when the player passes a cue's x
## (in tiles) press jump for that many ticks, or with a negative count let go of everything for that many ticks.
## It also hops a slime that comes within reach on its own floor, which a fixed list of cues cannot time.
## Its output goes through PlayerIntent like any other input, so a bot run can be recorded and replayed as a tape.
class_name RouteBot
extends RefCounted

var _cues: Array
var _next: int = 0
var _hold: int = 0
var _wait: int = 0
var _jumped_last_tick: bool = false


func _init(cues: Array) -> void:
	_cues = cues


func next_bits(level: Level) -> int:
	var bits := _choose(level.player.global_position.x / 16.0)
	if bits == PlayerIntent.RIGHT and not _jumped_last_tick and _slime_ahead(level):
		_hold = 13
		bits |= PlayerIntent.JUMP
	_jumped_last_tick = bits & PlayerIntent.JUMP != 0
	return bits


func _choose(x_tiles: float) -> int:
	if _wait > 0:
		_wait -= 1
		return 0
	if _hold > 0:
		_hold -= 1
		return PlayerIntent.RIGHT | PlayerIntent.JUMP
	if _next < _cues.size() and x_tiles >= float(_cues[_next][0]) and not _jumped_last_tick:
		var count: int = _cues[_next][1]
		_next += 1
		if count < 0:
			_wait = -count - 1
			return 0
		_hold = count - 1
		return PlayerIntent.RIGHT | PlayerIntent.JUMP
	return PlayerIntent.RIGHT


func _slime_ahead(level: Level) -> bool:
	if not level.player.grounded:
		return false
	var feet := level.player.global_position
	for slime: Slime in level.enemies():
		var gap := slime.global_position - feet
		if slime.alive and gap.x > 4.0 and gap.x < 40.0 and absf(gap.y) < 8.0:
			return true
	return false
