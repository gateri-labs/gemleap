class_name GateriWorkbenchCustody
extends Node
## Input custody and the tick head. It calls the host's `before_tick()` ahead of the runner on every physics frame, as the proof
## does (what the host updates before a tick reads it), keeps every actor on neutral input while no run drives it, owns the
## workbench's hotkeys, ends a recording when the window loses focus, and merges the mouse motion of a recording to one event
## a tick before it reaches the game (a 1000 Hz mouse would otherwise push up to sixteen motion events through one tick).
##
## Keys reach the game through the engine's input state, and during a take every event that is not a workbench hotkey is also
## pushed into the game viewport (the game is shown as a picture, so nothing else delivers it): a game that learns the active
## device or reads `_unhandled_input` sees the take as it sees `task run`. Mouse motion and buttons take the merging path below,
## every other device the same one, with no case per device. A recorded actor reports what it consumed.
##
## The pointer: a host that answers `workbench_captures_mouse()` true has the mouse captured for the live part of a take and given
## back (visible) on stop, pause and focus loss. Outside a take the workbench's pointer is visible whatever the game asked for.
##
## A pointer actor is recorded through the replay door instead: while a recording runs, the window's mouse events are swallowed,
## converted to the game viewport's logical pixels, merged into one pointer value a tick, handed to the actor's adapter through
## `apply_channel_state()` (the very call a replay makes) and stored as `encode_channel_state()` of that value. The game never
## sees a raw event in a take, so a take and its replay cannot differ in what reached the game. One door per actor: an actor
## that records what it consumed is observed, never also doored.

## Ahead of the runner's head (`GateriScenarioRunner.RUNNER_PHYSICS_PRIORITY`): the same slot the proof's custody holds.
const PHYSICS_PRIORITY := -70
const DOOR_PHYSICS_PRIORITY := -55
## The four workbench keys and the project settings that move them (a game whose own action uses one sets another keycode).
const SETTING_KEY_RECORD := "gateri_replay/workbench/key_record"
const SETTING_KEY_STOP := "gateri_replay/workbench/key_stop"
const SETTING_KEY_LAYOUT := "gateri_replay/workbench/key_layout"
const SETTING_KEY_HELP := "gateri_replay/workbench/key_help"

var key_record: int = KEY_F4
var key_stop: int = KEY_ESCAPE
var key_layout: int = KEY_F11
var key_help: int = KEY_F12

var _wb: GateriWorkbench
var _motion_relative := Vector2.ZERO
var _motion_event: InputEventMouseMotion
var _motions_merged := 0
## The door: the adapter and channel the pointer is recorded through, and what this tick has seen so far.
var _door_adapter: GateriScenarioActorAdapter
var _door_channel: StringName = &""
var _door_position := Vector2.ZERO
var _door_has_position := false
var _door_held := 0
var _door_wheel := Vector2.ZERO
var _door_relative := Vector2.ZERO
var _door_double := 0
var _door_edges: Array = []
var _door_node: DoorHead
var _door_ticks := 0
## Action to the number of events its `InputMap` entry held once the door opened: what the first door tick must leave as it is.
var _door_map_counts: Dictionary = {}

## `action|key` pairs already reported, so a conflict is said once and a later rebinding is said when a take arms.
var _conflicts_reported := {}


## Runs between the runner's head (-60) and the game: the runner has taken its tick-head observations, as it does before a
## replay applies a tape's input, and no gameplay consumer has run yet.
class DoorHead extends Node:
	var custody: GateriWorkbenchCustody

	func _physics_process(_delta: float) -> void:
		custody.door_tick()


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	process_physics_priority = PHYSICS_PRIORITY
	set_physics_process(true)
	_door_node = DoorHead.new()
	_door_node.custody = self
	_door_node.process_physics_priority = DOOR_PHYSICS_PRIORITY
	add_child(_door_node)
	key_record = int(ProjectSettings.get_setting(SETTING_KEY_RECORD, KEY_F4))
	key_stop = int(ProjectSettings.get_setting(SETTING_KEY_STOP, KEY_ESCAPE))
	key_layout = int(ProjectSettings.get_setting(SETTING_KEY_LAYOUT, KEY_F11))
	key_help = int(ProjectSettings.get_setting(SETTING_KEY_HELP, KEY_F12))
	# The buttons name the keys that are actually bound, so a moved key never leaves a stale label.
	_wb.commands.set_key(&"record", key_record)
	_wb.commands.set_key(&"layout", key_layout)
	_wb.commands.set_key(&"stop", key_stop)
	_wb.commands.set_key(&"play", KEY_SPACE)
	_wb.commands.set_key(&"step", KEY_PERIOD)
	check_hotkey_conflicts()


