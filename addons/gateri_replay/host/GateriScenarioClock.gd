class_name GateriScenarioClock
extends RefCounted
## The simulation clock a `GateriScenarioHost` hands the runner: how long one tick is, what advances it, and the one speed
## seam the runner may use. The runner counts ticks itself; the clock never keeps a second count.
##
## This base is a clock with no authority over time: ticks are physics frames at the engine's rate and scale, and every
## speed request is refused, so a scaled recipe fails closed and a seek replays at 1x. A game with a time controller
## extends it and answers `set_review_speed()` through that controller, never by writing `Engine` timing from here.

## What starts and ends a tick.
enum TickSource {
	## The runner counts physics frames: its head runs at physics priority -60 and its tail at 500, around every
	## gameplay consumer of the frame.
	PHYSICS_FRAME,
	## The game steps its own simulation (several steps a frame when catching up, or none) and calls the runner's
	## `begin_tick()` before a step's first gameplay consumer and `end_tick()` after its last.
	HOST_STEPPED,
}


func tick_source() -> TickSource:
	return TickSource.PHYSICS_FRAME


## Ticks per second of simulation time at review speed 1. A tape records it and an exact replay refuses another.
func tick_rate() -> int:
	return Engine.physics_ticks_per_second


## The scale of simulation time per tick, as every gameplay consumer of the tick sees it: one tick advances
## `time_scale() / tick_rate()` seconds of gameplay time.
func time_scale() -> float:
	return Engine.time_scale


## The review speed the clock's time authority currently runs at; 1.0 when it has none.
func review_speed() -> float:
	return 1.0


## Asks the time authority to run at `speed` x. `preserve_precision` keeps the logical step of a 1x tick, so only
## wall-clock time changes (a seek); without it the step itself scales (an authored clock profile). Returns false when
## the request is refused, and the runner then fails closed rather than run actors and its schedule in two time domains.
func set_review_speed(_speed: float, _preserve_precision: bool) -> bool:
	return false
