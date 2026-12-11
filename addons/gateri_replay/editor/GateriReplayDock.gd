@tool
extends EditorDock
## The Scenarios dock: a results tree, an output pane, a status bar and a toolbar over `GateriReplayDockModel`. It draws the model
## and forwards clicks; it holds no state the model does not, so redrawing from `model.rows` after any signal gives the same
## tree. Built in code (the layout is a handful of containers), so the dock is one script.

const Model := preload("res://addons/gateri_replay/editor/model/GateriReplayDockModel.gd")
const Reader := preload("res://addons/gateri_replay/editor/model/GateriReplayVerdictReader.gd")
const Slots := preload("res://addons/gateri_replay/editor/GateriReplayDockSlots.gd")

const SESSION_FILE := "last_session.json"
const OUTPUT_LINE_LIMIT := 5000
const REDRAW_INTERVAL_MSEC := 100
const REFRESH_DEBOUNCE_S := 0.5
const GROUPS := [["builtin", "Built-in"], ["project", "Project"], ["personal", "Personal"], ["run", "Runs"]]
const FILTERS := ["All", "Failed", "Passed"]

const MENU_RUN := 0
const MENU_VERIFY := 1
const MENU_FOLDER := 2
const MENU_COPY := 3
const MENU_ACTION_BASE := 100

var model: Model

var _tree: Tree
var _slots_queued := false
## Row id -> its TreeItem, and the ids drawn in order: an unchanged list is updated in place, never rebuilt.
var _items := {}
var _drawn: Array[int] = []
var _output: RichTextLabel
var _tabs: TabContainer
var _status: Label
var _progress: ProgressBar
var _elapsed: Label
var _filter: OptionButton
var _search: LineEdit
var _slot_toolbar: HBoxContainer
var _buttons := {}
var _menu: PopupMenu
var _menu_row := -1
var _menu_actions: Array[Dictionary] = []
var _debounce: Timer
var _dirty := true
var _last_redraw := 0
var _output_lines := 0
var _shown_log := ""


func _init() -> void:
	title = "Scenarios"
	layout_key = "gateri_replay_scenarios"
	default_slot = EditorDock.DOCK_SLOT_BOTTOM
	model = Model.new()
	model.before_session = _save_open_files


func _ready() -> void:
	_build()
	model.configure({})
	model.rows_changed.connect(func(_ids: PackedInt32Array) -> void: _dirty = true)
	model.output_line.connect(_append_output)
	model.session_finished.connect(_on_session_finished)
	ProjectSettings.settings_changed.connect(func() -> void:
		if not model.is_busy():
			model.configure({}))
	Slots.instance().changed.connect(_queue_slot_rebuild)
	_rebuild_slots()
	model.load_session(model.runs_root().path_join(SESSION_FILE))
	model.discover()
	var filesystem := EditorInterface.get_resource_filesystem()
	if filesystem != null:
		filesystem.filesystem_changed.connect(_debounce.start.bind(REFRESH_DEBOUNCE_S))
	_redraw()


func _exit_tree() -> void:
	if model != null:
		model.cancel()


func _process(_delta: float) -> void:
	model.poll(Time.get_ticks_msec())
	if _dirty and Time.get_ticks_msec() - _last_redraw >= REDRAW_INTERVAL_MSEC:
		_redraw()


# --- building ------------------------------------------------------------------------------------------------------------

