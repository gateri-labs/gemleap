class_name GateriWorkbenchCommands
extends RefCounted
## The workbench's one command registry. A command is an id, a label, an icon, a `Shortcut`, a tooltip, an enabled state and a
## `run` callable. Toolbar buttons and menu items are built from it, so a label, an icon, a key name or a disabled reason is said
## in one place and every control that shows the command follows it.
##
## The registry does not route keys: custody owns the hotkeys that must work while a take is live, and a command's shortcut is
## the same key shown to the operator (a button's tooltip names it).

const ICON_DIR := "res://addons/gateri_replay/workbench/icons/"

var _commands: Dictionary = {}
## id -> Array of {control: Button, text: bool} or {menu: PopupMenu, item: int}.
var _bound: Dictionary = {}
var _next_item := 1


## Adds a command. `icon` is the file name stem under `icons/` ("" for none). `tooltip` names the action; the shortcut and the
## reason a disabled command is disabled are added to it.
func register(id: StringName, label: String, icon: String, tooltip: String, run: Callable, shortcut: Shortcut = null) -> void:
	_commands[id] = {
		"label": label, "icon": icon, "tooltip": tooltip, "run": run, "shortcut": shortcut,
		"enabled": true, "why": "", "checkable": false, "checked": false,
	}


func has(id: StringName) -> bool:
	return _commands.has(id)


func ids() -> Array[StringName]:
	var found: Array[StringName] = []
	for id: Variant in _commands.keys():
		found.append(id)
	return found


func label_of(id: StringName) -> String:
	return String(_commands[id]["label"])


func tooltip_of(id: StringName) -> String:
	var command: Dictionary = _commands[id]
	var text := String(command["tooltip"])
	var shortcut := command["shortcut"] as Shortcut
	if shortcut != null and shortcut.has_valid_event():
		text += " (%s)" % shortcut.get_as_text()
	if not bool(command["enabled"]) and not String(command["why"]).is_empty():
		text += "\n" + String(command["why"])
	return text


func is_enabled(id: StringName) -> bool:
	return bool(_commands[id]["enabled"])


func is_checked(id: StringName) -> bool:
	return bool(_commands[id]["checked"])


func run(id: StringName) -> void:
	if _commands.has(id) and is_enabled(id):
		(_commands[id]["run"] as Callable).call()


## Enables or disables every control that shows the command. `why` is added to the tooltip while it is disabled.
func set_enabled(id: StringName, enabled: bool, why := "") -> void:
	var command: Dictionary = _commands[id]
	if bool(command["enabled"]) == enabled and String(command["why"]) == why:
		return
	command["enabled"] = enabled
	command["why"] = why
	_refresh(id)


func set_label(id: StringName, label: String) -> void:
	if String(_commands[id]["label"]) != label:
		_commands[id]["label"] = label
		_refresh(id)


func set_tooltip(id: StringName, tooltip: String) -> void:
	if String(_commands[id]["tooltip"]) != tooltip:
		_commands[id]["tooltip"] = tooltip
		_refresh(id)


func set_checkable(id: StringName, checked: bool) -> void:
	_commands[id]["checkable"] = true
	_commands[id]["checked"] = checked
	_refresh(id)


func set_checked(id: StringName, checked: bool) -> void:
	_commands[id]["checked"] = checked
	_refresh(id)


## The key a command's shortcut shows, from the project setting that moved it.
func set_key(id: StringName, keycode: int) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode as Key
	var shortcut := Shortcut.new()
	shortcut.events = [event]
	_commands[id]["shortcut"] = shortcut
	_refresh(id)


## Shows the command on `button`: its icon (and its label when `with_text`), tooltip and shortcut; pressing runs it.
func bind_button(button: BaseButton, id: StringName, with_text := true) -> void:
	_bound.get_or_add(id, []).append({"control": button, "text": with_text})
	button.pressed.connect(func() -> void: (_commands[id]["run"] as Callable).call())
	_refresh(id)


## Adds the command to `menu` as an item and returns the item's id.
func bind_menu_item(menu: PopupMenu, id: StringName) -> int:
	var item := _next_item
	_next_item += 1
	menu.add_item(label_of(id), item)
	_bound.get_or_add(id, []).append({"menu": menu, "item": item})
	if not menu.id_pressed.is_connected(_on_menu_pressed):
		menu.id_pressed.connect(_on_menu_pressed.bind(menu))
	_refresh(id)
	return item


func _on_menu_pressed(item: int, menu: PopupMenu) -> void:
	for id: Variant in _bound.keys():
		for entry: Dictionary in _bound[id]:
			if entry.get("menu") == menu and int(entry["item"]) == item:
				run(id as StringName)
				return


func _refresh(id: StringName) -> void:
	var command: Dictionary = _commands[id]
	var icon := _icon(String(command["icon"]))
	for entry: Dictionary in _bound.get(id, []):
		if entry.has("control"):
			var button := entry["control"] as BaseButton
			if not is_instance_valid(button):
				continue
			button.disabled = not bool(command["enabled"])
			button.tooltip_text = tooltip_of(id)
			if button is Button:
				(button as Button).icon = icon
				(button as Button).text = String(command["label"]) if bool(entry["text"]) else ""
		else:
			var menu := entry["menu"] as PopupMenu
			if not is_instance_valid(menu):
				continue
			var index := menu.get_item_index(int(entry["item"]))
			menu.set_item_text(index, String(command["label"]))
			menu.set_item_icon(index, icon)
			menu.set_item_disabled(index, not bool(command["enabled"]))
			menu.set_item_tooltip(index, tooltip_of(id))
			if bool(command["checkable"]):
				menu.set_item_as_checkable(index, true)
				menu.set_item_checked(index, bool(command["checked"]))


static func _icon(stem: String) -> Texture2D:
	if stem.is_empty():
		return null
	var path := ICON_DIR + stem + ".svg"
	return load(path) as Texture2D if ResourceLoader.exists(path) else null
