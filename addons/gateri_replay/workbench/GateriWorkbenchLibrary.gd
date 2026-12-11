class_name GateriWorkbenchLibrary
extends Node
## The scenario library and the read-only outline of the open scenario. The library lists the three roots (built-in, project,
## personal); built-ins are read-only and every other action goes through `GateriScenarioStore`, which writes atomically and
## refuses to overwrite a file that changed on disk. The outline lists one actor's blocks with their planned timing and flags,
## so a take can be read without an editor: authoring blocks is a separate panel an edition adds through `add_panel()`.

## A scenario was written to `path` by Save, Save as or Rename; panels that edit the open scenario use it to clear their unsaved mark.
signal saved(path: String)

## Each action: label, icon, tooltip, and whether the toolbar shows it (the rest sit in the More menu, in this order).
const ACTIONS: Array[Dictionary] = [
	{"label": "New", "icon": "new", "tip": "Start a new scenario from the host's template.", "bar": true},
	{"label": "Open", "icon": "open", "tip": "Open the selected scenario.", "bar": true},
	{"label": "Save", "icon": "save", "tip": "Save the open scenario. With a new take selected, keep that take as the scenario's recording.", "bar": true},
	{"label": "Duplicate", "icon": "duplicate", "tip": "Make a personal copy of the open scenario.", "bar": true},
	{"label": "Delete", "icon": "delete", "tip": "Delete the selected scenario with its kept take, or the selected take.", "bar": true},
	{"label": "Keep take", "icon": "save", "tip": "Keep the selected new take as the scenario's exact recording.", "bar": false},
	{"label": "Save as", "icon": "save", "tip": "Save the scenario under a new name in your personal library.", "bar": false},
	{"label": "Rename", "icon": "", "tip": "Rename the open scenario.", "bar": false},
	{"label": "Import", "icon": "load", "tip": "Add a scenario file to your personal library.", "bar": false},
	{"label": "Export", "icon": "save", "tip": "Write the open scenario to a file of your choice.", "bar": false},
]
const NEW_TAKE_COLOR := Color(0.62, 0.66, 0.72)
const KIND_SCENARIO: StringName = &"scenario"
const KIND_KEPT: StringName = &"kept"
const KIND_NEW: StringName = &"new"
const KIND_ORPHAN: StringName = &"orphan"
const READ_ONLY_WHY := "Built-in scenarios are read-only. Save as makes your own copy."

var _wb: GateriWorkbench
var _tree: Tree
var _outline: Tree
var _actors: OptionButton
var _prompt: ConfirmationDialog
var _prompt_field: LineEdit
var _prompt_action := Callable()
var _file_dialog: FileDialog
var _unsaved_dialog: ConfirmationDialog
var _unsaved_proceed := Callable()
## Library row by file path: `{kind, scenario}` for a take, `{kind, entry}` for a scenario. Rebuilt by `refresh()`.
var _rows: Dictionary = {}


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	_tree = _wb.get_node("%LibraryTree") as Tree
	_outline = _wb.get_node("%OutlineTree") as Tree
	_actors = _wb.get_node("%ActorSelect") as OptionButton
	_tree.item_activated.connect(func() -> void: open_selected())
	_tree.item_selected.connect(_refresh_buttons)
	_tree.nothing_selected.connect(_refresh_buttons)
	_wb.recording.take_written.connect(_on_take_written)
	_wb.dirty_changed.connect(refresh)
	_actors.item_selected.connect(func(_index: int) -> void: refresh_outline())
	var bar := _wb.get_node("%LibraryButtons") as Control
	var more := MenuButton.new()
	more.name = "More"
	more.flat = true
	more.tooltip_text = "More: Save as, Rename, Import, Export."
	more.icon = GateriWorkbenchCommands._icon("more")
	for action: Dictionary in ACTIONS:
		var label := String(action["label"])
		var id := _command_id(label)
		_wb.commands.register(id, label, String(action["icon"]), String(action["tip"]), _on_action.bind(label))
		if bool(action["bar"]):
			var button := Button.new()
			button.flat = true
			if label == "Delete":
				button.theme_type_variation = &"DangerButton"
			bar.add_child(button)
			_wb.commands.bind_button(button, id, false)
		else:
			_wb.commands.bind_menu_item(more.get_popup(), id)
	bar.add_child(more)
	_outline.columns = 4
	_outline.set_column_titles_visible(true)
	for column: int in 4:
		_outline.set_column_title(column, ["Block", "From", "To", "Flags"][column])
		_outline.set_column_expand(column, column == 0)
	_wb.document_changed.connect(_on_document_changed)
	refresh()


