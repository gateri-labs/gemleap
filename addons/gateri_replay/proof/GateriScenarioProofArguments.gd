class_name GateriScenarioProofArguments
extends RefCounted
## What a proof run is asked to do: its flags, parsed and checked before the proof touches a world, and the environment
## switches its project prefixes. The command line (`cli/main.gd`) and a chain of runs in one process parse with
## `parse()`; `GateriScenarioProof` refuses what `refusal()` names. Flags:
##   --run | --replay-tape=<tape.json>     the route (the command line's route name supplies it)
##   --scenario=<slug, uuid, name or path> the scenario (a replay's tape must belong to it)
##   --output=<directory>                  where a run writes result.json, tape.json and its telemetry stream
##   --speed=<0.25..4>                     the clock's review speed for a run; the gameplay step is unchanged
##   --verify-exact                        replay the run's generated tape in this process and judge it per tick
##   --best-effort                         judge the run as best effort whatever the scenario says: a divergence ends in
##                                         `REPLAY_INEXACT` (exit 5) naming the first tick, not in a failure
##   --digest-telemetry, --motion-review-telemetry   record the adapters' `digest` or `motion_review` channel set
##   --profile=<name or path>, --channel=<id>:<detail>  the capture profile of a run's stream (default full)
##   --expect-ticks=<n>, --expect-hash=<hash>          what a replay must end on (the recording's)
##   --telemetry=<path>                    a replay streams its telemetry there (stream format 3), the column to compare a
##                                         rendered replay's hashes with
##   --frame-index=<path>, --camera=<id>   a replay of an engine started with --write-movie writes its frame index, and
##                                         shows the host camera `id` (both are the replay verb's, `GateriScenarioVideoVerb`)
##   --stamp=off                           a movie replay draws no stamp (the host may restyle it: `footage_stamp()`)
##   --footage-note=<res://script>         a movie replay's `GateriScenarioFootageNote`: extra stamp lines, and when to end

const ENVIRONMENT_PREFIX_SETTING := "gateri_replay/proof/environment_prefix"
const ENVIRONMENT_PREFIX_DEFAULT := "GATERI_REPLAY_"


## The headless short form `replay <tape.json> [flags]` as the long form: the positional tape becomes `--replay-tape=` and, with no
## `--scenario`, the scenario is the tape's own (the id the tape was recorded from, which the store resolves). Arguments that
## are already the long form, or that name no readable tape, are returned unchanged for `parse`/`refusal` to judge.
static func expand_short_form(raw: PackedStringArray) -> PackedStringArray:
	var tape_path := ""
	var expanded := PackedStringArray()
	var named := false
	for argument: String in raw:
		if argument.begins_with("--replay-tape=") or argument == "--run":
			return raw
		if not argument.begins_with("--") and tape_path.is_empty():
			tape_path = argument
			continue
		named = named or argument.begins_with("--scenario=")
		expanded.append(argument)
	if tape_path.is_empty():
		return raw
	expanded.insert(0, "--replay-tape=%s" % tape_path)
	if not named:
		var tape := GateriScenarioStore.new().load_tape(tape_path).get("tape", null) as GateriScenarioTape
		if tape != null:
			expanded.append("--scenario=%s" % tape.scenario_uuid)
	return expanded


## The flags above as a Dictionary; an unrecognised one is kept as `unknown`, which `refusal()` refuses.
static func parse(raw: PackedStringArray) -> Dictionary:
	var parsed: Dictionary = {}
	for argument: String in raw:
		var value := argument.split("=", true, 1)[1] if argument.contains("=") else ""
		# `--output=` once meant the root of the file system, where the run wrote its tape and result.
		if argument.begins_with("--") and argument.contains("=") and value.is_empty():
			parsed["empty_value"] = argument
		if argument == "--run":
			parsed["mode"] = "run"
		elif argument.begins_with("--replay-tape="):
			parsed["mode"] = "replay_tape"
			parsed["replay_tape"] = value
		elif argument == "--verify-exact":
			parsed["verify_exact"] = true
		elif argument == "--best-effort":
			parsed["best_effort"] = true
		elif argument == "--motion-review-telemetry":
			parsed["motion_review_telemetry"] = true
		elif argument == "--digest-telemetry":
			parsed["digest_telemetry"] = true
		elif argument.begins_with("--profile="):
			parsed["profile"] = value
		elif argument.begins_with("--channel="):
			var channels: PackedStringArray = parsed.get("channels", PackedStringArray())
			channels.append(value)
			parsed["channels"] = channels
		elif argument.begins_with("--expect-ticks="):
			if not value.is_valid_int():
				parsed["bad_number"] = argument
			parsed["expect_ticks"] = int(value)
		elif argument.begins_with("--expect-hash="):
			parsed["expect_hash"] = value
		elif argument.begins_with("--telemetry="):
			parsed["telemetry"] = value
		elif argument.begins_with("--frame-index="):
			parsed["frame_index"] = value
		elif argument.begins_with("--camera="):
			parsed["camera"] = value
		elif argument.begins_with("--stamp="):
			parsed["stamp"] = value
		elif argument.begins_with("--footage-note="):
			parsed["footage_note"] = value
		elif argument.begins_with("--scenario="):
			parsed["scenario"] = value
		elif argument.begins_with("--output="):
			parsed["output"] = value
		elif argument.begins_with("--speed="):
			if not value.is_valid_float():
				parsed["bad_number"] = argument
			parsed["speed"] = float(value)
		else:
			# A tool that answers a different question than the one asked is worse than one that refuses.
			parsed["unknown"] = argument
	return parsed


## "" or why `parsed` is refused before any world is built: the checks that need nothing but the flags.
static func refusal(parsed: Dictionary) -> String:
	if parsed.has("unknown"):
		return "Unrecognised argument: %s" % String(parsed["unknown"])
	if parsed.has("empty_value"):
		return "%s needs a value after the equals sign." % String(parsed["empty_value"]).split("=")[0]
	if parsed.has("bad_number"):
		return "%s is not a number." % String(parsed["bad_number"])
	var mode := String(parsed.get("mode", ""))
	if mode.is_empty():
		return "SCENARIO_PROOF needs --run or --replay-tape=<tape>."
	if bool(parsed.get("motion_review_telemetry", false)) and bool(parsed.get("digest_telemetry", false)):
		return "--motion-review-telemetry and --digest-telemetry select different telemetry tiers; pass one."
	if mode == "replay_tape" and (parsed.has("profile") or parsed.has("channels")):
		return "--profile and --channel apply to --run only."
	if mode == "run" and (parsed.has("telemetry") or parsed.has("frame_index") or parsed.has("camera") or parsed.has("stamp") or parsed.has("footage_note")):
		return "--telemetry, --frame-index, --camera, --stamp and --footage-note apply to a replay only."
	return GateriScenarioReplayFootage.argument_refusal(parsed) if mode == "replay_tape" else ""


## `<prefix><name>` from the environment, the prefix being the project's (`gateri_replay/proof/environment_prefix`).
static func environment(name: String) -> String:
	var prefix := String(ProjectSettings.get_setting(ENVIRONMENT_PREFIX_SETTING, ENVIRONMENT_PREFIX_DEFAULT))
	return OS.get_environment(prefix + name)
