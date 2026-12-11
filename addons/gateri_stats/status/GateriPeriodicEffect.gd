class_name GateriPeriodicEffect
extends RefCounted
## One periodic tick of one stack, attributed to whoever applied that stack. The component emits one per stack per tick.

var effect_occurrence_id: StringName
var application_occurrence_id: StringName
var status_id: StringName
## `&"damage"` or `&"healing"`.
var kind: StringName
var tick_index := 0
var stack_index := 0
var amount := 0.0
var source_id: StringName
var instigator_id: StringName
var cause_id: StringName
var cause_instance := 0
