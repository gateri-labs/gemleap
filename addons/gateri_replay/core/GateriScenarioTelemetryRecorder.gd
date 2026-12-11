class_name GateriScenarioTelemetryRecorder
extends RefCounted
## A run's telemetry (the format notes), owned by `GateriScenarioRunner`, which hands it one sample a
## tick at its tail with the runner's own fields filled.
##
## The run records one channel set (`select()`): each adapter names its sets (`GateriScenarioActorAdapter.
## telemetry_channel_sets()`) and builds the packet holding exactly those channels. A live reader that wants more (a
## workbench panel) adds a view set, which reaches the last sample and not the record. A pass is either streamed
## (`open_stream()`, stream format 3: written and hashed as it goes, nothing held) or kept in memory up to
## `SAMPLE_LIMIT` samples for an in-process reader (the workbench timeline, a capture). A full packet is about 100 KB a
## tick; keeping a two-minute human recording's 7 200 of them is what used to make Stop hang the workbench, so its set
## is a few scalars a tick.
##
## A capture profile (`set_profile()`, `GateriScenarioCaptureProfile`) says which channels' text a stream writes; every channel
## it does not turn `off` is still sampled and hashed. With capture off (`set_capture(false)`) a pass builds no packet
## at all: an exact replay judges itself by the semantic hash of every tick (`GateriScenarioRunner`), not by its telemetry.

const SET_FULL: StringName = &"full"
const SAMPLE_LIMIT := 7200

var _set := SET_FULL
var _view: StringName = &""
var _samples: Array[Dictionary] = []
# Per actor, this pass's table rule for its recorded set (`GateriScenarioTelemetryTables`), the recorded set's channels and
# layout, its ids, and the view's ids; rebuilt when a pass starts or a set changes.
var _tables: Dictionary = {}
var _layouts: Dictionary = {}
var _ids: Dictionary = {}
var _view_ids: Dictionary = {}
var _last_sample: Dictionary = {}
var _stream: GateriScenarioTelemetryStream
var _profile: GateriScenarioCaptureProfile
var _capture := true


## The runner's own channels: the sample's clock fields and semantic hash, the tick-head observations and the world's
## report. Its `actors` key holds one packet an actor, each cut by its adapter's channels.
static func runner_channels() -> Array[GateriScenarioTelemetryChannel]:
	var sample := GateriScenarioTelemetryChannel.make(&"sample")
	sample.paths = PackedStringArray(["tick", "gameplay_us", "clock_segment", "semantic_state_hash", "sample_phase", "pre_tick_observation_phase"])
	return [sample, GateriScenarioTelemetryChannel.make(&"pre_tick_observations"), GateriScenarioTelemetryChannel.make(&"world")]


## The profile of the next stream (`null`: every channel every tick). Channels it turns `off` are not sampled.
func set_profile(profile: GateriScenarioCaptureProfile, adapters: Dictionary) -> void:
	_profile = profile
	_rebuild(adapters)


func profile() -> GateriScenarioCaptureProfile:
	return _profile


## False: from the next tick no packet is built, kept or streamed (the last sample stays empty).
func set_capture(enabled: bool) -> void:
	_capture = enabled


## The runner's own sets: its sample channel (tick, clocks and semantic hash) is its run summary and its review.
static func runner_channel_sets() -> Dictionary:
	var sample := PackedStringArray(["sample"])
	return {GateriScenarioCaptureProfile.RUN_SUMMARY_SET: sample, GateriScenarioCaptureProfile.REVIEW_SET: sample}


## The channel set every adapter records from the next tick.
func select(set_name: StringName, adapters: Dictionary) -> void:
	_set = set_name
	_rebuild(adapters)


func channel_set() -> StringName:
	return _set


## A set sampled beside the recorded one into the last sample only; `&""` for none. The view changes no table rule:
## the recorded packets of a pass keep one rule from its first sample.
func set_view(set_name: StringName, adapters: Dictionary) -> void:
	if set_name != _view:
		_view = set_name
		_rebuild_view(adapters)


## The last tick's sample, recorded set and view set together. Shared with the game: read it, do not keep it.
func last_sample() -> Dictionary:
	return _last_sample


## The samples kept in memory this pass (none while a stream is open), each a deep copy.
func samples() -> Array[Dictionary]:
	return _samples.duplicate(true)


## The samples kept this pass, not copied: read-only, and still whole after the next pass begins (a pass starts a new list, it
## never empties this one), so a worker may read it while the host starts the next run. `samples()` is the copy to edit.
func shared_samples() -> Array[Dictionary]:
	return _samples


