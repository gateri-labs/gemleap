## The routes of `main.gd`, in their own script because they name the toolkit's classes: that script cannot compile before Godot
## has built the project's class cache, and `main.gd` checks for the cache first.
extends RefCounted

const ROUTES: PackedStringArray = ["judge", "run", "replay", "verify", "workbench"]
const WORKBENCH_SCENE_PATH := "res://addons/gateri_replay/workbench/GateriWorkbench.tscn"
## Loaded only by the routes that need it, so `judge` compiles no game script.
const PROOF_SCENE_PATH := "res://addons/gateri_replay/proof/GateriScenarioProof.tscn"

var _tree: SceneTree
var _entry_path := ""


func run(tree: SceneTree, entry_path: String) -> void:
	_tree = tree
	_entry_path = entry_path
	var arguments := OS.get_cmdline_user_args()
	if arguments.is_empty() or not ROUTES.has(arguments[0]):
		printerr("main.gd: route one of %s, then its arguments" % ", ".join(ROUTES))
		_tree.quit(2)
		return
	var rest := arguments.slice(1)
	match arguments[0]:
		"judge":
			_tree.quit(GateriScenarioJudge.run(rest))
		"run":
			rest.insert(0, "--run")
			_add_proof(rest)
		"replay":
			if GateriScenarioVideoVerb.wants(rest):
				_tree.quit(GateriScenarioVideoVerb.run(rest))
			else:
				_add_proof(GateriScenarioProofArguments.expand_short_form(rest))
		"verify":
			_tree.quit(GateriScenarioVerify.run(rest, _entry_path))
		"workbench":
			_add_workbench(rest)


## The proof enters the tree here, synchronously: `_initialize` runs before the root enters the tree, so the proof's
## `_ready` comes before the first frame, as a main scene's does. A deferred add would cost it a physics step.
func _add_proof(raw: PackedStringArray) -> void:
	var proof := (load(PROOF_SCENE_PATH) as PackedScene).instantiate() as GateriScenarioProof
	proof.arguments = GateriScenarioProofArguments.parse(raw)
	_tree.get_root().add_child(proof)


## The workbench enters the tree here, synchronously, for the reason the proof does.
func _add_workbench(raw: PackedStringArray) -> void:
	var bench := (load(WORKBENCH_SCENE_PATH) as PackedScene).instantiate() as GateriWorkbench
	var smoke: GateriWorkbenchSmoke
	for argument: String in raw:
		if argument.begins_with("--scenario="):
			bench.initial_scenario = argument.trim_prefix("--scenario=")
		elif argument == "--smoke":
			smoke = GateriWorkbenchSmoke.new()
	if smoke != null:
		for argument: String in raw:
			if argument.begins_with("--scenario="):
				smoke.scenario = argument.trim_prefix("--scenario=")
			elif argument.begins_with("--output="):
				smoke.output = argument.trim_prefix("--output=")
			elif argument == "--full":
				smoke.full = true
			elif argument.begins_with("--door-scenario="):
				smoke.door_scenario = argument.trim_prefix("--door-scenario=")
		bench.initial_scenario = ""
	_tree.get_root().add_child(bench)
	if smoke != null:
		bench.add_child(smoke)
