class_name GateriReactionTable
extends Resource
## The reactions of one ruleset, matched symmetrically by status pair.

@export var reactions: Array[GateriReaction] = []


## The reaction for the pair in either order, or null. If a table (wrongly) holds two for one pair, the one whose id
## sorts first by text wins, so the answer never depends on array order.
func find(status_a: StringName, status_b: StringName) -> GateriReaction:
	if status_a == status_b or status_a == &"" or status_b == &"":
		return null
	var best: GateriReaction = null
	for reaction in reactions:
		if reaction == null or not reaction.problem().is_empty() or not reaction.matches(status_a, status_b):
			continue
		if best == null or String(reaction.id) < String(best.id):
			best = reaction
	return best


## One line per problem: an unusable reaction, a repeated id or two reactions for one pair. Empty when sound.
func problems() -> PackedStringArray:
	var found := PackedStringArray()
	var ids := {}
	var pairs := {}
	for reaction in reactions:
		if reaction == null:
			found.append("a reaction is null")
			continue
		var text := reaction.problem()
		if not text.is_empty():
			found.append(text)
			continue
		if ids.has(reaction.id):
			found.append("%s: duplicate reaction id" % String(reaction.id))
		ids[reaction.id] = true
		var pair := [String(reaction.first_status), String(reaction.second_status)]
		pair.sort()
		var key := ":".join(pair)
		if pairs.has(key):
			found.append("%s: pair %s is already taken by %s" % [String(reaction.id), key, pairs[key]])
		else:
			pairs[key] = String(reaction.id)
	return found