## Warns, once per action and key, about each game action that shares a key with a workbench hotkey. Runs at bind and again when a
## take arms: a game that installs its actions at run time (from a binding table, or a rebinding screen) has them by then.
func check_hotkey_conflicts() -> void:
	for conflict: Dictionary in hotkey_conflicts([key_record, key_stop, key_layout, key_help]):
		var identity := "%s|%s" % [conflict["action"], conflict["key"]]
		if _conflicts_reported.has(identity):
			continue
		_conflicts_reported[identity] = true
		_wb.report("The key %s is a workbench hotkey and the action %s also uses it; a press would do both. Move the workbench key with the gateri_replay/workbench/key_* project settings." % [
				conflict["key"], conflict["action"]], false)


## The game's own actions that share a key with a workbench hotkey, each action once, in name order. Every action in the
## `InputMap` counts, whether `project.godot` declares it or the game installed it at run time; only the engine's `ui_*` actions
## are not the game's and never count.
static func hotkey_conflicts(hotkeys: Array[int]) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var names: Array[String] = []
	for action: StringName in InputMap.get_actions():
		names.append(String(action))
	names.sort()
	for action_name: String in names:
		if action_name.begins_with("ui_"):
			continue
		for event: InputEvent in InputMap.action_get_events(StringName(action_name)):
			if event is InputEventKey and (hotkeys.has((event as InputEventKey).keycode) or hotkeys.has((event as InputEventKey).physical_keycode)):
				found.append({"action": action_name, "key": event.as_text()})
				break
	return found


func _physics_process(_delta: float) -> void:
	if _wb.host == null:
		return
	_wb.host.before_tick()
	_flush_motion()
	_sync_pointer()
	var state := _wb.runner.state
	var recording := _wb.recording.is_recording() or _wb.recording.is_counting_down()
	if recording or state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]:
		return
	# Nothing outside a run reaches gameplay: every actor gets explicit neutral input.
	# The built-in `ui_*` actions stay with the operator while idle: the workbench's own tree and buttons read them.
	GateriInputMapActorAdapter.set_idle_apply(true)
	for adapter: GateriScenarioActorAdapter in _wb.host.actor_adapters().values():
		var profile := adapter.channel_profile()
		if not profile.is_empty():
			adapter.apply_channel_state(profile.neutral_state())
	GateriInputMapActorAdapter.set_idle_apply(false)


func _input(event: InputEvent) -> void:
	if _wb == null:
		return
	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var key := (event as InputEventKey).keycode
		var hotkey := true
		if key == key_record:
			_wb.recording.toggle()
		elif key == key_stop and (_wb.recording.is_recording() or _wb.recording.is_counting_down()):
			_wb.recording.finish(&"operator")
		elif key == key_stop and _wb.layout() == GateriWorkbench.LAYOUT_CINEMA:
			_wb.cycle_layout()
		elif key == key_layout:
			_wb.cycle_layout()
		elif (key == KEY_SPACE or key == KEY_PERIOD) and _transport_keys_free():
			# Space plays or pauses and the period steps, as in a video editor; while a take runs or a field is being typed in, they
			# are not the workbench's.
			if key == KEY_PERIOD:
				_wb.commands.run(&"step")
			elif _wb.runner.state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]:
				_wb.commands.run(&"pause")
			else:
				_wb.commands.run(&"play")
		elif key == key_help:
			_wb.report("Space play or pause, . step, %s record or stop, %s stop, %s cinema view, %s this help." % [OS.get_keycode_string(key_record), OS.get_keycode_string(key_stop), OS.get_keycode_string(key_layout), OS.get_keycode_string(key_help)])
		else:
			hotkey = false
		# Any other press is the game's: it falls through to the take's forwarding below, as its release does.
		if hotkey:
			get_viewport().set_input_as_handled()
			return
	if _wb.recording.is_recording():
		# Stop stays clickable through a take: its press ends the take and never reaches the game, like the stop key.
		if event is InputEventMouseButton and _over_stop((event as InputEventMouseButton).position):
			if (event as InputEventMouseButton).pressed and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
				_wb.recording.finish(&"operator")
			get_viewport().set_input_as_handled()
			return
		if _door_adapter != null:
			if event is InputEventMouseMotion or event is InputEventMouseButton:
				_door_mouse(event)
			else:
				# Keys, pad and touch are not the door's: a game that reads them as events (`_input`) must see them live, as a game that
				# polls `Input` does, or the take records a key the game never acted on and its replay presses it.
				_forward(event)
		elif event is InputEventMouseMotion or event is InputEventMouseButton:
			_custody_mouse(event)
		else:
			_forward(event)


