class_name GateriScenarioHost
extends Node
## The root of the scene a game hands the scenario toolkit: the one place the toolkit asks for the game's world, actors,
## clock and content identity. A proof instantiates the host scene, builds a scenario's world, binds a `GateriScenarioRunner`
## to it, runs, and tears the world down; every part a game does not need keeps the default here.
##
## The order a caller keeps:
##  1. `build_world(document)`, then `bind_world(runner)`; a recording starts on that build, or, when
##     `rebuild_before_record()` is true, on a second build before tick 0 (a recording then starts where its replay starts),
##     and every build replaces the last one's actors and world whole;
##  2. `runner.configure(program, actor_adapters(), clock())` or `configure_exact(tape, actor_adapters(), clock(),
##     content_hash(), rules_domains(document))`, then the run;
##  3. `teardown_world()` once the run is over, before the host is freed or builds another scenario's world.
## A world built after `teardown_world()` must equal one built by a new host: that re-entry is what a chained run
## against its fresh run proves.

const RuntimeDomain := preload("res://addons/gateri_replay/core/GateriScenarioRuntimeDomain.gd")


## Called once, before any world is built, with the `SubViewport` the host's world lives in (a proof gives it one of
## `viewport_size()`, with an explicit `world_3d` the host may replace and `own_world_3d` off). Returns every problem found.
## Keep it: a game whose menus or code read input events hands it to its `GateriInputMapActorAdapter` (`set_viewport()`,
## then `set_event_door(true)`) in `build_world()`, so the adapter's actions arrive as events, not only as polling state.
## The workbench has already made the viewport pausable, like the host, so a paused tree stops the world: do not set it again.
func bind(_game_viewport: SubViewport) -> PackedStringArray:
	return PackedStringArray()


## Ends the host after its last run: the world (`teardown_world()`), then whatever `bind()` made.
func teardown() -> void:
	teardown_world()


## The fixed logical size of the gameplay viewport. A game whose simulation reads its viewport (an aim cone from the
## camera aspect, screen-space layout recorded in a packet) records that size into every run, so a proof sizes its viewport
## from this and never from a window or an editor layout: a layout change must not move a recording.
func viewport_size() -> Vector2i:
	return Vector2i(
		int(ProjectSettings.get_setting("display/window/size/viewport_width", 1152)),
		int(ProjectSettings.get_setting("display/window/size/viewport_height", 648)),
	)


## Called on every physics frame before the runner's head, whether or not a run is ticking: what the host updates ahead
## of a tick that the simulation then reads (a camera a projection reads, overlays).
func before_tick() -> void:
	pass


## Camera id to the `Camera3D` or `Camera2D` a rendered replay may show (`replay <tape> --video=<path> --camera=<id>`,
## the format notes); the footage makes the one named current before the first tick. Empty: the
## active camera is used and `--camera` is refused.
func cameras() -> Dictionary:
	return {}


## How a rendered replay's stamp is drawn (`GateriScenarioReplayFootage`); a host restyles it or turns it off by answering keys:
## `enabled` (bool, default true: no stamp at all, the strip and the label both), `strip` (bool, default true: the tick's
## low 16 bits as black and white cells, which a reader of the pixels decodes without the frame index), `corner`
## (`top_left` default, `top_right`, `bottom_left`, `bottom_right`), `scale` (float, default 1.0, the stamp's size
## against the window) and `color` (a `Color` or an HTML colour string, default white, the label's). A key left out keeps
## its default. The replay verb's `--stamp=off` turns the stamp off whatever the host answers. The stamp is drawn over the
## picture the movie records and touches no gameplay state, so the index and the hashes are the same with it or without.
func footage_stamp() -> Dictionary:
	return {}


## Called once by a rendered replay (`replay <tape> --video=<path>`), at the tail of the first tick that differs from the
## tape, with the first differing semantic field and its two values as text: `recorded` is the tape's checkpoint, `replayed`
## this run's. A host that can show where the value sits in its world draws the marker here (a ghost at the recorded
## position, a ring on the actor); the frame the movie takes after the tick shows it. It must change nothing the
## simulation reads, and it is not called by a replay that leaves no footage. The default draws nothing.
func draw_divergence(_field: String, _recorded: String, _replayed: String) -> void:
	pass


