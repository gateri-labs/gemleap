@tool
class_name GateriScenarioStore
extends RefCounted
## Durable, versioned scenario persistence.
##
## Scenario files are data. Loading one never executes anything: the reader accepts JSON only,
## rejects anything the document validator does not recognise, and never resolves a path or a
## script name out of file content.
##
## Writing is atomic (temporary file plus rename) and keeps the last valid document as a backup,
## because losing a recipe someone spent an afternoon authoring is the failure mode that makes a
## tool untrustworthy.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

## The store's roots are project settings (`SETTINGS`), registered by the plugin with these defaults. A game states its own in
## `project.godot`; the scripts read them once, at first use, as static variables so a root reads like the constant it was.
## The script is a tool script: a static of a non-tool script is empty inside the editor, where the dock and Pro's toolbar read it.
## Setting name -> default, in the order the plugin registers them.
const SETTINGS := {
	"gateri_replay/store/builtin_root": "res://scenarios/builtin",
	"gateri_replay/store/project_root": "res://scenarios",
	"gateri_replay/store/personal_root": "user://gateri_replay/scenarios",
	"gateri_replay/store/scratch_root": "user://gateri_replay/scratch",
}

## Read-only scenarios shipped with the project.
static var BUILTIN_ROOT := _root("gateri_replay/store/builtin_root")
## The largest tape file `load_tape` reads. A tape is about 500 bytes a tick for the bare host, so this is hours of one actor.
const MAX_TAPE_BYTES := 128 * 1048576
## Scenarios explicitly exported to the repository for the team.
static var PROJECT_ROOT := _root("gateri_replay/store/project_root")
## Personal drafts. Never tracked by Git, never shared implicitly.
static var PERSONAL_ROOT := _root("gateri_replay/store/personal_root")
## Crash-recovery drafts, written continuously while editing.
static var RECOVERY_ROOT := _root("gateri_replay/store/personal_root") + "/.recovery"
## Atomic-write scratch/backups for repository-owned project scenarios. Never write disposable
## `.tmp`/`.bak` sidecars beside tracked scenario JSON under the project root.
static var PROJECT_SCRATCH_ROOT := _root("gateri_replay/store/scratch_root")
const FILE_EXTENSION := "scenario.json"

## Per-path load fingerprints, used to detect an external edit before overwriting it.
var _fingerprints: Dictionary = {}


static func _root(setting: String) -> String:
	return String(ProjectSettings.get_setting(setting, SETTINGS[setting]))


static func ensure_directories() -> void:
	for path: String in [PERSONAL_ROOT, RECOVERY_ROOT, PROJECT_SCRATCH_ROOT]:
		DirAccess.make_dir_recursive_absolute(path)


static func root_for_origin(origin: StringName) -> String:
	match origin:
		Schema.ORIGIN_BUILTIN:
			return BUILTIN_ROOT
		Schema.ORIGIN_PROJECT:
			return PROJECT_ROOT
	return PERSONAL_ROOT


static func is_read_only(origin: StringName) -> bool:
	return origin == Schema.ORIGIN_BUILTIN


static func suggested_file_name(document: GateriScenarioDocument) -> String:
	var base := document.name.to_snake_case()
	var cleaned := ""
	for index in base.length():
		var code := base.unicode_at(index)
		var digit := code >= 48 and code <= 57
		var lower := code >= 97 and code <= 122
		cleaned += String.chr(code) if (digit or lower or code == 95) else "_"
	while cleaned.contains("__"):
		cleaned = cleaned.replace("__", "_")
	cleaned = cleaned.strip_edges().lstrip("_").rstrip("_")
	if cleaned.is_empty():
		cleaned = "scenario"
	return "%s.%s" % [cleaned, FILE_EXTENSION]


## Enumerates every discoverable scenario with the metadata the library panel needs. Files that
## fail to parse are listed with their error rather than hidden, so a broken export is visible.
func list_scenarios() -> Array[Dictionary]:
	ensure_directories()
	var entries: Array[Dictionary] = []
	for pair: Array in [[BUILTIN_ROOT, Schema.ORIGIN_BUILTIN], [PROJECT_ROOT, Schema.ORIGIN_PROJECT], [PERSONAL_ROOT, Schema.ORIGIN_PERSONAL]]:
		var root := String(pair[0])
		var origin := StringName(pair[1])
		for file_name: String in _list_files(root):
			var path := "%s/%s" % [root, file_name]
			entries.append(_describe(path, origin))
	return entries