func _build() -> void:
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(root)

	var toolbar := HBoxContainer.new()
	root.add_child(toolbar)
	for entry: Array in [["run_all", "Run all", "Play"], ["run_selected", "Run selected", "PlayScene"], ["rerun_failed", "Re-run failed", "Reload"],
			["rerun_last", "Re-run last", "Loop"], ["stop", "Stop", "Stop"]]:
		var button := Button.new()
		button.text = entry[1]
		button.icon = _icon(entry[2])
		button.pressed.connect(model.execute.bind(StringName(entry[0])))
		toolbar.add_child(button)
		_buttons[entry[0]] = button
	_filter = OptionButton.new()
	for name: String in FILTERS:
		_filter.add_item(name)
	_filter.item_selected.connect(func(_at: int) -> void: _dirty = true)
	toolbar.add_child(_filter)
	_search = LineEdit.new()
	_search.placeholder_text = "Search"
	_search.clear_button_enabled = true
	_search.custom_minimum_size.x = 160
	_search.text_changed.connect(func(_text: String) -> void: _dirty = true)
	toolbar.add_child(_search)
	var refresh := Button.new()
	refresh.icon = _icon("Reload")
	refresh.tooltip_text = "Refresh the scenario list"
	refresh.pressed.connect(func() -> void:
		if not model.is_busy():
			model.discover())
	toolbar.add_child(refresh)
	_slot_toolbar = HBoxContainer.new()
	_slot_toolbar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_slot_toolbar.alignment = BoxContainer.ALIGNMENT_END
	toolbar.add_child(_slot_toolbar)

	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(split)
	_tree = Tree.new()
	_tree.columns = 2
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_MULTI
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, 70)
	_tree.custom_minimum_size.x = 360
	_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tree.allow_rmb_select = true
	_tree.multi_selected.connect(func(_item: TreeItem, _column: int, _selected: bool) -> void: _on_selection_changed())
	_tree.item_selected.connect(_on_selection_changed)
	_tree.item_activated.connect(_on_item_activated)
	_tree.item_mouse_selected.connect(_on_item_mouse_selected)
	split.add_child(_tree)
	_tabs = TabContainer.new()
	_tabs.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tabs.custom_minimum_size.x = 320
	split.add_child(_tabs)
	_output = RichTextLabel.new()
	_output.name = "Output"
	_output.scroll_following = true
	_output.selection_enabled = true
	_output.context_menu_enabled = true
	_tabs.add_child(_output)

	var bar := HBoxContainer.new()
	root.add_child(bar)
	_status = Label.new()
	_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(_status)
	_progress = ProgressBar.new()
	_progress.custom_minimum_size.x = 220
	_progress.show_percentage = false
	bar.add_child(_progress)
	_elapsed = Label.new()
	_elapsed.custom_minimum_size.x = 70
	bar.add_child(_elapsed)

	_menu = PopupMenu.new()
	_menu.id_pressed.connect(_on_menu_chosen)
	add_child(_menu)
	_debounce = Timer.new()
	_debounce.one_shot = true
	_debounce.timeout.connect(func() -> void:
		if not model.is_busy():
			model.discover())
	add_child(_debounce)


## A companion registers several entries in a row; one deferred rebuild per burst keeps the old panel's name from
## colliding with its replacement's, which the engine would resolve by renaming the new tab.
func _queue_slot_rebuild() -> void:
	if not _slots_queued:
		_slots_queued = true
		_rebuild_slots.call_deferred()


func _rebuild_slots() -> void:
	_slots_queued = false
	for child: Node in _slot_toolbar.get_children():
		_slot_toolbar.remove_child(child)
		child.queue_free()
	for at: int in range(_tabs.get_child_count() - 1, 0, -1):
		var old := _tabs.get_child(at)
		_tabs.remove_child(old)
		old.queue_free()
	var slots := Slots.instance()
	for entry: Dictionary in slots.entries(&"toolbar"):
		var button := Button.new()
		button.text = String(entry.get("text", entry["id"]))
		if entry.get("icon", null) is Texture2D:
			button.icon = entry["icon"]
		button.tooltip_text = String(entry.get("tooltip", ""))
		button.pressed.connect((entry["command"] as Callable).bind(model))
		_slot_toolbar.add_child(button)
	for entry: Dictionary in slots.entries(&"side_panel"):
		var panel := (entry["scene"] as PackedScene).instantiate()
		panel.name = String(entry.get("title", entry["id"]))
		if panel.has_method("set_model"):
			panel.call("set_model", model)
		_tabs.add_child(panel)
		_tabs.set_tab_title(_tabs.get_tab_idx_from_control(panel), String(entry.get("title", entry["id"])))