func clear_samples() -> void:
	_samples = []


## Begins a pass: no samples, no last sample, and every table written again on the first.
func begin_pass(adapters: Dictionary) -> void:
	_samples = []
	_last_sample = {}
	_rebuild(adapters)


## True when the next tick's sample has somewhere to go.
func wants_sample() -> bool:
	return _capture and (_stream != null or _samples.size() < SAMPLE_LIMIT)


## Fills `sample["actors"]` with each actor's packet for the recorded set, under the table rule, and keeps the sample
## as the last one (with the view's packets in its place when a view is set).
func sample_actors(sample: Dictionary, adapters: Dictionary) -> void:
	var view_actors := {}
	for key in adapters:
		var actor_id := StringName(key)
		var actor_key := String(actor_id)
		var adapter := adapters[actor_id] as GateriScenarioActorAdapter
		var packet: Dictionary
		if _view_ids.has(actor_id):
			var viewed := adapter.sample_channels(_view_ids[actor_id])
			view_actors[actor_key] = viewed
			var layout: Array = _layouts[actor_id]
			packet = GateriScenarioTelemetryChannel.compose(layout[1], GateriScenarioTelemetryChannel.values_at(layout[0], viewed))
		else:
			packet = adapter.sample_channels(_ids.get(actor_id, PackedStringArray()))
			view_actors[actor_key] = packet
		var tables := _tables.get(actor_id) as GateriScenarioTelemetryTables
		(sample["actors"] as Dictionary)[actor_key] = tables.apply(packet) if tables != null else packet
	if _view_ids.is_empty():
		_last_sample = sample
	else:
		_last_sample = sample.duplicate()
		_last_sample["actors"] = view_actors


## The tick's sample, taken by the runner at its tail after every gameplay consumer: `clock` is `[tick, gameplay_us,
## clock_segment, semantic_state_hash]`, then the world's report, the tick-head observations and every actor's packet.
func capture(clock: Array, world_report: Callable, head_observations: Dictionary, adapters: Dictionary) -> Dictionary:
	# Review telemetry is sampled at the tail after gameplay consumers have run. Pair it with the
	# phase-invariant tick-head snapshot captured before *any* RECIPE/EXACT_TAPE/RECORD input work.
	# Do not use the runner's last observations here: recipe mode updates them before composing semantic input,
	# while exact tape updates them after applying tape input/external events, so the same field would
	# otherwise mean different phases depending on how the run was produced.
	var sample := {
		"tick": clock[0],
		"gameplay_us": clock[1],
		"clock_segment": clock[2],
		# Camera passes are allowed to recreate presentation-only node/instance identifiers, so raw
		# telemetry is not byte-stable across views. This hash is the camera-free gameplay authority
		# sampled at the same post-tail phase and lets evidence tooling prove per-tick replay identity,
		# including transient divergences that could disappear before the next periodic checkpoint.
		"semantic_state_hash": clock[3],
		"sample_phase": "post_gameplay_tail",
		"pre_tick_observation_phase": "tick_head_pre_input",
		"pre_tick_observations": {},
		"actors": {},
	}
	if world_report.is_valid():
		sample["world"] = world_report.call()
	# In the adapters' order, as the actors' packets (`sample_actors`).
	for key in adapters:
		var actor_id := StringName(key)
		if head_observations.has(actor_id):
			# The runner took each head observation as a deep copy of its own and replaces it next tick, so the sample keeps it.
			(sample["pre_tick_observations"] as Dictionary)[String(actor_id)] = head_observations[actor_id]
	sample_actors(sample, adapters)
	return sample


## Streams the sample when a stream is open, keeps it otherwise.
func record(sample: Dictionary) -> void:
	if _stream != null:
		_stream.append(sample)
	else:
		_samples.append(sample)


