class_name GateriWorkbench
extends Control
## The toolkit's scenario workbench: one window that opens a scenario on the game's host, plays it, records a take, replays
## the take exactly and has a fresh process verify it. Everything it knows about the game is a `GateriScenarioHost` answer
## (`workbench_*` methods, every one optional), so a host that overrides none of them still gets a working workbench.
##
## The shell owns the session: the host, the runner, the open document and its compiled program, and the exact tape in hand.
## Its parts are siblings that hold a reference back to it and own one concern each: transport, recording, input custody, the
## library and outline, the timeline, the telemetry strip, the verify action and the host's optional authoring seams. Panels another edition adds join through
## `add_panel()`; the shell keeps no list of them and asks no edition question.
##
## Layout never reaches a recording: the game's `SubViewport` is fixed at `host.viewport_size()` and only shown at a size
## the layout chooses, so moving a splitter cannot move a tick.
##
## Entry: `godot --path <project> res://addons/gateri_replay/workbench/GateriWorkbench.tscn`, or the command line's
## `workbench` route (`cli/main.gd`), which also runs the headless contract (`--smoke`).

signal document_changed()
## The unsaved mark of the open document changed (an edit set it, Save, Save as, Revert or opening another scenario cleared it).
signal dirty_changed()
signal tape_changed()
signal reported(text: String, is_error: bool)

const LAYOUT_EDIT: StringName = &"edit"
const LAYOUT_RECORD: StringName = &"record"
const LAYOUT_CINEMA: StringName = &"cinema"
const LOG_LINES := 200
## Per-user state (last open scenario), never part of the project or a tape.
const CONFIG_PATH := "user://gateri_replay/workbench.cfg"
const EMPTY_STATE_TEXT := "Double-click a scenario on the left to open it, or press New."

## The scenario (id, name or path) opened at start; empty opens none.
@export var initial_scenario := ""

var host: GateriScenarioHost
var runner: GateriScenarioRunner
var store := GateriScenarioStore.new()
var document: GateriScenarioDocument
var document_path := ""
## True while the open document holds edits that are not saved. Set through `mark_dirty()` only.
var dirty := false
var _countdown_text := ""
var _take_note := ""
var program: GateriScenarioProgram
## The exact tape the replay actions use: the last recording or a loaded file.
var tape: GateriScenarioTape
## The last recording of this session (a tape loaded from disk is not one), the only tape Save offers.
var source_tape: GateriScenarioTape
## The one place a command's label, icon, key, tooltip and enabled state are said; the toolbars and menus are built from it.
var commands := GateriWorkbenchCommands.new()
var transport: GateriWorkbenchTransport
var recording: GateriWorkbenchRecording
var custody: GateriWorkbenchCustody
var library: GateriWorkbenchLibrary
var timeline: GateriWorkbenchTimeline
var telemetry: GateriWorkbenchTelemetry
var verify: GateriWorkbenchVerify
var host_seams: GateriWorkbenchHostSeams

const _SHIPPED_THEME: Theme = preload("res://addons/gateri_replay/workbench/GateriWorkbenchTheme.tres")

## The smallest window the workbench lays out in.
const MIN_WINDOW_SIZE := Vector2i(1280, 720)
## `gateri_replay/workbench/ui_scale`: `0` (the default) or "auto" follows the screen the window is on, any other number is the scale.
const SETTING_UI_SCALE := "gateri_replay/workbench/ui_scale"
const UI_SCALE_MIN := 0.5
const UI_SCALE_MAX := 3.0
## The part of a screen's usable area the opening window may take.
const SCREEN_FILL := 0.9

var _ui_scale := 1.0
var _scale_screen := -1
var _scale_note := ""

var _layout: StringName = LAYOUT_EDIT
var _empty_label: Label
## A smoke run neither reads nor writes the per-user file, so a developer's own state cannot change a contract.
var remember_state := not OS.get_cmdline_user_args().has("--smoke")
var _log := PackedStringArray()
var _shutting_down := false
var _shut_down := false
## The View menu's items in order: `{id, label, callable, checkable, checked, visible}`; `tools`-slot buttons join it too.
var _view_items: Array[Dictionary] = []


func _enter_tree() -> void:
	# The workbench keeps running while the gameplay subtree is paused (the countdown, a paused run).
	process_mode = Node.PROCESS_MODE_ALWAYS