# --- drawing -------------------------------------------------------------------------------------------------------------

func _redraw() -> void:
	_dirty = false
	_last_redraw = Time.get_ticks_msec()
	var query := _search.text.strip_edges().to_lower()
	var wanted: Array[int] = []
	for id: int in model.order:
		var row := model.row_of(id)
		if int(row["parent"]) < 0 and _shown(row, query):
			_collect(id, wanted)
	if wanted == _drawn and not _items.is_empty():
		for id: int in wanted:
			_fill_item(_items[id], model.row_of(id))
		_update_groups()
	else:
		_rebuild_tree(wanted)
	_update_status()
	_update_buttons()


func _collect(id: int, into: Array[int]) -> void:
	into.append(id)
	for child_id: int in model.children_of(id):
		_collect(child_id, into)


## The set of rows changed (a filter, a new session): rebuild, keeping the first visible row in view and the groups the user folded.
func _rebuild_tree(wanted: Array[int]) -> void:
	var kept := {}
	for id: int in model.selection:
		kept[id] = true
	var folded := {}
	var previous: TreeItem = _tree.get_root()
	if previous != null:
		for group: TreeItem in previous.get_children():
			folded[group.get_text(0).get_slice(" (", 0)] = group.collapsed
	var top_id := -1
	var top: TreeItem = _tree.get_item_at_position(Vector2(4, 4)) if previous != null else null
	if top != null and top.get_metadata(0) != null:
		top_id = int(top.get_metadata(0))
	_tree.clear()
	_items.clear()
	_drawn = wanted
	var root := _tree.create_item()
	var groups := {}
	for pair: Array in GROUPS:
		var group := _tree.create_item(root)
		group.set_text(0, pair[1])
		group.set_selectable(0, false)
		group.set_selectable(1, false)
		group.collapsed = bool(folded.get(String(pair[1]), false))
		groups[pair[0]] = group
	for id: int in wanted:
		var row := model.row_of(id)
		if int(row["parent"]) >= 0:
			continue
		_add_item(groups.get(String(row["origin"]), groups["project"]), row, kept)
	_update_groups()
	if _items.has(top_id):
		_tree.scroll_to_item.call_deferred(_items[top_id])


func _update_groups() -> void:
	var root := _tree.get_root()
	if root == null:
		return
	var at := 0
	for group: TreeItem in root.get_children():
		group.set_text(0, "%s (%d)" % [GROUPS[at][1], group.get_child_count()])
		at += 1


func _add_item(parent: TreeItem, row: Dictionary, kept: Dictionary) -> void:
	var item := _tree.create_item(parent)
	_items[int(row["id"])] = item
	item.set_metadata(0, int(row["id"]))
	_fill_item(item, row)
	if kept.has(int(row["id"])):
		item.select(0)
	for child_id: int in model.children_of(int(row["id"])):
		_add_item(item, model.row_of(child_id), kept)


func _fill_item(item: TreeItem, row: Dictionary) -> void:
	var state := int(row["state"])
	item.set_text(0, String(row["label"]))
	item.set_icon(0, _state_icon(state))
	var color := _state_color(state)
	if color != Color.TRANSPARENT:
		item.set_custom_color(0, color)
	else:
		item.clear_custom_color(0)
	item.set_tooltip_text(0, "%s\n%s\n%s" % [row["path"], Reader.state_name(state), row["reason"]])
	if int(row["elapsed_ms"]) > 0:
		item.set_text(1, "%.1fs" % (int(row["elapsed_ms"]) / 1000.0))
		item.set_text_alignment(1, HORIZONTAL_ALIGNMENT_RIGHT)
	else:
		item.set_text(1, "")


func _shown(row: Dictionary, query: String) -> bool:
	var state := int(row["state"])
	var passed := state == Reader.State.PASSED
	var failed := state not in [Reader.State.IDLE, Reader.State.QUEUED, Reader.State.RUNNING, Reader.State.PASSED]
	match _filter.selected:
		1:
			if not failed:
				return false
		2:
			if not passed:
				return false
	return query.is_empty() or String(row["label"]).to_lower().contains(query) or String(row["path"]).to_lower().contains(query)


