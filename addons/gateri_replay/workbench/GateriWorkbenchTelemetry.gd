class_name GateriWorkbenchTelemetry
extends Node
## The telemetry strip and the diagnostics tab. The strip is plain labels with fixed fields, refreshed at most ten times a second
## and only when the tick moved and the text changed (a rich-text rebuild every frame was the cost that made the old stage lag).
## The large "view" packet is requested from the runner only while the run is paused or stepping and nothing records, so a
## recording builds exactly the packet it stores and no more.

const REFRESH_SECONDS := 0.1
const LINES := 8
const VIEW_SET: StringName = &"full"

var _wb: GateriWorkbench
var _labels: Array[Label] = []
var _since := 0.0
var _last_tick := -1
var _refreshes := 0


func bind_workbench(workbench: GateriWorkbench) -> void:
	_wb = workbench
	var box := _wb.get_node("%TelemetryBox") as VBoxContainer
	for _line in LINES:
		var label := Label.new()
		label.clip_text = true
		box.add_child(label)
		_labels.append(label)
	_wb.runner.state_changed.connect(_on_state)
	_wb.reported.connect(func(_text: String, _is_error: bool) -> void: _refresh_diagnostics())
	_wb.tape_changed.connect(_refresh_diagnostics)
	_refresh_diagnostics()


func refresh_count() -> int:
	return _refreshes


func _process(delta: float) -> void:
	_since += delta
	if _since < REFRESH_SECONDS or _wb.runner == null or not (_wb.get_node("%BottomTabs") as Control).is_visible_in_tree():
		return
	_since = 0.0
	var tick := _wb.runner.current_tick()
	if tick == _last_tick or _wb.host == null:
		return
	_last_tick = tick
	_refreshes += 1
	var lines := _wb.host.workbench_telemetry_lines({
		"tick": tick, "gameplay_us": _wb.runner.current_gameplay_us(), "sample": _wb.runner.last_telemetry_sample(),
	})
	for index: int in LINES:
		var text := lines[index] if index < lines.size() else ""
		if _labels[index].text != text:
			_labels[index].text = text


func _on_state(state: int) -> void:
	var inspecting := state == GateriScenarioRunner.State.PAUSED and not _wb.recording.is_recording()
	_wb.runner.set_telemetry_view(VIEW_SET if inspecting else &"")


func _refresh_diagnostics() -> void:
	var lines := PackedStringArray()
	var tape := _wb.tape
	if tape != null:
		lines.append("Tape %s: %d input ticks, %d checkpoints%s" % [
			tape.kind, tape.input_count(), tape.checkpoint_count(), ", TRUNCATED HOLD" if tape.has_truncated_hold() else ""])
		var pacing := tape.provenance.get("pacing", {}) as Dictionary
		if not pacing.is_empty():
			lines.append("Pacing: %d frames, %d ran more than one tick, longest %.1f ms, render scale %.2f, %s" % [
				int(pacing.get("frames", 0)), int(pacing.get("frames_over_one_tick", 0)), float(pacing.get("longest_frame_ms", 0.0)),
				float(pacing.get("render_scale", 1.0)), String(pacing.get("renderer", ""))])
	lines.append_array(_wb.log_lines().slice(maxi(0, _wb.log_lines().size() - 40)))
	(_wb.get_node("%DiagnosticsLabel") as Label).text = "\n".join(lines)