## The channel profile `actor` (a document's actor entry) compiles against when the built world has no adapter for it.
func channel_profile_for(_actor: Dictionary) -> GateriScenarioChannelProfile:
	return GateriScenarioChannelProfile.new()


## The provenance a tape recorded on this host carries (`GateriScenarioTape.provenance`): who made it, from what source.
func tape_provenance(document: GateriScenarioDocument) -> Dictionary:
	return {
		"commit": source_revision(),
		"godot_version": Engine.get_version_info().get("string", ""),
		"scenario_name": document.name if document != null else "",
		"base_physics_ticks": Engine.physics_ticks_per_second,
		"recorded_utc": Time.get_datetime_string_from_system(true, true),
	}


## The source revision a run's result names, or "" when the host cannot tell.
func source_revision() -> String:
	return ""


## Lines a finished run prints after its runner stops, before its result is judged (a world's own summary).
func run_report_lines() -> PackedStringArray:
	return PackedStringArray()


## Arms any observer the host attaches to a recording run, as a child of `parent`. The run's own telemetry and result
## must not depend on it.
func begin_run_observation(_parent: Node) -> void:
	pass


## Finishes and frees what `begin_run_observation()` armed.
func end_run_observation() -> void:
	pass


## What releases the process-lifetime caches the world filled (shared meshes), so an exiting process holds none: a
## callable a caller takes after `teardown()` and calls once the host and its world have been freed and their frees have
## run. A static function of the host's script, since no host is left to ask; an empty Callable when there is nothing.
func release_after_free() -> Callable:
	return Callable()


## True when this host's first build of a world differs from a rebuild of it (state a first build leaves that a rebuild
## does not, or the reverse). A recording then runs on a second build, so it starts where its exact replay starts, at the
## cost of one more build per `run`. Default false: one build. A host that is not sure leaves it false and reads the hint a
## `run --verify-exact` prints when its replay differs from tick 0.
func rebuild_before_record() -> bool:
	return false


# ---- The workbench seam (`workbench/GateriWorkbench.gd`) ----
# Every method below is optional and has a neutral default, so a host that answers none of them still gets a working
# workbench over its world. The `workbench_` prefix keeps them off the proof's path: a run, a replay and a verify never call one.

## The cameras the operator may pick: `{id: StringName, label: String, gameplay: bool, inspect: bool}`. Empty: the active
## camera only. `gameplay` marks the camera the input is relative to; a recording switches to it and restores the pick after.
func workbench_cameras() -> Array[Dictionary]:
	return []


## Makes the camera `id` (a `workbench_cameras()` entry) the one the game viewport shows.
func workbench_select_camera(_id: StringName) -> void:
	pass


## An inspection camera move: `op` is `orbit`, `pan`, `zoom` or `focus`, `amount` its screen-space delta. The workbench calls
## it for a drag, a wheel turn or a double click on the game view while the shown camera is one `workbench_cameras()` marks
## `inspect`, outside a take. A host that leaves it alone marks no camera `inspect`.
func workbench_inspect(_op: StringName, _amount: Vector2) -> void:
	pass


## The debug overlays the operator may switch, and the switch. An overlay refreshes only while it is on. The workbench shows
## one check box for each id in the tools row and calls `workbench_set_overlay` on a toggle, and again after every rebuild of
## the world for each overlay still switched on.
func workbench_overlays() -> Array[StringName]:
	return []


func workbench_set_overlay(_id: StringName, _on: bool) -> void:
	pass


