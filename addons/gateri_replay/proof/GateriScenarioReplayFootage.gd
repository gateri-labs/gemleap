class_name GateriScenarioReplayFootage
extends RefCounted
## What a cold replay leaves besides its verdict (the format notes): its telemetry stream
## (`--telemetry=<path>`, the column a rendered replay's hashes are compared with) and, when the engine was started with
## `--write-movie`, the frame index (`--frame-index=<path>`, `GateriScenarioFrameIndex`) and the picture the movie records.
##
## The movie is the window, so this puts the gameplay viewport in it, with a stamp: the tick and the first eight digits of
## its semantic hash, and the tick's low 16 bits as a strip of black and white cells a reader of the pixels can decode
## without the index (the proof that the index maps frames to ticks reads these). A tick that differs from the tape is
## stamped. Nothing here reads or writes simulation state: the footage observes the runner's `tick_advanced`, after the
## tick's tail has judged it.
##
## The stamp is the host's to restyle or turn off (`GateriScenarioHost.footage_stamp()`), and the verb's `--stamp=off` turns it off
## whatever the host says; with it off the picture is the viewport alone and the index and hashes are unchanged. A host that
## implements `GateriScenarioHost.draw_divergence()` is called once, at the tail of the first tick that differs. An extension
## (`--footage-note=<script>`, a `GateriScenarioFootageNote`) adds stamp lines and may end the replay once the footage has shown
## enough; the replay then ends early, so it is judged by its divergence and not by its tape's end.
##
## A movie replay is refused unless the movie's rate is the tape's tick rate and the engine's physics rate (a frame per
## tick, as the writer takes one per main iteration), exit 2 as every refused argument is.

const STAMP_LAYER := 100
const CODE_CELLS := 16
const NOTE_FOLDER := "/addons/"
const CORNERS := ["top_left", "top_right", "bottom_left", "bottom_right"]

## "" or why the footage cannot be made; `GateriScenarioProof` refuses the replay (exit 2) when it is set.
var refusal := ""

var _proof: Node
var _runner: GateriScenarioRunner
var _host: GateriScenarioHost
var _viewport: SubViewport
var _cli: Dictionary
var _header: Dictionary
var _movie := movie_path()
var _index := GateriScenarioFrameIndex.new()
var _identity: Dictionary = {}
var _hash_at: Dictionary = {}
var _layer: CanvasLayer
var _label: Label
var _box: Control
var _stamp_rect := Rect2()
var _cells: Array[ColorRect] = []
var _note: GateriScenarioFootageNote
var _cursor: GateriScenarioFootageCursor
var _drawn := false
var _rows: Array = []
var _columns := PackedStringArray()
var _tape_rate_value := 0


## True when the flags or the engine ask for footage, which makes the replay build telemetry packets.
static func requested(cli: Dictionary) -> bool:
	return cli.has("telemetry") or cli.has("frame_index") or movie_path() != ""


static func movie_path() -> String:
	return Engine.get_write_movie_path()


## The rate the engine writes its movie at, read from the step it takes a frame: `--fixed-fps` is consumed by the engine
## and never reaches a script's command line, but the process step of a movie run is one over the rate
## (`main/main_timer_sync.cpp:433-434`). 0 until a frame has run.
func movie_rate() -> int:
	var step := _proof.get_process_delta_time()
	return roundi(1.0 / step) if step > 0.0 else 0


func _init(proof: Node, runner: GateriScenarioRunner, host: GateriScenarioHost, viewport: SubViewport, cli: Dictionary, header: Dictionary) -> void:
	_proof = proof
	_runner = runner
	_host = host
	_viewport = viewport
	_cli = cli
	_header = header


## "" or why the flags alone refuse footage: an index with no stream to take its hashes from, or with no movie to index.
static func argument_refusal(cli: Dictionary) -> String:
	var moving := movie_path() != ""
	if cli.has("frame_index") and not (cli.has("telemetry") and moving):
		return "--frame-index needs --telemetry and an engine started with --write-movie: the index's hash columns are the stream's, and its frames the movie's (use the replay verb with --video)."
	if moving and not cli.has("frame_index"):
		return "A movie replay needs --frame-index and --telemetry: a movie frame is not a tick until the index says so (use the replay verb with --video)."
	if cli.has("camera") and not moving:
		return "--camera applies to a movie replay."
	if (cli.has("stamp") or cli.has("footage_note")) and not moving:
		return "--stamp and --footage-note apply to a movie replay."
	if cli.has("stamp") and String(cli["stamp"]) != "off":
		return "--stamp=%s is not a stamp setting: the stamp is on unless --stamp=off." % String(cli["stamp"])
	return ""


