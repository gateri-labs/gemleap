## One level: the tile map, its gems, enemies and checkpoints, the player and the rules that join them.
##
## The level owns the game state and steps it in a fixed order once per physics tick (intent, player, enemies,
## contacts, falls, respawn), so a run repeats exactly from its inputs. Its one random generator is part of that state.
## snapshot() captures every piece of it and restore() puts it back, which is what a replay or a test needs to start
## from the middle of a run.
class_name Level
extends Node2D

signal gems_changed(count: int, total: int)
## One-shot happenings, for sound and anything else that only watches. They fire on the tick the thing happens and
## never when a snapshot is restored.
signal jumped
signal landed(fall_speed: float)
signal stomped
signal hurt
signal gem_collected
signal checkpoint_reached
signal goal_reached
## The player reached the goal. `ticks` is the time taken in physics ticks.
signal finished(ticks: int, gems: int, total: int)

const TICKS_PER_SECOND := 60
## The player is lost once the feet fall this far below the lowest tile.
const FALL_MARGIN := 48.0

@export var title: String = ""
@export var rng_seed: int = 1

var tick: int = 0
var gems: int = 0
var gem_total: int = 0
var deaths: int = 0
var jumps: int = 0
var completed: bool = false
var rng := RandomNumberGenerator.new()

var _respawn_point: Vector2
var _fall_limit: float
var _gems: Array[Gem] = []
var _slimes: Array[Slime] = []
var _checkpoints: Array[Checkpoint] = []

@onready var terrain: TileMapLayer = $Terrain
@onready var player: Player = $Player
@onready var intent: PlayerIntent = $Intent
@onready var camera: LevelCamera = $Camera
@onready var _entities: Node2D = $Entities
@onready var _terrain_body: TerrainBody = $TerrainBody


func _ready() -> void:
	_terrain_body.build(terrain)
	rng.seed = rng_seed
	player.jumped.connect(_on_player_jumped)
	player.landed.connect(landed.emit)
	player.stomped.connect(stomped.emit)
	player.died.connect(hurt.emit)
	_respawn_point = player.global_position
	var children := _entities.get_children()
	children.sort_custom(func(a: Node, b: Node) -> bool: return String(a.name) < String(b.name))
	for child: Node in children:
		if child is Gem:
			_gems.append(child)
		elif child is Slime:
			_slimes.append(child)
		elif child is Checkpoint:
			_checkpoints.append(child)
	gem_total = _gems.size()
	var tile_size := Vector2(terrain.tile_set.tile_size)
	var used := terrain.get_used_rect()
	var bounds := Rect2(Vector2(used.position) * tile_size, Vector2(used.size) * tile_size)
	_fall_limit = bounds.end.y + FALL_MARGIN
	camera.set_bounds(bounds)
	camera.follow(player, true)


func _physics_process(_delta: float) -> void:
	if not completed:
		step_tick()


## Advances the game by one tick. The order of the calls below is part of the rules.
func step_tick() -> void:
	intent.sample()
	player.step(intent)
	for slime: Slime in _slimes:
		slime.step(rng)
	_resolve_contacts()
	if player.alive and player.global_position.y > _fall_limit:
		_lose_life()
	if player.ready_to_respawn():
		player.respawn(_respawn_point)
		camera.follow(player, true)
	camera.follow(player, false)
	tick += 1
	if completed:
		finished.emit(tick, gems, gem_total)


## The level's gems in name order, for readers such as a test bot and the replay adapter.
func gems_in_order() -> Array[Gem]:
	return _gems.duplicate()


## The level's enemies in name order, for readers such as a test bot.
func enemies() -> Array[Slime]:
	return _slimes.duplicate()


func _resolve_contacts() -> void:
	for node: Node2D in player.touching():
		if not player.alive or completed:
			return
		if node is Gem:
			var gem := node as Gem
			if not gem.collected:
				gem.collect()
				gems += 1
				gems_changed.emit(gems, gem_total)
				gem_collected.emit()
		elif node is Slime:
			var slime := node as Slime
			if not slime.is_dangerous():
				continue
			if player.velocity.y > 0.0 and player.previous_feet_y <= slime.top() + 3.0:
				slime.squash()
				player.bounce(intent.jump_held)
				camera.shake(3.0)
			elif player.can_be_hurt_by_enemies():
				_lose_life()
		elif node is Hazard:
			_lose_life()
		elif node is Checkpoint:
			var checkpoint := node as Checkpoint
			if not checkpoint.active:
				checkpoint.activate()
				_respawn_point = checkpoint.spawn_point()
				checkpoint_reached.emit()
		elif node is Goal:
			completed = true
			goal_reached.emit()


func _on_player_jumped() -> void:
	jumps += 1
	jumped.emit()


func _lose_life() -> void:
	deaths += 1
	player.kill()
	camera.shake(2.0)


func snapshot() -> Dictionary:
	var entities := {}
	for gem: Gem in _gems:
		entities[String(gem.name)] = gem.snapshot()
	for slime: Slime in _slimes:
		entities[String(slime.name)] = slime.snapshot()
	for checkpoint: Checkpoint in _checkpoints:
		entities[String(checkpoint.name)] = checkpoint.snapshot()
	return {
		"tick": tick,
		"rng_state": rng.state,
		"gems": gems,
		"deaths": deaths,
		"jumps": jumps,
		"completed": completed,
		"respawn_point": _respawn_point,
		"intent": intent.snapshot(),
		"player": player.snapshot(),
		"entities": entities,
	}


func restore(state: Dictionary) -> void:
	tick = state["tick"]
	rng.state = state["rng_state"]
	gems = state["gems"]
	deaths = state["deaths"]
	jumps = state["jumps"]
	completed = state["completed"]
	_respawn_point = state["respawn_point"]
	intent.restore(state["intent"])
	player.restore(state["player"])
	var entities: Dictionary = state["entities"]
	for gem: Gem in _gems:
		gem.restore(entities[String(gem.name)])
	for slime: Slime in _slimes:
		slime.restore(entities[String(slime.name)])
	for checkpoint: Checkpoint in _checkpoints:
		checkpoint.restore(entities[String(checkpoint.name)])
	camera.follow(player, true)
	gems_changed.emit(gems, gem_total)


## A short fingerprint of a snapshot. Two runs that agree on it agree on every value in the snapshot, bit for bit.
static func state_hash(state: Dictionary) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(var_to_bytes(state))
	return hashing.finish().hex_encode().left(16)


## Ticks as M:SS.CC, the way the HUD and the level card show a time.
static func format_ticks(ticks: int) -> String:
	var hundredths := floori(ticks * 100.0 / TICKS_PER_SECOND)
	return "%d:%02d.%02d" % [floori(hundredths / 6000.0), floori(hundredths / 100.0) % 60, hundredths % 100]