## The library listing: origin > scenario > takes. A scenario lists its kept take first (star) and then the new takes recorded from
## it, newest first; a take whose scenario is gone sits under "Takes without a scenario". An entry whose file does not validate is
## shown red and says why. The selection survives the rebuild (`select` names another row to take it).
func refresh(select := "") -> void:
	var wanted := select if not select.is_empty() else (selected_path() if _tree.get_selected() != null else _wb.document_path)
	_tree.clear()
	_rows.clear()
	var root := _tree.create_item()
	var groups: Dictionary = {}
	var by_uuid: Dictionary = {}
	var scenario_items: Dictionary = {}
	for entry: Dictionary in _wb.store.list_scenarios():
		var origin := String(entry.get("origin", ""))
		if not groups.has(origin):
			var group := _tree.create_item(root)
			group.set_text(0, origin.capitalize())
			group.set_selectable(0, false)
			groups[origin] = group
		var path := String(entry.get("path", ""))
		var item := _tree.create_item(groups[origin] as TreeItem)
		item.set_text(0, String(entry.get("name", "")) + (" *" if _wb.dirty and path == _wb.document_path else ""))
		item.set_metadata(0, path)
		_rows[path] = {"kind": KIND_SCENARIO, "entry": entry}
		scenario_items[path] = item
		if not String(entry.get("uuid", "")).is_empty() and not by_uuid.has(entry["uuid"]):
			by_uuid[entry["uuid"]] = path
		if not String(entry.get("error", "")).is_empty():
			item.set_custom_color(0, Color(1.0, 0.5, 0.45))
			item.set_tooltip_text(0, String(entry["error"]))
		else:
			item.set_tooltip_text(0, ProjectSettings.globalize_path(path))
		var kept_path := _tape_beside(path)
		if FileAccess.file_exists(kept_path):
			var kept := _tree.create_item(item)
			kept.set_text(0, "\u2605 Kept take")
			kept.set_metadata(0, kept_path)
			kept.set_tooltip_text(0, "The scenario's exact recording: %s" % ProjectSettings.globalize_path(kept_path))
			_rows[kept_path] = {"kind": KIND_KEPT, "scenario": path}
	var kept_ids: Dictionary = {}
	for path: String in _rows.keys():
		if _rows[path]["kind"] == KIND_KEPT:
			kept_ids[String(_head_ids(path).get("uuid", ""))] = true
	var takes: Array[Dictionary] = []
	for take_path: String in _new_take_paths():
		var ids := _head_ids(take_path)
		if kept_ids.has(String(ids.get("uuid", ""))) and not String(ids.get("uuid", "")).is_empty():
			continue
		takes.append({"path": take_path, "scenario": String(by_uuid.get(String(ids.get("scenario_uuid", "")), "")), "time": FileAccess.get_modified_time(take_path)})
	takes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a["time"]) > int(b["time"]) or (int(a["time"]) == int(b["time"]) and String(a["path"]) > String(b["path"])))
	var orphans: TreeItem = null
	for take: Dictionary in takes:
		var parent: TreeItem = scenario_items.get(String(take["scenario"]), null) as TreeItem
		if parent == null:
			if orphans == null:
				orphans = _tree.create_item(root)
				orphans.set_text(0, "Takes without a scenario")
				orphans.set_selectable(0, false)
			parent = orphans
		var row := _tree.create_item(parent)
		var local := int(take["time"]) + int(Time.get_time_zone_from_system().get("bias", 0)) * 60
		row.set_text(0, "New take, %s" % Time.get_datetime_string_from_unix_time(local).split("T")[-1])
		row.set_metadata(0, String(take["path"]))
		row.set_custom_color(0, NEW_TAKE_COLOR)
		var why := "" if parent != orphans else " Its scenario is not in the Library (deleted or renamed), so it cannot be kept."
		row.set_tooltip_text(0, "Not kept yet: %s.%s" % [ProjectSettings.globalize_path(String(take["path"])), why])
		_rows[String(take["path"])] = {"kind": KIND_NEW if parent != orphans else KIND_ORPHAN, "scenario": String(take["scenario"])}
	_select_row(root, wanted)
	_refresh_buttons()


