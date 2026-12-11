extends SceneTree
## Prints this process's runtime domain (`GateriScenarioRuntimeDomain.identity()`) as one line for tools outside the engine:
## `RUNTIME_DOMAIN <json>`. Run headless with the project's path, so the project's extensions load as they do for a run:
##   godot --headless --path <project> --script res://addons/gateri_replay/core/GateriScenarioRuntimeDomainProbe.gd

const RuntimeDomain := preload("res://addons/gateri_replay/core/GateriScenarioRuntimeDomain.gd")


func _initialize() -> void:
	print("RUNTIME_DOMAIN " + JSON.stringify(RuntimeDomain.identity(), "", true))
	quit(0)