## The path of the scenario `identifier` names, or "": a `.json` path that exists, the one file named `<slug>.scenario.json`
## in the roots, then a uuid, a display name (any case) or a file name prefix, in the listing's order.
func resolve(identifier: String) -> String:
	if identifier.ends_with(".json") and FileAccess.file_exists(identifier):
		return identifier
	var direct := path_by_slug(identifier)
	if not direct.is_empty():
		return direct
	for entry: Dictionary in list_scenarios():
		if String(entry.get("uuid", "")) == identifier:
			return String(entry.get("path", ""))
		if String(entry.get("name", "")).to_lower() == identifier.to_lower():
			return String(entry.get("path", ""))
		if String(entry.get("path", "")).get_file().begins_with(identifier):
			return String(entry.get("path", ""))
	return ""


## The one scenario file named `<slug>.scenario.json` in the roots, or "" when there is none or several. It lists file names
## only: the scan in `resolve()` opens and parses every file in the library to learn the same answer.
static func path_by_slug(slug: String) -> String:
	if slug.is_empty() or slug.contains("/"):
		return ""
	var wanted := "%s.%s" % [slug, FILE_EXTENSION]
	var found := ""
	for root: String in [BUILTIN_ROOT, PROJECT_ROOT, PERSONAL_ROOT]:
		for relative: String in _list_files(root):
			if relative.get_file() != wanted:
				continue
			if not found.is_empty():
				return ""
			found = "%s/%s" % [root, relative]
	return found


func load_document(path: String) -> Dictionary:
	# Packed arrays are value types; build the error list locally and store it once.
	var errors := PackedStringArray()
	var result := {"errors": errors, "document": null, "path": path}
	if not FileAccess.file_exists(path):
		errors.append("Scenario file does not exist: %s" % path)
		result["errors"] = errors
		return result
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		errors.append("Scenario file is empty: %s" % path)
		result["errors"] = errors
		return result
	var read := GateriJsonText.parse(text)
	var parsed: Variant = read["value"]
	if not parsed is Dictionary:
		errors.append("Scenario file is not a JSON object%s: %s" % [(" (%s)" % read["error"]) if not String(read["error"]).is_empty() else "", path])
		result["errors"] = errors
		return result
	var document := GateriScenarioDocument.from_dictionary(parsed as Dictionary)
	var validation := document.validate()
	if not validation.is_empty():
		result["errors"] = validation
		result["document"] = document
		return result
	_fingerprints[path] = _fingerprint(path, text)
	result["document"] = document
	return result


## `expect_unchanged` refuses to clobber a file that changed on disk since it was loaded. The
## caller decides whether to reload, save elsewhere, or force.
func save_document(document: GateriScenarioDocument, path: String, expect_unchanged := true) -> Dictionary:
	var result := {"errors": PackedStringArray(), "path": path, "stale": false}
	var errors := document.validate()
	if not errors.is_empty():
		result["errors"] = errors
		return result
	if expect_unchanged and FileAccess.file_exists(path) and _fingerprints.has(path):
		var current := _fingerprint(path, FileAccess.get_file_as_string(path))
		if current != _fingerprints[path]:
			result["stale"] = true
			errors.append(
				"%s changed on disk since it was loaded. Reload it or use Save As; this save was refused rather than overwriting someone's work." % path
			)
			result["errors"] = errors
			return result
	document.touch_modified()
	var text := JSON.stringify(document.to_dictionary(), "\t", false, true)
	var write_errors := _atomic_write(path, text)
	if not write_errors.is_empty():
		result["errors"] = write_errors
		return result
	_fingerprints[path] = _fingerprint(path, text)
	return result