func _select_row(root: TreeItem, path: String) -> void:
	if path.is_empty():
		return
	var pending: Array[TreeItem] = [root]
	while not pending.is_empty():
		var item: TreeItem = pending.pop_back()
		if item.get_metadata(0) != null and String(item.get_metadata(0)) == path:
			item.select(0)
			var parent := item.get_parent()
			if parent != null:
				parent.collapsed = false
			_tree.scroll_to_item(item)
			return
		pending.append_array(item.get_children())


## The take files a recording wrote and nobody has kept: `*.tape.json` in the personal root that are not a scenario's own `<name>.tape.json`.
func _new_take_paths() -> PackedStringArray:
	var paths := PackedStringArray()
	var directory := DirAccess.open(GateriScenarioStore.PERSONAL_ROOT)
	if directory == null:
		return paths
	directory.list_dir_begin()
	var entry := directory.get_next()
	while not entry.is_empty():
		if not directory.current_is_dir() and entry.ends_with(".tape.json"):
			paths.append("%s/%s" % [GateriScenarioStore.PERSONAL_ROOT, entry])
		entry = directory.get_next()
	directory.list_dir_end()
	paths.sort()
	var result := PackedStringArray()
	for path: String in paths:
		var stem := path.trim_suffix(".tape.json")
		if not FileAccess.file_exists("%s.%s" % [stem, GateriScenarioStore.FILE_EXTENSION]):
			result.append(path)
	return result


