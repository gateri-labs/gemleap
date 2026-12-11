class_name GateriStatusAttribution
extends Resource
## Who applied one stack of a status, so a periodic effect can be traced to its cause. All ids are the host's.

## Names one application. Empty on input: the component mints one from its application serial.
@export var occurrence_id: StringName
@export var source_id: StringName
## Defaults to `source_id` when left empty.
@export var instigator_id: StringName
@export var cause_id: StringName
@export var cause_instance := 0


static func make(source: StringName, cause: StringName = &"", cause_serial := 0) -> GateriStatusAttribution:
	var attribution := GateriStatusAttribution.new()
	attribution.source_id = source
	attribution.cause_id = cause
	attribution.cause_instance = cause_serial
	return attribution