## The workbench's own theme: a copy of the engine's default theme with the shipped overrides on top. A control's theme only
## answers for the items it holds and the lookup then continues to the project theme (`gui/theme/custom`), so a theme that
## held only the shipped overrides let a game's fonts and styles in and cropped the toolbar. Every item the default theme
## has is copied here, and the default font and its size are set, so nothing is left to fall through (engine order:
## owner-node themes, then the project's themes, then the fallback; `scene/theme/theme_owner.cpp`, `get_theme_item_in_types`).
static func build_theme() -> Theme:
	var built := Theme.new()
	var base: Theme = ThemeDB.get_default_theme()
	if base != null:
		built.merge_with(base)
		built.default_base_scale = base.default_base_scale
	built.merge_with(_SHIPPED_THEME)
	built.default_font = ThemeDB.fallback_font
	built.default_font_size = 13
	return built


## The scale the workbench's interface takes on `screen`: the project setting when it is a number, otherwise the screen's own.
## `0` and "auto" mean the screen's. The game never sees it: the game viewport keeps `host.viewport_size()` and the pointer
## coordinates custody records are the viewport's logical ones (`GateriWorkbenchCustody._logical`).
static func resolve_ui_scale(screen: int) -> float:
	var forced: Variant = ProjectSettings.get_setting(SETTING_UI_SCALE, 0.0)
	if (forced is float or forced is int) and float(forced) > 0.0:
		return clampf(float(forced), UI_SCALE_MIN, UI_SCALE_MAX)
	return clampf(auto_ui_scale(screen), UI_SCALE_MIN, UI_SCALE_MAX)


## The screen's own scale, the editor's rule copied from `EditorSettings::get_auto_display_scale()`
## (`editor/settings/editor_settings.cpp`, 4.7.2, line 1978): `screen_get_scale()` is only meaningful on macOS and Wayland, so
## there it is the answer (macOS and Android take `screen_get_max_scale()`); Windows takes dpi / 96; every other platform takes
## 2.0 for a 192 dpi screen at least 1400 high, 1.5 for a smallest dimension of 1700 or more, 0.75 for 800 or less.
static func auto_ui_scale(screen: int) -> float:
	var display := DisplayServer.get_name()
	if display == "headless" or screen < 0 or DisplayServer.screen_get_size(screen) == Vector2i.ZERO:
		return 1.0
	if display == "Wayland":
		var window_scale := DisplayServer.screen_get_scale(screen)
		if DisplayServer.get_screen_count() == 1 or fmod(window_scale, 1.0) != 0.0:
			return window_scale
		return DisplayServer.screen_get_max_scale()
	if OS.get_name() in ["macOS", "Android"]:
		return DisplayServer.screen_get_max_scale()
	var dpi := DisplayServer.screen_get_dpi(screen)
	if OS.get_name() == "Windows":
		return dpi / 96.0
	var size := DisplayServer.screen_get_size(screen)
	var smallest := mini(size.x, size.y)
	if dpi >= 192 and smallest >= 1400:
		return 2.0
	if smallest >= 1700:
		return 1.5
	if smallest <= 800:
		return 0.75
	return 1.0


## The largest scale at most `requested` at which the smallest layout (`MIN_WINDOW_SIZE`) still fits `usable`, rounded down to a
## hundredth so the window never has to be a pixel larger than the screen. An unknown screen (zero size, headless) keeps `requested`.
## A window can never grow past the usable screen, so a scale above this cuts the panels off.
static func fit_ui_scale(requested: float, usable: Vector2i) -> float:
	if usable.x <= 0 or usable.y <= 0:
		return requested
	var fit := minf(float(usable.x) / float(MIN_WINDOW_SIZE.x), float(usable.y) / float(MIN_WINDOW_SIZE.y))
	return minf(requested, maxf(UI_SCALE_MIN, floorf(fit * 100.0) / 100.0))


## Plain words for a lowered scale, or "" when the requested one fits.
static func ui_scale_note(requested: float, applied: float, usable: Vector2i) -> String:
	if applied >= requested - 0.001:
		return ""
	return "Interface scale lowered from %s to %s so the workbench fits this %dx%d screen." % [String.num(requested, 2), String.num(applied, 2), usable.x, usable.y]


