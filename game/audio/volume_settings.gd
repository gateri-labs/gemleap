## The volume the player chose for each audio bus, kept between runs in user://settings.cfg. A bus is set in whole
## steps (off, quarter, half, three quarters, full) so the menu can be a plain button.
class_name VolumeSettings
extends RefCounted

const PATH := "user://settings.cfg"
const LEVELS: Array[float] = [0.0, 0.25, 0.5, 0.75, 1.0]
const DEFAULT_STEP := 3


## The saved step for `bus`, or the default when nothing was saved.
static func load_step(bus: StringName) -> int:
	var config := ConfigFile.new()
	if config.load(PATH) != OK:
		return DEFAULT_STEP
	return clampi(int(config.get_value("volume", String(bus), DEFAULT_STEP)), 0, LEVELS.size() - 1)


static func save_step(bus: StringName, step: int) -> void:
	var config := ConfigFile.new()
	config.load(PATH)
	config.set_value("volume", String(bus), step)
	config.save(PATH)


## Sets the bus to the loudness of `step`; step 0 mutes it.
static func apply(bus: StringName, step: int) -> void:
	var index := AudioServer.get_bus_index(bus)
	if index < 0:
		push_error("VolumeSettings: no audio bus named '%s'" % bus)
		return
	AudioServer.set_bus_volume_db(index, linear_to_db(LEVELS[step]))
	AudioServer.set_bus_mute(index, step == 0)
