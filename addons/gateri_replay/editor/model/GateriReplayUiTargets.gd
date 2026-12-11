extends RefCounted
## The replay UI target ids a scene's controls carry, and the checks on them. A target id is node metadata (`META`), so it is
## saved in the scene beside the node and a document names the id, never a node path. The toolkit reads no scene itself: the
## game's host answers `ui_target_rect(id)` and finds the control by this metadata (see the start guide). Plain functions on
## nodes, so the contract tests run them without an editor.

const META := &"gateri_replay_ui_target"


## "" when `id` is usable as a target name, else the reason. An empty id is valid: it means the control has no target id.
static func problem_with(id: String) -> String:
	if id.is_empty():
		return ""
	if not GateriScenarioSchema.is_identifier(id):
		return "%s is not an identifier: letters, digits, underscore and hyphen, at most 64." % JSON.stringify(id)
	return ""


static func id_of(node: Node) -> String:
	return String(node.get_meta(META, "")) if node != null else ""


## Target id to the paths (relative to `root`, sorted by text) of every Control that carries it, in a scene's tree.
static func ids_in(root: Node) -> Dictionary:
	var found := {}
	if root == null:
		return found
	var nodes: Array[Node] = [root]
	nodes.append_array(root.find_children("*", "Control", true, false))
	for node: Node in nodes:
		var id := id_of(node)
		if node is Control and not id.is_empty():
			var paths: PackedStringArray = found.get(id, PackedStringArray())
			paths.append(str(root.get_path_to(node)))
			found[id] = paths
	for id: String in found:
		var sorted_paths: PackedStringArray = found[id]
		sorted_paths.sort()
		found[id] = sorted_paths
	return found


## The ids two or more controls carry, with their paths.
static func duplicates(root: Node) -> Dictionary:
	var found := ids_in(root)
	for id: String in found.keys():
		if (found[id] as PackedStringArray).size() < 2:
			found.erase(id)
	return found


## What the inspector shows under the field for `id` on `node`: {"level": "ok" | "warn" | "error", "text": String}.
static func status(root: Node, node: Node, id: String) -> Dictionary:
	if id.is_empty():
		return {"level": "ok", "text": "No target id: a recipe cannot name this control."}
	var bad := problem_with(id)
	if not bad.is_empty():
		return {"level": "error", "text": bad}
	var others := PackedStringArray()
	var own := str(root.get_path_to(node)) if root != null and node != null and (node == root or root.is_ancestor_of(node)) else ""
	for path: String in (ids_in(root).get(id, PackedStringArray()) as PackedStringArray):
		if path != own:
			others.append(path)
	if not others.is_empty():
		return {"level": "warn", "text": "Also used by %s. A recipe's click would reach only one of them." % ", ".join(others)}
	return {"level": "ok", "text": "Unique in this scene."}
