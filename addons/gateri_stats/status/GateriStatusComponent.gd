class_name GateriStatusComponent
extends Node
## Timed statuses on one entity, advanced on a fixed step the host drives.
##
## Statuses are `GateriStatusSpec` Resources. Applying one again adds a stack up to its maximum. Applying an element
## looks up the spec that names it (`specs`), and if another active status forms a pair in `reactions`, both are
## consumed and the reaction is announced instead. The component owns timing and stacks only: health, movement and
## damage stay with the host, which reads the multipliers, tags and signals.
##
## Time. The component never reads a clock. The host calls `advance(host_ticks)` once per simulation tick, or leaves
## `auto_advance` on to be driven by the physics tick. Logic runs in whole steps of 1 / `step_rate` seconds, and the
## bank toward the next step is an integer count of host ticks, so the same simulated time gives bit-identical state at
## 30, 60 or 144 Hz. Statuses are walked in id text order, never in dictionary or StringName order.

signal changed(snapshot: GateriStatusSnapshot)
signal damage_tick(amount: float)
signal healing_tick(amount: float)
## One per stack per periodic tick, attributed to whoever applied the stack.
signal periodic_effect(effect: GateriPeriodicEffect)
signal reaction_triggered(reaction: GateriReaction)
signal status_applied(status_id: StringName, stacks: int)
signal status_removed(status_id: StringName, reason: StringName)

## Element specs, looked up by `GateriStatusSpec.element`.
@export var specs: Array[GateriStatusSpec] = []
@export var reactions: GateriReactionTable
## Logic steps per second. Set it before the first `advance()`.
@export_range(1, 240) var step_rate := 10
## Host ticks per second that `advance()` counts; 0 follows `Engine.physics_ticks_per_second`.
@export_range(0, 1000) var host_rate := 0
## Drive `advance(1)` from `_physics_process`. Turn it off when the host calls `advance()` from its own tick.
@export var auto_advance := true
@export var max_active_statuses := 64
## Combined damage multipliers are clamped to [0, this].
@export var max_combined_multiplier := 100.0

## The state a `reset()` carries over: none. A reset clears every status and restarts the application serial.
const RESET_CARRIES: Array[StringName] = []
const MAX_MOVEMENT_MULTIPLIER := 5.0

var state := GateriStatusState.new()


func _physics_process(_delta: float) -> void:
	if auto_advance:
		advance(1)


## Advances `host_ticks` host ticks (default one). False, and nothing advanced, for a negative count or one longer than
## a second of host time: a bad integration must not turn one frame into thousands of steps.
func advance(host_ticks := 1) -> bool:
	var rate := _host_rate()
	if host_ticks < 0 or host_ticks > rate:
		return false
	_rebase_bank(rate)
	var step_seconds := 1.0 / float(step_rate)
	for _tick in host_ticks:
		state.accumulator_units += step_rate
		while state.accumulator_units >= rate:
			state.accumulator_units -= rate
			_advance_logic(step_seconds)
	return true


## Applies the status of `element_id`. Returns the reaction it triggered, or null (also when the element has no spec,
## or `duration_multiplier` is not positive). A reaction consumes both statuses and applies nothing.
func apply_element(element_id: StringName, duration_multiplier := 1.0, attribution: GateriStatusAttribution = null) -> GateriReaction:
	var template := spec_for_element(element_id)
	if template == null:
		return null
	if reactions != null:
		for existing in _sorted_status_ids():
			var reaction := reactions.find(existing, template.id)
			if reaction == null:
				continue
			_erase_status(existing, &"reaction")
			_erase_status(template.id, &"reaction")
			changed.emit(snapshot())
			reaction_triggered.emit(reaction)
			return reaction
	var safe := clampf(duration_multiplier, 0.0, 10.0) if is_finite(duration_multiplier) else 1.0
	if safe <= 0.0:
		return null
	var spec := template.duplicate(true) as GateriStatusSpec
	spec.duration = clampf(spec.duration * safe, 0.01, 300.0)
	apply_status(spec, attribution)
	return null


## The spec of `element_id`; if several name it, the one whose id sorts first by text. Null when none does.
func spec_for_element(element_id: StringName) -> GateriStatusSpec:
	if element_id == &"":
		return null
	var best: GateriStatusSpec = null
	for spec in specs:
		if spec != null and spec.element == element_id and (best == null or String(spec.id) < String(best.id)):
			best = spec
	return best


