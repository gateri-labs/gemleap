class_name GateriScenarioTelemetryChannel
extends Resource
## One channel of a telemetry packet (the format notes): the values at `paths` inside an
## actor's packet, or inside the runner's sample for the runner's own channels. The stream writer hashes each hashed
## channel on every tick, and a judge compares or leaves out a channel by these fields.
##
## Every leaf of a packet lies in exactly one channel of the set that produced it: the channel with the deepest path
## above it. A channel inside another channel of the same set (the follow camera inside a review block, a table inside
## an animation block) is carried by its parent's value, and its parent's hash leaves it out.

enum Kind {
	## A value on every tick.
	STATE,
	## Changes seldom. The runner writes it on the first sample of a pass and on a sample where it differs from the
	## version last written, and `<key>_serial`, the number of versions written so far, beside it on every sample
	## (`GateriScenarioTelemetryTables`). Carrying the last version forward gives the value on every tick.
	TABLE,
}

## Unique within its adapter and stable across runs: it names the channel's hash column.
@export var id: StringName
## Dotted paths inside the packet that the channel owns, in packet order. Empty: one path, the id. Only the runner's
## sample channel owns several (its clock fields).
@export var paths: PackedStringArray = []
@export var kind := Kind.STATE
## False for process bookkeeping (a frame counter): never hashed and never compared. It exists so that the field has a
## declared home.
@export var hashed := true
## Dotted paths from the packet's root that lie inside this channel and are bookkeeping that cannot move without
## changing the packet's shape (a wall-clock measurement, an engine instance id). They are written, blanked to null
## before hashing, and left out by every judge. This is the one list: the hasher, the compare and the chain proof read
## it from the stream header.
@export var volatile: PackedStringArray = []
## False leaves the channel out of the baseline policy, which compares a run against a label recorded in another
## process; every other policy, the chain proof's included, keeps it.
@export var baseline := true


static func make(channel_id: StringName, channel_path := "", channel_kind := Kind.STATE) -> GateriScenarioTelemetryChannel:
	var channel := GateriScenarioTelemetryChannel.new()
	channel.id = channel_id
	if channel_path != "":
		channel.paths = PackedStringArray([channel_path])
	channel.kind = channel_kind
	return channel


func with_volatile(volatile_paths: PackedStringArray) -> GateriScenarioTelemetryChannel:
	volatile = volatile_paths
	return self


func bookkeeping() -> GateriScenarioTelemetryChannel:
	hashed = false
	return self


func outside_baseline() -> GateriScenarioTelemetryChannel:
	baseline = false
	return self


func owned_paths() -> PackedStringArray:
	return paths if not paths.is_empty() else PackedStringArray([String(id)])


func describe() -> Dictionary:
	return {
		"id": String(id),
		"paths": owned_paths(),
		"kind": "table" if kind == Kind.TABLE else "state",
		"hashed": hashed,
		"volatile": volatile,
		"baseline": baseline,
	}


## The channels of `channels` named in `ids`, in the order of `ids`: a set's order is its packet's order.
static func select(channels: Array[GateriScenarioTelemetryChannel], ids: PackedStringArray) -> Array[GateriScenarioTelemetryChannel]:
	var by_id := {}
	for channel: GateriScenarioTelemetryChannel in channels:
		by_id[String(channel.id)] = channel
	var selected: Array[GateriScenarioTelemetryChannel] = []
	for id: String in ids:
		if by_id.has(id):
			selected.append(by_id[id])
	return selected


## Where `compose()` puts each channel of `selected`: `[[id, steps], ...]` in order, without the channels that lie inside
## another selected channel (their parent's value carries them). Build it once a set.
static func layout(selected: Array[GateriScenarioTelemetryChannel]) -> Array:
	var placed: Array = []
	for channel: GateriScenarioTelemetryChannel in selected:
		var path := channel.owned_paths()[0]
		if not _inside_another(selected, channel, path):
			placed.append([channel.id, path.split(".")])
	return placed


## The packet of a set from `values` (channel id to value), laid out by `layout()`: each value at its path. A channel
## absent from `values` is absent from the packet, and the containers on its path are still there. A value whose key
## `declared` (the adapter's channel ids) does not hold is placed at the top level as it is, so that the stream refuses
## it by path (closure, proof 1 of 2.6.1) instead of the packet losing it unseen.
static func compose(placed: Array, values: Dictionary, declared: Dictionary = {}) -> Dictionary:
	var packet := {}
	for entry: Array in placed:
		var steps: PackedStringArray = entry[1]
		var container := packet
		for index in steps.size() - 1:
			if not container.get(steps[index]) is Dictionary:
				container[steps[index]] = {}
			container = container[steps[index]]
		if values.has(entry[0]):
			container[steps[steps.size() - 1]] = values[entry[0]]
	if not declared.is_empty():
		for key in values:
			if not declared.has(key):
				packet[key] = values[key]
	return packet


## The value at each selected channel's path in `packet`, by channel id; a channel whose path is missing is absent.
static func values_at(selected: Array[GateriScenarioTelemetryChannel], packet: Dictionary) -> Dictionary:
	var values := {}
	for channel: GateriScenarioTelemetryChannel in selected:
		var steps := channel.owned_paths()[0].split(".")
		var container := packet
		for index in steps.size() - 1:
			if not container.get(steps[index]) is Dictionary:
				container = {}
				break
			container = container[steps[index]]
		if container.has(steps[steps.size() - 1]):
			values[channel.id] = container[steps[steps.size() - 1]]
	return values


static func _inside_another(selected: Array[GateriScenarioTelemetryChannel], channel: GateriScenarioTelemetryChannel, path: String) -> bool:
	for other: GateriScenarioTelemetryChannel in selected:
		if other != channel:
			for other_path: String in other.owned_paths():
				if path.begins_with(other_path + "."):
					return true
	return false
