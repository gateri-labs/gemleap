## The scene root the scenario toolkit instantiates: it builds one Gemleap level for a scenario, hands the toolkit its
## one actor, and names what a tape is bound to. The level steps itself in `_physics_process`, as in play, between the
## runner's head (input) and tail (sampling) in each physics frame, so the host owns no step of its own.
class_name GemleapHost
extends GateriScenarioHost

const CATALOG_PATH := "res://game/levels/levels.tres"
const PLAYER_ID := &"player"
## Folders whose files decide how a run plays out. Art, sound, the HUD and the menus are left out: changing a sound
## must not refuse a tape.
const RULES_FOLDERS: Array[String] = [
	"res://game/level", "res://game/levels", "res://game/player", "res://game/enemy", "res://game/pickups",
	"res://game/hazards", "res://game/checkpoint", "res://game/goal", "res://game/input",
]

var _viewport: SubViewport
var _level: Level
var _adapters: Dictionary = {}
var _catalog: LevelCatalog
var _marker: GemleapDivergenceMarker


func bind(game_viewport: SubViewport) -> PackedStringArray:
	_viewport = game_viewport
	_catalog = load(CATALOG_PATH) as LevelCatalog
	return PackedStringArray() if _catalog != null else PackedStringArray(["%s is not a level catalog." % CATALOG_PATH])


## `stage.options.level` is the level's number, 1 to 3. One actor, `player`.
func build_world(document: GateriScenarioDocument) -> PackedStringArray:
	teardown_world()
	var errors := PackedStringArray()
	var number := int((document.stage.get("options", {}) as Dictionary).get("level", 1))
	if number < 1 or number > _catalog.levels.size():
		errors.append("stage.options.level %d is not one of the %d levels." % [number, _catalog.levels.size()])
	for actor: Dictionary in document.actors:
		if StringName(String(actor.get("id", ""))) != PLAYER_ID:
			errors.append("Actor %s: Gemleap has one actor, %s." % [String(actor.get("id", "")), PLAYER_ID])
	if not errors.is_empty():
		return errors
	# A new physics world per build: a run starts in a space with no contact history from the last one.
	_viewport.world_2d = World2D.new()
	_level = _catalog.levels[number - 1].instantiate() as Level
	# The level hangs off the game viewport, not this host, so under the workbench (always processing) it would keep ticking
	# through the recording countdown; pausable makes arming freeze it, as the host is.
	_level.process_mode = Node.PROCESS_MODE_PAUSABLE
	_viewport.add_child(_level)
	var adapter := GemleapAdapter.new(PLAYER_ID, _level)
	_adapters[PLAYER_ID] = adapter
	return errors


## A rendered replay (`replay <tape> --video=...`) calls this once, at the first tick that differs from its tape: a ring
## around the player in the picture. Nothing in the simulation reads it.
func draw_divergence(_field: String, _recorded: String, _replayed: String) -> void:
	if _level == null or _marker != null:
		return
	_marker = GemleapDivergenceMarker.new(_level.player)
	_viewport.add_child(_marker)


func teardown_world() -> void:
	if _marker != null:
		_viewport.remove_child(_marker)
		_marker.free()
		_marker = null
	for adapter: GemleapAdapter in _adapters.values():
		adapter.dispose()
	_adapters.clear()
	if _level != null:
		_viewport.remove_child(_level)
		_level.free()
		_level = null


func actor_adapters() -> Dictionary:
	return _adapters.duplicate()


func clock() -> GateriScenarioClock:
	return GateriScenarioClock.new()


func channel_profile_for(_actor: Dictionary) -> GateriScenarioChannelProfile:
	return GemleapAdapter.new(PLAYER_ID, null).channel_profile()


## The levels and the physics terrain they are built from.
func content_hash() -> String:
	var files: Array[String] = []
	for folder: String in ["res://game/levels", "res://game/level"]:
		collect_files(folder, ["tscn", "tres"], files)
	return hash_files(files)


## What decides how a run plays out: every rules script and scene, and the checkpoint packet's layout.
func rules_domains(_document: GateriScenarioDocument) -> Dictionary:
	var files: Array[String] = []
	for folder: String in RULES_FOLDERS:
		collect_files(folder, ["gd", "tscn", "tres"], files)
	return {
		"gemleap_rules": hash_files(files),
		"gemleap_checkpoint": checkpoint_binding(checkpoint_schemas()),
	}


func checkpoint_schemas() -> Dictionary:
	return {"player": GemleapAdapter.CHECKPOINT_SCHEMA}


func run_report_lines() -> PackedStringArray:
	if _level == null:
		return PackedStringArray()
	var slimes_alive := 0
	for slime: Slime in _level.enemies():
		slimes_alive += int(slime.alive)
	return PackedStringArray(["GEMLEAP_SUMMARY gems=%d/%d deaths=%d jumps=%d slimes_alive=%d/%d completed=%s x=%.1f" % [
		_level.gems, _level.gem_total, _level.deaths, _level.jumps, slimes_alive, _level.enemies().size(),
		str(_level.completed).to_lower(), _level.player.global_position.x,
	]])
