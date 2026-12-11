## Replays tapes one after another in one process, each in a fresh proof (the toolkit's `chain_segment` seam), and
## exits 0 only when every segment matched its tape. The tapes were recorded one to a process, so a chained pass is the
## chained run equal to the fresh one: nothing a segment left behind (physics contact history, input state, a freed
## level) moved the next. Arguments after `--`: the tape directory, then the scenario slugs in the order to replay.
##   godot --headless --fixed-fps 60 --script res://tests/replay_chain.gd -- <tape directory> <slug>...
extends SceneTree

const PROOF_SCENE := "res://addons/gateri_replay/proof/GateriScenarioProof.tscn"


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var arguments := OS.get_cmdline_user_args()
	if arguments.size() < 2:
		printerr("replay_chain: a tape directory, then one or more scenario slugs")
		quit(2)
		return
	var directory := arguments[0]
	var failures := 0
	for slug: String in arguments.slice(1):
		var proof := (load(PROOF_SCENE) as PackedScene).instantiate() as GateriScenarioProof
		proof.chain_segment = true
		proof.chain_arguments = GateriScenarioProofArguments.parse(PackedStringArray([
			"--replay-tape=%s" % directory.path_join(slug).path_join("tape.json"), "--scenario=%s" % slug,
		]))
		root.add_child(proof)
		var code: int = await proof.chain_segment_finished
		proof.queue_free()
		await process_frame
		print("CHAIN %s %s" % [slug, "ok" if code == 0 else "exit %d" % code])
		failures += int(code != 0)
	print("CHAIN %s: %d segment(s), %d failure(s)" % ["failed" if failures > 0 else "ok", arguments.size() - 1, failures])
	quit(1 if failures > 0 else 0)