func _update_status() -> void:
	var summary := model.summary()
	var parts := PackedStringArray()
	var counts: Dictionary = summary["counts"]
	for name: String in Reader.State.keys():
		if counts.has(name) and name != "IDLE":
			parts.append("%s %d" % [name.capitalize().replace("_", " "), int(counts[name])])
	_status.text = "  ".join(parts) if not parts.is_empty() else "No results yet"
	_progress.max_value = maxi(int(summary["steps_total"]), 1)
	_progress.value = int(summary["steps_done"])
	_elapsed.text = "%.1fs" % (maxi(int(summary["elapsed_ms"]), 0) / 1000.0)


func _update_buttons() -> void:
	var busy := model.is_busy()
	for id: String in ["run_all", "run_selected", "rerun_failed", "rerun_last"]:
		(_buttons[id] as Button).disabled = busy
	(_buttons["stop"] as Button).disabled = not busy


# --- output and selection ------------------------------------------------------------------------------------------------

func _append_output(_job_id: int, line: String, is_stderr: bool) -> void:
	if is_stderr:
		_output.push_color(_error_color())
	_output.add_text(line + "\n")
	if is_stderr:
		_output.pop()
	_output_lines += 1
	if _output_lines > OUTPUT_LINE_LIMIT:
		_output.remove_paragraph(0)
		_output_lines -= 1


func _on_session_finished(_summary: Dictionary) -> void:
	model.save_session(model.runs_root().path_join(SESSION_FILE))
	_dirty = true


func _on_selection_changed() -> void:
	var ids := PackedInt32Array()
	var item := _tree.get_next_selected(null)
	while item != null:
		if item.get_metadata(0) != null:
			ids.append(int(item.get_metadata(0)))
		item = _tree.get_next_selected(item)
	model.set_selection(ids)
	if ids.size() == 1 and not model.is_busy():
		_show_log(model.row_of(ids[0]), "")


## Shows a finished row's log, from the file (the full evidence); `focus` scrolls to the first line holding it.
func _show_log(row: Dictionary, focus: String) -> void:
	var path := String(row.get("log_path", ""))
	if path.is_empty() and not String(row.get("output_dir", "")).is_empty():
		for child_id: int in model.children_of(int(row["id"])):
			path = String(model.row_of(child_id)["log_path"])
			if not path.is_empty():
				break
	if path.is_empty() or not FileAccess.file_exists(path):
		return
	var lines := FileAccess.get_file_as_string(path).split("\n")
	var shown := lines.slice(maxi(lines.size() - OUTPUT_LINE_LIMIT, 0))
	_output.clear()
	_output_lines = shown.size()
	_output.add_text("\n".join(shown))
	_shown_log = path
	if not focus.is_empty():
		for at: int in shown.size():
			if shown[at].contains(focus):
				_output.scroll_following = false
				_output.scroll_to_line(at)
				return
	_output.scroll_following = true


func _on_item_activated() -> void:
	var item := _tree.get_selected()
	if item == null or item.get_metadata(0) == null:
		return
	var row := model.row_of(int(item.get_metadata(0)))
	var path := String(row["path"])
	if row["kind"] == "divergence":
		var tape := ProjectSettings.localize_path(String(row["output_dir"]).path_join("tape.json"))
		if tape.begins_with("res://"):
			EditorInterface.select_file(tape)
		_show_log(row, "diverged at tick")
		return
	if path.begins_with("res://") and FileAccess.file_exists(path):
		EditorInterface.select_file(path)


# --- row menu ------------------------------------------------------------------------------------------------------------