## A new scenario document for the library's New action: one actor for each adapter the built world holds, on the default stage.
func workbench_new_document() -> GateriScenarioDocument:
	var document := GateriScenarioDocument.create("New scenario")
	for actor_id: StringName in actor_adapters().keys():
		document.actors.append({"id": String(actor_id), "role": "player", "actor_kind": String(actor_id), "team": "player",
			"behavior": "scripted", "transform": {"position": [0.0, 0.0, 0.0], "yaw_deg": 0.0}})
		document.tracks.append({"actor": String(actor_id), "blocks": []})
	return document


## The stage presets a document may name (a picker sets `stage.preset` of the open document) and the actor templates it may
## add: `{id: StringName, label: String, actor: Dictionary}`, `actor` a document actor entry without its `id`, which the
## workbench makes unique (`id`, `id_2`, ...) together with an empty track. Both pickers appear only when the host answers.
func workbench_stage_presets() -> Array[StringName]:
	return []


func workbench_actor_templates() -> Array[Dictionary]:
	return []


var _quick_actions_from_default := false


## The default reads `res://gateri_replay/quick_actions.json` (`GateriQuickActions`) when the file exists, so a user adds
## buttons by editing JSON; a bad file is reported and offers none. With no file the list is generated from the actor's own
## channels and commands (`GateriQuickActions.generated`), so a host that declares nothing more still has a palette. A host that
## overrides this method owns the list instead.
func workbench_quick_actions(actor: Dictionary) -> Array[Dictionary]:
	_quick_actions_from_default = true
	if FileAccess.file_exists(GateriQuickActions.DEFAULT_PATH):
		var loaded := GateriQuickActions.load_file()
		for error: String in loaded["errors"] as PackedStringArray:
			push_error(error)
		return loaded["actions"] as Array[Dictionary]
	var adapter := actor_adapters().get(StringName(String(actor.get("id", ""))), null) as GateriScenarioActorAdapter
	if adapter != null:
		return GateriQuickActions.generated(adapter.channel_profile(), adapter.command_ids())
	return GateriQuickActions.generated(channel_profile_for(actor))


## True once the default `workbench_quick_actions` has answered for this host, the one that reads
## `res://gateri_replay/quick_actions.json`. A host that overrides the method without calling `super` owns its list, so a file
## written for it would never be read; the workbench offers "Save quick actions as JSON" only when this is true.
func workbench_reads_quick_actions_file() -> bool:
	return _quick_actions_from_default


## The telemetry strip's lines for `sample` (the runner's last telemetry sample). The default names the tick and the time.
func workbench_telemetry_lines(sample: Dictionary) -> PackedStringArray:
	return PackedStringArray(["tick %d" % int(sample.get("tick", 0)), "gameplay %.2f s" % (int(sample.get("gameplay_us", 0)) / 1_000_000.0)])


## Timeline lanes a host adds beside the toolkit's own: `{field: StringName, label: String, color: Color}`, `field` a key of a
## telemetry sample, or a path through it with `/` between the steps (`actors/player/animation`: every actor's values sit under
## `actors` in the sample), whose value is a string for each tick (an empty string draws nothing).
func workbench_timeline_lanes() -> Array[Dictionary]:
	return []


## Lines of the help overlay for the keys the host's game reads.
func workbench_help_lines() -> PackedStringArray:
	return PackedStringArray()


## Tools a host adds to the workbench's tool slot: `{id: StringName, label: String, callable: Callable}`.
func workbench_tools() -> Array[Dictionary]:
	return []


## Builds the scenario's world, its actors and their adapters from `document`. Returns every problem found; on any
## problem the host leaves no half-built world running.
func build_world(_document: GateriScenarioDocument) -> PackedStringArray:
	return PackedStringArray(["%s does not implement GateriScenarioHost.build_world()." % get_script().resource_path])


## Releases what `build_world()` made: the actors' adapters, the world, and anything the world changed outside itself.
func teardown_world() -> void:
	pass


## Actor id to `GateriScenarioActorAdapter` for the built world. A copy: the runner holds its own.
func actor_adapters() -> Dictionary:
	return {}


## The simulation clock of the built world. Null means a clock with no time authority (`GateriScenarioClock` itself).
func clock() -> GateriScenarioClock:
	return null


