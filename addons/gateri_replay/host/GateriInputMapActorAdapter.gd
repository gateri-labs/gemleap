class_name GateriInputMapActorAdapter
extends GateriScenarioActorAdapter
## An actor adapter for a game whose gameplay reads the engine's `InputMap` (`Input.is_action_pressed()` and friends).
## The scenario's channels are projected onto named input actions, so the game is driven through the same door a
## keyboard uses and needs no adapter-side input code of its own: bind each channel to its actions, return the adapter
## from `GateriScenarioHost.actor_adapters()`, and extend it with `observe()` and `checkpoint_state()` for the game's state.
##
##     var adapter := GateriInputMapActorAdapter.new(&"player")
##     adapter.bind_axis(&"move", &"move_left", &"move_right")
##     adapter.bind_button(&"jump", &"jump", GateriScenarioSchema.ChannelKind.PRESS_HOLD)
##
## A button channel presses its action while the channel is held (a pulse for one tick); an axis channel presses the
## negative and positive actions of each axis with the strength of the vector's component. The adapter only releases
## what it pressed, releases all of it on `administrative_reset()` and `dispose()`, and presses in the order the
## channels were bound, so what the game reads never depends on dictionary or node order.
##
## Strength. A stick pushed half way reads differently by the call: with a deadzone of 0.2, `Input.get_action_strength()` and
## `Input.get_axis()` give the travel after the deadzone and `Input.get_vector()` gives the travel itself. The engine keeps both for a
## pad but one number for `Input.action_press()`, which is how a replay presses, so an axis records one of them: `RAW` (the default)
## for a game that reads `get_vector()`, `SCALED` for one that reads `get_axis()` or `get_action_strength()`, chosen per binding:
## `bind_axis(&"move", &"left", &"right", &"", &"", GateriInputMapActorAdapter.Strength.SCALED)`, or `options["strength"]: "scaled"`
## for `from_input_map()`. A game that reads both kinds for one action cannot be replayed exactly through this adapter; it records the
## input it consumed in its own adapter.
##
## Opposed ends. An axis channel records the net value of its two end actions (positive minus negative) in `vector`. When both ends of
## a pair are held at once (a keyboard key and a stick pushed the other way, two keys rolled over), the net hides what the game
## read, and a game that reads the two actions separately (Gemleap's `PlayerIntent`: both held means no move) would diverge on replay.
## So a snapshot with both ends of a pair down also carries `ends`, the four strengths `[negative x, positive x, negative y, positive y]`
## as the game read them, and a replay presses each end at its own strength. A snapshot without `ends` is what it always was, so no
## tape, hash or format changes for a take that never held opposing ends.
##
## Zero hand binding. `from_input_map()` binds the project's whole `InputMap` for you, so a host is about five lines:
##
##     var adapter := GateriInputMapActorAdapter.from_input_map(&"player")
##
## An adapter that also reports the game's state is a subclass that calls `bind_input_map()` in its `_init`.
##
## Every action becomes a `PRESS_HOLD` button channel named after the action, in action-name text order. Actions that come as a
## pair (`move_left` with `move_right`, `move_up` with `move_down`, `forward` with `back`) become one `VECTOR2` axis channel
## named by what they share (`move`), and an action an axis took is not also a button. Built-in `ui_*` actions are skipped
## unless `options["include_ui"]` is true; an action whose name is not a valid channel id is left out. Options (all optional): `include_ui`, `skip` (action names to leave out), and
## `strength` (`"raw"`, the default, or `"scaled"`: see Strength) and `axes`, a JSON override: `{"move": {"left": "a", "right": "d", "up": "w", "down": "s"}}`, or the path of a JSON file
## holding it (`options["axes_file"]`), for actions whose names the detection cannot pair.
##
## The event door (off by default). `Input.action_press()` changes polling state only: a focused `Button`, focus
## navigation and `_input`/`_unhandled_input` never see it. For a game whose menus or code read action events, give the
## adapter the game viewport and open the door; every press and release then also reaches that viewport as an
## `InputEventAction`, in the same order, so the GUI runs through the engine's own path:
##
##     adapter.set_viewport(game_viewport)   # the viewport the host's `bind()` was handed
##     adapter.set_event_door(true)
##
## A press event is pushed when an action starts or changes strength, a release event when it ends (the same moments
## the polling state changes), and a disposal or reset releases what the door pressed. With the door shut a run is what
## it was before the door existed, so no tape, hash or format changes.
##
## Recording. The workbench records a take through the adapter's consumed-intent seam, and this adapter implements it: while a
## take is observed, once per physics frame, before any node's `_physics_process` reads input, it samples each bound action
## through `Input` and emits `consumed_intent_snapshot` with the channel state the game is about to read (`held`, `pressed` and
## `released` edges, `pulse`, `level`, and a vector built from the raw strengths of the axis ends that the engine counts as pressed, so a resting pad stick under the action's deadzone records as no input). That snapshot is the exact
## inverse of what `apply_channel_state()` presses on replay, so a take replays the same `Input` reads in a fresh process. A game
## that reads input some other way than through `InputMap` (raw `InputEvent`s, `Input.get_vector` over unbound actions, a mouse
## position) is not seen by this adapter and needs its own adapter that implements the same seam.
##
## Edges. `Input.is_action_just_pressed()` and `is_action_just_released()` are true in the one physics step whose number the engine
## stamped on the change, and a key reaches `Input` between two steps, so a take records the level and the edge on the same tick.
## A replay that pressed during that step would show the edge one step later, so a recorded snapshot is applied at the tail of the
## tick before (`applies_consumed_intent_between_ticks()`; the runner's `_deliver_recorded_input_ahead()` has the engine source).
## What a recipe generates is applied at the head of its own tick as before: its press reads as held on that tick and as just
## pressed on the next. One effect to know: a `_process()` that reads these actions in the frame whose last step is tick N-1 sees
## tick N's recorded state, as it would if the key had arrived a moment earlier.
##
## Pads. A replayed take owns its actions both ways: for the replay the pad's events are taken out of the bound actions' `InputMap`
## entries and restored on reset, dispose, free and window close (`_take_custody()` has the engine facts). Recording is untouched.