## Streams the next pass's samples to `path` (stream format 3, `GateriScenarioTelemetryStream`) instead of keeping them.
## `header` is the caller's part of the stream header (scenario and tape identities); this adds the channel set, each
## adapter's channel table and packet schema, the tick rate and the runtime. Actors are listed by id as text.
func open_stream(path: String, header: Dictionary, adapters: Dictionary) -> Error:
	close_stream()
	var runner := runner_channels()
	var scopes: Array = [{"scope": "runner", "channels": runner, "details": _details("runner", runner, runner_channel_sets())}]
	var actor_ids: Array[String] = []
	for key in adapters:
		actor_ids.append(String(key))
	actor_ids.sort()
	for actor_key: String in actor_ids:
		var adapter := adapters[StringName(actor_key)] as GateriScenarioActorAdapter
		var channels := GateriScenarioTelemetryChannel.select(adapter.telemetry_channels(), _set_ids(adapter, _set))
		scopes.append({
			"scope": actor_key,
			"adapter": adapter.get_script().get_global_name() if adapter.get_script() != null else "",
			"packet_schema": adapter.telemetry_packet_schema(),
			"channels": channels,
			"details": _details(actor_key, channels, adapter.telemetry_channel_sets()),
		})
	var full_header := header.duplicate()
	full_header["profile"] = profile_header(scopes)
	full_header["channel_set"] = String(_set)
	full_header["tick_rate"] = Engine.physics_ticks_per_second
	full_header["runtime"] = {"engine": String(Engine.get_version_info().get("string", ""))}
	var stream := GateriScenarioTelemetryStream.new()
	var error := stream.open(path, full_header, scopes)
	if error == OK:
		_stream = stream
	return error


## The open stream's first problem while the pass runs ("" when none is open or it met none).
func stream_error() -> String:
	return _stream.error() if _stream != null else ""


## Closes the open stream and returns its summary (`{samples, blocks, error}`), or `{}` when none is open.
func close_stream() -> Dictionary:
	if _stream == null:
		return {}
	var summary := _stream.close()
	_stream = null
	return summary


## What the stream header says of the profile: its name and content hash, whether it is full detail, and the detail of
## every channel that is not written on every tick (`"<scope>:<id>": detail`).
func profile_header(scopes: Array) -> Dictionary:
	var details := {}
	for scope: Dictionary in scopes:
		var channels: Array = scope["channels"]
		var scope_details: PackedStringArray = scope["details"]
		for index in channels.size():
			if scope_details[index] != GateriScenarioCaptureProfile.EVERY_TICK:
				details["%s:%s" % [scope["scope"], String((channels[index] as GateriScenarioTelemetryChannel).id)]] = scope_details[index]
	if _profile == null:
		return {"name": "full", "content_hash": "", "full": true, "details": details}
	return {"name": String(_profile.profile_name), "content_hash": _profile.content_hash(), "full": _profile.is_full(), "details": details}


func _details(scope: String, channels: Array[GateriScenarioTelemetryChannel], sets: Dictionary) -> PackedStringArray:
	var details := PackedStringArray()
	for channel: GateriScenarioTelemetryChannel in channels:
		var detail := GateriScenarioCaptureProfile.EVERY_TICK
		if _profile != null:
			var holding := PackedStringArray()
			for set_name: String in PackedStringArray(sets.keys()):
				if PackedStringArray(sets[StringName(set_name)] if sets.has(StringName(set_name)) else sets[set_name]).has(String(channel.id)):
					holding.append(set_name)
			holding.sort()
			detail = _profile.detail_of(scope, String(channel.id), holding)
		details.append(detail)
	return details


func _rebuild(adapters: Dictionary) -> void:
	_tables.clear()
	_layouts.clear()
	_ids.clear()
	for key in adapters:
		var actor_id := StringName(key)
		var adapter := adapters[actor_id] as GateriScenarioActorAdapter
		var ids := _set_ids(adapter, _set)
		if _profile != null:
			ids = ids.duplicate()
			var selected := GateriScenarioTelemetryChannel.select(adapter.telemetry_channels(), ids)
			var details := _details(String(actor_id), selected, adapter.telemetry_channel_sets())
			for index in selected.size():
				if details[index] == GateriScenarioCaptureProfile.OFF:
					ids.remove_at(ids.find(String(selected[index].id)))
		var recorded := GateriScenarioTelemetryChannel.select(adapter.telemetry_channels(), ids)
		_layouts[actor_id] = [recorded, GateriScenarioTelemetryChannel.layout(recorded)]
		_ids[actor_id] = ids
		_tables[actor_id] = GateriScenarioTelemetryTables.new(recorded)
	_rebuild_view(adapters)


func _rebuild_view(adapters: Dictionary) -> void:
	_view_ids.clear()
	if _view == &"":
		return
	for key in adapters:
		var actor_id := StringName(key)
		var ids: PackedStringArray = _ids.get(actor_id, PackedStringArray())
		var union := ids.duplicate()
		for id: String in _set_ids(adapters[actor_id] as GateriScenarioActorAdapter, _view):
			if not union.has(id):
				union.append(id)
		if union.size() > ids.size():
			_view_ids[actor_id] = union


static func _set_ids(adapter: GateriScenarioActorAdapter, set_name: StringName) -> PackedStringArray:
	return PackedStringArray(adapter.telemetry_channel_sets().get(set_name, PackedStringArray()))