## The footage of `tape`'s replay, or null when none is asked for. `header` is the stream's header.
static func prepare(proof: Node, runner: GateriScenarioRunner, host: GateriScenarioHost, viewport: SubViewport, cli: Dictionary,
		tape: GateriScenarioTape, header: Dictionary) -> GateriScenarioReplayFootage:
	if not requested(cli):
		return null
	var footage := GateriScenarioReplayFootage.new(proof, runner, host, viewport, cli, header)
	footage.refusal = footage.refuse_for(tape)
	return footage


## Called once the runner has started (it clears its streams then): opens the stream, shows the viewport and watches ticks.
func begin() -> PackedStringArray:
	var errors := PackedStringArray()
	var stream_path := String(_cli.get("telemetry", ""))
	if _runner.stream_telemetry_to(stream_path, _header) != OK:
		errors.append("Cannot open the telemetry stream %s." % stream_path)
	if _movie != "":
		_select_camera(String(_cli.get("camera", "")))
		_build_stamp()
		_runner.tick_advanced.connect(_on_tick_advanced)
		# A signal's callable does not keep this alive past the replay; the proof's metadata does, until the engine leaves.
		_proof.set_meta(&"replay_footage", self)
		_proof.tree_exiting.connect(_write_index, CONNECT_ONE_SHOT)
	return errors


## Closes the stream and checks it against what the footage saw at each tick tail. Errors fail the replay.
func finish(result: Dictionary) -> PackedStringArray:
	var errors := PackedStringArray()
	var summary := _runner.close_telemetry_stream()
	if String(summary.get("error", "")) != "":
		errors.append("Telemetry stream: %s" % String(summary["error"]))
		return errors
	var reader := GateriScenarioTelemetryReader.new()
	if not reader.open(String(_cli["telemetry"])):
		errors.append(reader.error)
		return errors
	if int(summary.get("samples", 0)) != int(result.get("ticks", -1)):
		errors.append("The telemetry stream holds %d samples for a %d-tick replay." % [int(summary.get("samples", 0)), int(result.get("ticks", -1))])
	_rows = reader.rows
	_columns = PackedStringArray(reader.header.get("columns", []))
	if _movie == "":
		return errors
	if _index.tick_count() != _rows.size():
		errors.append("The footage saw %d ticks, the stream holds %d." % [_index.tick_count(), _rows.size()])
	for row: Array in _rows:
		if String(_hash_at.get(int(row[0]), "")) != String(row[1]):
			errors.append("Tick %d: the stream's semantic hash is not the one the tail produced." % int(row[0]))
			break
	_identity = {
		"scenario": String((_header.get("scenario", {}) as Dictionary).get("name", "")),
		"tape_hash": String(_header.get("tape_hash", "")),
		"tick_rate": _tape_rate_value,
		"movie_fps": movie_rate(),
		"video": _movie.get_file(),
		"stream": String(_cli["telemetry"]).get_file(),
	}
	return errors


## True when the engine is writing a movie of this replay: the movie ends on the frame of the last tick, so
## the replay requests its exit from the tick that ends it (`GateriScenarioProof`), before that iteration's draw.
func records_movie() -> bool:
	return _movie != ""


## "" or why this replay cannot leave footage: the flags, then the movie's format and rate, then the camera.
func refuse_for(tape: GateriScenarioTape) -> String:
	var flags := argument_refusal(_cli)
	if flags != "":
		return flags
	_tape_rate_value = _rate_of(tape)
	if _movie == "":
		return ""
	if _movie.get_extension() not in ["avi", "png"]:
		return "The movie %s is not an .avi or a .png sequence, the formats the engine's writer makes." % _movie
	if movie_rate() != _tape_rate_value or Engine.physics_ticks_per_second != _tape_rate_value:
		return "The movie runs at %d frames a second and physics at %d ticks a second; the tape is %d ticks a second. A movie frame is one tick only when all three agree." % [
			movie_rate(), Engine.physics_ticks_per_second, _tape_rate_value,
		]
	var camera := String(_cli.get("camera", ""))
	var cameras := _host.cameras()
	if camera != "" and not cameras.has(camera):
		return "The host has no camera '%s' (it names: %s)." % [camera, ", ".join(PackedStringArray(cameras.keys())) if not cameras.is_empty() else "none"]
	return _load_note(String(_cli.get("footage_note", "")))


