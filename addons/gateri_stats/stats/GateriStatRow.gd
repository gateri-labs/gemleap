class_name GateriStatRow
extends Resource
## One stat of a `GateriStatTable`: its id, its base value and the floor and ceiling every final is clamped to.

@export var id: StringName = &""
@export var base := 0.0
@export var floor_value := 0.0
@export var ceiling_value := 1000000.0


static func make(stat_id: StringName, base_value: float, floor_bound: float, ceiling_bound: float) -> GateriStatRow:
	var row := GateriStatRow.new()
	row.id = stat_id
	row.base = base_value
	row.floor_value = floor_bound
	row.ceiling_value = ceiling_bound
	return row


## "" when the row is usable: a named stat, finite numbers and a base inside [floor, ceiling].
func problem() -> String:
	if String(id).is_empty():
		return "stat id is empty"
	for number: float in [base, floor_value, ceiling_value]:
		if is_nan(number) or is_inf(number):
			return "%s: a number is not finite" % String(id)
	if not (floor_value <= base and base <= ceiling_value):
		return "%s: base is outside [floor, ceiling]" % String(id)
	return ""