## What the workbench said about a lowered scale at the last `apply_ui_scale()`, "" when none.
func ui_scale_message() -> String:
	return _scale_note


## Sets the window's content scale and the sizes that follow it. At `opening` the window is also sized to fit its screen; later
## (the window moved to another screen) it keeps its logical size, clamped to the new screen.
func apply_ui_scale(opening := false) -> void:
	var window := get_window()
	var screen := window.current_screen
	var usable := DisplayServer.screen_get_usable_rect(screen) if screen >= 0 else Rect2i()
	var requested := resolve_ui_scale(screen)
	var next := fit_ui_scale(requested, usable.size)
	_scale_note = ui_scale_note(requested, next, usable.size)
	if not _scale_note.is_empty():
		if has_node("%Status"):
			report(_scale_note, false)
	# Read before the minimum is set: a minimum larger than the window grows it at once, and opening would scale that grown size again.
	var before := Vector2(window.size)
	var logical := before / _ui_scale
	_scale_screen = screen
	_ui_scale = next
	window.content_scale_factor = next
	var minimum := Vector2(MIN_WINDOW_SIZE) * next
	if usable.size != Vector2i.ZERO:
		minimum = minimum.min(Vector2(usable.size))
	window.min_size = Vector2i(minimum.round())
	# A game's window is sized in its own pixels, the workbench's in logical ones.
	var wanted := before * next if opening else logical * next
	wanted = wanted.max(minimum)
	if usable.size != Vector2i.ZERO:
		wanted = wanted.min(Vector2(usable.size) * SCREEN_FILL).max(minimum)
	if Vector2i(wanted.round()) != window.size:
		window.size = Vector2i(wanted.round())
		if usable.size != Vector2i.ZERO:
			window.position = window.position.clamp(usable.position, (usable.end - window.size).max(usable.position))


func ui_scale() -> float:
	return _ui_scale


func _process(_delta: float) -> void:
	_refresh_hint()
	# Moving the window to another screen rescales it (X11 and Windows send no signal for a move between screens).
	if get_window().current_screen != _scale_screen:
		apply_ui_scale()


func _ready() -> void:
	theme = build_theme()
	get_tree().auto_accept_quit = false
	# The workbench lays itself out in the window; a game's stretch settings apply to the game viewport, not to this tool.
	get_window().content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	# A game's integer stretch (`display/window/stretch/scale_mode="integer"`, usual for pixel art) rounds the content scale factor
	# down to a whole number: 1.2 and 1.5 became 1 and the panels were laid out at the window's full size, past the screen.
	get_window().content_scale_stretch = Window.CONTENT_SCALE_STRETCH_FRACTIONAL
	get_window().unresizable = false
	# The scale is the screen's, the way the editor's own is. A game with a small fixed window (320x180 pixel art) must still
	# open a usable tool: the window grows to the minimum and may be resized.
	apply_ui_scale(true)
	get_window().dpi_changed.connect(func() -> void: apply_ui_scale())
	GateriScenarioStore.ensure_directories()
	# The game is shown as a picture, not through a SubViewportContainer: the container keeps a viewport's GUI from taking
	# pushed events (a pointer actor's replay is exactly that), and a recording's events reach the game through custody anyway.
	view_container().texture = game_viewport().get_texture()
	var errors := _instantiate_host()
	runner = GateriScenarioRunner.new()
	runner.name = "GateriScenarioRunner"
	add_child(runner)
	transport = GateriWorkbenchTransport.new()
	recording = GateriWorkbenchRecording.new()
	custody = GateriWorkbenchCustody.new()
	library = GateriWorkbenchLibrary.new()
	timeline = GateriWorkbenchTimeline.new()
	telemetry = GateriWorkbenchTelemetry.new()
	verify = GateriWorkbenchVerify.new()
	host_seams = GateriWorkbenchHostSeams.new()
	for part: Node in [transport, recording, custody, library, timeline, telemetry, verify, host_seams]:
		add_child(part)
	commands.register(&"layout", "Cinema view", "layout", "Hide the panels and show only the game. Esc or the Exit button brings them back.", cycle_layout)
	commands.bind_button(%Cinema as Button, &"layout")
	# Each part finds the others through the shell, so they are bound once every one exists.
	for part: Node in [transport, recording, custody, library, timeline, telemetry, verify, host_seams]:
		part.call("bind_workbench", self)
	(%ViewMenu as MenuButton).get_popup().id_pressed.connect(_on_view_item)
	document_changed.connect(_show_scenario_name)
	for tool: Dictionary in host.workbench_tools() if host != null else []:
		add_view_item(StringName(String(tool.get("id", tool.get("label", "")))), String(tool.get("label", tool.get("id", ""))), tool.get("callable", Callable()) as Callable)
	if host != null:
		# Hidden until the host's answer is known to come from the default, the list that reads this file back.
		add_view_item(&"save_quick_actions", "Save quick actions as JSON", _save_quick_actions, false, false, false)
	if host != null and not host.workbench_help_lines().is_empty():
		report("\n".join(host.workbench_help_lines()), false)
	set_layout(LAYOUT_EDIT)
	_build_hint()
	for error: String in errors:
		report(error, true)
	_build_empty_state()
	_show_scenario_name()
	var wanted := initial_scenario
	if wanted.is_empty() and remember_state:
		wanted = String(_read_state().get_value("workbench", "last_scenario", ""))
	if not wanted.is_empty():
		await get_tree().process_frame
		# A remembered scenario that no longer exists leaves the empty state, without an error.
		if initial_scenario.is_empty() and store.resolve(wanted).is_empty():
			return
		open_scenario(wanted)