## "" or why the footage note at `path` cannot be used; sets `_note` when it can.
func _load_note(path: String) -> String:
	if path == "":
		return ""
	if not path.contains(NOTE_FOLDER) or not ResourceLoader.exists(path):
		return "--footage-note=%s is not a script under an addons folder." % path
	var script := load(path) as GDScript
	var note: Object = script.new() if script != null and script.can_instantiate() else null
	if not note is GateriScenarioFootageNote:
		return "--footage-note=%s does not extend GateriScenarioFootageNote." % path
	_note = note as GateriScenarioFootageNote
	return ""


static func _rate_of(tape: GateriScenarioTape) -> int:
	return int((tape.clock_segments[0] as Dictionary).get("physics_ticks_per_second", 0)) if not tape.clock_segments.is_empty() else 0


func _select_camera(camera_id: String) -> void:
	var camera := _host.cameras().get(camera_id) as Node if camera_id != "" else null
	if camera is Camera3D:
		(camera as Camera3D).make_current()
	elif camera is Camera2D:
		(camera as Camera2D).make_current()


func _build_stamp() -> void:
	# The stamp is canvas content, so it is sized by the canvas the movie records (the window's size, or the viewport's
	# logical size under a `viewport` stretch mode), not by the window's pixels.
	var canvas_size := _proof.get_viewport().get_visible_rect().size
	_layer = CanvasLayer.new()
	_layer.layer = STAMP_LAYER
	var picture := TextureRect.new()
	picture.texture = _viewport.get_texture()
	picture.set_anchors_preset(Control.PRESET_FULL_RECT)
	picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_layer.add_child(picture)
	_proof.add_child(_layer)
	var style := _host.footage_stamp()
	if String(_cli.get("stamp", "")) == "off" or not bool(style.get("enabled", true)):
		return
	if not _pointer_adapters().is_empty():
		# Under the stamp's box, so the strip a reader decodes is never covered; presentation only.
		_cursor = GateriScenarioFootageCursor.new()
		_cursor.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_layer.add_child(_cursor)
	var cell := maxi(4, roundi(maxi(4, int(canvas_size.x) / (CODE_CELLS * 2)) * clampf(float(style.get("scale", 1.0)), 0.25, 4.0)))
	var corner := String(style.get("corner", "top_left"))
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(box)
	if bool(style.get("strip", true)):
		var strip := Control.new()
		strip.custom_minimum_size = Vector2(cell * CODE_CELLS, cell)
		strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		box.add_child(strip)
		var backdrop := ColorRect.new()
		backdrop.color = Color(0.5, 0.5, 0.5)
		backdrop.size = Vector2(cell * CODE_CELLS, cell)
		strip.add_child(backdrop)
		for bit in CODE_CELLS:
			var rect := ColorRect.new()
			rect.position = Vector2(cell * bit, 0)
			rect.size = Vector2(cell, cell)
			strip.add_child(rect)
			_cells.append(rect)
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", cell)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", maxi(1, cell / 4))
	var tint := Color.WHITE
	if style.get("color") is Color:
		tint = style["color"] as Color
	elif style.has("color"):
		tint = Color.html(String(style["color"]))
	_label.add_theme_color_override("font_color", tint)
	box.add_child(_label)
	_box = box
	_place(box, corner if CORNERS.has(corner) else "top_left")


## Puts the stamp's box in `corner` of the window, growing away from it.
func _place(box: Control, corner: String) -> void:
	var preset := {
		"top_left": Control.PRESET_TOP_LEFT, "top_right": Control.PRESET_TOP_RIGHT,
		"bottom_left": Control.PRESET_BOTTOM_LEFT, "bottom_right": Control.PRESET_BOTTOM_RIGHT,
	}[corner] as Control.LayoutPreset
	box.set_anchors_and_offsets_preset(preset)
	box.grow_horizontal = Control.GROW_DIRECTION_END if corner.ends_with("left") else Control.GROW_DIRECTION_BEGIN
	box.grow_vertical = Control.GROW_DIRECTION_END if corner.begins_with("top") else Control.GROW_DIRECTION_BEGIN


## After tick `completed`'s tail: which frame it will be drawn on, and its stamp.
func _on_tick_advanced(_next_tick: int, _gameplay_us: int) -> void:
	var completed := _runner.completed_tick()
	var semantic_hash := String(_runner.last_telemetry_sample().get("semantic_state_hash", ""))
	var divergence := _runner.divergence()
	_hash_at[completed] = semantic_hash
	_index.note_tick(completed, Engine.get_frames_drawn(), divergence)
	if not divergence.is_empty() and not _drawn:
		_drawn = true
		_host.draw_divergence(String(divergence.get("first_divergent_field", "")), String(divergence.get("expected_value", "")),
			String(divergence.get("actual_value", "")))
	if _cursor != null:
		_draw_cursor()
	if _label != null:
		_stamp(completed, semantic_hash, divergence)
	if _note != null and _note.ends_after(completed, divergence):
		_end_replay.call_deferred()


