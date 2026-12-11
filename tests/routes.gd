## One scripted route per level, in catalog order, as RouteBot cues: [x in tiles, ticks to hold jump]. Tuned by hand
## with `tests/run.sh --probe=N`; a level edit that moves a jump usually means moving its cue.
class_name Routes
extends RefCounted

const CUES: Array[Array] = [
	[[14.5, 14], [31.2, 18], [42.5, 10], [59.6, 18], [67.6, 18], [74.2, 12]],
	[[9.0, 18], [19.0, 14], [30.6, 18], [48.3, 18], [64.0, 12], [69.0, 14], [74.0, 18], [86.0, 18], [95.0, 18]],
	[[13.0, 18], [19.6, 18], [26.6, 14], [32.6, 16], [37.6, 18], [50.6, 12], [56.6, 10], [62.6, 16], [67.6, 18],
		[82.6, 12], [87.6, 18], [92.6, 18], [97.6, 12], [106.6, 12], [112.6, 18], [118.6, 14]],
]