## Deletes one mutable scenario and any exact recording stored beside it. Built-ins and paths
## outside the scenario roots are refused: a UI action must never become an arbitrary file delete.
func delete_document(path: String, document_uuid := "") -> PackedStringArray:
	var errors := PackedStringArray()
	if path.is_empty():
		errors.append("Nothing to delete: this scenario has never been saved.")
		return errors
	# Validate the canonicalized path, not the spelling supplied by a caller. Without this, a path
	# that began inside PROJECT_ROOT and then escaped with `../` passed the prefix check and turned a
	# UI delete action into an arbitrary project-file delete.
	var normalized := path.simplify_path()
	if normalized.begins_with("%s/" % BUILTIN_ROOT):
		errors.append("Built-in scenarios are read-only and cannot be deleted.")
		return errors
	var under_project := normalized.begins_with("%s/" % PROJECT_ROOT)
	var under_personal := normalized.begins_with("%s/" % PERSONAL_ROOT)
	if not under_project and not under_personal:
		errors.append("Refusing to delete a path outside the scenario library: %s" % path)
		return errors
	if not normalized.ends_with(".%s" % FILE_EXTENSION):
		errors.append("Refusing to delete a non-scenario file: %s" % path)
		return errors
	if not FileAccess.file_exists(normalized):
		errors.append("Scenario file does not exist: %s" % normalized)
		return errors
	var tape_path := "%s.tape.json" % normalized.trim_suffix(".%s" % FILE_EXTENSION)
	for candidate: String in [normalized, _backup_path(normalized), tape_path, _backup_path(tape_path)]:
		if not FileAccess.file_exists(candidate):
			continue
		var remove_error := DirAccess.remove_absolute(candidate)
		if remove_error != OK:
			errors.append("Could not delete %s (error %d)." % [candidate, remove_error])
	if errors.is_empty():
		forget(normalized)
		if not document_uuid.is_empty():
			clear_recovery_draft(document_uuid)
	return errors


## Continuously written while editing so an unsaved recipe survives a crash. Recovery drafts are
## keyed by document uuid, never by file name, so Save As cannot orphan one.
func write_recovery_draft(document: GateriScenarioDocument) -> void:
	ensure_directories()
	var path := "%s/%s.%s" % [RECOVERY_ROOT, document.uuid, FILE_EXTENSION]
	_atomic_write(path, JSON.stringify(document.to_dictionary(), "\t", false, true))


func clear_recovery_draft(document_uuid: String) -> void:
	var path := "%s/%s.%s" % [RECOVERY_ROOT, document_uuid, FILE_EXTENSION]
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


func import_document(source_path: String, destination_root := PERSONAL_ROOT) -> Dictionary:
	var loaded := load_document(source_path)
	if not (loaded["errors"] as PackedStringArray).is_empty():
		return loaded
	var document := loaded["document"] as GateriScenarioDocument
	# An imported scenario becomes a personal draft with a fresh identity, so importing the same
	# file twice cannot silently overwrite the first copy or collide with a teammate's uuid.
	document.origin = Schema.ORIGIN_PERSONAL
	if document.source_uuid.is_empty():
		document.source_uuid = document.uuid
	document.uuid = Schema.new_uuid()
	var destination := "%s/%s" % [destination_root, suggested_file_name(document)]
	destination = _unique_path(destination)
	var saved := save_document(document, destination, false)
	saved["document"] = document
	return saved


func export_document(document: GateriScenarioDocument, destination_root := PROJECT_ROOT) -> Dictionary:
	var copy := GateriScenarioDocument.from_dictionary(document.to_dictionary())
	copy.origin = Schema.ORIGIN_PROJECT
	var destination := _unique_path("%s/%s" % [destination_root, suggested_file_name(copy)])
	var saved := save_document(copy, destination, false)
	saved["document"] = copy
	return saved


func write_tape(tape: GateriScenarioTape, path: String) -> PackedStringArray:
	var errors := tape.validate()
	if not errors.is_empty():
		return errors
	return _atomic_write_with(path, tape.write_json)