## Every actor adapter that answers a pointer (`pointer_position()` and `held_buttons()`, `GateriPointerActorAdapter`'s).
func _pointer_adapters() -> Array:
	var found: Array = []
	var adapters := _host.actor_adapters()
	var ids := adapters.keys()
	ids.sort_custom(func(a: Variant, b: Variant) -> bool: return String(a) < String(b))
	for id in ids:
		var adapter: Object = adapters[id]
		if adapter != null and adapter.has_method("pointer_position") and adapter.has_method("held_buttons"):
			found.append(adapter)
	return found


## Draws the first pointer actor's cursor where its value put it this tick, mapped from the gameplay viewport to the canvas the
## way the picture is (centred, aspect kept). It reads the adapter after the tick, never the other way round.
func _draw_cursor() -> void:
	var adapters := _pointer_adapters()
	if adapters.is_empty():
		_cursor.visible = false
		return
	var position: Vector2 = adapters[0].pointer_position()
	var held: int = adapters[0].held_buttons()
	_cursor.visible = position != Vector2.ZERO or held != 0
	var canvas := _proof.get_viewport().get_visible_rect().size
	var source := Vector2(_viewport.size)
	var factor := minf(canvas.x / source.x, canvas.y / source.y)
	_cursor.place((canvas - source * factor) * 0.5 + position * factor, held != 0, maxf(1.0, factor))


func _stamp(completed: int, semantic_hash: String, divergence: Dictionary) -> void:
	for bit in _cells.size():
		_cells[bit].color = Color.WHITE if (completed >> bit) & 1 == 1 else Color.BLACK
	var lines := PackedStringArray(["t%05d %s" % [completed, semantic_hash.substr(0, 8)]])
	if not divergence.is_empty():
		lines[0] += " DIVERGED t%d %s" % [int(divergence.get("tick", -1)), String(divergence.get("first_divergent_field", ""))]
	if _note != null:
		lines.append_array(_note.lines(completed, divergence))
	_label.text = "\n".join(lines)
	_grow_stamp_rect()


## The stamp's own extent on the canvas, outline included, as the union of every size its box took: the index carries it so a
## checker measures the stamp that was drawn, not a size it assumed.
func _grow_stamp_rect() -> void:
	if _box == null or not is_instance_valid(_box):
		return
	var reach := float(_label.get_theme_constant("outline_size"))
	# Each child's minimum size is computed now: the box's own size (and its cached minimum) lags the text a layout pass behind.
	var extent := Vector2.ZERO
	for child in _box.get_children():
		var part := (child as Control).get_combined_minimum_size()
		extent = Vector2(maxf(extent.x, part.x), extent.y + part.y)
	var rect := Rect2(_box.get_global_rect().position, extent).grow(reach)
	_stamp_rect = rect if _stamp_rect.size == Vector2.ZERO else _stamp_rect.merge(rect)


## The note asked for the replay to end: the runner stops after this tick, and the replay's verdict is its divergence.
func _end_replay() -> void:
	_runner.stop(&"aborted")


## As the engine leaves: the writer takes a frame for every main iteration, so the movie holds as many frames as the
## engine drew (the frame counter is read here, and the writer's own count must agree: `GateriScenarioVideoVerb` checks).
func _write_index() -> void:
	_grow_stamp_rect()
	var index := _index.build(_rows, _columns, Engine.get_frames_drawn(), _identity)
	if _stamp_rect.size != Vector2.ZERO:
		var canvas := _proof.get_viewport().get_visible_rect().size
		var rect := _stamp_rect.intersection(Rect2(Vector2.ZERO, canvas))
		index["stamp_rect"] = [floori(rect.position.x), floori(rect.position.y), ceili(rect.end.x), ceili(rect.end.y)]
	var problem := GateriScenarioFrameIndex.refusal(index)
	if problem != "":
		printerr("SCENARIO_FOOTAGE %s" % problem)
		return
	var file := FileAccess.open(String(_cli["frame_index"]), FileAccess.WRITE)
	if file == null:
		printerr("SCENARIO_FOOTAGE cannot write %s" % String(_cli["frame_index"]))
		return
	file.store_string(JSON.stringify(index, "\t", false, true))
	file.close()
