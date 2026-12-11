## Gemleap's one actor for the scenario toolkit. The base class drives the game through its InputMap (move_left,
## move_right, jump), the door the keyboard uses, so PlayerIntent stays in `live` mode and nothing in the game knows a
## scenario is running. This subclass says what a scenario can observe and what a checkpoint compares.
class_name GemleapAdapter
extends GateriInputMapActorAdapter

## Raised when `checkpoint_state()` gains or loses a field, so an older tape is refused by name and not replayed.
const CHECKPOINT_SCHEMA := 1
## The level's one-shot signals, as the event names a scenario can wait for.
const EVENTS: Array[StringName] = [&"jumped", &"landed", &"stomped", &"hurt", &"gem_collected", &"checkpoint_reached", &"goal_reached"]

var _level: Level
var _pending: Array[StringName] = []


func _init(adapter_id: StringName, level: Level) -> void:
	super(adapter_id)
	_level = level
	bind_axis(&"move", &"move_left", &"move_right")
	bind_button(&"jump", &"jump", GateriScenarioSchema.ChannelKind.PRESS_HOLD)
	if level == null:
		return
	level.jumped.connect(_on_jumped)
	level.landed.connect(_on_landed)
	level.stomped.connect(_on_stomped)
	level.hurt.connect(_on_hurt)
	level.gem_collected.connect(_on_gem_collected)
	level.checkpoint_reached.connect(_on_checkpoint_reached)
	level.goal_reached.connect(_on_goal_reached)


func observe() -> Dictionary:
	var player := _level.player
	return {
		"position": player.global_position,
		"velocity": player.velocity,
		"grounded": player.grounded,
		"alive": player.alive,
		"gems": _level.gems,
		"deaths": _level.deaths,
		"jumps": _level.jumps,
		"completed": _level.completed,
	}


## What two runs must agree on to be the same run: the player's body (`player.x`, `player.vy`, ...; the toolkit puts the
## actor's id in front of each name), the level's counters, every slime and every gem taken.
## Quantised, because a position that differs in the tenth decimal is not a different game (the toolkit's note on
## `checkpoint_state()`). `rng_state` is text, since a 64-bit state does not survive a JSON number.
func checkpoint_state() -> Dictionary:
	var player := _level.player
	var slimes := {}
	for slime: Slime in _level.enemies():
		slimes[String(slime.name)] = {
			"x": checkpoint_scalar(slime.global_position.x),
			"y": checkpoint_scalar(slime.global_position.y),
			"alive": slime.alive,
			"direction": slime.direction,
		}
	var collected := PackedStringArray()
	for gem: Node in get_tree_gems():
		if (gem as Gem).collected:
			collected.append(String(gem.name))
	return {
		"x": checkpoint_scalar(player.global_position.x),
		"y": checkpoint_scalar(player.global_position.y),
		"vx": checkpoint_scalar(player.velocity.x),
		"vy": checkpoint_scalar(player.velocity.y),
		"grounded": player.grounded,
		"alive": player.alive,
		"facing": player.facing,
		"level": {
			"tick": _level.tick,
			"gems": _level.gems,
			"deaths": _level.deaths,
			"jumps": _level.jumps,
			"completed": _level.completed,
			"rng_state": str(_level.rng.state),
		},
		"slimes": slimes,
		"gems_taken": ",".join(collected),
	}


func drain_events() -> Array[StringName]:
	var events := _pending.duplicate()
	_pending.clear()
	return events


func dispose() -> void:
	super()
	if _level == null or not is_instance_valid(_level):
		return
	for signal_name: StringName in EVENTS:
		var handler := Callable(self, "_on_%s" % signal_name)
		if _level.is_connected(signal_name, handler):
			_level.disconnect(signal_name, handler)
	_level = null


## The level's gems in name order.
func get_tree_gems() -> Array[Node]:
	var gems: Array[Node] = []
	gems.assign(_level.gems_in_order())
	return gems


func _on_jumped() -> void:
	_pending.append(&"jumped")


func _on_landed(_fall_speed: float) -> void:
	_pending.append(&"landed")


func _on_stomped() -> void:
	_pending.append(&"stomped")


func _on_hurt() -> void:
	_pending.append(&"hurt")


func _on_gem_collected() -> void:
	_pending.append(&"gem_collected")


func _on_checkpoint_reached() -> void:
	_pending.append(&"checkpoint_reached")


func _on_goal_reached() -> void:
	_pending.append(&"goal_reached")
