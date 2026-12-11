class_name GateriScenarioTickTail
extends Node
## The physics-frame tick source's tail: a child of the `GateriScenarioRunner` at physics priority 500, so the runner closes
## each tick (count, telemetry, checkpoint) after every gameplay consumer of the frame has run. A host-stepped clock
## closes its ticks through `GateriScenarioRunner.end_tick()` instead, and the runner leaves this hook idle.

## Called once a physics frame; the runner binds it and clears it on `dispose()`.
var on_physics_frame := Callable()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_physics_priority = GateriScenarioRunner.TAIL_PHYSICS_PRIORITY


func _physics_process(_delta: float) -> void:
	if on_physics_frame.is_valid():
		on_physics_frame.call()
