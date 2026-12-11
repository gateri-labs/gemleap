class_name GateriScenarioSemanticTrack
extends RefCounted
## The semantic hash of every tick of a pass (the format notes). A recording that `retain`s keeps
## each tick's hash with the state it hashes; an exact replay `expect`ing that record is judged on every tick by it
## (`GateriScenarioRunner`), which is finer than the tape's checkpoint cadence, under the checkpoints' straddle rule. It is
## what lets a replay pass build no telemetry packet at all. Nothing of it enters a tape or a checkpoint.

## True: the next recording keeps every tick's hash and state, for the replay that follows it.
var retain := false
## This replay's ticks judged against the expected record, and how many differed by one quantisation bucket only.
var compared := 0
var straddles := 0
var _recorded: Dictionary = {}
var _expected: Dictionary = {}


## Starts a pass: a recording drops what it kept, a replay its counts.
func begin(recording: bool) -> void:
	compared = 0
	straddles = 0
	if recording:
		_recorded = {}


func record(tick: int, semantic_hash: String, state: Dictionary) -> void:
	if retain:
		_recorded[tick] = [semantic_hash, state]


## The last recording's ticks (`{tick: [hash, state]}`), handed over and no longer kept here.
func take_record() -> Dictionary:
	var taken := _recorded
	_recorded = {}
	return taken


## The record the next replay is judged by; `{}` judges none.
func expect(record: Dictionary) -> void:
	_expected = record


## True while a recording keeps its ticks or a replay has a record to be judged by.
func active() -> bool:
	return retain or not _expected.is_empty()


## Judges a replay's `tick` by the expected record: `compare(expected_hash, expected_state, actual_hash, state)` records
## a divergence and returns true for a straddle (`GateriScenarioRunner._compare_semantic`).
func judge(tick: int, semantic_hash: String, state: Dictionary, compare: Callable) -> void:
	var expected: Array = _expected.get(tick, [])
	if expected.is_empty():
		return
	compared += 1
	var straddle: bool = compare.call(String(expected[0]), expected[1], semantic_hash, state)
	if straddle:
		straddles += 1
