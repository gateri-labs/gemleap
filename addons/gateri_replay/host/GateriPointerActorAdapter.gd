class_name GateriPointerActorAdapter
extends GateriScenarioActorAdapter
## An actor adapter for a game driven by a mouse or by pointer-operated UI. One `POINTER` channel carries the cursor, and
## each tick this adapter replays it into the game viewport as the real `InputEvent`s a mouse would have sent, so every
## `Control`, `gui_input`, drag and drop and `_input` handler runs through the engine's own path:
##
##     var adapter := GateriPointerActorAdapter.new(&"player")
##     adapter.set_viewport(game_viewport)   # the viewport the host's `bind()` was handed
##
## Extend it with `observe()` and `checkpoint_state()` for the game's state (a click counter, the selection, the dragged
## item: whatever the pointer changed), or compose it beside another adapter on the same actor.
##
## What one tick pushes, in this fixed order, each push synchronous (a handler and every signal it causes has run before
## the next push, and all of it before the simulation's physics step):
##  1. one `InputEventMouseMotion` to the value's `position`, when the position moved or the value has relative motion,
##     carrying the buttons held before this tick's transitions and the relative motion: the value's, or when it has none
##     the distance the cursor travelled, because the engine starts a drag from the sum of the events' relative motion
##     (velocity zero: the engine's own is wall-clock and never reaches a replay);
##  2. each button transition, in the value's `edges` order or, with no edges, the held mask's changes in ascending button
##     index (1 left, 2 right, 3 middle, 8 and 9 the side buttons), each an `InputEventMouseButton` at the cursor, a double
##     click for a button the value's `double` mask names;
##  3. the wheel, vertical then horizontal, one press and one release per notch.
## Positions are in the game viewport's logical pixels (`GateriScenarioHost.viewport_size()`), never window pixels, so a tape
## replays at any resolution. A value with no position leaves the cursor where it is; a cursor never teleports home.
##
## What the engine does not do with a pushed event: `Input.get_last_mouse_velocity()`, `Input.get_mouse_button_mask()`
## and `DisplayServer.mouse_get_position()` stay as they were, and the root window's mouse position is not moved; read the
## event or the game viewport (docs/design/POINTER_AND_UI_INPUT.md, E3 and E9). Engine physics picking, which the viewport
## setting `physics_object_picking` turns on, delivers a pick on the physics frame after the push, not inside it (E8).
##
## The first position also tells the viewport the mouse is inside it (`notify_mouse_entered()`), because the engine drops
## hover motion and physics picking without that. The adapter releases the buttons it pressed, and tells the viewport the
## mouse left, on `administrative_reset()` and `dispose()`, so a stopped run never leaves a held button or a hover behind.

const Value := preload("res://addons/gateri_replay/core/GateriPointerValue.gd")

var _id: StringName
var _channel: StringName
var _profile := GateriScenarioChannelProfile.new()
var _viewport: Viewport
var _position := Vector2.ZERO
var _has_position := false
var _held := 0
var _entered := false


## `channel` names the pointer channel in the profile and in a scenario document (`set_axis` on it).
func _init(actor_id: StringName, channel: StringName = &"pointer") -> void:
	_id = actor_id
	_channel = channel
	_profile.declare(channel, GateriScenarioSchema.ChannelKind.POINTER)


## The viewport the events are pushed into. A host passes the game viewport its `bind()` was handed.
func set_viewport(viewport: Viewport) -> GateriPointerActorAdapter:
	_viewport = viewport
	return self


## Where the cursor was last put (the viewport's logical pixels) and which buttons are held, for a game's own `observe()`.
func pointer_position() -> Vector2:
	return _position


func held_buttons() -> int:
	return _held


func actor_id() -> StringName:
	return _id


func channel_profile() -> GateriScenarioChannelProfile:
	return _profile