## "Save quick actions as JSON" is offered while the host's list is the default one: a host that owns its list never reads the file.
func _refresh_save_actions() -> void:
	if document == null or not has_view_item(&"save_quick_actions"):
		return
	if document.actors.is_empty() and host.actor_adapters().is_empty():
		return
	host.workbench_quick_actions(_first_actor())
	set_view_item_visible(&"save_quick_actions", host.workbench_reads_quick_actions_file())


func _first_actor() -> Dictionary:
	# The file is one list for every actor, so it starts from the first actor's palette.
	var first_actor: Dictionary = document.actors[0] if document != null and not document.actors.is_empty() else {}
	if first_actor.is_empty() and not host.actor_adapters().is_empty():
		first_actor = {"id": String(host.actor_adapters().keys()[0])}
	return first_actor


func _save_quick_actions() -> void:
	var errors := GateriQuickActions.save(host.workbench_quick_actions(_first_actor()))
	report(errors[0] if not errors.is_empty() else "Quick actions saved to %s." % GateriQuickActions.DEFAULT_PATH, not errors.is_empty())


## The viewport the game lives in.
func game_viewport() -> SubViewport:
	return %GameViewport as SubViewport


## The control the game viewport is shown in: custody's coordinate frame.
func view_container() -> TextureRect:
	return %ViewContainer as TextureRect


## Puts `control` in a slot. Returns false, and adds nothing, for a slot that does not exist or a control the slot cannot hold.
## - `left`, `right`: a control beside the library or beside the game view (`right` shows only while it holds something).
## - `bottom_tabs`: a tab. The workbench wraps it in a `ScrollContainer` itself, so no panel can be cropped by its slot.
## - `action_list`: the body of the Actions section. The last control added replaces the read-only outline (the outline is
##   hidden, not freed, and comes back if the control is freed).
## - `view_menu`: a Dictionary `{id, label, callable}` (optionally `checkable`, `checked`) that becomes a View menu item.
## - `tools`: kept for editions that predate `view_menu`. A `Button` becomes a View menu item that presses it; any other control
##   sits in the header.
func add_panel(slot: StringName, control: Variant) -> bool:
	if slot == &"view_menu":
		if not control is Dictionary:
			return false
		var item: Dictionary = control
		add_view_item(StringName(String(item.get("id", item.get("label", "")))), String(item.get("label", "")),
				item.get("callable", Callable()) as Callable, bool(item.get("checkable", false)), bool(item.get("checked", false)))
		return true
	if not control is Control:
		return false
	var panel := control as Control
	match slot:
		&"left":
			(%Left as Control).add_child(panel)
		&"right":
			(%Right as Control).add_child(panel)
		&"action_list":
			_add_action_list(panel)
		&"tools":
			if panel is Button:
				var button := panel as Button
				add_view_item(StringName(button.name), button.text, func() -> void: button.pressed.emit())
				button.hide()
				(%Tools as Control).add_child(button)
			else:
				(%Tools as Control).add_child(panel)
				(%Tools as Control).show()
		&"bottom_tabs":
			var scroll := ScrollContainer.new()
			scroll.name = panel.name
			panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			scroll.add_child(panel)
			(%BottomTabs as TabContainer).add_child(scroll)
		_:
			return false
	return true