func _transport_keys_free() -> bool:
	if _wb.recording.is_recording() or _wb.recording.is_counting_down():
		return false
	var focus := get_viewport().gui_get_focus_owner()
	return not (focus is LineEdit or focus is TextEdit or focus is SpinBox)


func _over_stop(window_position: Vector2) -> bool:
	var stop := _wb.get_node_or_null("%Stop") as Control
	return stop != null and stop.is_visible_in_tree() and stop.get_global_rect().has_point(window_position) \
			and not _wb.view_container().get_global_rect().has_point(window_position)


## Every other event of a take reaches the game viewport as it would reach a window, and is marked handled so no workbench
## control takes half of a press. The engine's `Input` state was updated before this node saw the event, so polling is unaffected.
func _forward(event: InputEvent) -> void:
	_wb.game_viewport().push_input(event.duplicate() as InputEvent)
	get_viewport().set_input_as_handled()


## True while the take is live: running and not paused, the only time the host may hold the pointer.
func take_is_live() -> bool:
	return _wb != null and _wb.recording != null and _wb.recording.is_recording() and _wb.runner.state == GateriScenarioRunner.State.RUNNING \
			and not get_tree().paused


## The pointer follows the take: captured only while a take is live, the host asked for it and the window has focus, otherwise
## visible. A pointer actor recorded through the door needs the visible pointer, so it never captures.
func _sync_pointer() -> void:
	var wanted := Input.MOUSE_MODE_VISIBLE
	if take_is_live() and _door_adapter == null and _host_captures_mouse() and DisplayServer.window_is_focused():
		wanted = Input.MOUSE_MODE_CAPTURED
	if Input.mouse_mode != wanted:
		Input.mouse_mode = wanted


func _host_captures_mouse() -> bool:
	return _wb.host != null and _wb.host.has_method("workbench_captures_mouse") and bool(_wb.host.call("workbench_captures_mouse"))


func release_pointer() -> void:
	if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## The tick's merged motion. `relative` sums, `position` is the last, buttons ride along as they arrive.
