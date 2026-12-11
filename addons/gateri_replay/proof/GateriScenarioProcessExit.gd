class_name GateriScenarioProcessExit
extends RefCounted
## What a headless scenario process waits for before it exits, so the exit is clean: the wrappers treat ObjectDB,
## resource and RID leak diagnostics as failures. Shared by the proof and any workbench that runs a scenario and quits.

## Wall-clock bound on waiting for the mixer to release the playbacks a shutdown began with.
const AUDIO_RELEASE_TIMEOUT_MS := 2000
## Frames the queued frees get to drain after the world is freed. The budget is generous on purpose: retirement spreads
## over deferred frees, a rendering-server round trip and any live Tween, and a two-frame drain left a variable handful
## of objects alive at exit.
const DRAIN_FRAMES := 6


## Weak references to the playback of every audio player in `tree` that currently holds one. Audio playbacks are
## retired by AudioServer's mix thread, not by the main loop, so a voice still sounding when the world is freed can
## outlive the drain frames whenever the mixer has not run (under `--fixed-fps` a frame is not wall time); take these
## before the world goes and wait on them with `await_audio_released()`.
static func live_audio_playbacks(tree: SceneTree) -> Array[WeakRef]:
	var refs: Array[WeakRef] = []
	for node: Node in tree.root.find_children("*", "", true, false):
		if (node is AudioStreamPlayer or node is AudioStreamPlayer2D or node is AudioStreamPlayer3D) \
				and node.has_stream_playback():
			refs.append(weakref(node.get_stream_playback()))
	return refs


## Pumps frames until AudioServer has released every playback in `refs`, bounded in wall time because the mix thread
## runs on wall time. Nothing live means no wait at all.
static func await_audio_released(tree: SceneTree, refs: Array[WeakRef]) -> void:
	var deadline := Time.get_ticks_msec() + AUDIO_RELEASE_TIMEOUT_MS
	while true:
		var held := 0
		for ref: WeakRef in refs:
			if ref.get_ref() != null:
				held += 1
		if held == 0:
			return
		if Time.get_ticks_msec() >= deadline:
			printerr("SCENARIO_SHUTDOWN %d audio playback(s) still held after %d ms" % [held, AUDIO_RELEASE_TIMEOUT_MS])
			return
		await tree.process_frame


## After the world's frees ran and anything that waited on them was released: the tweens are killed and the drain frames
## run, a drawn frame when there is a display, and the playbacks in `audio` are waited out.
static func drain(tree: SceneTree, audio: Array[WeakRef]) -> void:
	for tween: Tween in tree.get_processed_tweens():
		tween.kill()
	for _drain_frame in DRAIN_FRAMES:
		await tree.process_frame
	if not Engine.is_editor_hint() and DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
	await await_audio_released(tree, audio)
	await tree.process_frame
