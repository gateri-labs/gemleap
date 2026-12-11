class_name GateriScenarioActorAdapter
extends RefCounted
## The single seam between the deterministic scenario core and a project's actors.
##
## Everything above this class is generic: documents, compilation, input lifecycle, replay,
## timeline and capture. Everything below it is project-specific. Adding a new controllable actor
## kind — or surviving a combat rewrite — means writing one adapter, not touching the runner.
##
## Implementations must obey three rules:
##  1. `apply_channel_state` may only enqueue semantic intent through the actor's normal input
##     entry point. It may never call private action starters, move hitboxes or inject damage.
##  2. `observe` must be read-only.
##  3. `administrative_reset` must clear transient input/charge/toggle state *without* generating
##     a gameplay release edge, healing, moving or respawning the actor.


func actor_id() -> StringName:
	return &""


## Channels this actor accepts. An actor that only takes commands returns an empty profile.
func channel_profile() -> GateriScenarioChannelProfile:
	return GateriScenarioChannelProfile.new()


## Called once per authoritative physics tick, before the actor consumes input. `state` is the
## complete merged channel state for this tick — never a partial write.
func apply_channel_state(_state: Dictionary) -> void:
	pass


## Converts a complete merged channel state into this adapter's exact semantic input packet.
## The core stores the inert Dictionary opaquely; only the adapter needs to understand it.
func encode_channel_state(_state: Dictionary) -> Dictionary:
	return {}


## Exact-tape playback path. `snapshot` is the recorded semantic intent for this tick.
func apply_intent_snapshot(_snapshot: Dictionary) -> void:
	pass


## Inverse of `apply_channel_state`: projects a recorded semantic intent snapshot back onto this
## actor's channels. It is what lets the recorder derive a readable recipe from an exact tape
## without the scenario core ever learning the project's intent field names.
func decode_intent_snapshot(_snapshot: Dictionary) -> Dictionary:
	return {}


## An adapter whose actor reads physical input itself (a game's own input intake) emits the intent it consumed each tick
## here, and the workbench records that: `records_consumed_intent()` is true, `start_consumed_intent_observation()` begins
## the emission and `stop_consumed_intent_observation()` ends it (the seam `GateriScenarioRecorder.record()` documents).
## `source_kind` names where the intent came from (`physical`, `queued`). A door adapter, which only applies the channel
## state it is handed, leaves all four at their defaults and is recorded from the state the workbench applied.
signal consumed_intent_snapshot(snapshot: Dictionary, source_kind: StringName)

## What the workbench's door last told this adapter (`set_live_take()`).
var _live_take_told := false


func records_consumed_intent() -> bool:
	return false


## A pointer actor that also declares other channels (the keys beside the mouse: a shift that adds to a selection, a hotkey
## for a control group) is recorded through the workbench's replay door, which carries the pointer. The other channels reach the
## tape only if the adapter reads them: return true here and give `sample_door_channels()` the channel state the game will read
## this tick (`GateriInputMapActorAdapter.sample_channel_state()` does it for bound actions). Left false, a take of an adapter
## with such channels is refused before it starts, because it would record the mouse alone and replay without the keys.
func samples_door_channels() -> bool:
	return false


## One value per declared channel other than the pointer, sampled once per tick as the workbench hands the take's pointer to
## the adapter. It is only encoded onto the tape (`encode_channel_state()` is called with the pointer and these merged); the
## live keys already reached the game, so they are never applied a second time. Must hold every channel the profile declares
## besides the pointer: a take that finds one missing stops and says so.
func sample_door_channels() -> Dictionary:
	return {}


## True for an adapter whose recorded snapshot describes what its game READ during tick N from an engine singleton that stamps
## an input edge with the physics frame it arrived in (`Input`'s `just_pressed` and `just_released`). A live key lands between
## two physics steps, so the game's step N sees the level and the edge together; a replay that applies the snapshot during
## step N (the default, and what every other adapter wants) lands one frame later, and the edge shows on step N+1. When this
## returns true the exact replay applies the snapshot of tick N at the tail of tick N-1 instead, and only for a snapshot that
## a recording made (a `source_kind` other than `generated`): a generated snapshot is what the runner decided at the head of N,
## so it still lands there. Ignored while the clock is host-stepped, which ticks outside the engine's physics frames.
## Return true from a hand-written adapter that applies a snapshot by driving `Input` (`action_press`, `parse_input_event`) and a
## game that reads `is_action_just_pressed()`; leave false when the adapter sets the game's own variables.
func applies_consumed_intent_between_ticks() -> bool:
	return false


func start_consumed_intent_observation() -> void:
	pass


func stop_consumed_intent_observation() -> void:
	pass


## The workbench's door tells an adapter its take is live with this (`true` when the take begins, `false` when it ends), never by
## calling `set_live_take()` itself. It records the fact on this adapter, tells every adapter in `wrapped_adapters()` the same way,
## and then calls `set_live_take()` for the adapter's own reaction. It is not meant to be overridden: because the fact is kept here
## and not in `set_live_take()`, an adapter written for 1.0, whose `set_live_take()` never reaches the base class, is still told.
func tell_live_take(live: bool) -> void:
	_live_take_told = live
	for inner: GateriScenarioActorAdapter in wrapped_adapters():
		inner.tell_live_take(live)
	set_live_take(live)