func _add_action_list(panel: Control) -> void:
	var holder := %ActionList as Control
	for child: Node in holder.get_children():
		if child is Control:
			(child as Control).visible = false
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
	holder.add_child(panel)
	panel.tree_exited.connect(func() -> void:
		if is_instance_valid(holder) and holder.is_inside_tree():
			(%OutlineTree as Control).visible = true)


## The header names the open scenario. It is not a picker: the Library chooses which scenario is open.
func _show_scenario_name() -> void:
	var label := %ScenarioName as Label
	var new_take := transport != null and transport.has_new_take()
	# `*` is unsaved edits, which the unsaved guard protects. A new take is named apart: it is already a file in the Library, so
	# leaving it unkept loses nothing, and Save keeps it.
	label.text = (document.name + (" (new take)" if new_take else "") + (" *" if dirty else "")) if document != null else ""
	label.tooltip_text = document_path if not document_path.is_empty() else label.text
	get_window().title = "%s - Gateri Workbench" % label.text if document != null else "Gateri Workbench"
	if new_take:
		label.tooltip_text += "\nA new take is not kept yet: Save keeps it, Revert to original drops it."
	if _empty_label != null:
		_empty_label.visible = document == null
		_empty_label.get_parent().visible = document == null


## Sets or clears the unsaved mark. Every edit to the open document (the recipe editor, an actor added, a stage changed) goes through here.
func mark_dirty(on := true) -> void:
	if dirty == on or (on and document == null):
		return
	dirty = on
	_show_scenario_name()
	dirty_changed.emit()


## The centred message the game frame shows while no scenario is open, on the workbench's own panel: the game's clear colour
## behind it could be any colour (a sky blue made the muted text unreadable).
func _build_empty_state() -> void:
	var cover := Panel.new()
	cover.name = "EmptyStateCover"
	cover.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cover.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	view_container().add_child(cover)
	_empty_label = Label.new()
	_empty_label.name = "EmptyState"
	_empty_label.text = EMPTY_STATE_TEXT
	_empty_label.theme_type_variation = &"MutedLabel"
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_empty_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cover.add_child(_empty_label)


func _read_state() -> ConfigFile:
	var config := ConfigFile.new()
	config.load(CONFIG_PATH)
	return config


func _write_state() -> void:
	if not remember_state or document_path.is_empty():
		return
	var config := _read_state()
	config.set_value("workbench", "last_scenario", document_path)
	DirAccess.make_dir_recursive_absolute(CONFIG_PATH.get_base_dir())
	config.save(CONFIG_PATH)


# ---- The View menu ----

func add_view_item(id: StringName, label: String, callable: Callable, checkable := false, checked := false, shown := true) -> void:
	for item: Dictionary in _view_items:
		if item["id"] == id:
			return
	_view_items.append({"id": id, "label": label, "callable": callable, "checkable": checkable, "checked": checked, "visible": shown})
	_rebuild_view_menu()


func has_view_item(id: StringName) -> bool:
	for item: Dictionary in _view_items:
		if item["id"] == id:
			return true
	return false


func view_item_shown(id: StringName) -> bool:
	for item: Dictionary in _view_items:
		if item["id"] == id:
			return bool(item["visible"])
	return false


func set_view_item_visible(id: StringName, shown: bool) -> void:
	for item: Dictionary in _view_items:
		if item["id"] == id:
			item["visible"] = shown
	_rebuild_view_menu()


func set_view_item_checked(id: StringName, checked: bool) -> void:
	for item: Dictionary in _view_items:
		if item["id"] == id:
			item["checked"] = checked
	_rebuild_view_menu()


## The labels of the items the View menu shows now, in order.
func view_menu_labels() -> PackedStringArray:
	var labels := PackedStringArray()
	for item: Dictionary in _view_items:
		if bool(item["visible"]):
			labels.append(String(item["label"]))
	return labels