var _id: StringName
var _profile := GateriScenarioChannelProfile.new()
## Channel id to its binding: `{"kind": int, "actions": Array[StringName]}`. Buttons hold one action; an axis holds
## `[left, right, up, down]`, where an unused end is `&""`.
var _bindings: Dictionary = {}
var _order: Array[StringName] = []
## Action to the strength this adapter is holding it at.
var _held: Dictionary = {}
var _viewport: Viewport
var _door_open := false
var _observing := false
## The physics frame last sampled, so a frame that is not a gameplay tick (a second signal in one frame) never records twice.
var _sampled_frame := -1
## How much of its actions this adapter has taken custody of (`_take_custody`): none, all but the built-in `ui_*` actions (the
## workbench's idle apply), or all of them (a replay).
var _custody_scope := CUSTODY_NONE
## The `_custody_epoch` this adapter's holds were taken in; a mismatch means the door emptied the table under it.
var _custody_seen_epoch := 0
## Actions this adapter is a holder of in the shared custody table, and the id it holds them under (kept as a number: `self` is not
## usable from `NOTIFICATION_PREDELETE`).
var _custody_actions: Dictionary = {}
var _holder_id := 0
## True while the workbench's door tells the adapter a live take runs: the operator's pad is the input, never held off.
var _live_take := false

enum { CUSTODY_NONE, CUSTODY_IDLE, CUSTODY_FULL }

## Which of the engine's two strengths an axis channel records (`bind_axis()`, `options["strength"]` of `bind_input_map()`).
## `RAW` is the stick's travel as the device reports it, what `Input.get_vector()` reads; `SCALED` is the strength after the
## action's deadzone, what `Input.get_action_strength()` and `Input.get_axis()` read. The engine keeps the two apart only for a
## device event: a replay presses with `Input.action_press()`, which sets both to one number, so the recorded value is the one the
## game's own read of this binding gets back. See the class notes for the limit.
enum Strength { RAW, SCALED }