## Binds the runner to a world the host steps after every tick (`GateriScenarioRunner.set_world`), or clears the binding, and
## hands it `ui_target_rect()` for the pointer blocks that name a UI target. A host that overrides this calls `super()`.
func bind_world(runner: GateriScenarioRunner) -> void:
	runner.set_world()
	runner.set_ui_targets(Callable(self, "ui_target_rect"), Rect2(Vector2.ZERO, Vector2(viewport_size())))


## Where the UI target `target_id` is, a `Rect2` in the gameplay viewport's logical pixels (the same frame `viewport_size()` and
## a pointer channel use; for a `Control` in the game viewport, `get_global_rect()`). A `point`, `click`, `drag` or `scroll`
## block that names a target (`"target": "play_button"`) resolves it here, at the head of the tick after the block starts, and
## acts on the rect's centre moved by the block's `offset`: layout runs on the next frame, so a control a block before it built
## this tick has no rect until then. The toolkit never reads a scene: a game names its own targets (a unique name, a menu id, a
## card slot) and answers for them. Answer a `Rect2()` for a name you do not know, hidden or not built yet; the run then fails
## naming the target. The answer must follow simulation state, never a wall-clock tween or window size, or a recipe's tape
## will not replay.
func ui_target_rect(_target_id: StringName) -> Rect2:
	return Rect2()


## The content identity of the build's base content, as the tape header's `content_hash` binds it; "" binds none.
func content_hash() -> String:
	return ""


## Every content domain a tape of `document` is bound to: domain name to identity text, in the order a tape records
## them. A tape records the map and an exact replay refuses any domain that is missing, extra or different, by name
## (`GateriScenarioTape.compatibility_errors`). Read from the document, not the built world, because an exact replay checks
## compatibility before it builds. A domain over source files can use `hash_files()`; one over packet schemas can use
## `checkpoint_binding()`.
func rules_domains(_document: GateriScenarioDocument) -> Dictionary:
	return {}


## The runtime domain this process runs in (`GateriScenarioRuntimeDomain`, the format notes): the engine build, the loaded
## extension libraries and the host's maths, measured by the toolkit. Every tape binds it whatever a host answers above; a
## host reports it, and does not override it, so a run can write the domain it ran in beside its result, where the headless
## probe a stamp was made with is checked against it.
func runtime_domain() -> String:
	return RuntimeDomain.id()


## Actor kind to the version of the checkpoint packet its adapter writes, in the order the binding lists them.
func checkpoint_schemas() -> Dictionary:
	return {}


## The checkpoint packets a tape is comparable with, as one text: `<kind>:<version>` joined by `;` in the order
## `schemas` (a `checkpoint_schemas()` answer) lists them. The order is the host's declaration, never a hash or an
## interned-name order.
static func checkpoint_binding(schemas: Dictionary) -> String:
	var parts := PackedStringArray()
	for kind: String in schemas:
		parts.append("%s:%d" % [String(kind), int(schemas[kind])])
	return ";".join(parts)


## SHA-256 over `paths` sorted as text, each path's text then its bytes, then each of `trailer` as UTF-8 text. A rules
## domain over source files: any edit to a listed file, a comment included, refuses an older tape.
static func hash_files(paths: Array[String], trailer: PackedStringArray = PackedStringArray()) -> String:
	var sorted := paths.duplicate()
	sorted.sort()
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	for path: String in sorted:
		context.update(path.to_utf8_buffer())
		context.update(FileAccess.get_file_as_bytes(path))
	for line: String in trailer:
		context.update(line.to_utf8_buffer())
	return context.finish().hex_encode()


## Appends to `into` every file under `directory`, recursively, whose extension is one of `kinds`.
static func collect_files(directory: String, kinds: Array[String], into: Array[String]) -> void:
	var access := DirAccess.open(directory)
	if access == null:
		return
	for file: String in access.get_files():
		if kinds.has(file.get_extension()):
			into.append(directory.path_join(file))
	for child: String in access.get_directories():
		collect_files(directory.path_join(child), kinds, into)