func _rebuild_view_menu() -> void:
	var popup := (%ViewMenu as MenuButton).get_popup()
	popup.clear()
	for index in _view_items.size():
		var item: Dictionary = _view_items[index]
		if not bool(item["visible"]):
			continue
		popup.add_item(String(item["label"]), index)
		if bool(item["checkable"]):
			popup.set_item_as_checkable(popup.item_count - 1, true)
			popup.set_item_checked(popup.item_count - 1, bool(item["checked"]))
	(%ViewMenu as Control).visible = popup.item_count > 0


func _on_view_item(index: int) -> void:
	var item: Dictionary = _view_items[index]
	if bool(item["checkable"]):
		item["checked"] = not bool(item["checked"])
		_rebuild_view_menu()
		(item["callable"] as Callable).call(bool(item["checked"]))
	else:
		(item["callable"] as Callable).call()


func layout() -> StringName:
	return _layout


## Edit shows everything; record shows the game, the transport and the status bar; cinema shows the game alone. A recording always
## switches to record and restores the layout it came from, so nothing but the game is redrawn while it matters.
func set_layout(next: StringName) -> void:
	_layout = next
	var edit := next == LAYOUT_EDIT
	(%Left as Control).visible = edit
	(%Right as Control).visible = edit and (%Right as Control).get_child_count() > 0
	(%BottomTabs as Control).visible = edit
	(%HeaderBar as Control).visible = edit
	# The record layout keeps the transport and the status bar, so a take can be stopped and read; cinema shows the game alone.
	var bars := next != LAYOUT_CINEMA
	(%Transport as Control).visible = bars
	(%StatusBar as Control).visible = bars
	_refresh_countdown_visibility()


func cycle_layout() -> void:
	if recording != null and recording.is_recording():
		set_layout(LAYOUT_RECORD if _layout != LAYOUT_RECORD else LAYOUT_CINEMA)
	else:
		set_layout(LAYOUT_CINEMA if _layout == LAYOUT_EDIT else LAYOUT_EDIT)
	_refresh_countdown_visibility()


## The countdown overlay shows while a take is counting down, and never in the cinema layout, which shows the game alone.
func _refresh_countdown_visibility() -> void:
	(%CountdownOverlay as Control).visible = _countdown_text != "" and _layout != LAYOUT_CINEMA


## Shows the pre-take countdown over the game frame: `seconds` is the whole seconds left, 0 or below hides it.
func show_countdown(seconds: int) -> void:
	_countdown_text = "" if seconds <= 0 else str(seconds)
	if seconds > 0:
		(%CountdownNumber as Label).text = _countdown_text
		(%CountdownLine as Label).text = "Recording starts in %d s. Hands on the controls." % seconds
	_refresh_countdown_visibility()
	if transport != null:
		transport.refresh()


## What the recording session says about the take while it runs; empty once it ends, when the status bar describes the take in hand.
func set_take_note(text: String) -> void:
	if text != _take_note:
		_take_note = text
		refresh_take_state()


## The take state in the status bar: the live note, else whether the selected take is kept.
func refresh_take_state() -> void:
	_show_scenario_name()
	var text := _take_note
	if text.is_empty() and library != null:
		if library.has_fresh_take():
			text = "Take not kept yet"
		elif library.selected_kind() == GateriWorkbenchLibrary.KIND_KEPT:
			text = "Take kept as %s" % library.selected_path().get_file().trim_suffix(".tape.json")
	var label := %TakeState as Label
	if label.text != text:
		label.text = text
		label.tooltip_text = text


## A line for the operator: the status strip and the diagnostics tab; a headless run also prints it, so a contract can read it.
func report(text: String, is_error := false) -> void:
	(%Status as Label).text = text
	(%Status as Label).tooltip_text = text
	(%Status as Label).modulate = Color(1.0, 0.55, 0.5) if is_error else Color.WHITE
	_log.append(("ERROR " if is_error else "") + text)
	if _log.size() > LOG_LINES:
		_log = _log.slice(_log.size() - LOG_LINES)
	if DisplayServer.get_name() == "headless":
		print("WORKBENCH %s%s" % ["ERROR " if is_error else "", text])
	reported.emit(text, is_error)