## Custody is per action, not per adapter: action -> `{"events": the InputMap entry before any adapter took it, "holders": {adapter
## instance id: true}}`. The first adapter to take an action saves its events, any other adapter bound to it joins as a holder, and
## the events go back, once and in their original order, when the last holder lets go.
static var _custody_table: Dictionary = {}
## True from the workbench door's `set_door_live(true)` to `set_door_live(false)`: a live take is running, so no adapter in the process takes custody.
static var _door_live := false
## True while the workbench applies neutral input to an idle scenario (`set_idle_apply()`): custody then leaves the built-in `ui_*` actions alone.
static var _idle_apply := false
## Bumped whenever the table is emptied for the whole process, so an adapter that holds a stale record starts again.
static var _custody_epoch := 0

func _init(id: StringName) -> void:
	_id = id


## One adapter for the project's `InputMap`, with no `bind_*` call of yours. See the class notes for what is bound and the options.
static func from_input_map(id: StringName, options: Dictionary = {}) -> GateriInputMapActorAdapter:
	# `new` and not the class name: a static function that names its own class keeps the script alive past the engine's shutdown
	# once a game holds the class by type (`resources still in use at exit`).
	return new(id).bind_input_map(options)


## What `from_input_map()` does, on an adapter you already made: a subclass that adds `observe()` and `checkpoint_state()`
## calls `bind_input_map()` from its `_init`. Returns this adapter.
func bind_input_map(options: Dictionary = {}) -> GateriInputMapActorAdapter:
	var adapter := self
	var skip: Dictionary = {}
	for name: Variant in options.get("skip", []) as Array:
		skip[StringName(String(name))] = true
	var names: Array[String] = []
	for action: StringName in InputMap.get_actions():
		var text := String(action)
		if skip.has(action) or (text.begins_with("ui_") and not bool(options.get("include_ui", false))):
			continue
		# An action name a channel id cannot carry (the engine's platform variants hold a dot) is left out, not an error.
		if not GateriScenarioSchema.is_identifier(text):
			continue
		names.append(text)
	names.sort()
	var read := Strength.SCALED if String(options.get("strength", "raw")).to_lower() == "scaled" else Strength.RAW
	var axes: Dictionary = _axes_override(options)
	if axes.is_empty():
		axes = _detect_axes(names)
	var taken: Dictionary = {}
	var channels: Array = axes.keys()
	channels.sort_custom(func(left: Variant, right: Variant) -> bool: return String(left) < String(right))
	for channel: Variant in channels:
		var ends := axes[channel] as Dictionary
		var left := StringName(String(ends.get("left", "")))
		var right := StringName(String(ends.get("right", "")))
		var up := StringName(String(ends.get("up", "")))
		var down := StringName(String(ends.get("down", "")))
		adapter.bind_axis(StringName(String(channel)), left, right, up, down, read)
		for action: StringName in [left, right, up, down]:
			taken[action] = true
	for text: String in names:
		if not taken.has(StringName(text)):
			adapter.bind_button(StringName(text), StringName(text))
	return adapter


## Channel name to `{left, right, up, down}` from the names alone: the end word is the last `_`-separated word of the action
## (`left`, `right`, `up`, `down`, `forward` for up, `back` or `backward` for down), the rest is the channel, `move` when empty.
## A group that holds no complete pair stays buttons.
static func _detect_axes(names: Array[String]) -> Dictionary:
	var ends_of := {"left": "left", "right": "right", "up": "up", "down": "down", "forward": "up", "back": "down", "backward": "down"}
	var groups: Dictionary = {}
	for text: String in names:
		var cut := text.rfind("_")
		var word := text.substr(cut + 1) if cut >= 0 else text
		if not ends_of.has(word):
			continue
		var group := text.substr(0, cut) if cut >= 0 else "move"
		if group.is_empty():
			group = "move"
		var ends: Dictionary = groups.get(group, {})
		if not ends.has(ends_of[word]):
			ends[ends_of[word]] = text
		groups[group] = ends
	var axes: Dictionary = {}
	for group: Variant in groups.keys():
		var ends := groups[group] as Dictionary
		var pairs: Dictionary = {}
		if ends.has("left") and ends.has("right"):
			pairs["left"] = ends["left"]
			pairs["right"] = ends["right"]
		if ends.has("up") and ends.has("down"):
			pairs["up"] = ends["up"]
			pairs["down"] = ends["down"]
		if not pairs.is_empty():
			axes[group] = pairs
	return axes


