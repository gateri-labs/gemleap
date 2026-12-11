class_name GateriScenarioFootageNote
extends RefCounted
## What a rendered replay's footage asks of an extension (`--footage-note=<res://path of a script that extends this>` on
## the replay verb): extra lines under the stamp, and an end to the replay once the footage has shown enough. The default
## adds nothing and ends nothing. The footage calls it after each tick's tail and never reads or writes simulation state
## through it; `divergence` is the runner's record of the first divergence from the tape, `{}` until there is one.


## Extra stamp lines for the tick that just completed.
func lines(_tick: int, _divergence: Dictionary) -> PackedStringArray:
	return PackedStringArray()


## True when the replay ends after this tick: the movie then holds the frames up to it.
func ends_after(_tick: int, _divergence: Dictionary) -> bool:
	return false
