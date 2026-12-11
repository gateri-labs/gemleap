extends SceneTree
## The toolkit's command line: `godot --headless --fixed-fps <rate> --path <project> --script
## res://addons/gateri_replay/cli/main.gd -- <route> <arguments>`. A route is a verb; its exit code is the
## process's.
##
## - `run [options]`: record a scenario on the game's host, write its result, tape and telemetry stream, and with
##   `--verify-exact` replay the tape in the same process (`GateriScenarioProof`, the flags on that class).
## - `replay <tape.json> [--expect-ticks=<n>] [--expect-hash=<hash>]`: replay a persisted tape in this fresh process and judge it
##   by its checkpoints (`GateriScenarioProof`); the scenario is the tape's. The long form `replay --replay-tape=<tape.json>
##   --scenario=<id>` still works.
## - `replay <tape.json> --video=<out.avi> [--camera=<id>]`: the same replay in a child engine that writes a movie and a frame
##   index beside it (`GateriScenarioVideoVerb`); its exit code is the replay judge's.
## - `judge <run> [<run>] [options]`: the first-divergence judge (`GateriScenarioJudge`, the format notes). With
##   two runs, the first run's `telemetry.json` is the baseline and the second's the candidate; with one, its recording is
##   judged against its exact replay. Options as the reference script takes them.
## - `verify <tape.json> [--scenario=<id>]` or `verify --scenario=<id> [--output=<dir>]`: the proof a tape holds, judged in
##   a fresh child engine; the second form records the scenario first (`GateriScenarioVerify`).
## - `workbench [--scenario=<id>]`: opens the workbench window on the project's host (`GateriWorkbench`); with `--smoke` it
##   runs the workbench's headless contract instead (`--output=<dir>` keeps the take's tape; `--door-scenario=<id>` names a
##   scenario with no recordable actor for the refusal check) and exits 0 only when every check held.
##
## This file names no toolkit class on purpose. A project that was never opened in the editor (a fresh clone, a CI box) has no
## global class cache, and the routes (`routes.gd`) cannot compile without it: run `godot --headless --path <project> --import`
## once first. Without the cache this prints that one line and exits 2 instead of a wall of parse errors.

## The oldest class and the newest one this version added. A class cache left by an older addon holds the first and not the second,
## and the routes would then fail with parse errors for every new class. Name the newest class here again when a version adds one.
const REQUIRED_CLASSES: Array[String] = ["GateriScenarioJudge", "GateriScenarioViewport"]
const ROUTES_PATH := "res://addons/gateri_replay/cli/routes.gd"


func _initialize() -> void:
	if _class_cache_ready():
		(load(ROUTES_PATH) as GDScript).new().run(self, (get_script() as Script).resource_path)
		return
	_refuse_without_class_cache()


## True when the project's global class cache holds every class in REQUIRED_CLASSES. The Pro entry asks it too, before it loads a Pro verb.
func _class_cache_ready() -> bool:
	var found: Array[String] = []
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		found.append(String(entry.get("class", "")))
	for required in REQUIRED_CLASSES:
		if not found.has(required):
			return false
	return true


func _refuse_without_class_cache() -> void:
	printerr("main.gd: the project has no class cache yet, or an older one. Run `godot --headless --path <project> --import` once, then repeat this command.")
	quit(2)
