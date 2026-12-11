## The game's sound effects by name. The WAVs are synthesised from tools/art/legacy/audio/sounds.txt and this Resource is built
## from them by tools/build/build_resources.gd, so a new line in the text file is a new sound here.
class_name SoundBank
extends Resource

@export var sounds: Dictionary[StringName, AudioStream] = {}


## The ids in `wanted` that have no sound with any samples, in the order given.
func missing(wanted: Array[StringName]) -> Array[StringName]:
	var absent: Array[StringName] = []
	for id in wanted:
		var stream := sounds.get(id) as AudioStream
		if stream == null or stream.get_length() <= 0.0:
			absent.append(id)
	return absent