static func _axes_override(options: Dictionary) -> Dictionary:
	var given: Variant = options.get("axes", {})
	var path := String(options.get("axes_file", ""))
	if not path.is_empty():
		var read := GateriJsonText.parse(FileAccess.get_file_as_string(path))
		given = read["value"]
		if not given is Dictionary:
			push_error("GateriInputMapActorAdapter: %s is not a JSON object of axes%s." % [path, (" (%s)" % read["error"]) if not String(read["error"]).is_empty() else ""])
			return {}
	return given as Dictionary if given is Dictionary else {}


## Binds a boolean channel (`PULSE`, `PRESS_HOLD_RELEASE`, `PRESS_HOLD` or `LEVEL`) to one input action.
func bind_button(channel: StringName, action: StringName, kind: int = GateriScenarioSchema.ChannelKind.PRESS_HOLD) -> GateriInputMapActorAdapter:
	if kind == GateriScenarioSchema.ChannelKind.VECTOR2:
		push_error("GateriInputMapActorAdapter: %s is a vector channel; use bind_axis()." % String(channel))
		return self
	var actions: Array[StringName] = [action]
	_bind(channel, kind, actions)
	return self


## Binds a `VECTOR2` channel to the actions at the ends of its axes. `up` and `down` are the vector's negative and
## positive y; leave them out for a channel that only moves along x. `read` is the strength a take records (`Strength`).
func bind_axis(channel: StringName, left: StringName, right: StringName, up := &"", down := &"", read: int = Strength.RAW) -> GateriInputMapActorAdapter:
	var actions: Array[StringName] = [left, right, up, down]
	_bind(channel, GateriScenarioSchema.ChannelKind.VECTOR2, actions, read)
	return self


## The viewport the event door pushes into. A host passes the game viewport its `bind()` was handed.
func set_viewport(viewport: Viewport) -> GateriInputMapActorAdapter:
	_viewport = viewport
	return self


## Opens or shuts the event door. Shut by default; it needs `set_viewport()`, which `validate_setup()` checks.
func set_event_door(open: bool) -> GateriInputMapActorAdapter:
	_door_open = open
	return self


func actor_id() -> StringName:
	return _id


func channel_profile() -> GateriScenarioChannelProfile:
	return _profile


