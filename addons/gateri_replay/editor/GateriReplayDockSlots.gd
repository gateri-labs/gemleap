extends RefCounted
## Where a companion plugin (the Pro edition, a game) puts its own parts into the dock: toolbar buttons, row actions, side
## panels and job kinds. Basic never names a companion; a companion registers in `_enter_tree` and unregisters in `_exit_tree`,
## and the dock redraws on `changed`, so plugin load order does not matter. Reached by
## `load("res://addons/gateri_replay/editor/GateriReplayDockSlots.gd").instance()`.
##
## Slots and what an entry holds:
##   &"toolbar"     {text, icon (optional Texture2D), command: Callable(model)}
##   &"row_action"  {text, accepts: Callable(row) -> bool, run: Callable(model, row)}
##   &"side_panel"  {title, scene: PackedScene}      instanced into the Output tab container; given `set_model(model)` if it has one
##   &"workbench"   {scene: String, priority: int}     the scene the Record button plays; the highest priority wins (ties: id text)
##   &"job_kind"    {entry_script (optional), build: Callable(request, directory) -> Array of steps}
##                  a step is {name, route, arguments: Array, tick_rate, entry_script (optional)}; each step is a leaf route
##                  one child engine runs (a verb that starts children of its own must be composed from leaves, so a kill ends the tree)

signal changed

## The one instance lives in the engine's metadata, not in a static variable (a script that holds a static of itself is held
## by it past the editor's exit); the Basic plugin removes it in `_exit_tree`.
const META := &"gateri_replay_dock_slots"

var _slots := {}


static func instance() -> RefCounted:
	if not Engine.has_meta(META):
		Engine.set_meta(META, (load("res://addons/gateri_replay/editor/GateriReplayDockSlots.gd") as GDScript).new())
	return Engine.get_meta(META)


func register(slot: StringName, id: StringName, entry: Dictionary) -> void:
	if not _slots.has(slot):
		_slots[slot] = {}
	(_slots[slot] as Dictionary)[id] = entry
	changed.emit()


func unregister(slot: StringName, id: StringName) -> void:
	if _slots.has(slot) and (_slots[slot] as Dictionary).erase(id):
		changed.emit()


## The slot's entries with their `id`, sorted by id text: never by insertion order or by StringName address.
func entries(slot: StringName) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var held: Dictionary = _slots.get(slot, {})
	var ids := PackedStringArray()
	for id: StringName in held:
		ids.append(String(id))
	ids.sort()
	for id: String in ids:
		var entry: Dictionary = (held[StringName(id)] as Dictionary).duplicate()
		entry["id"] = StringName(id)
		found.append(entry)
	return found


## The `workbench` slot's winning scene path, or "" when none is registered.
func workbench_scene() -> String:
	var best := ""
	var best_priority := -2147483648
	for entry: Dictionary in entries(&"workbench"):
		if int(entry.get("priority", 0)) > best_priority:
			best_priority = int(entry.get("priority", 0))
			best = String(entry.get("scene", ""))
	return best


## True when no companion or Basic entry is registered in any slot.
func is_empty() -> bool:
	for slot: StringName in _slots:
		if not (_slots[slot] as Dictionary).is_empty():
			return false
	return true