func validate_setup(_config: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	if not is_instance_valid(_viewport):
		errors.append("The pointer adapter has no viewport; call set_viewport() with the viewport the host's bind() was handed.")
	return errors


func apply_channel_state(state: Dictionary) -> void:
	if not is_instance_valid(_viewport):
		return
	var value := Value.read(state.get(_channel, {}) as Dictionary)
	var moved := false
	var travelled := Vector2.ZERO
	if value.has(Value.KEY_POSITION):
		var target := value[Value.KEY_POSITION] as Vector2
		moved = not _has_position or not target.is_equal_approx(_position)
		travelled = target - _position if _has_position else Vector2.ZERO
		_position = target
		_has_position = true
	if _has_position:
		_enter_viewport()
	var relative := value[Value.KEY_RELATIVE] as Vector2
	if _has_position and (moved or not relative.is_zero_approx()):
		# The engine starts a drag from the sum of the motion events' `relative`, not from positions, so a move the value
		# gives no relative motion for carries the distance the cursor travelled.
		_push_motion(relative if not relative.is_zero_approx() else travelled)
	for transition: Dictionary in _transitions(value):
		_push_button(int(transition["button"]), bool(transition["pressed"]), (int(value[Value.KEY_DOUBLE]) & Value.mask_of(int(transition["button"]))) != 0)
	_held = int(value[Value.KEY_BUTTONS])
	_push_wheel(value[Value.KEY_WHEEL] as Vector2)


## The tape's packet is the value itself, read to its one shape (whole-pixel position, integer masks), so what the tape holds
## is what replay applies.
func encode_channel_state(state: Dictionary) -> Dictionary:
	return {_channel: Value.read(state.get(_channel, {}) as Dictionary)}


func apply_intent_snapshot(snapshot: Dictionary) -> void:
	apply_channel_state(snapshot)


func decode_intent_snapshot(snapshot: Dictionary) -> Dictionary:
	return {_channel: Value.read(snapshot.get(_channel, {}) as Dictionary)}


func administrative_reset() -> void:
	_release_all()


func dispose() -> void:
	_release_all()
	_viewport = null


## The button transitions of one tick: the value's `edges` as given, else the changes between the held mask and the value's
## mask in ascending button index. An edge that repeats the held state is still pushed; the author asked for it.
func _transitions(value: Dictionary) -> Array[Dictionary]:
	var transitions: Array[Dictionary] = []
	var edges := value[Value.KEY_EDGES] as Array
	if not edges.is_empty():
		for edge_variant: Variant in edges:
			var edge := edge_variant as Dictionary
			transitions.append({"button": int(edge["button"]), "pressed": bool(edge["pressed"])})
		return transitions
	var wanted := int(value[Value.KEY_BUTTONS])
	for button: int in Value.HELD_BUTTONS:
		var bit := Value.mask_of(button)
		if (wanted & bit) != (_held & bit):
			transitions.append({"button": button, "pressed": (wanted & bit) != 0})
	return transitions


## Tells the game viewport the mouse is inside it, once, with the first position. Without it the engine drops motion that
## holds no button (hover, `mouse_entered`, hover styles) and never runs physics picking; with it both work, and a physics
## pick lands on the next physics frame (docs/design/POINTER_AND_UI_INPUT.md, E8). Held-button motion and clicks need no
## notice, which is why a drag worked without it.
func _enter_viewport() -> void:
	if _entered:
		return
	_entered = true
	if _viewport.has_method(&"notify_mouse_entered"):
		_viewport.call(&"notify_mouse_entered")


func _push_motion(relative: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = _position
	event.global_position = _position
	event.relative = relative
	event.screen_relative = relative
	event.velocity = Vector2.ZERO
	event.screen_velocity = Vector2.ZERO
	event.button_mask = _held
	_viewport.push_input(event, true)


func _push_button(button: int, pressed: bool, double_click: bool) -> void:
	var bit := Value.mask_of(button)
	_held = (_held | bit) if pressed else (_held & ~bit)
	var event := InputEventMouseButton.new()
	event.position = _position
	event.global_position = _position
	event.button_index = button as MouseButton
	event.pressed = pressed
	event.double_click = pressed and double_click
	event.button_mask = _held
	_viewport.push_input(event, true)


func _push_wheel(wheel: Vector2) -> void:
	for _notch in int(absf(wheel.y)):
		_push_wheel_notch(MOUSE_BUTTON_WHEEL_UP if wheel.y > 0.0 else MOUSE_BUTTON_WHEEL_DOWN)
	for _notch in int(absf(wheel.x)):
		_push_wheel_notch(MOUSE_BUTTON_WHEEL_RIGHT if wheel.x > 0.0 else MOUSE_BUTTON_WHEEL_LEFT)


## A wheel notch is a press and a release of the wheel's button at the cursor, as the engine's own devices send it.
func _push_wheel_notch(button: MouseButton) -> void:
	_push_wheel_event(button, true)
	_push_wheel_event(button, false)


func _push_wheel_event(button: MouseButton, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = _position
	event.global_position = _position
	event.button_index = button
	event.pressed = pressed
	event.factor = 1.0
	event.button_mask = _held
	_viewport.push_input(event, true)


func _release_all() -> void:
	if is_instance_valid(_viewport):
		for button: int in Value.HELD_BUTTONS:
			if (_held & Value.mask_of(button)) != 0:
				_push_button(button, false, false)
	_held = 0
	_has_position = false
	if _entered and is_instance_valid(_viewport) and _viewport.has_method(&"notify_mouse_exited"):
		_viewport.call(&"notify_mouse_exited")
	_entered = false