## Every action a channel names exists in the project's `InputMap`; read-only, so a stage can refuse before it moves anything.
func validate_setup(_config: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	for channel: StringName in _order:
		for action: StringName in _actions_of(channel):
			if not InputMap.has_action(action):
				errors.append("Channel %s names input action %s, which the InputMap does not hold." % [String(channel), String(action)])
	if _door_open and not is_instance_valid(_viewport):
		errors.append("The event door is open but the adapter has no viewport; call set_viewport() first.")
	return errors


func apply_channel_state(state: Dictionary) -> void:
	# A recipe or generated run drives the adapter through here, so it owns its actions as a recorded take does. The workbench does
	# the same while it idles (it applies neutral input outside a run), and a take's first observation hands the pad back.
	_take_custody()
	var wanted: Dictionary = {}
	for channel: StringName in _order:
		_collect(channel, state.get(channel, {}) as Dictionary, wanted)
	# Releases before presses, each in binding order, so an action two channels share is never released after it was pressed.
	for channel: StringName in _order:
		for action: StringName in _actions_of(channel):
			if _held.has(action) and not wanted.has(action):
				_release(action)
				_held.erase(action)
	for channel: StringName in _order:
		for action: StringName in _actions_of(channel):
			if wanted.has(action) and not is_equal_approx(float(_held.get(action, 0.0)), float(wanted[action])):
				_press(action, float(wanted[action]))
				_held[action] = wanted[action]


func encode_channel_state(state: Dictionary) -> Dictionary:
	return state.duplicate(true)


func apply_intent_snapshot(snapshot: Dictionary) -> void:
	_take_custody()
	apply_channel_state(snapshot)
	# A key that went down and up between two steps leaves the game a press edge with no level (`pressed` true, `held` false): the
	# two calls that make the same reads, release edge included.
	for channel: StringName in _order:
		var kind := int((_bindings[channel] as Dictionary)["kind"])
		if kind != GateriScenarioSchema.ChannelKind.PRESS_HOLD and kind != GateriScenarioSchema.ChannelKind.PRESS_HOLD_RELEASE:
			continue
		var value := snapshot.get(channel, {}) as Dictionary
		if bool(value.get(&"pressed", false)) and not bool(value.get(&"held", false)):
			var action: StringName = ((_bindings[channel] as Dictionary)["actions"] as Array)[0]
			_press(action, 1.0)
			_release(action)


func decode_intent_snapshot(snapshot: Dictionary) -> Dictionary:
	return snapshot.duplicate(true)


func records_consumed_intent() -> bool:
	return true


func applies_consumed_intent_between_ticks() -> bool:
	return true


func start_consumed_intent_observation() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if _observing or tree == null:
		return
	_observing = true
	_release_custody()
	# A take that begins where a replay stopped (a branch from a checkpoint runs no reset) starts with the operator's devices as the
	# only input: what the replay still holds down is let go, so no character keeps running with nobody holding the key. An action a
	# device really holds stays pressed (the engine ORs the two).
	_release_held()
	_sampled_frame = -1
	tree.physics_frame.connect(_sample_input)


func stop_consumed_intent_observation() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if _observing and tree != null and tree.physics_frame.is_connected(_sample_input):
		tree.physics_frame.disconnect(_sample_input)
	_observing = false


## The channel state the game's next physics step will read from `Input`, one value per bound channel in binding order.
func sample_channel_state() -> Dictionary:
	var state: Dictionary = {}
	for channel: StringName in _order:
		var binding := _bindings[channel] as Dictionary
		var actions: Array = binding["actions"]
		var kind := int(binding["kind"])
		match kind:
			GateriScenarioSchema.ChannelKind.VECTOR2:
				var scaled := int(binding.get("read", Strength.RAW)) == Strength.SCALED
				var ends := [_end(actions[0], scaled), _end(actions[1], scaled), _end(actions[2], scaled), _end(actions[3], scaled)]
				var value := {"vector": Vector2(float(ends[1]) - float(ends[0]), float(ends[3]) - float(ends[2]))}
				# Both ends of a pair down: the net cannot say what the game read, so the ends are kept beside it.
				if (float(ends[0]) > 0.0 and float(ends[1]) > 0.0) or (float(ends[2]) > 0.0 and float(ends[3]) > 0.0):
					value["ends"] = ends
				state[channel] = value
			GateriScenarioSchema.ChannelKind.PULSE:
				state[channel] = {"pulse": _is_just_pressed(actions[0])}
			GateriScenarioSchema.ChannelKind.LEVEL:
				state[channel] = {"level": Input.is_action_pressed(actions[0])}
			GateriScenarioSchema.ChannelKind.PRESS_HOLD_RELEASE:
				state[channel] = {"pressed": _is_just_pressed(actions[0]), "held": Input.is_action_pressed(actions[0]), "released": Input.is_action_just_released(actions[0])}
			_:
				state[channel] = {"pressed": _is_just_pressed(actions[0]), "held": Input.is_action_pressed(actions[0])}
	return state


## An axis end's strength as the game consumes it: the raw strength (what `action_press()` set it to on replay) while the engine
## counts the action pressed, 0 otherwise. A pad's resting stick reports a raw strength under the action's deadzone while
## `is_action_pressed()` is false (core/input/input.cpp, `_parse_input_event_impl` stores `raw_strength` for every matching event but
## `pressed` only past the deadzone); recording that value would replay as a press the original run never had, because
## `action_press()` marks an action pressed at any strength above 0 (same file, `action_press`).
## With `scaled`, the strength after the deadzone instead (`Input.get_action_strength()`), for a game that reads `get_axis()`.
static func _end(action: StringName, scaled := false) -> float:
	if action == &"" or not Input.is_action_pressed(action):
		return 0.0
	return clampf(Input.get_action_strength(action) if scaled else Input.get_action_raw_strength(action), 0.0, 1.0)


static func _is_just_pressed(action: StringName) -> bool:
	return Input.is_action_just_pressed(action)


func _sample_input() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	var frame := Engine.get_physics_frames()
	if tree == null or tree.paused or frame == _sampled_frame:
		return
	_sampled_frame = frame
	consumed_intent_snapshot.emit(sample_channel_state(), &"physical")


func administrative_reset() -> void:
	_release_all()


func dispose() -> void:
	stop_consumed_intent_observation()
	_release_all()


func _bind(channel: StringName, kind: int, actions: Array[StringName], read: int = Strength.RAW) -> void:
	_profile.declare(channel, kind)
	if not _profile.has_channel(channel):
		return
	if not _bindings.has(channel):
		_order.append(channel)
	_bindings[channel] = {"kind": kind, "actions": actions, "read": read}


func _actions_of(channel: StringName) -> Array[StringName]:
	var found: Array[StringName] = []
	for action: StringName in (_bindings[channel] as Dictionary)["actions"]:
		if action != &"":
			found.append(action)
	return found


## Adds to `wanted` each action the channel's `value` presses, with its strength.
func _collect(channel: StringName, value: Dictionary, wanted: Dictionary) -> void:
	var binding := _bindings[channel] as Dictionary
	var actions: Array = binding["actions"]
	match int(binding["kind"]):
		GateriScenarioSchema.ChannelKind.PULSE:
			if bool(value.get(&"pulse", false)):
				wanted[actions[0]] = 1.0
		GateriScenarioSchema.ChannelKind.PRESS_HOLD_RELEASE, GateriScenarioSchema.ChannelKind.PRESS_HOLD:
			if bool(value.get(&"held", false)):
				wanted[actions[0]] = 1.0
		GateriScenarioSchema.ChannelKind.LEVEL:
			if bool(value.get(&"level", false)):
				wanted[actions[0]] = 1.0
		GateriScenarioSchema.ChannelKind.VECTOR2:
			# A take that held both ends of a pair carries the four strengths; press each as the game read it.
			var ends := _ends_in(value)
			if not ends.is_empty():
				for index in 4:
					_press_end(wanted, actions[index], ends[index])
				return
			var vector := _vector_in(value)
			_press_end(wanted, actions[0], -vector.x)
			_press_end(wanted, actions[1], vector.x)
			_press_end(wanted, actions[2], -vector.y)
			_press_end(wanted, actions[3], vector.y)


static func _press_end(wanted: Dictionary, action: StringName, strength: float) -> void:
	if action != &"" and strength > 0.0:
		wanted[action] = minf(strength, 1.0)


## The four end strengths of an opposed take, or empty when the value holds none (or not four numbers).
static func _ends_in(value: Dictionary) -> Array[float]:
	var found: Array[float] = []
	var raw: Variant = value.get("ends", null)
	if raw is Array and (raw as Array).size() == 4:
		for entry: Variant in raw as Array:
			if typeof(entry) != TYPE_FLOAT and typeof(entry) != TYPE_INT:
				return []
			found.append(float(entry))
	return found


## The channel's vector: a tape read back from disk may hold it as its two numbers.
static func _vector_in(value: Dictionary) -> Vector2:
	match typeof(value.get(&"vector", Vector2.ZERO)):
		TYPE_VECTOR2:
			return value.get(&"vector", Vector2.ZERO) as Vector2
		TYPE_ARRAY:
			var pair := value[&"vector"] as Array
			if pair.size() == 2:
				return Vector2(float(pair[0]), float(pair[1]))
	return Vector2.ZERO


func _press(action: StringName, strength: float) -> void:
	Input.action_press(action, strength)
	_push(action, true, strength)


func _release(action: StringName) -> void:
	Input.action_release(action)
	_push(action, false, 0.0)


## The event half of a press or release; a no-op while the door is shut or the viewport is gone.
func _push(action: StringName, pressed: bool, strength: float) -> void:
	if not _door_open or not is_instance_valid(_viewport):
		return
	var event := InputEventAction.new()
	event.action = action
	event.pressed = pressed
	event.strength = strength
	_viewport.push_input(event)


## Replay custody. A recorded take owns every action this adapter is bound to, in both directions: a pad stick resting under the
## deadzone must not release a replayed hold, and a pad, key or mouse button pressed past it must not press anything. The engine gives a script no switch
## that keeps device events out of `Input`, and fighting them every step would show `is_action_just_pressed()` a step late. The
## data layer does it: for the replay's lifetime the device events (pad, key, mouse button, touch, anything but an `InputEventAction`) of each bound action are taken out of its `InputMap` entry, and put
## back, in their original order, on `administrative_reset()`, `dispose()`, when the adapter is freed and when the window closes.
## Engine facts (core/input/input.cpp, 4.7.2): `_parse_input_event_impl` walks the action map and `continue`s when
## `InputMap::event_get_index(event, action)` is -1, before it touches that action's `ActionState`, so a device event that matches no
## event of the action changes nothing; `action_press()` and `action_release()` read no `InputMap` event, so the injected state
## is the only writer left and the edges keep the timing `GateriScenarioRunner._deliver_recorded_input_ahead()` gives them.
## A same-window replay is where a live key or mouse press matters: the engine writes the action state from the operator's event before
## any node sees it, so a bound key held while a take replays is a press the take never recorded (`replay_device_custody_test.gd`
## measures it). An `InputEventAction` is no device and stays. A take in progress is never touched (custody starts with the first
## state applied, which a take in progress never applies to the adapter that observes it).
## The door of a live take says so, as a fact and not as a guess from call order: no custody while it holds, and any already held
## (the workbench idles with neutral input) is given back now. `set_door_live()` says the same for every adapter in the process at
## once, which is what a composed adapter that never forwards this call needs (`wrapped_adapters()` is the seam that forwards it).
func set_live_take(live: bool) -> void:
	super(live)
	_live_take = live
	if live:
		_release_custody()


func is_live_take() -> bool:
	return _live_take


## The workbench's door opens or closes for the whole process. While it is open (a live take) no adapter takes custody, whatever
## wraps it or tells it, and opening it gives back at once every event any adapter already holds, in the original order. The
## effect check in `GateriWorkbenchCustody.door_tick()` is the backstop for an adapter that holds the pad off some other way.
static func set_door_live(live: bool) -> void:
	_door_live = live
	if live:
		for action: StringName in _custody_table:
			_put_back_action(action, (_custody_table[action] as Dictionary)["events"] as Array)
		_custody_table.clear()
		_custody_epoch += 1


## The workbench applies neutral input to an idle scenario between takes: while this is on, custody leaves the built-in `ui_*`
## actions (arrow keys and Enter that move the workbench's own focus) with the operator and takes only what the game binds.
static func set_idle_apply(idle: bool) -> void:
	_idle_apply = idle


## Returns the process-wide custody state to its post-boot value, for a host that runs scenarios one after another in one process (a
## warm worker, a chained run): a run that inherits a door left live, an idle flag or a custody record is not the fresh run.
## Call it once the previous run's adapters are disposed and its tree is gone. Any events custody still holds go back to the
## `InputMap` first, in the original order. Returns the names of the statics it found changed, in a fixed order; empty when none was.
## The custody epoch is a generation counter and is never returned to 0: a reset that emptied a held table moves it forward, so no adapter
## that survived the reset still believes it holds custody.
static func reset_process_state() -> PackedStringArray:
	var found := PackedStringArray()
	if not _custody_table.is_empty():
		found.append("_custody_table")
		for action: StringName in _custody_table:
			_put_back_action(action, (_custody_table[action] as Dictionary)["events"] as Array)
		_custody_table.clear()
		# The table was emptied under every adapter that still thinks it holds: a new epoch tells them so. Zeroing the epoch would
		# match an adapter that last saw 0 and let it keep a custody that no longer exists.
		_custody_epoch += 1
	if _door_live:
		found.append("_door_live")
		_door_live = false
	if _idle_apply:
		found.append("_idle_apply")
		_idle_apply = false
	return found


func _take_custody() -> void:
	if _observing or _live_take or _door_live:
		return
	var scope := CUSTODY_IDLE if _idle_apply else CUSTODY_FULL
	if _custody_seen_epoch == _custody_epoch and _custody_scope >= scope:
		if _custody_scope > scope:
			_step_down_custody(scope)
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	if _custody_seen_epoch != _custody_epoch:
		_custody_actions.clear()
		_custody_seen_epoch = _custody_epoch
	if not tree.root.tree_exiting.is_connected(_release_custody):
		tree.root.tree_exiting.connect(_release_custody)
	for channel: StringName in _order:
		for action: StringName in _actions_of(channel):
			if _custody_actions.has(action) or not InputMap.has_action(action):
				continue
			if scope == CUSTODY_IDLE and String(action).begins_with("ui_"):
				continue
			_take_action(action)
	_custody_scope = scope


## The workbench went back to idle after a replay that held every bound action: give back the built-in `ui_*` actions (the idle apply
## leaves them with the operator, so focus navigation works again) and keep the game's own.
func _step_down_custody(scope: int) -> void:
	var given := {}
	for action: StringName in _custody_actions:
		if scope == CUSTODY_IDLE and String(action).begins_with("ui_"):
			given[action] = true
	_let_go(given, _holder_id)
	for action: StringName in given:
		_custody_actions.erase(action)
	_custody_scope = scope


## Takes one action: the first holder strips the device events out of its `InputMap` entry and saves them, a later holder only joins.
func _take_action(action: StringName) -> void:
	_holder_id = get_instance_id()
	var id := _holder_id
	if _custody_table.has(action):
		((_custody_table[action] as Dictionary)["holders"] as Dictionary)[id] = true
		_custody_actions[action] = true
		return
	var original := InputMap.action_get_events(action)
	var kept: Array[InputEvent] = []
	for event: InputEvent in original:
		if event is InputEventAction:
			kept.append(event)
	if kept.size() == original.size():
		return
	# A pad that already holds the action keeps it in `Input` after its events leave the map; only a release clears that.
	if Input.is_action_pressed(action) and not _held.has(action):
		Input.action_release(action)
	_custody_table[action] = {"events": original, "holders": {id: true}}
	_custody_actions[action] = true
	InputMap.action_erase_events(action)
	for event: InputEvent in kept:
		InputMap.action_add_event(action, event)


func _release_custody() -> void:
	_let_go(_custody_actions, _holder_id)
	_custody_actions.clear()
	_custody_scope = CUSTODY_NONE
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null and tree.root.tree_exiting.is_connected(_release_custody):
		tree.root.tree_exiting.disconnect(_release_custody)


## A static, so a freed adapter (an error that never reached `dispose()`) can still hand the events back from its own predelete.
## The events of an action go back when its last holder lets go.
static func _let_go(actions: Dictionary, id: int) -> void:
	for action: StringName in actions:
		var entry := _custody_table.get(action, {}) as Dictionary
		var holders := entry.get("holders", {}) as Dictionary
		if not holders.has(id):
			continue
		holders.erase(id)
		if holders.is_empty():
			_put_back_action(action, entry["events"] as Array)
			_custody_table.erase(action)


static func _put_back_action(action: StringName, events: Array) -> void:
	if not InputMap.has_action(action):
		return
	InputMap.action_erase_events(action)
	for event: InputEvent in events:
		InputMap.action_add_event(action, event)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_let_go(_custody_actions, _holder_id)


func _release_all() -> void:
	_release_custody()
	_release_held()


## Lets go of every action this adapter pressed. Binding order, not dictionary order, so the events a reset pushes are in a defined order too.
func _release_held() -> void:
	for channel: StringName in _order:
		for action: StringName in _actions_of(channel):
			if _held.has(action):
				_release(action)
				_held.erase(action)
	_held.clear()