func log_lines() -> PackedStringArray:
	return _log


# ---- The document and the world ----

## Opens a scenario by id, name or path. Returns false (and says why) when it cannot be opened.
func open_scenario(identifier: String) -> bool:
	var path := store.resolve(identifier)
	if path.is_empty():
		report("No scenario matched '%s'." % identifier, true)
		return false
	return open_path(path)


func open_path(path: String) -> bool:
	var loaded := store.load_document(path)
	var errors := loaded.get("errors", PackedStringArray()) as PackedStringArray
	if not errors.is_empty():
		report("Scenario %s is invalid: %s" % [path.get_file(), errors[0]], true)
		return false
	set_document(loaded["document"] as GateriScenarioDocument, path)
	return true


func set_document(next: GateriScenarioDocument, path: String) -> void:
	if recording != null and recording.is_recording():
		return
	if runner.state in [GateriScenarioRunner.State.RUNNING, GateriScenarioRunner.State.PAUSED]:
		runner.stop(&"aborted")
	document = next
	document_path = path
	dirty = false
	apply_document()
	document_changed.emit()


## Sizes the gameplay viewport (and the frame that shows it) before a world is built in it; the size is part of what a recording is.
func size_game_viewport(size: Vector2i) -> void:
	var viewport := game_viewport()
	if viewport.size == size:
		return
	viewport.size = size
	(%Frame as AspectRatioContainer).ratio = float(size.x) / float(maxi(1, size.y))


## Builds the document's world again and compiles it: what every run starts from, so a run begins where its replay begins.
## `for_tape` is the tape about to be replayed: the viewport takes its recorded size. Returns false, and says why, when the host refused the document.
func apply_document(for_tape: GateriScenarioTape = null) -> bool:
	if document == null or host == null:
		return false
	var viewport_refusal := GateriScenarioViewport.refusal(document, for_tape)
	if not viewport_refusal.is_empty():
		report(viewport_refusal, true)
		return false
	size_game_viewport(GateriScenarioViewport.resolve(document, for_tape, host.viewport_size()))
	var errors := host.build_world(document)
	host.bind_world(runner)
	# The identities a take or a replay binds to are read here, outside a run, so a host that measures them once pays on opening
	# a scenario and not in the first run's end frame (measured at 164 ms on a large content tree).
	_refresh_save_actions()
	document.content_hash()
	host.content_hash()
	host.rules_domains(document)
	host.runtime_domain()
	for error: String in errors:
		report("The world could not be set up: %s. Check build_world() in your host." % error, true)
	recompile()
	return errors.is_empty()


func recompile() -> void:
	if document == null:
		program = null
		return
	var profiles: Dictionary = {}
	var adapters := host.actor_adapters()
	for actor: Dictionary in document.actors:
		var actor_id := StringName(actor.get("id", ""))
		if adapters.has(actor_id):
			profiles[actor_id] = (adapters[actor_id] as GateriScenarioActorAdapter).channel_profile()
		else:
			profiles[actor_id] = host.channel_profile_for(actor)
	program = GateriScenarioCompiler.compile(document, profiles)
	for error: String in program.errors:
		report("The scenario does not compile: %s" % error, true)


## The tape in hand changed (a recording finished or a file was loaded).
func set_tape(next: GateriScenarioTape, recorded: bool) -> void:
	tape = next
	if recorded:
		source_tape = next
	tape_changed.emit()
	refresh_take_state()


## What the tape header binds a run to, read only from the host: never a game registry.
func initial_semantic_state() -> Dictionary:
	var semantic: Dictionary = {}
	var adapters := host.actor_adapters()
	for actor_id: StringName in adapters.keys():
		semantic[String(actor_id)] = (adapters[actor_id] as GateriScenarioActorAdapter).checkpoint_state()
	return semantic


# ---- Lifecycle ----

