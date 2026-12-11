class_name GateriReaction
extends Resource
## What happens when two statuses meet: the pair, the result's id and a payload for the host. The component consumes
## both statuses and announces the reaction; what a reaction does to the world is the host's, so `payload` is plain
## named data the component never reads (a damage amount, a radius, the element a reaction spreads).

@export var id: StringName
@export var first_status: StringName
@export var second_status: StringName
@export var payload: Dictionary = {}
@export var tags: Array[StringName] = []


static func make(reaction_id: StringName, first: StringName, second: StringName, data: Dictionary = {}) -> GateriReaction:
	var reaction := GateriReaction.new()
	reaction.id = reaction_id
	reaction.first_status = first
	reaction.second_status = second
	reaction.payload = data.duplicate(true)
	return reaction


## True for the pair in either order.
func matches(status_a: StringName, status_b: StringName) -> bool:
	return (first_status == status_a and second_status == status_b) or (first_status == status_b and second_status == status_a)


## "" when the reaction is usable: an id, two different named statuses.
func problem() -> String:
	if id == &"":
		return "reaction id is empty"
	if first_status == &"" or second_status == &"":
		return "%s: a status is not named" % String(id)
	if first_status == second_status:
		return "%s: a status cannot react with itself" % String(id)
	return ""