func _on_item_mouse_selected(_position: Vector2, button: int) -> void:
	if button != MOUSE_BUTTON_RIGHT:
		return
	var item := _tree.get_selected()
	if item == null or item.get_metadata(0) == null:
		return
	_menu_row = int(item.get_metadata(0))
	var row := model.row_of(_menu_row)
	_menu.clear()
	_menu_actions.clear()
	var busy := model.is_busy()
	var top := int(row["parent"]) < 0
	if top and row["kind"] == "scenario":
		_menu.add_item("Run", MENU_RUN)
		_menu.set_item_disabled(_menu.get_item_index(MENU_RUN), busy)
	if top and (row["kind"] == "tape" or FileAccess.file_exists(String(row["output_dir"]).path_join("tape.json"))):
		_menu.add_item("Verify", MENU_VERIFY)
		_menu.set_item_disabled(_menu.get_item_index(MENU_VERIFY), busy)
	if not String(row["output_dir"]).is_empty():
		_menu.add_item("Show output folder", MENU_FOLDER)
	if not model.command_line(_menu_row).is_empty():
		_menu.add_item("Copy command line", MENU_COPY)
	var first := true
	for entry: Dictionary in Slots.instance().entries(&"row_action"):
		if (entry["accepts"] as Callable).call(row):
			if first and _menu.item_count > 0:
				_menu.add_separator()
			first = false
			_menu.add_item(String(entry.get("text", entry["id"])), MENU_ACTION_BASE + _menu_actions.size())
			_menu_actions.append(entry)
	if _menu.item_count > 0:
		_menu.popup(Rect2i(Vector2i(DisplayServer.mouse_get_position()), Vector2i.ZERO))


func _on_menu_chosen(id: int) -> void:
	var row := model.row_of(_menu_row)
	if row.is_empty():
		return
	match id:
		MENU_RUN:
			model.run_scenarios(PackedStringArray([String(row["path"])]))
		MENU_VERIFY:
			var tape := String(row["path"]) if row["kind"] == "tape" else String(row["output_dir"]).path_join("tape.json")
			model.verify_tapes(PackedStringArray([tape]))
		MENU_FOLDER:
			OS.shell_show_in_file_manager(String(row["output_dir"]))
		MENU_COPY:
			DisplayServer.clipboard_set(model.command_line(_menu_row))
		_:
			var at := id - MENU_ACTION_BASE
			if at >= 0 and at < _menu_actions.size():
				(_menu_actions[at]["run"] as Callable).call(model, row)


# --- editor files and theme ----------------------------------------------------------------------------------------------

## A child engine reads the files on disk, so an unsaved edit would be invisible to it.
func _save_open_files() -> void:
	EditorInterface.save_all_scenes()
	var scripts := EditorInterface.get_script_editor()
	if scripts != null:
		scripts.save_all_scripts()


func _icon(name: String) -> Texture2D:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_icon(name, &"EditorIcons") if theme != null and theme.has_icon(name, &"EditorIcons") else null


func _state_icon(state: int) -> Texture2D:
	match state:
		Reader.State.PASSED:
			return _icon("StatusSuccess")
		Reader.State.DIVERGED, Reader.State.FAILED, Reader.State.ERROR, Reader.State.STATE_LEAK:
			return _icon("StatusError")
		Reader.State.REFUSED, Reader.State.FOREIGN_DOMAIN:
			return _icon("StatusWarning")
		Reader.State.CANCELLED:
			return _icon("Stop")
		Reader.State.RUNNING:
			return _icon("Play")
		Reader.State.QUEUED:
			return _icon("Time")
	return null


func _state_color(state: int) -> Color:
	match state:
		Reader.State.PASSED:
			return _theme_color("success_color")
		Reader.State.DIVERGED, Reader.State.FAILED, Reader.State.ERROR, Reader.State.STATE_LEAK:
			return _theme_color("error_color")
		Reader.State.REFUSED, Reader.State.FOREIGN_DOMAIN:
			return _theme_color("warning_color")
	return Color.TRANSPARENT


func _error_color() -> Color:
	var color := _theme_color("error_color")
	return color if color != Color.TRANSPARENT else Color.INDIAN_RED


func _theme_color(name: String) -> Color:
	var theme := EditorInterface.get_editor_theme()
	return theme.get_color(name, &"Editor") if theme != null and theme.has_color(name, &"Editor") else Color.TRANSPARENT
