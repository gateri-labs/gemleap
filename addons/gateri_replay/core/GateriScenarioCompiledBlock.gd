class_name GateriScenarioCompiledBlock
extends RefCounted
## One authored action block resolved into runner-ready form.
##
## Durations are integer gameplay microseconds so a block means the same thing at 0.25x, 1x and
## 2x gameplay scale, and so quantisation to authoritative ticks is exact rather than accumulated
## floating-point drift.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

var id := ""
var actor_id: StringName = &""
var index := 0
var kind: StringName = &""
var label := ""
var disabled := false
## `parallel` blocks start and immediately release the track cursor, so later blocks overlap them.
var parallel := false

var channel: StringName = &""
var channel_kind := -1
var vector := Vector2.ZERO
## The `GateriPointerValue` a `set_axis` on a pointer channel authors (empty for any other block).
var pointer: Dictionary = {}

## For a segment a pointer block (`point`, `click`, `drag`, `scroll`) was lowered to: the authored block's kind and id (this
## block's own `kind` is `set_axis`, and its `id` is the authored id, a dot, the segment's number and its part).
var source_kind: StringName = &""
var source_id := ""
## Where the segment's cursor goes when it names a UI target: `{"target": StringName, "offset": Vector2}` (empty for a fixed
## position, which `pointer` already holds). A sweep goes from `anchor` to `anchor_to`, both resolved when the segment opens.
var anchor: Dictionary = {}
var anchor_to: Dictionary = {}
var sweep := false

## -1 means "not time-bounded"; `single_tick` means exactly one authoritative tick.
var duration_us := -1
var single_tick := false

var condition: Dictionary = {}
var timeout_us := 0
var on_timeout: StringName = Schema.ON_TIMEOUT_FAIL

var command: StringName = &""
var params: Dictionary = {}
var bookmark: StringName = &""

## Does this block own both the press and the release edge of its channel?
var self_closing := false
## True for an unmatched `down`: the runner closes it with a visible AUTO-CLOSED release at the
## scenario's normal gameplay closure boundary.
var auto_closed := false
## Recorded truncated holds opt into administrative terminal neutralisation. This is metadata on
## the unmatched Down; adding an explicit Up naturally restores ordinary gameplay closure.
var terminal_closure: StringName = &""


## True when the block occupies zero gameplay time and the track cursor moves on the same tick.
func is_instantaneous() -> bool:
	if kind == Schema.ACTION_SET_AXIS:
		return duration_us < 0
	return kind in [Schema.ACTION_DOWN, Schema.ACTION_UP, Schema.ACTION_COMMAND, Schema.ACTION_BOOKMARK, Schema.ACTION_END]


func is_channel_block() -> bool:
	return channel != &""


func is_gated() -> bool:
	return kind in [Schema.ACTION_HOLD_UNTIL, Schema.ACTION_WAIT_FOR]


func nominal_duration_us() -> int:
	if single_tick:
		return 0
	if duration_us >= 0:
		return duration_us
	if is_gated():
		return timeout_us
	return 0


func describe() -> Dictionary:
	return {
		"id": id,
		"actor": String(actor_id),
		"index": index,
		"kind": String(kind),
		"source_kind": String(source_kind),
		"source_id": source_id,
		"label": label,
		"channel": String(channel),
		"parallel": parallel,
		"disabled": disabled,
		"duration_us": duration_us,
		"single_tick": single_tick,
		"timeout_us": timeout_us,
		"auto_closed": auto_closed,
		"terminal_closure": String(terminal_closure),
		"self_closing": self_closing,
		"command": String(command),
		"bookmark": String(bookmark),
	}