## The adapter's own reaction to a live take (the door calls it through `tell_live_take()`): the operator's own devices are
## driving the game, and `apply_channel_state()` is only how the pointer reaches the adapter. An adapter that keeps the operator's
## input off its actions for a run (`GateriInputMapActorAdapter`) must not do it now, and gives it back at once. The base class also
## keeps the fact and passes it to every adapter in `wrapped_adapters()`, so a direct call on a wrapper still reaches what it holds;
## an override may call `super()` or not.
func set_live_take(live: bool) -> void:
	_live_take_told = live
	for inner: GateriScenarioActorAdapter in wrapped_adapters():
		inner.set_live_take(live)


## Whether the adapter is in the live-take state the workbench's door asked for. The workbench reads it right after the door opens
## and stops the take, naming the actor, when an adapter that was told still answers `false`: an adapter that overrides this to
## answer from its own state, and does not follow the door, would record a take that cannot be played. An adapter that was never
## told answers `false`, and so does one whose wrapped adapter says no.
func is_live_take() -> bool:
	if not _live_take_told:
		return false
	for inner: GateriScenarioActorAdapter in wrapped_adapters():
		if not inner.is_live_take():
			return false
	return true


## The adapters this one holds and drives, for the live-take door: an adapter that delegates `apply_channel_state()` to an inner
## adapter (a pointer adapter that holds a `GateriInputMapActorAdapter` for the keys beside the mouse) returns it here, and the
## door reaches it through `set_live_take()` with no further code. This is the one seam a wrapping adapter needs; return the same
## adapters every call.
func wrapped_adapters() -> Array[GateriScenarioActorAdapter]:
	return []


## Read-only observation used for event gates, telemetry and divergence checkpoints. Must contain
## only semantic values (no Nodes/Objects/Callables) so it can be hashed and written to disk.
func observe() -> Dictionary:
	return {}


## The `observe()` field that holds the actor's authoritative position, a `Vector3` or a `Vector2`. The runner hands
## the positions to a stepped world (`GateriScenarioRunner.set_world`); an actor without that field is left out.
func position_field() -> StringName:
	return &"position"


## Edge events observed since the previous tick, as identifier names (`contact`, `landed`, ...).
func drain_events() -> Array[StringName]:
	return []


## Bounded semantic state used for replay checkpoint hashing. Camera, UI and capture state must
## never appear here.
##
## Continuous quantities must be quantised on the way in — see `checkpoint_vector`.
func checkpoint_state() -> Dictionary:
	return {}


## Checkpoint resolution.
##
## A checkpoint hash answers "did these two runs play out the same way", and it is compared
## exactly. Continuous physics quantities do not reproduce to the last float bit across two
## instantiations inside one process: a CharacterBody3D settling on the floor came to rest 24
## micrometres apart between a run and its own replay, and hashing that raw reported a divergence
## on a body that never moved. These steps are orders of magnitude below any gameplay decision, so
## a real divergence — a different position by centimetres, a different action, a different health
## — still fails loudly.
const CHECKPOINT_POSITION_STEP := 0.001
const CHECKPOINT_VELOCITY_STEP := 0.001
const CHECKPOINT_SCALAR_STEP := 0.0001


static func checkpoint_vector(value: Vector3, step: float) -> Vector3:
	return Vector3(snappedf(value.x, step), snappedf(value.y, step), snappedf(value.z, step))


static func checkpoint_scalar(value: float, step := CHECKPOINT_SCALAR_STEP) -> float:
	return snappedf(value, step)


## Non-gameplay neutralisation. Used by Stop, Abort, Restart, focus loss and teardown.
func administrative_reset() -> void:
	pass


## Read-only preflight for a complete setup packet. Stage orchestrators call this before moving,
## resetting or reconfiguring any actor so malformed content cannot leave a partial world.
func validate_setup(_config: Dictionary) -> PackedStringArray:
	return PackedStringArray()


## Releases project-owned signal connections and actor references. RefCounted adapters commonly
## subscribe to Node signals, so relying on scene-tree destruction alone can create a retention
## cycle (actor signal -> adapter callable -> actor) during repeated stage rebuilds or process
## shutdown. Disposal is administrative and must not generate gameplay input.
func dispose() -> void:
	pass


## Deterministic setup applied before a run begins (transform, health, target, behaviour).
func apply_setup(_config: Dictionary) -> PackedStringArray:
	return PackedStringArray()


func supports_command(_command_id: StringName) -> bool:
	return false


## Executes an authored command through the actor's production command seam. Returns a semantic
## result dictionary; an `error` key marks a failed command.
func execute_command(_command_id: StringName, _params: Dictionary) -> Dictionary:
	return {"error": "unsupported"}


## Identifier list for the editor's command picker.
func command_ids() -> Array[StringName]:
	return []


## The channels of this actor's telemetry packet, in packet order (the format notes). Every
## leaf of a packet `sample_channels()` returns lies in exactly one channel of the set it was asked for; the runner's
## stream hashes each hashed channel on every tick, and a judge reads the volatile paths from the stream header.
func telemetry_channels() -> Array[GateriScenarioTelemetryChannel]:
	return []


## Named sets of channel ids, each a packet the runner can record (`GateriScenarioRunner.set_telemetry_set()`). An adapter
## without the set the runner asks for records an empty packet.
func telemetry_channel_sets() -> Dictionary:
	return {}


## What this adapter's packet holds, as `<kind>:<version>`; the stream header carries it beside the channel table.
func telemetry_packet_schema() -> String:
	return ""


## This tick's packet holding exactly the channels `channel_ids` names, each at its path. The runner calls it once a
## tick at its tail, after every gameplay consumer; a channel with sampling state (a delta since the previous sample)
## is sampled only here, so nothing else may call it during a run.
func sample_channels(_channel_ids: PackedStringArray) -> Dictionary:
	return {}
