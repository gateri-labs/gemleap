class_name GateriScenarioCaptureProfile
extends Resource
## How much of each telemetry channel a run writes (the format notes). Every hashed channel is
## hashed on every tick at every profile; a profile decides only which channels' text the stream also writes, and on
## which ticks. The addon ships three (`profiles/`): `full` (every channel every tick, tables on change), `quick` (the
## host's run summary every tick, every other channel hash only) and `standard` (the host's review set every tick).
##
## Details are text: `every_tick`, `every_nth:<N>`, `on_change`, `events_only`, `hash_only` or `off`. `off` builds and
## hashes nothing; a run with any channel off makes no identity claim, and a hash compare refuses it. A table channel
## is written on change by its kind, so `on_change` and `every_tick` mean the same for it. A channel inside another is
## written only inside its parent's written text.

const EVERY_TICK := "every_tick"
const ON_CHANGE := "on_change"
const EVENTS_ONLY := "events_only"
const HASH_ONLY := "hash_only"
const OFF := "off"
const EVERY_NTH := "every_nth"
## The channel sets a host names for the shipped profiles (`GateriScenarioActorAdapter.telemetry_channel_sets()`).
const RUN_SUMMARY_SET: StringName = &"run_summary"
const REVIEW_SET: StringName = &"review"
## The addon's own profiles, by name.
const SHIPPED := {
	"full": "res://addons/gateri_replay/profiles/full.tres",
	"quick": "res://addons/gateri_replay/profiles/quick.tres",
	"standard": "res://addons/gateri_replay/profiles/standard.tres",
}

@export var profile_name: StringName = &"full"
## The detail of a channel no rule below names.
@export var default_detail := EVERY_TICK
## Channel set name to detail: every channel of the set, in each scope that declares it.
@export var set_details: Dictionary = {}
## Channel id (`<id>`, or `<scope>:<id>` for one scope) to detail; overrides `set_details`.
@export var channel_details: Dictionary = {}


## The detail of one channel of `scope`, given the names of the sets that hold it.
func detail_of(scope: String, channel_id: String, sets: PackedStringArray) -> String:
	var key := "%s:%s" % [scope, channel_id]
	if channel_details.has(key):
		return String(channel_details[key])
	if channel_details.has(channel_id):
		return String(channel_details[channel_id])
	for set_name: String in sets:
		if set_details.has(set_name):
			return String(set_details[set_name])
	return default_detail


## A copy with `overrides` (`--channel=<id>:<detail>` texts, `<id>` possibly `<scope>:<id>`) applied; check them with
## `override_error()` first, since a malformed one is skipped here.
func with_overrides(overrides: PackedStringArray) -> GateriScenarioCaptureProfile:
	var copy := duplicate() as GateriScenarioCaptureProfile
	copy.set_details = set_details.duplicate()
	copy.channel_details = channel_details.duplicate()
	for text: String in overrides:
		var cut := _detail_cut(text)
		if cut > 0 and is_valid_detail(text.substr(cut + 1)):
			copy.channel_details[text.substr(0, cut)] = text.substr(cut + 1)
	return copy


## "" when every override is `<id>:<detail>` with a valid detail, else the first one's reason.
static func override_error(overrides: PackedStringArray) -> String:
	for text: String in overrides:
		var cut := _detail_cut(text)
		if cut <= 0 or not is_valid_detail(text.substr(cut + 1)):
			return "--channel=%s is not <id>:<detail> with a detail of every_tick, every_nth:<N>, on_change, events_only, hash_only or off" % text
	return ""


## True when every rule says what `full` says: nothing is left out of the text.
func is_full() -> bool:
	return default_detail in [EVERY_TICK, ON_CHANGE] and _all_full(set_details) and _all_full(channel_details)


## SHA-256 over the profile's rules in key order: the stream header and `result.json` carry it.
func content_hash() -> String:
	return JSON.stringify(describe(), "", true, true).sha256_text()


func describe() -> Dictionary:
	return {"name": String(profile_name), "default": default_detail, "sets": set_details, "channels": channel_details}


static func is_valid_detail(detail: String) -> bool:
	if detail.begins_with(EVERY_NTH + ":"):
		var count := detail.trim_prefix(EVERY_NTH + ":")
		return count.is_valid_int() and int(count) >= 1
	return detail in [EVERY_TICK, ON_CHANGE, EVENTS_ONLY, HASH_ONLY, OFF]


## A shipped profile by name (`SHIPPED`) or a profile Resource by path; null when neither loads.
static func named(name_or_path: String) -> GateriScenarioCaptureProfile:
	var path: String = SHIPPED.get(name_or_path, name_or_path)
	if not path.contains("/") or not ResourceLoader.exists(path):
		return null
	return load(path) as GateriScenarioCaptureProfile


static func _all_full(rules: Dictionary) -> bool:
	for detail: String in PackedStringArray(rules.values()):
		if not detail in [EVERY_TICK, ON_CHANGE]:
			return false
	return true


# Where the detail starts in `<id>:<detail>`: `every_nth:<N>` holds a colon of its own.
static func _detail_cut(text: String) -> int:
	var nth := text.rfind(":" + EVERY_NTH + ":")
	return nth if nth > 0 else text.rfind(":")
