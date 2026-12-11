class_name GateriScenarioFrameIndex
extends RefCounted
## The sidecar of a rendered replay (the format notes): which movie frame shows which tick. A movie
## frame is not a tick until this index says so: the movie starts with the process, before the host builds its world, and
## the writer takes one frame per main iteration whether or not a tick ran in it. The runner notes each tick's frame at its
## tail; every frame that holds no tick is marked, so `frames` equals the marked frames plus the ticks.
##
## Format 1, one JSON object:
##   `frames`                 the movie's frame count
##   `unticked`               `[[first, last], ...]`, the marked frames: those before tick 0 and after the last tick
##   `ticks`                  how many ticks the replay ran
##   `columns`                the hash columns of `rows`, as the telemetry stream names them
##   `rows`                   `[frame, tick, semantic_state_hash, <one hash a column>]`, one per tick, in tick order
##   `first_divergent_tick`   the replay's first divergence from its tape (-1 when none), with `divergence` its record
## plus the run's identities (`scenario`, `tape_hash`, `tick_rate`, `movie_fps`) and the names of the movie and of the
## telemetry stream beside it, whose hash rows `rows` copies, so a headless replay's stream is the column to compare.

const FORMAT := 1
const SUFFIX := ".index.json"

## The movie frame each tick was drawn on, as the tail noted it.
var _frame_of: Dictionary = {}
var _divergence: Dictionary = {}


## The index beside a movie: `out.avi` is indexed by `out.index.json`.
static func path_for(video: String) -> String:
	return "%s%s" % [video.get_basename(), SUFFIX]


## The telemetry stream beside a movie, which the index's hash columns are read from.
static func stream_path_for(video: String) -> String:
	return "%s.telemetry.json.zst" % video.get_basename()


## Notes that `tick` was drawn on movie frame `frame`, and the replay's divergence as it stands at that tick.
func note_tick(tick: int, frame: int, divergence: Dictionary) -> void:
	_frame_of[tick] = frame
	if _divergence.is_empty() and not divergence.is_empty():
		_divergence = divergence.duplicate(true)


func tick_count() -> int:
	return _frame_of.size()


## The frame tick `tick` was drawn on, or -1.
func frame_of(tick: int) -> int:
	return int(_frame_of.get(tick, -1))


## The index as a Dictionary. `stream_rows` and `columns` are the telemetry stream's (`GateriScenarioTelemetryReader.rows`, and
## the `columns` of its header); `frames` is the movie's frame count; `identity` is merged in as given.
func build(stream_rows: Array, columns: PackedStringArray, frames: int, identity: Dictionary) -> Dictionary:
	var rows: Array = []
	for row_variant: Array in stream_rows:
		var tick := int(row_variant[0])
		var row: Array = [frame_of(tick), tick]
		row.append_array(row_variant.slice(1))
		rows.append(row)
	var index := identity.duplicate(true)
	index["index_format"] = FORMAT
	index["frames"] = frames
	index["ticks"] = rows.size()
	index["unticked"] = _unticked(frames)
	index["columns"] = columns
	index["rows"] = rows
	index["first_divergent_tick"] = int(_divergence.get("tick", -1))
	index["divergence"] = _divergence.duplicate(true)
	return index


## "" or why `index` cannot be what a movie of its ticks is: a frame with two meanings, or a count that does not close.
static func refusal(index: Dictionary) -> String:
	if int(index.get("index_format", 0)) != FORMAT:
		return "frame index format %s is not %d" % [str(index.get("index_format", "none")), FORMAT]
	var rows: Array = index.get("rows", [])
	var marked := 0
	for span: Array in index.get("unticked", []):
		marked += int(span[1]) - int(span[0]) + 1
	if marked + rows.size() != int(index.get("frames", -1)):
		return "frame index: %d marked frames and %d ticks are not its %s frames" % [marked, rows.size(), str(index.get("frames", "?"))]
	var previous_frame := -1
	var previous_tick := -1
	for row: Array in rows:
		if int(row[0]) <= previous_frame or int(row[1]) != previous_tick + 1:
			return "frame index: tick %d is on frame %d, after frame %d" % [int(row[1]), int(row[0]), previous_frame]
		previous_frame = int(row[0])
		previous_tick = int(row[1])
	return ""


## The frames no tick was drawn on, as ranges: `frames` covers `0..frames-1`, and the ticks' frames are one run.
func _unticked(frames: int) -> Array:
	var spans: Array = []
	if _frame_of.is_empty():
		return [[0, frames - 1]] if frames > 0 else spans
	var ticks: Array = _frame_of.keys()
	ticks.sort()
	var first := int(_frame_of[ticks[0]])
	var last := int(_frame_of[ticks[ticks.size() - 1]])
	if first > 0:
		spans.append([0, first - 1])
	if frames - 1 > last:
		spans.append([last + 1, frames - 1])
	return spans