## Ends the session cleanly: the runner, the host and the world it built, and the frees they queue. A headless caller awaits it
## and quits; an editor window just closes.
func shutdown() -> void:
	if _shutting_down:
		return
	_shutting_down = true
	_write_state()
	if recording != null and recording.is_recording():
		recording.finish(&"shutdown")
	if recording != null:
		recording.wait_for_write()
	var live_playbacks := GateriScenarioProcessExit.live_audio_playbacks(get_tree())
	runner.dispose()
	var release := Callable()
	if is_instance_valid(host):
		host.teardown()
		release = host.release_after_free()
	document = null
	program = null
	tape = null
	source_tape = null
	runner.queue_free()
	if is_instance_valid(host):
		host.queue_free()
	runner = null
	host = null
	await get_tree().process_frame
	if release.is_valid():
		release.call()
	await GateriScenarioProcessExit.drain(get_tree(), live_playbacks)
	_shut_down = true


## The window's close is held until `shutdown()` has released what the world holds: the engine would otherwise accept the close in
## the same frame, before the frame `shutdown()` waits for, and a closed window could print leak lines at exit.
func _notification(what: int) -> void:
	if what != NOTIFICATION_WM_CLOSE_REQUEST:
		return
	if not _shutting_down:
		request_close(_close_after_shutdown)
	elif _shut_down:
		get_tree().quit()


## The window was asked to close. With unsaved changes it asks Save, Discard or Cancel first, and only Save (when the save worked)
## and Discard run `closer`; without them `closer` runs at once. A contract passes its own `closer`.
func request_close(closer: Callable) -> void:
	if dirty and library != null:
		library.guard_unsaved(closer)
	else:
		closer.call()


func _close_after_shutdown() -> void:
	await shutdown()
	get_tree().quit()


func _instantiate_host() -> PackedStringArray:
	var path := String(ProjectSettings.get_setting(GateriScenarioProof.HOST_SCENE_SETTING, ""))
	var scene := load(path) as PackedScene if not path.is_empty() else null
	var instance: Node = scene.instantiate() if scene != null else null
	if not instance is GateriScenarioHost:
		if instance != null:
			instance.free()
		return PackedStringArray(["%s names no scene whose root is a GateriScenarioHost (%s)." % [GateriScenarioProof.HOST_SCENE_SETTING, path]])
	host = instance as GateriScenarioHost
	# The game pauses with the tree; the workbench and its runner do not.
	host.process_mode = Node.PROCESS_MODE_PAUSABLE
	var viewport := game_viewport()
	# The viewport sits beside the host, not under it, so it needs the same mode or the game's nodes keep stepping through a
	# countdown or a pause (a host's own `bind()` no longer sets it).
	viewport.process_mode = Node.PROCESS_MODE_PAUSABLE
	viewport.size = host.viewport_size()
	viewport.world_3d = World3D.new()
	(%Frame as AspectRatioContainer).ratio = float(viewport.size.x) / float(maxi(1, viewport.size.y))
	add_child(host)
	return host.bind(viewport)


var _hint: Label
var _exit_cinema: Button


## A one-line banner at the top of the game frame for the two states where the usual controls are hidden or swallowed: a take
## being recorded (the mouse cannot reach Stop, the keys can) and the cinema layout (the header with its Layout button is hidden).
func _build_hint() -> void:
	_hint = Label.new()
	_hint.name = "StateHint"
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.add_theme_color_override("font_color", Color(1, 0.85, 0.85))
	_hint.add_theme_color_override("font_outline_color", Color(0.45, 0.05, 0.05))
	_hint.add_theme_constant_override("outline_size", 6)
	_hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 8)
	_hint.visible = false
	add_child(_hint)
	_exit_cinema = Button.new()
	_exit_cinema.name = "ExitCinema"
	_exit_cinema.text = "Exit cinema view"
	_exit_cinema.focus_mode = Control.FOCUS_NONE
	_exit_cinema.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 8)
	_exit_cinema.visible = false
	_exit_cinema.pressed.connect(cycle_layout)
	add_child(_exit_cinema)


func _refresh_hint() -> void:
	if _hint == null:
		return
	var text := ""
	if recording != null and recording.is_recording():
		text = "Recording. Press Stop, %s or %s to stop." % [OS.get_keycode_string(custody.key_record), OS.get_keycode_string(custody.key_stop)]
	elif _layout == LAYOUT_CINEMA:
		text = "Cinema view. Press Esc or %s to bring the controls back." % OS.get_keycode_string(custody.key_layout)
	_hint.text = text
	_hint.visible = text != ""
	_exit_cinema.visible = _layout == LAYOUT_CINEMA and not (recording != null and recording.is_recording())