func _custody_mouse(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		if _motion_event == null:
			_motion_event = motion.duplicate() as InputEventMouseMotion
			_motion_relative = Vector2.ZERO
		_motion_event.position = _logical(motion.position)
		_motion_event.global_position = _motion_event.position
		_motion_event.button_mask = motion.button_mask
		_motion_relative += motion.relative
		_motions_merged += 1
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		# A button keeps its order against the motion before it: that motion goes first, then the button.
		_flush_motion()
		var button := (event as InputEventMouseButton).duplicate() as InputEventMouseButton
		button.position = _logical(button.position)
		button.global_position = button.position
		_wb.game_viewport().push_input(button)
		get_viewport().set_input_as_handled()


func _flush_motion() -> void:
	if _motion_event == null:
		return
	_motion_event.relative = _motion_relative
	_wb.game_viewport().push_input(_motion_event)
	_motion_event = null
	_motion_relative = Vector2.ZERO


## Window coordinates to the game viewport's logical ones, snapped to whole pixels: the view is a scaled picture of a viewport of
## fixed size, so where the layout puts it never changes what the game is told.
func _logical(window_position: Vector2) -> Vector2:
	var container := _wb.view_container()
	var rect := container.get_global_rect()
	var size := Vector2(_wb.game_viewport().size)
	return ((window_position - rect.position) * size / Vector2(maxf(1.0, rect.size.x), maxf(1.0, rect.size.y))).round()


## The pointer actor a recording records through the door: the first, by id, whose adapter has a `POINTER` channel and does not
## report what it consumed. Null when there is none.
static func door_actor(adapters: Dictionary) -> GateriScenarioActorAdapter:
	var ids: Array[String] = []
	for id: Variant in adapters.keys():
		ids.append(String(id))
	ids.sort()
	for id: String in ids:
		var adapter := adapters[StringName(id)] as GateriScenarioActorAdapter
		if adapter != null and not adapter.records_consumed_intent() and not pointer_channel_of(adapter).is_empty():
			return adapter
	return null


## The channels a door take would lose: every channel the adapter declares besides its pointer that the adapter does not sample
## (`samples_door_channels()`). A take of such an adapter is refused, never recorded as the mouse alone.
static func uncaptured_door_channels(adapter: GateriScenarioActorAdapter) -> PackedStringArray:
	var lost := PackedStringArray()
	if adapter.samples_door_channels():
		return lost
	var pointer := pointer_channel_of(adapter)
	for channel: StringName in adapter.channel_profile().channel_ids():
		if channel != pointer:
			lost.append(String(channel))
	return lost


static func pointer_channel_of(adapter: GateriScenarioActorAdapter) -> StringName:
	var profile := adapter.channel_profile()
	for channel: StringName in profile.channel_ids():
		if profile.kind_of(channel) == GateriScenarioSchema.ChannelKind.POINTER:
			return channel
	return &""


## A recording begins: the door opens for the pointer actor, if the scenario has one.
func begin_door(adapters: Dictionary) -> bool:
	_door_adapter = door_actor(adapters)
	_door_channel = pointer_channel_of(_door_adapter) if _door_adapter != null else &""
	_door_has_position = false
	_door_held = 0
	_door_ticks = 0
	_reset_door_tick()
	_door_map_counts.clear()
	if _door_adapter != null:
		# The operator's pad and keys drive this take, so no adapter in the process may keep them off its actions: the process-wide
		# door first (it reaches an InputMap adapter however it is wrapped), then the adapter the door drives is told.
		GateriInputMapActorAdapter.set_door_live(true)
		_door_adapter.tell_live_take(true)
		_door_map_counts = _map_counts()
	return _door_adapter != null


## Empty while the door's adapter reports the live-take state it was told and a neutral state applied to it takes nothing off the
## `InputMap`, otherwise the plain words for the take that must stop. The second half does not ask the adapter anything: it applies
## what the door will apply and counts the events of every action, so an adapter that answers yes and holds the pad off anyway is
## still found before the take begins.
func live_take_refusal() -> String:
	if _door_adapter == null:
		return ""
	if not _door_adapter.is_live_take():
		return "Actor %s did not enter the live-take state, so it would keep your pad off its actions and the take could not be played back. Nothing was recorded. An adapter that holds other adapters returns them from wrapped_adapters(); one that overrides is_live_take() answers true while the door holds." % _door_adapter.actor_id()
	var profile := _door_adapter.channel_profile()
	if not profile.is_empty():
		_door_adapter.apply_channel_state(profile.neutral_state())
	return _door_effect_refusal()


## A recording ends: the door shuts. The adapter's own reset releases what it pressed.
func end_door() -> void:
	if _door_adapter != null:
		_door_adapter.tell_live_take(false)
	GateriInputMapActorAdapter.set_door_live(false)
	_door_adapter = null
	_door_channel = &""
	_door_map_counts.clear()


## Every `InputMap` action to how many events it holds.
static func _map_counts() -> Dictionary:
	var counts: Dictionary = {}
	for action: StringName in InputMap.get_actions():
		counts[action] = InputMap.action_get_events(action).size()
	return counts


## Empty while no action has lost an event since the door opened; otherwise the words for the take that must stop. Names the
## first action in name order, so the message is the same every run.
func _door_effect_refusal() -> String:
	var lost: Array[String] = []
	for action: StringName in _door_map_counts:
		if InputMap.has_action(action) and InputMap.action_get_events(action).size() < int(_door_map_counts[action]):
			lost.append(String(action))
	if lost.is_empty():
		return ""
	lost.sort()
	return "Actor %s took the keys and pad off %s during a live take, so they could not reach the game and the take could not be played back. Nothing was recorded." % [_door_adapter.actor_id(), lost[0]]


func door_ticks() -> int:
	return _door_ticks


func _reset_door_tick() -> void:
	_door_wheel = Vector2.ZERO
	_door_relative = Vector2.ZERO
	_door_double = 0
	_door_edges = []


## What a mouse event adds to the tick's pointer value. An event over the game's picture is taken from the game; a press that
## began there keeps the drag, wherever it ends. Wheel events count notches; a button press or release is an edge.
func _door_mouse(event: InputEvent) -> void:
	if not (event is InputEventMouseMotion or event is InputEventMouseButton):
		return
	var window_position := (event as InputEventMouse).position
	var rect := _wb.view_container().get_global_rect()
	if _door_held == 0 and not rect.has_point(window_position):
		return
	_door_position = _logical(window_position)
	_door_has_position = true
	if event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		_door_relative += motion.relative * Vector2(_wb.game_viewport().size) / Vector2(maxf(1.0, rect.size.x), maxf(1.0, rect.size.y))
		_motions_merged += 1
	else:
		var button := event as InputEventMouseButton
		match button.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_door_wheel.y += 1.0 if button.pressed else 0.0
			MOUSE_BUTTON_WHEEL_DOWN:
				_door_wheel.y -= 1.0 if button.pressed else 0.0
			MOUSE_BUTTON_WHEEL_RIGHT:
				_door_wheel.x += 1.0 if button.pressed else 0.0
			MOUSE_BUTTON_WHEEL_LEFT:
				_door_wheel.x -= 1.0 if button.pressed else 0.0
			_:
				if GateriPointerValue.HELD_BUTTONS.has(int(button.button_index)):
					var bit := GateriPointerValue.mask_of(int(button.button_index))
					_door_held = (_door_held | bit) if button.pressed else (_door_held & ~bit)
					_door_edges.append({"button": int(button.button_index), "pressed": button.pressed})
					if button.pressed and button.double_click:
						_door_double |= bit
	get_viewport().set_input_as_handled()


## The tick's pointer value, applied through the replay path and recorded.
func door_tick() -> void:
	if _door_adapter == null or _wb == null or _wb.runner.state != GateriScenarioRunner.State.RUNNING or get_tree().paused:
		return
	var value := {
		GateriPointerValue.KEY_BUTTONS: _door_held,
		GateriPointerValue.KEY_WHEEL: _door_wheel,
		GateriPointerValue.KEY_RELATIVE: _door_relative,
		GateriPointerValue.KEY_DOUBLE: _door_double,
		# One transition is the held mask changing; edges exist only for two or more inside one tick (a click that is
		# pressed and released between two ticks would otherwise leave no trace).
		GateriPointerValue.KEY_EDGES: _door_edges.duplicate(true) if _door_edges.size() > 1 else [],
	}
	if _door_has_position:
		value[GateriPointerValue.KEY_POSITION] = _door_position
	var state := {_door_channel: value}
	# The pointer is handed to the adapter as a replay does. The other channels are only encoded: their keys already reached the
	# game live, and applying them again would press them twice.
	_door_adapter.apply_channel_state(state)
	var packet_state := state
	if _door_adapter.samples_door_channels():
		packet_state = state.duplicate()
		packet_state.merge(_door_adapter.sample_door_channels())
		for channel: StringName in _door_adapter.channel_profile().channel_ids():
			if not packet_state.has(channel):
				_wb.recording.finish_uncaptured(_door_adapter.actor_id(), channel)
				return
	_wb.recording.record_door(_door_adapter.actor_id(), _door_adapter.encode_channel_state(packet_state))
	_door_ticks += 1
	_reset_door_tick()


func motions_merged() -> int:
	return _motions_merged


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		release_pointer()
		if _wb != null and _wb.recording != null and _wb.recording.is_recording():
			_wb.recording.finish(&"focus_lost")
	elif what == NOTIFICATION_PREDELETE or what == NOTIFICATION_EXIT_TREE:
		release_pointer()
		# A workbench that closes inside a take must not leave the process-wide door open.
		if _door_adapter != null:
			GateriInputMapActorAdapter.set_door_live(false)
