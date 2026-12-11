class_name GateriScenarioRunVerdict
extends RefCounted
## How a run ended, as its result says it (`GateriScenarioRunner.run_finished`), so that a caller reading only `status` and
## `errors` never reads a pass that was not one:
## - `completed`: the run reached its end and nothing below holds;
## - `failed`, its `errors` saying why. Besides a refused start, a gate timeout or the duration limit, a recording fails
##   at the tick its evidence breaks: its telemetry stream met a problem (a leaf in no declared channel), or the replay
##   contract refuses its semantic state, so its tape would keep no checkpoint and a replay would be judged by nothing;
## - `diverged`: an exact replay that reached its tape's end after differing from it on the way;
## - the status `stop()` was given (`aborted`, `recorded`).
## However a run ended, its `errors` name a divergence, beside the `divergence` record: its tick, the first differing
## semantic field and both its values.


## The errors a recording's tick adds: `semantic` (the tick's checkpoint state, `{}` on a tick without one) refused by
## the replay contract, with the validator's own messages, the ones an exact replay of its tape is refused with; and the
## telemetry stream's problem. A write failure the stream finds only when its caller closes it stays in the close summary.
static func recording_errors(tick: int, semantic: Dictionary, stream_error: String) -> PackedStringArray:
	var errors := PackedStringArray()
	for refusal: String in GateriScenarioReplayContract.validate_semantic_value(semantic):
		errors.append("Semantic state at tick %d: %s" % [tick, refusal])
	if stream_error != "":
		errors.append("Telemetry stream: %s" % stream_error)
	return errors


## `ended` as the result says it: `completed` is `diverged` for a replay that differed from its tape.
static func status(ended: StringName, divergence: Dictionary) -> StringName:
	return &"diverged" if ended == &"completed" and not divergence.is_empty() else ended


## The run's errors, the divergence named last when there is one.
static func errors(run_errors: PackedStringArray, divergence: Dictionary) -> PackedStringArray:
	var named := run_errors.duplicate()
	if not divergence.is_empty():
		named.append(divergence_message(divergence))
	return named


## The first divergence in one line: its tick, the first differing semantic field and both its values.
static func divergence_message(divergence: Dictionary) -> String:
	return "Exact replay diverged at tick %d (%s: expected %s, got %s)." % [
		int(divergence.get("tick", -1)), String(divergence.get("first_divergent_field", "")),
		String(divergence.get("expected_value", "?")), String(divergence.get("actual_value", "?")),
	]


## The exit code of a replay that differed from its tape and was judged best effort (`exactness: best_effort` or
## `--best-effort`): it reports where the game stopped being repeatable and claims nothing.
const EXIT_INEXACT := 5


## `REPLAY_INEXACT first_tick=<n> fields=<k>`: where the first divergence is and how many fields differed at that tick.
static func inexact_line(divergence: Dictionary) -> String:
	return "REPLAY_INEXACT first_tick=%d fields=%d" % [int(divergence.get("tick", -1)), int(divergence.get("divergent_field_count", 1))]


## True when a replay is judged best effort and its only fault is a divergence: the tape loaded, the replay ran to its end.
static func is_inexact(result: Dictionary, best_effort: bool) -> bool:
	return best_effort and String(result.get("status", "")) == "diverged" and not (result.get("divergence", {}) as Dictionary).is_empty()


## The cold replay's verdict, printed as the proof prints it (`SCENARIO_COLD_REPLAY`), and whether it was exact: it
## completed, compared every checkpoint the tape carries, ended where `expect_ticks` and `expect_hash` say (-1 and "" ask
## nothing), and `extra_errors` (what a replay's footage reports) is empty. A best-effort replay (`best_effort`) that only
## diverged prints `inexact` and the `REPLAY_INEXACT` line instead of `failed`; the caller exits `EXIT_INEXACT` for it.
static func cold_replay(result: Dictionary, checkpoints: int, expect_ticks: int, expect_hash: String, tape_path: String,
		extra_errors: PackedStringArray, best_effort := false) -> bool:
	var divergence := result.get("divergence", {}) as Dictionary
	# What the replay COMPARED, not what the tape holds: a replay at a coarser cadence than the recording visits fewer.
	var compared := int(result.get("checkpoints_compared", 0))
	var exact := String(result.get("status", "")) == "completed" and divergence.is_empty()
	if exact and compared < checkpoints:
		exact = false
		printerr("SCENARIO_COLD_REPLAY compared %d of the tape's %d checkpoints." % [compared, checkpoints])
	if exact and expect_ticks >= 0 and int(result.get("ticks", -1)) != expect_ticks:
		exact = false
		printerr("SCENARIO_COLD_REPLAY tick count %d does not match the recording's %d." % [int(result.get("ticks", -1)), expect_ticks])
	if exact and not expect_hash.is_empty() and String(result.get("final_state_hash", "")) != expect_hash:
		exact = false
		printerr("SCENARIO_COLD_REPLAY final state hash does not match the recording.")
	if not divergence.is_empty():
		printerr("SCENARIO_COLD_REPLAY diverged at tick %d (%s: expected %s, got %s)." % [
			int(divergence.get("tick", -1)), String(divergence.get("first_divergent_field", "?")),
			String(divergence.get("expected_value", "?")), String(divergence.get("actual_value", "?")),
		])
	for error: String in extra_errors:
		exact = false
		printerr("SCENARIO_COLD_REPLAY footage: %s" % error)
	var inexact := is_inexact(result, best_effort) and extra_errors.is_empty()
	print("SCENARIO_COLD_REPLAY %s ticks=%d checkpoints=%d exact=%s tape=%s" % [
		"completed" if exact else ("inexact" if inexact else "failed"), int(result.get("ticks", 0)), compared, str(exact), tape_path,
	])
	if inexact:
		print(inexact_line(divergence))
	return exact
