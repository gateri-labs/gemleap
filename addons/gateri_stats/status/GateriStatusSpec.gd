class_name GateriStatusSpec
extends Resource
## Designer-facing definition of one bounded timed status: a buff, a debuff, a damage or healing over time, a slow, a
## vulnerability, a cleanse target.
##
## The component owns timing and stacks only. The host decides what the multipliers and tags mean for its own rules.
## `element` is the data that replaces a hard-coded element match: `GateriStatusComponent.apply_element()` looks up
## the spec whose `element` equals the one it is given, so a project defines its own elements as specs.

const MIN_PERIODIC_TICK_INTERVAL := 0.05

@export var id: StringName
## The element that applies this status through `apply_element()`. Empty means the status is applied only directly.
@export var element: StringName
@export_range(0.01, 300.0, 0.01) var duration := 1.0
@export_range(1, 99, 1) var max_stacks := 1
@export var refresh_duration_on_reapply := true
@export_range(0.0, 60.0, 0.01) var tick_interval := 0.0
@export_range(0.0, 10000.0, 0.1) var tick_damage_per_stack := 0.0
@export_range(0.0, 10000.0, 0.1) var tick_heal_per_stack := 0.0
@export_range(0.0, 5.0, 0.01) var movement_multiplier := 1.0
@export_range(0.0, 10.0, 0.01) var incoming_damage_multiplier := 1.0
@export_range(0.0, 10.0, 0.01) var outgoing_damage_multiplier := 1.0
@export var tags: Array[StringName] = []


## True when two specs describe the same effect: same ids, counts and flags, numbers equal approximately, tags equal as
## a set. A status id names one effect, so a component refuses a reapplication that differs.
func semantically_equivalent(other: GateriStatusSpec) -> bool:
	if other == null:
		return false
	if id != other.id \
			or element != other.element \
			or max_stacks != other.max_stacks \
			or refresh_duration_on_reapply != other.refresh_duration_on_reapply:
		return false
	for pair: Array in [
		[duration, other.duration],
		[tick_interval, other.tick_interval],
		[tick_damage_per_stack, other.tick_damage_per_stack],
		[tick_heal_per_stack, other.tick_heal_per_stack],
		[movement_multiplier, other.movement_multiplier],
		[incoming_damage_multiplier, other.incoming_damage_multiplier],
		[outgoing_damage_multiplier, other.outgoing_damage_multiplier],
	]:
		if not is_equal_approx(float(pair[0]), float(pair[1])):
			return false
	var own_tags := tags.duplicate()
	var other_tags := other.tags.duplicate()
	own_tags.sort_custom(func(left: Variant, right: Variant) -> bool: return String(left) < String(right))
	other_tags.sort_custom(func(left: Variant, right: Variant) -> bool: return String(left) < String(right))
	return own_tags == other_tags


## One line per problem; empty when the spec can be applied.
func validate() -> PackedStringArray:
	var errors := PackedStringArray()
	if id == &"":
		errors.append("Status id is required.")
	if not is_finite(duration) or duration < 0.01 or duration > 300.0:
		errors.append("Status duration must be finite and inside [0.01, 300].")
	if max_stacks < 1 or max_stacks > 99:
		errors.append("Status max_stacks must be inside [1, 99].")
	if not is_finite(tick_interval) or tick_interval < 0.0 or tick_interval > 60.0:
		errors.append("Status tick interval must be finite and inside [0, 60].")
	if not _bounded(tick_damage_per_stack, 0.0, 10000.0) or not _bounded(tick_heal_per_stack, 0.0, 10000.0):
		errors.append("Status tick health values must be finite and inside [0, 10000].")
	if tick_damage_per_stack > 0.0 and tick_heal_per_stack > 0.0:
		errors.append("One status may not deal periodic damage and healing simultaneously.")
	if tick_damage_per_stack > 0.0 or tick_heal_per_stack > 0.0:
		if tick_interval < MIN_PERIODIC_TICK_INTERVAL:
			errors.append("Periodic status effects require a tick interval of at least %.2f seconds." % MIN_PERIODIC_TICK_INTERVAL)
	if not _bounded(movement_multiplier, 0.0, 5.0):
		errors.append("Status movement multiplier must be finite and inside [0, 5].")
	if not _bounded(incoming_damage_multiplier, 0.0, 10.0) or not _bounded(outgoing_damage_multiplier, 0.0, 10.0):
		errors.append("Status damage multipliers must be finite and inside [0, 10].")
	var seen: Dictionary = {}
	for tag: StringName in tags:
		if tag == &"":
			errors.append("Status tags may not be empty.")
		elif seen.has(tag):
			errors.append("Duplicate status tag: %s." % String(tag))
		else:
			seen[tag] = true
	return errors


func _bounded(value: float, minimum: float, maximum: float) -> bool:
	return is_finite(value) and value >= minimum and value <= maximum