## Applies or reapplies a validated spec. Reapplication adds one stack up to `max_stacks` and optionally refreshes the
## duration. The component stores its own copy, so editing the caller's Resource afterwards changes nothing. False
## when the spec is invalid, the table of statuses is full, or the id is active with a different definition: one id is
## one effect, so the result never depends on which applier came first.
func apply_status(spec: GateriStatusSpec, attribution: GateriStatusAttribution = null) -> bool:
	if spec == null or not spec.validate().is_empty():
		return false
	var existing := state.statuses.get(spec.id) as GateriStatusEntry
	if existing == null and state.statuses.size() >= max_active_statuses:
		return false
	var runtime: GateriStatusSpec
	if existing != null:
		if existing.spec == null or not existing.spec.semantically_equivalent(spec):
			return false
		runtime = existing.spec.duplicate(true) as GateriStatusSpec
	else:
		runtime = spec.duplicate(true) as GateriStatusSpec
	var previous_stacks := existing.stacks if existing != null else 0
	var new_stacks := mini(runtime.max_stacks, previous_stacks + 1)
	var entry := GateriStatusEntry.new()
	entry.spec = runtime
	entry.stacks = new_stacks
	entry.remaining = runtime.duration
	var attributions: Array[GateriStatusAttribution] = []
	if existing != null:
		if not runtime.refresh_duration_on_reapply:
			entry.remaining = maxf(0.0, existing.remaining)
		entry.tick_accumulator = maxf(0.0, existing.tick_accumulator)
		entry.tick_index = maxi(0, existing.tick_index)
		attributions = existing.attributions.duplicate()
	state.application_serial += 1
	var minted := _normalize_attribution(attribution, runtime.id, state.application_serial)
	if new_stacks > previous_stacks:
		attributions.append(minted)
	elif not attributions.is_empty():
		# At the stack cap the newest stack's owner is refreshed, so older stacks keep theirs.
		attributions[attributions.size() - 1] = minted
	while attributions.size() < new_stacks:
		attributions.append(minted)
	if attributions.size() > new_stacks:
		attributions.resize(new_stacks)
	entry.attributions = attributions
	state.statuses[runtime.id] = entry
	changed.emit(snapshot())
	status_applied.emit(runtime.id, new_stacks)
	return true


func remove_status(status_id: StringName, reason: StringName = &"removed") -> bool:
	if not state.statuses.has(status_id):
		return false
	_erase_status(status_id, reason)
	changed.emit(snapshot())
	return true


## Cleanse seam: removes every status whose spec carries `tag`, in id text order. Content decides what a tag means.
func remove_statuses_with_tag(tag: StringName, reason: StringName = &"cleanse") -> int:
	if tag == &"":
		return 0
	var remove_ids: Array[StringName] = []
	for status_id in _sorted_status_ids():
		var spec := _spec_for(status_id)
		if spec != null and tag in spec.tags:
			remove_ids.append(status_id)
	for status_id in remove_ids:
		_erase_status(status_id, reason)
	if not remove_ids.is_empty():
		changed.emit(snapshot())
	return remove_ids.size()


## Every status gone, announced.
func reset_statuses() -> void:
	reset()
	changed.emit(snapshot())


## The state back to a new one, less `RESET_CARRIES`. Announces nothing; `reset_statuses()` does.
func reset() -> void:
	state = GateriStatusState.new()


## A copy of the state that shares nothing with the live one, each status's spec included.
func capture() -> GateriStatusState:
	return state.duplicate(true) as GateriStatusState


## Takes a captured state, announcing nothing and caching nothing from it.
func restore(captured: GateriStatusState) -> void:
	state = captured.duplicate(true) as GateriStatusState


func has_status(status_id: StringName) -> bool:
	return state.statuses.has(status_id)


func has_status_tag(tag: StringName) -> bool:
	if tag == &"":
		return false
	for status_id in _sorted_status_ids():
		var spec := _spec_for(status_id)
		if spec != null and tag in spec.tags:
			return true
	return false


func stacks(status_id: StringName) -> int:
	var entry := state.statuses.get(status_id) as GateriStatusEntry
	return entry.stacks if entry != null else 0


func movement_multiplier() -> float:
	return _combined_multiplier(&"movement_multiplier", MAX_MOVEMENT_MULTIPLIER)


func incoming_damage_multiplier() -> float:
	return _combined_multiplier(&"incoming_damage_multiplier", max_combined_multiplier)


func outgoing_damage_multiplier() -> float:
	return _combined_multiplier(&"outgoing_damage_multiplier", max_combined_multiplier)


## Every active status in id text order, as a record that shares nothing with the state.
func snapshot() -> GateriStatusSnapshot:
	var result := GateriStatusSnapshot.new()
	for status_id in _sorted_status_ids():
		var entry := state.statuses[status_id] as GateriStatusEntry
		var row := GateriStatusSnapshot.Entry.new()
		row.id = status_id
		row.remaining = entry.remaining
		row.stacks = entry.stacks
		row.tick_index = entry.tick_index
		if entry.spec != null:
			row.max_stacks = entry.spec.max_stacks
			row.tags = entry.spec.tags.duplicate()
			row.movement_multiplier = entry.spec.movement_multiplier
			row.incoming_damage_multiplier = entry.spec.incoming_damage_multiplier
			row.outgoing_damage_multiplier = entry.spec.outgoing_damage_multiplier
		result.entries.append(row)
	return result


## SHA-256 (hex) of the statuses: per status in id text order, its remaining time, stacks and tick progress, bit for
## bit. Excludes the bank toward the next step (its unit depends on the host rate) and the attribution ids.
func fingerprint() -> String:
	var rows: Array = []
	for status_id in _sorted_status_ids():
		var entry := state.statuses[status_id] as GateriStatusEntry
		rows.append([String(status_id), entry.remaining, entry.stacks, entry.tick_index, entry.tick_accumulator])
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(var_to_bytes(rows))
	return context.finish().hex_encode()


