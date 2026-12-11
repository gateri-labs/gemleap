class_name GateriWorldStage
extends RefCounted
## One generated world's hooks in the scenario system, so a catalog and a player hold a list of
## worlds and no world's classes. A world supplies its stage preset (description, builder) and the identity a tape binds for its
## generator result. The source files a tape's rules hash covers are the player's own table.

## The stage preset this world answers to; also the preset id in a scenario document.
func preset_id() -> StringName:
	return &""


## The key of the tape's content binding: `<key>` carries `identity`, `<key>_rules` carries the rules hash.
func content_key() -> String:
	return ""


## The preset's description, in the shape the host's stage catalog returns.
func describe() -> Dictionary:
	return {}


## Builds the world under `root` from the scenario stage `options`.
func build(_root: Node3D, _options: Dictionary) -> void:
	pass


## The world's identity for a stage: the plan the seed gives, the envelope's own data and whatever else the generator result
## depends on, as one digest. A tape refuses a replay against a different result.
func identity(_options: Dictionary) -> String:
	return ""



## Binds the runner to the world `build` made under `stage_root`, as callables the runner holds for this stage only:
## `{step: Callable(positions), digest: Callable() -> String, report: Callable() -> Dictionary, run_line: Callable() -> String, state: Callable() -> Dictionary}`.
## `context` has `tick`, a callable giving the runner's current tick, and `bodies`, a callable giving the actors' bodies (a world whose
## devices act on them needs both). An empty dictionary means the stage has no stepped world, and every other stage's behaviour and hashes
## stay untouched. The runner calls `step` once per tick after every gameplay consumer; the digest joins the checkpoint and the tape's
## initial state; `report` joins telemetry; `run_line` is the one stdout line of a finished run, or ""; `state` (optional) is extra checkpoint keys, merged beside the digest, and `state_keys` (an `Array[StringName]`, required with `state`) names them so the runner never reads one as an actor.
func bind(_stage_root: Node3D, _context: Dictionary) -> Dictionary:
	return {}
