class_name GateriStatModifier
extends Resource
## One record in a stat's modifier set: which stat, how it combines, by how much and from whom. A Resource, so a
## modifier can be authored in the inspector and saved. Immutable by convention: `GateriStatBlock.set_source` stores
## copies, so a caller that edits its record afterwards changes nothing.
##
## MORE and LESS carry the FACTOR itself (1.2, 0.7), not the fraction (0.2, 0.3): a legacy multiplier m enters the
## evaluator as the same double, where 1.0 + 0.35 is not guaranteed to equal the literal 1.35. INCREASED and REDUCED
## carry the fraction (0.1 is "+10%") because they share one additive pool.

enum Op { FLAT, INCREASED, REDUCED, MORE, LESS, SET }

@export var stat: StringName = &""
## An `Op` value. Kept an int, so a record carrying an unknown op is representable and `problem()` can refuse it.
@export_enum("Flat", "Increased", "Reduced", "More", "Less", "Set") var op: int = Op.FLAT
@export var value := 0.0
@export var source: StringName = &""
## Only SET reads it (the ordered operation): lower priorities apply first, the highest applies last and wins.
@export var priority := 0


static func make(stat_id: StringName, operation: int, amount: float, source_id: StringName, order := 0) -> GateriStatModifier:
	var record := GateriStatModifier.new()
	record.stat = stat_id
	record.op = operation
	record.value = amount
	record.source = source_id
	record.priority = order
	return record


## "" when the record is well formed on its own (the table check belongs to `GateriStatBlock`).
func problem() -> String:
	if String(stat).is_empty():
		return "stat id is empty"
	if String(source).is_empty():
		return "source id is empty"
	if op < Op.FLAT or op > Op.SET:
		return "unknown op %d" % op
	if is_nan(value) or is_inf(value):
		return "value is not finite"
	if (op == Op.MORE or op == Op.LESS) and value < 0.0:
		return "a factor cannot be negative"
	return ""


## A private copy with the sign of zero normalised: -0.0 and 0.0 compare equal in a sort, so an order-independent
## evaluator may not let them differ.
func copy() -> GateriStatModifier:
	return make(stat, op, value + 0.0, source, priority)


func snapshot() -> Dictionary:
	return {"stat": String(stat), "op": op, "value": value, "source": String(source), "priority": priority}


## Null when the dictionary is malformed. Ids come back as StringNames; the order of any collection of them is the
## caller's to take by text.
static func from_snapshot(data: Variant) -> GateriStatModifier:
	if not (data is Dictionary):
		return null
	var fields: Dictionary = data
	if fields.size() != 5:
		return null
	for key: String in ["stat", "op", "value", "source", "priority"]:
		if not fields.has(key):
			return null
	if not (fields["stat"] is String and fields["source"] is String):
		return null
	if not (fields["op"] is int and fields["priority"] is int and (fields["value"] is float or fields["value"] is int)):
		return null
	var record := make(StringName(fields["stat"]), int(fields["op"]), float(fields["value"]), StringName(fields["source"]),
		int(fields["priority"]))
	return null if not record.problem().is_empty() else record.copy()


## The evaluator's order: source text, then op, then value. Text compares, never StringName compares: those order by
## interned address, which is process history and differs between runs.
static func evaluation_before(left: GateriStatModifier, right: GateriStatModifier) -> bool:
	var left_source := String(left.source)
	var right_source := String(right.source)
	if left_source != right_source:
		return left_source < right_source
	if left.op != right.op:
		return left.op < right.op
	return left.value < right.value


## SET's order: priority, then source text, then value; the last record in this order wins.
static func ordered_before(left: GateriStatModifier, right: GateriStatModifier) -> bool:
	if left.priority != right.priority:
		return left.priority < right.priority
	var left_source := String(left.source)
	var right_source := String(right.source)
	if left_source != right_source:
		return left_source < right_source
	return left.value < right.value


## The snapshot's order: stat text, op, value, priority.
static func snapshot_before(left: GateriStatModifier, right: GateriStatModifier) -> bool:
	var left_stat := String(left.stat)
	var right_stat := String(right.stat)
	if left_stat != right_stat:
		return left_stat < right_stat
	if left.op != right.op:
		return left.op < right.op
	if left.value != right.value:
		return left.value < right.value
	return left.priority < right.priority