func load_tape(path: String) -> Dictionary:
	var errors := PackedStringArray()
	var result := {"errors": errors, "tape": null}
	if not FileAccess.file_exists(path):
		errors.append("Tape file does not exist: %s" % path)
		result["errors"] = errors
		return result
	var size := _file_length(path)
	if size > MAX_TAPE_BYTES:
		# Measured on the 4.7.2 engine: a 190 MB tape needs 7 GB of memory to load and 47 s to refuse.
		errors.append("Tape file is %d MB, over the %d MB the toolkit loads: %s" % [size / 1048576, MAX_TAPE_BYTES / 1048576, path])
		result["errors"] = errors
		return result
	var read := GateriJsonText.parse(FileAccess.get_file_as_string(path))
	var parsed: Variant = read["value"]
	if not parsed is Dictionary:
		errors.append("Tape file is not a JSON object%s: %s" % [(" (%s)" % read["error"]) if not String(read["error"]).is_empty() else "", path])
		result["errors"] = errors
		return result
	var tape := GateriScenarioTape.from_dictionary(parsed as Dictionary)
	result["errors"] = tape.validate()
	result["tape"] = tape
	return result


func is_stale(path: String) -> bool:
	if not _fingerprints.has(path) or not FileAccess.file_exists(path):
		return false
	return _fingerprint(path, FileAccess.get_file_as_string(path)) != _fingerprints[path]


func forget(path: String) -> void:
	_fingerprints.erase(path)


func _describe(path: String, origin: StringName) -> Dictionary:
	var entry := {
		"path": path,
		"origin": String(origin),
		"read_only": is_read_only(origin),
		"name": path.get_file(),
		"uuid": "",
		"tags": [],
		"description": "",
		"stage": "",
		"actors": 0,
		"error": "",
		"modified_unix": FileAccess.get_modified_time(path),
	}
	var read := GateriJsonText.parse(FileAccess.get_file_as_string(path))
	var parsed: Variant = read["value"]
	if not parsed is Dictionary:
		entry["error"] = "not a JSON object" if String(read["error"]).is_empty() else "not JSON: %s" % read["error"]
		return entry
	var raw := parsed as Dictionary
	# A listing reads a whole library, so one damaged file must not cost the others an engine error: text fields are read as text.
	entry["uuid"] = _text_of(raw.get("uuid", ""))
	entry["name"] = _text_of(raw.get("name", path.get_file()))
	entry["description"] = _text_of(raw.get("description", ""))
	entry["tags"] = raw.get("tags", [])
	entry["stage"] = _text_of((raw["stage"] as Dictionary).get("preset", "")) if raw.get("stage", null) is Dictionary else ""
	entry["actors"] = (raw.get("actors", []) as Array).size() if raw.get("actors", null) is Array else 0
	var document := GateriScenarioDocument.from_dictionary(raw)
	var errors := document.validate()
	if not errors.is_empty():
		entry["error"] = errors[0]
	return entry


## Every scenario under `root`, as a path relative to it.
##
## Scenario packs are organised one directory per task or agent (`v2-ground-lmb/`,
## `task05-launcher-aerial/`, ...), so a flat scan hides most of the corpus rather than a corner of
## it: 159 curated project scenarios could not be resolved by name at all, while only the generated
## builtins and a single loose file could. Callers compose `root + "/" + name`, so returning the
## relative path keeps that unchanged and keeps a pack's identity visible in the listing.
##
## Two directory classes are skipped. Dot-directories keep `.recovery` crash drafts out of the
## ordinary personal listing, and any *other* declared root nested inside this one is skipped so the
## builtins that live under `PROJECT_ROOT` are listed once, as builtins, instead of twice under two
## different origins.
static func _list_files(root: String) -> PackedStringArray:
	var names := PackedStringArray()
	if DirAccess.open(root) == null:
		return names
	var nested_roots: Array[String] = []
	for other: String in [BUILTIN_ROOT, PROJECT_ROOT, PERSONAL_ROOT, RECOVERY_ROOT, PROJECT_SCRATCH_ROOT]:
		if other != root and other.begins_with("%s/" % root):
			nested_roots.append(other)
	var pending: Array[String] = [""]
	while not pending.is_empty():
		var relative: String = pending.pop_back()
		var absolute := root if relative.is_empty() else "%s/%s" % [root, relative]
		var directory := DirAccess.open(absolute)
		if directory == null:
			continue
		directory.list_dir_begin()
		var entry := directory.get_next()
		while not entry.is_empty():
			var entry_relative := entry if relative.is_empty() else "%s/%s" % [relative, entry]
			if directory.current_is_dir():
				if not entry.begins_with(".") and not ("%s/%s" % [root, entry_relative]) in nested_roots:
					pending.append(entry_relative)
			elif entry.ends_with(FILE_EXTENSION):
				names.append(entry_relative)
			entry = directory.get_next()
		directory.list_dir_end()
	names.sort()
	return names