## The `uuid` and `scenario_uuid` a tape file names, read from its first bytes so listing never loads a take.
func _head_ids(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var head := file.get_buffer(2048).get_string_from_utf8()
	var ids := {}
	for key: String in ["uuid", "scenario_uuid"]:
		var matched := RegEx.create_from_string("\"%s\"\\s*:\\s*\"([^\"]*)\"" % key).search(head)
		if matched != null:
			ids[key] = matched.get_string(1)
	return ids


func selected_path() -> String:
	var item := _tree.get_selected()
	return String(item.get_metadata(0)) if item != null and item.get_metadata(0) != null else ""


## What the selection is: `scenario`, `kept` (a scenario's recording), `new` (a take not kept yet), `orphan` (a new take whose scenario
## is gone) or `` (nothing). The selection is the subject every action acts on.
func selected_kind() -> StringName:
	var path := selected_path()
	return StringName(_rows[path]["kind"]) if _rows.has(path) else &""


## The scenario file the selected row belongs to: the row itself for a scenario, the owner of a take.
func selected_scenario_path() -> String:
	var path := selected_path()
	if not _rows.has(path):
		return ""
	return path if _rows[path]["kind"] == KIND_SCENARIO else String(_rows[path].get("scenario", ""))


func open_selected() -> void:
	var path := selected_path()
	if path.is_empty():
		return
	var kind := selected_kind()
	var scenario_path := selected_scenario_path()
	if scenario_path.is_empty():
		_wb.report("That take has no scenario in the Library to open it with.", true)
		return
	guard_unsaved(func() -> void:
		if scenario_path != _wb.document_path or kind == KIND_SCENARIO:
			_wb.open_path(scenario_path)
		if kind != KIND_SCENARIO:
			var loaded := _wb.store.load_tape(path)
			if not (loaded["errors"] as PackedStringArray).is_empty():
				_wb.report("That take is not valid: %s" % (loaded["errors"] as PackedStringArray)[0], true)
				return
			_wb.set_tape(loaded["tape"] as GateriScenarioTape, false)
			refresh(path))


func new_document() -> void:
	guard_unsaved(func() -> void:
		var created := _wb.host.workbench_new_document()
		if created == null:
			_wb.report("This host offers no new-scenario template.", true)
			return
		_wb.set_document(created, "")
		# A new scenario is not any row of the Library: drop the highlight so it does not look like the old one is still open.
		_tree.deselect_all()
		_refresh_buttons()
		_wb.report("New scenario: Save as gives it a name in the personal library."))


## Runs `proceed` at once when the open document has no unsaved changes; otherwise asks Save, Discard or Cancel first.
func guard_unsaved(proceed: Callable) -> void:
	if not _wb.dirty:
		proceed.call()
		return
	if _unsaved_dialog == null:
		_unsaved_dialog = ConfirmationDialog.new()
		_unsaved_dialog.title = "Unsaved changes"
		_unsaved_dialog.ok_button_text = "Save"
		_unsaved_dialog.cancel_button_text = "Cancel"
		_unsaved_dialog.add_button("Discard", false, "discard")
		_unsaved_dialog.confirmed.connect(func() -> void:
			if save() and not _wb.dirty:
				_unsaved_proceed.call())
		_unsaved_dialog.custom_action.connect(func(action: StringName) -> void:
			if action == &"discard":
				_unsaved_dialog.hide()
				_wb.mark_dirty(false)
				_unsaved_proceed.call())
		_wb.add_child(_unsaved_dialog)
	_unsaved_proceed = proceed
	_unsaved_dialog.dialog_text = "%s has unsaved changes." % (_wb.document.name if _wb.document != null else "The scenario")
	_unsaved_dialog.popup_centered(Vector2i(380, 120))


## Save acts on the selection (5.3). A new take is kept as its scenario's recording; a kept take has nothing to save; otherwise the
## open scenario is written. A built-in, or a scenario that was never saved, goes to Save as instead.
func save(replace_take := false) -> bool:
	# The new take in hand is what Save keeps, wherever the Library's highlight went since it was recorded.
	if selected_kind() != KIND_NEW and _wb.transport != null and _wb.transport.has_new_take() and _wb.recording != null:
		var take_path := _wb.recording.last_saved_path()
		if not take_path.is_empty() and FileAccess.file_exists(take_path):
			refresh(take_path)
	match selected_kind():
		KIND_NEW:
			return keep_selected_take(replace_take)
		KIND_ORPHAN:
			_wb.report("That take's scenario is not in the Library, so it cannot be kept.", true)
			return false
		KIND_KEPT:
			_wb.report("Already kept.")
			return false
	if _wb.document == null:
		return false
	if _wb.document_path.is_empty() or GateriScenarioStore.is_read_only(_wb.document.origin):
		# Saying why Save turned into Save as: a built-in (or never-saved) scenario has no file of the user's to write.
		_ask_name("Save a copy (built-in scenarios are read-only)" if not _wb.document_path.is_empty() else "Save as", "%s copy" % _wb.document.name if not _wb.document_path.is_empty() else _wb.document.name, save_as)
		return false
	return _write(_wb.document, _wb.document_path)


## True when the selection is a new take, the one Save and Save as keep.
func has_fresh_take() -> bool:
	return selected_kind() == KIND_NEW


## Keeps the selected new take as the recording of its scenario (`<scenario>.tape.json` beside it), after a confirm when one is
## kept already. A take of a built-in scenario cannot be kept beside it, so that goes to Save as.
func keep_selected_take(replace_take := false) -> bool:
	if selected_kind() != KIND_NEW:
		return false
	var take_path := selected_path()
	var scenario_path := selected_scenario_path()
	var entry: Dictionary = _rows[scenario_path]["entry"]
	if bool(entry.get("read_only", false)):
		_ask_name("Save a copy (built-in scenarios are read-only)", "%s copy" % String(entry.get("name", "")), save_as)
		return false
	if _needs_replace_confirmation(scenario_path, replace_take):
		_confirm_replace(String(entry.get("name", scenario_path.get_file())), keep_selected_take.bind(true))
		return false
	var tape := _take_tape(take_path)
	if tape == null:
		return false
	# A take of the open scenario with unsaved edits saves the scenario with it: a kept take must match the file beside it.
	if _wb.dirty and scenario_path == _wb.document_path:
		return _write(_wb.document, scenario_path, tape)
	var errors := keep_take(tape, scenario_path)
	if not errors.is_empty():
		_wb.report("The take could not be kept: %s" % errors[0], true)
		return false
	_wb.report("Take kept as the recording of %s: %s" % [entry.get("name", ""), ProjectSettings.globalize_path(_tape_beside(scenario_path))])
	refresh(_tape_beside(scenario_path))
	return true


## The take the selected new take file holds: this session's own recording is the object in memory, any other is read from disk.
func _take_tape(path: String) -> GateriScenarioTape:
	if _wb.source_tape != null and _wb.recording.last_saved_path() == path:
		return _wb.source_tape
	var loaded := _wb.store.load_tape(path)
	if not (loaded["errors"] as PackedStringArray).is_empty():
		_wb.report("That take is not valid: %s" % (loaded["errors"] as PackedStringArray)[0], true)
		return null
	return loaded["tape"] as GateriScenarioTape


## Writes `tape` as the recording of the scenario saved at `scenario_path` (`<scenario>.tape.json` beside it) and marks it kept.
## Returns the errors, empty when it landed. The one place a take becomes a scenario's recording.
func keep_take(tape: GateriScenarioTape, scenario_path: String) -> PackedStringArray:
	if tape == null:
		return PackedStringArray(["There is no take to keep."])
	if _wb.recording != null:
		_wb.recording.wait_for_write()
	var errors := _wb.store.write_tape(tape, _tape_beside(scenario_path))
	if errors.is_empty() and _wb.transport != null:
		_wb.transport.mark_kept(tape)
	return errors


## A kept take replaces a recording already beside the scenario only after the operator agrees.
func _needs_replace_confirmation(scenario_path: String, replace_take: bool) -> bool:
	return not replace_take and FileAccess.file_exists(_tape_beside(scenario_path))


func _confirm_replace(scenario_name: String, proceed: Callable) -> void:
	_confirm("Replace the kept take of %s?" % scenario_name, proceed)


## The recording a scenario file keeps: `<scenario>.tape.json` in the same folder, which the library and the replay picker look for.
static func kept_take_path(scenario_path: String) -> String:
	return _tape_beside(scenario_path)


static func _tape_beside(scenario_path: String) -> String:
	return "%s.tape.json" % scenario_path.trim_suffix(".%s" % GateriScenarioStore.FILE_EXTENSION)


## Saves a copy with a fresh identity under `name` in the personal library, and opens it. With a new take selected the copy is of
## that take's scenario and keeps the take.
func save_as(name: String, replace_take := false) -> bool:
	var tape: GateriScenarioTape = null
	var source := _wb.document
	if selected_kind() == KIND_NEW:
		var scenario_path := selected_scenario_path()
		tape = _take_tape(selected_path())
		if tape == null:
			return false
		source = _wb.document if scenario_path == _wb.document_path else _document_at(scenario_path)
	if source == null or name.strip_edges().is_empty():
		return false
	var copy := source.duplicate_document(name.strip_edges())
	var path := "%s/%s" % [GateriScenarioStore.PERSONAL_ROOT, GateriScenarioStore.suggested_file_name(copy)]
	if _needs_replace_confirmation(path, replace_take) and tape != null:
		_confirm_replace(name, save_as.bind(name, true))
		return false
	if not _write(copy, path, tape):
		return false
	_wb.set_document(copy, path)
	refresh(_tape_beside(path) if tape != null else path)
	return true


func _document_at(path: String) -> GateriScenarioDocument:
	var loaded := _wb.store.load_document(path)
	return loaded.get("document", null) as GateriScenarioDocument if (loaded.get("errors", PackedStringArray()) as PackedStringArray).is_empty() else null


func duplicate_open() -> bool:
	return save_as("%s (copy)" % _wb.document.name) if _wb.document != null else false


func rename(name: String) -> bool:
	var document := _wb.document
	if document == null or _wb.document_path.is_empty() or GateriScenarioStore.is_read_only(document.origin) or name.strip_edges().is_empty():
		_wb.report("Only a saved, non-built-in scenario can be renamed.", true)
		return false
	document.name = name.strip_edges()
	return _write(document, _wb.document_path)


## Deletes what is selected (5.3): a scenario with its kept take, a new take, or a kept take only. The open scenario when nothing is.
func delete_selected() -> bool:
	var kind := selected_kind()
	var path := selected_path()
	if kind == &"" and _wb.document != null:
		path = _wb.document_path
		kind = KIND_SCENARIO
	var errors := PackedStringArray()
	var what := ""
	match kind:
		KIND_SCENARIO:
			var entry: Dictionary = _rows.get(path, {}).get("entry", {})
			errors = _wb.store.delete_document(path, String(entry.get("uuid", _wb.document.uuid if _wb.document != null and path == _wb.document_path else "")))
			what = String(entry.get("name", path.get_file()))
		KIND_NEW, KIND_ORPHAN, KIND_KEPT:
			if kind != KIND_KEPT and not path.begins_with("%s/" % GateriScenarioStore.PERSONAL_ROOT):
				errors.append("Refusing to delete a take outside the personal library.")
			elif DirAccess.remove_absolute(path) != OK:
				errors.append("Could not delete %s." % path.get_file())
			what = "the take"
		_:
			return false
	if not errors.is_empty():
		_wb.report(errors[0], true)
		return false
	_wb.report("Deleted %s." % what)
	refresh()
	return true


func delete_open() -> bool:
	if _wb.document == null:
		return false
	_tree.deselect_all()
	refresh(_wb.document_path)
	return delete_selected()


func import_file(path: String) -> bool:
	var saved := _wb.store.import_document(path)
	var errors := saved.get("errors", PackedStringArray()) as PackedStringArray
	if not errors.is_empty():
		_wb.report("Import failed: %s" % errors[0], true)
		return false
	_wb.report("Imported %s as a personal scenario." % path.get_file())
	refresh()
	return true


func export_open() -> bool:
	if _wb.document == null:
		return false
	var saved := _wb.store.export_document(_wb.document)
	var errors := saved.get("errors", PackedStringArray()) as PackedStringArray
	if not errors.is_empty():
		_wb.report("Export failed: %s" % errors[0], true)
		return false
	_wb.report("Exported to %s." % String(saved.get("path", "")))
	refresh()
	return true


## The outline of the selected actor: its blocks in track order with their planned span and flags (gated, parallel,
## auto-closed, disabled).
func refresh_outline() -> void:
	_outline.clear()
	var root := _outline.create_item()
	if _wb.program == null or _actors.item_count == 0:
		return
	var actor := String(_actors.get_item_text(maxi(0, _actors.selected)))
	for span: Dictionary in _wb.program.planned_spans():
		if String(span.get("actor", "")) != actor:
			continue
		var item := _outline.create_item(root)
		item.set_text(0, String(span.get("label", span.get("kind", ""))))
		item.set_text(1, "%.2f" % (int(span.get("start_us", 0)) / 1_000_000.0))
		item.set_text(2, "%.2f" % (int(span.get("end_us", 0)) / 1_000_000.0))
		var flags := PackedStringArray()
		for flag: String in ["gated", "parallel", "auto_closed"]:
			if bool(span.get(flag, false)):
				flags.append(flag.replace("_", " "))
		item.set_text(3, ", ".join(flags))


func outline_row_count() -> int:
	var root := _outline.get_root()
	return root.get_child_count() if root != null else 0


func library_row_count() -> int:
	var count := 0
	var root := _tree.get_root()
	if root == null:
		return 0
	for group: TreeItem in root.get_children():
		count += group.get_child_count()
	return count


## Writes `document` to `path`; `keep` is a take to keep beside it in the same step.
func _write(document: GateriScenarioDocument, path: String, keep: GateriScenarioTape = null) -> bool:
	var result := _wb.store.save_document(document, path)
	var errors := result.get("errors", PackedStringArray()) as PackedStringArray
	if not errors.is_empty():
		_wb.report("Save failed: %s" % errors[0], true)
		return false
	var kept := ""
	if keep != null:
		var tape_errors := keep_take(keep, path)
		if not tape_errors.is_empty():
			_wb.report("Saved %s, but its recording could not be kept: %s" % [path.get_file(), tape_errors[0]], true)
			refresh()
			return false
		kept = " The take is kept with it as %s." % _tape_beside(path).get_file()
	_wb.report("Saved %s.%s" % [ProjectSettings.globalize_path(path), kept])
	if document == _wb.document and path == _wb.document_path:
		_wb.mark_dirty(false)
	refresh(_tape_beside(path) if keep != null else path)
	saved.emit(path)
	return true


func _on_take_written(path: String, _errors: PackedStringArray) -> void:
	# The new take is selected the moment it exists, so Save keeps the take just made and never re-saves the old scenario.
	if not path.is_empty():
		refresh(path)


func _on_document_changed() -> void:
	_actors.clear()
	if _wb.document != null:
		for actor_id: StringName in _wb.document.actor_ids():
			_actors.add_item(String(actor_id))
	refresh_outline()
	refresh(_wb.document_path)


func _refresh_buttons() -> void:
	_wb.refresh_take_state()
	var has_document := _wb.document != null
	var saved := not _wb.document_path.is_empty()
	var editable := has_document and saved and not GateriScenarioStore.is_read_only(_wb.document.origin)
	var kind := selected_kind()
	var commands := _wb.commands
	var take_selected := kind == KIND_NEW
	var open_first := "Open a scenario first."
	commands.set_enabled(_command_id("Save"), (has_document or take_selected) and kind != KIND_KEPT and kind != KIND_ORPHAN,
			"Already kept." if kind == KIND_KEPT else ("That take's scenario is not in the Library." if kind == KIND_ORPHAN else open_first))
	commands.set_enabled(_command_id("Save as"), has_document or take_selected, open_first)
	commands.set_enabled(_command_id("Duplicate"), has_document, open_first)
	commands.set_enabled(_command_id("Export"), has_document, open_first)
	commands.set_enabled(_command_id("Keep take"), take_selected, "Select a new take in the Library first.")
	var why_read_only := open_first if not has_document else (READ_ONLY_WHY if saved else "Save the scenario first.")
	commands.set_enabled(_command_id("Rename"), editable, why_read_only)
	var deletable := kind in [KIND_NEW, KIND_ORPHAN, KIND_KEPT] or (kind == KIND_SCENARIO and not bool(_rows[selected_path()]["entry"].get("read_only", false)))
	commands.set_enabled(_command_id("Delete"), deletable, READ_ONLY_WHY if kind == KIND_SCENARIO else "Select a scenario or a take in the Library first.")


static func _command_id(label: String) -> StringName:
	return StringName("library_" + label.to_snake_case())


func _on_action(label: String) -> void:
	match label:
		"New":
			new_document()
		"Open":
			open_selected()
		"Save":
			save()
		"Save as":
			_ask_name("Save as", _wb.document.name if _wb.document != null else "", save_as)
		"Duplicate":
			duplicate_open()
		"Rename":
			_ask_name("Rename", _wb.document.name if _wb.document != null else "", rename)
		"Keep take":
			keep_selected_take()
		"Delete":
			var subject := "the selected take" if selected_kind() != KIND_SCENARIO else "%s and its kept take" % String(_rows.get(selected_path(), {}).get("entry", {}).get("name", "the scenario"))
			_confirm("Delete %s?" % subject, delete_selected)
		"Import":
			_pick_file(import_file)
		"Export":
			export_open()


func _ask_name(title: String, current: String, action: Callable) -> void:
	if _prompt == null:
		_prompt = ConfirmationDialog.new()
		_prompt_field = LineEdit.new()
		_prompt.add_child(_prompt_field)
		_prompt.confirmed.connect(func() -> void: _prompt_action.call(_prompt_field.text))
		_wb.add_child(_prompt)
	_prompt.title = title
	_prompt_field.text = current
	_prompt_field.show()
	_prompt_action = action
	_prompt.popup_centered(Vector2i(440, 110))
	if _prompt_field.visible:
		_prompt_field.grab_focus()
		_prompt_field.select_all()


func _confirm(text: String, action: Callable) -> void:
	_ask_name("Confirm", "", func(_ignored: String) -> void: action.call())
	_prompt.dialog_text = text
	_prompt_field.hide()


func _pick_file(action: Callable) -> void:
	if _file_dialog == null:
		_file_dialog = FileDialog.new()
		_file_dialog.access = FileDialog.ACCESS_FILESYSTEM
		_file_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		_file_dialog.filters = PackedStringArray(["*.json ; Scenario"])
		_wb.add_child(_file_dialog)
	for connection: Dictionary in _file_dialog.file_selected.get_connections():
		_file_dialog.file_selected.disconnect(connection["callable"] as Callable)
	_file_dialog.file_selected.connect(action)
	_file_dialog.popup_centered_ratio(0.7)
