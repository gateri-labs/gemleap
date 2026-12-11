class_name GateriStatusState
extends Resource
## Everything a `GateriStatusComponent` remembers: the active statuses, the host ticks banked toward the next fixed
## logic step and the application serial.
##
## One Resource, so it is captured with `duplicate(true)`, restored by assigning a duplicate back and reset with a new
## instance. Every field is `@export`: `Resource.duplicate()` copies only properties with storage, and a plain `var`
## here would silently stay at its default in a capture.

## Each active status by id (a `GateriStatusEntry`).
@export var statuses: Dictionary = {}
## Host ticks banked toward the next logic step, counted in 1/`accumulator_rate` of a step. Integers, so the same
## simulated time gives the same steps at any host rate.
@export var accumulator_units := 0
## The host rate `accumulator_units` is counted against (0 before the first advance).
@export var accumulator_rate := 0
## Applications so far; an application's occurrence id is minted from it.
@export var application_serial := 0