static func _unique_path(path: String) -> String:
	if not FileAccess.file_exists(path):
		return path
	var stem := path.trim_suffix(".%s" % FILE_EXTENSION)
	for index in range(2, 500):
		var candidate := "%s_%d.%s" % [stem, index, FILE_EXTENSION]
		if not FileAccess.file_exists(candidate):
			return candidate
	return path


## Temporary write plus rename, keeping the previous valid file as a backup. Project-owned
## scenario scratch/backups live under the `gateri_replay/store/scratch_root` setting (`user://gateri_replay/scratch` by
## default) so a project's source tree never accumulates `.tmp`/`.bak` files; personal user:// saves keep their recovery
## sibling beside the file.
static func _atomic_write(path: String, text: String) -> PackedStringArray:
	return _atomic_write_with(path, func(file: FileAccess) -> int:
		file.store_string(text)
		return text.to_utf8_buffer().size())


## The write of `_atomic_write`, with the content put into the file by `fill(file) -> bytes written`: a file too large to hold as one
## string (a long take) is written a piece at a time.
static func _atomic_write_with(path: String, fill: Callable) -> PackedStringArray:
	var errors := PackedStringArray()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var temporary := _temporary_path(path)
	var backup := _backup_path(path)
	DirAccess.make_dir_recursive_absolute(temporary.get_base_dir())
	DirAccess.make_dir_recursive_absolute(backup.get_base_dir())
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		errors.append("Cannot open %s for writing (error %d)." % [temporary, FileAccess.get_open_error()])
		return errors
	var expected_bytes: int = fill.call(file)
	file.flush()
	var write_error := file.get_error()
	file.close()
	# A full disk or a quota stops a write part way and still lets the file close: what is on disk must be all of the content, or the
	# previous file would be moved aside for a truncated one.
	if write_error != OK or _file_length(temporary) != expected_bytes:
		DirAccess.remove_absolute(temporary)
		errors.append("Could not write all of %s (the disk is full or the folder refuses writes); the previous file is untouched." % path)
		return errors
	if FileAccess.file_exists(path):
		if FileAccess.file_exists(backup):
			DirAccess.remove_absolute(backup)
		if DirAccess.rename_absolute(path, backup) != OK:
			DirAccess.remove_absolute(temporary)
			errors.append("Cannot preserve previous scenario as backup: %s" % backup)
			return errors
	if DirAccess.rename_absolute(temporary, path) != OK:
		errors.append("Cannot move %s into place." % temporary)
		if FileAccess.file_exists(backup) and not FileAccess.file_exists(path):
			DirAccess.rename_absolute(backup, path)
	return errors


static func _text_of(value: Variant) -> String:
	return String(value) if value is String or value is StringName else ""


static func _file_length(path: String) -> int:
	var file := FileAccess.open(path, FileAccess.READ)
	return file.get_length() if file != null else -1


static func _temporary_path(path: String) -> String:
	# One temporary file a process: two editors saving the same scenario must not write into each other's.
	var suffix := "%d.tmp" % OS.get_process_id()
	return _project_scratch_path(path, suffix) if _is_project_path(path) else "%s.%s" % [path, suffix]


static func _backup_path(path: String) -> String:
	return _project_scratch_path(path, "bak") if _is_project_path(path) else "%s.bak" % path


static func _is_project_path(path: String) -> bool:
	var normalized := path.simplify_path()
	return normalized.begins_with("%s/" % PROJECT_ROOT)


static func _project_scratch_path(path: String, suffix: String) -> String:
	var normalized := path.simplify_path()
	var readable_name := normalized.get_file().replace(".", "_")
	var key := normalized.sha256_text().left(16)
	return "%s/%s-%s.%s" % [PROJECT_SCRATCH_ROOT, readable_name, key, suffix]


static func _fingerprint(path: String, text: String) -> String:
	return "%d:%s" % [FileAccess.get_modified_time(path), text.sha256_text()]