func _host_rate() -> int:
	return host_rate if host_rate > 0 else maxi(1, Engine.physics_ticks_per_second)


## Re-expresses the banked units against a new host rate (rounded to the nearest unit), so changing the rate between
## calls neither loses nor invents more than half a host tick.
@warning_ignore("integer_division")
func _rebase_bank(rate: int) -> void:
	if state.accumulator_rate != rate:
		if state.accumulator_rate > 0:
			state.accumulator_units = (state.accumulator_units * rate * 2 + state.accumulator_rate) / (state.accumulator_rate * 2)
		state.accumulator_rate = rate


func _advance_logic(step_seconds: float) -> void:
	var expired: Array[StringName] = []
	for status_id in _sorted_status_ids():
		var entry := state.statuses[status_id] as GateriStatusEntry
		var spec := entry.spec
		if spec == null:
			expired.append(status_id)
			continue
		entry.remaining = maxf(0.0, entry.remaining - step_seconds)
		if entry.remaining > 0.0 and spec.tick_interval > 0.0:
			var accumulator := maxf(0.0, entry.tick_accumulator) + step_seconds
			while accumulator + 0.000001 >= spec.tick_interval:
				accumulator = maxf(0.0, accumulator - spec.tick_interval)
				var stack_count := maxi(1, entry.stacks)
				entry.tick_index += 1
				if spec.tick_damage_per_stack > 0.0:
					damage_tick.emit(spec.tick_damage_per_stack * float(stack_count))
					_emit_periodic(spec, entry, &"damage", spec.tick_damage_per_stack)
				if spec.tick_heal_per_stack > 0.0:
					healing_tick.emit(spec.tick_heal_per_stack * float(stack_count))
					_emit_periodic(spec, entry, &"healing", spec.tick_heal_per_stack)
			entry.tick_accumulator = accumulator
		if is_zero_approx(entry.remaining):
			expired.append(status_id)
	for status_id in expired:
		_erase_status(status_id, &"expired")
	if not expired.is_empty():
		changed.emit(snapshot())


func _emit_periodic(spec: GateriStatusSpec, entry: GateriStatusEntry, kind: StringName, amount_per_stack: float) -> void:
	for stack_index in maxi(1, entry.stacks):
		var attribution: GateriStatusAttribution = null
		if stack_index < entry.attributions.size():
			attribution = entry.attributions[stack_index]
		var application := attribution.occurrence_id if attribution != null and attribution.occurrence_id != &"" \
			else StringName("status:%s:unknown" % String(spec.id))
		var effect := GateriPeriodicEffect.new()
		effect.application_occurrence_id = application
		effect.effect_occurrence_id = StringName("%s/tick:%d/stack:%d/%s" % [String(application), entry.tick_index, stack_index, String(kind)])
		effect.status_id = spec.id
		effect.kind = kind
		effect.tick_index = entry.tick_index
		effect.stack_index = stack_index
		effect.amount = maxf(0.0, amount_per_stack)
		if attribution != null:
			effect.source_id = attribution.source_id
			effect.instigator_id = attribution.instigator_id
			effect.cause_id = attribution.cause_id
			effect.cause_instance = attribution.cause_instance
		periodic_effect.emit(effect)


func _normalize_attribution(raw: GateriStatusAttribution, status_id: StringName, serial: int) -> GateriStatusAttribution:
	var result := GateriStatusAttribution.new()
	if raw != null:
		result.occurrence_id = raw.occurrence_id
		result.source_id = raw.source_id
		result.instigator_id = raw.instigator_id if raw.instigator_id != &"" else raw.source_id
		result.cause_id = raw.cause_id
		result.cause_instance = maxi(0, raw.cause_instance)
	if result.occurrence_id == &"":
		result.occurrence_id = StringName("status:%s:application:%d" % [String(status_id), serial])
	return result


func _combined_multiplier(property: StringName, maximum: float) -> float:
	var result := 1.0
	for status_id in _sorted_status_ids():
		var spec := _spec_for(status_id)
		if spec != null:
			result *= spec.get(property)
	return clampf(result, 0.0, maximum)


func _spec_for(status_id: StringName) -> GateriStatusSpec:
	var entry := state.statuses.get(status_id) as GateriStatusEntry
	return entry.spec if entry != null else null


func _erase_status(status_id: StringName, reason: StringName) -> void:
	if state.statuses.erase(status_id):
		status_removed.emit(status_id, reason)


func _sorted_status_ids() -> Array[StringName]:
	var ids: Array[StringName] = []
	for raw_id: Variant in state.statuses.keys():
		ids.append(StringName(raw_id))
	# By text: `sort()` orders StringNames by interned address, which is process history.
	ids.sort_custom(func(left: StringName, right: StringName) -> bool: return String(left) < String(right))
	return ids
