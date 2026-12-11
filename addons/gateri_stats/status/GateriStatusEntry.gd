class_name GateriStatusEntry
extends Resource
## One active status inside a `GateriStatusState`.

## The component's own copy of the spec; nothing writes it after it is stored.
@export var spec: GateriStatusSpec
@export var remaining := 0.0
@export var stacks := 0
## Seconds banked toward the next periodic tick.
@export var tick_accumulator := 0.0
@export var tick_index := 0
## One per stack, oldest first.
@export var attributions: Array[GateriStatusAttribution] = []
