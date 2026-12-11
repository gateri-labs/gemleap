## Synthesises every sound in the game from the text files beside it, with no recorded or outside audio:
##   godot --headless --path . --script res://tools/art/legacy/audio/generate_audio.gd
## tools/art/legacy/audio/sounds.txt holds one sound effect per line (see the key list in that file); tools/art/legacy/audio/music.txt holds
## the music bed as tracks of notes. The WAVs land in audio/sfx/ and audio/music/ and are committed, so the game runs
## without regenerating. The noise source is a generator seeded per sound, so the same text gives the same bytes.
extends SceneTree

const SOUNDS_PATH := "res://tools/art/legacy/audio/sounds.txt"
const MUSIC_PATH := "res://tools/art/legacy/audio/music.txt"
const SFX_DIR := "res://audio/sfx"
const MUSIC_DIR := "res://audio/music"
const MIX_RATE := 22050
const SEMITONES: Dictionary = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}

var _errors: PackedStringArray = []
var _written: int = 0


func _init() -> void:
	DirAccess.make_dir_recursive_absolute(SFX_DIR)
	DirAccess.make_dir_recursive_absolute(MUSIC_DIR)
	_sound_effects()
	_music()
	if not _errors.is_empty():
		for message: String in _errors:
			printerr("generate_audio: ", message)
		quit(1)
		return
	print("generate_audio: wrote %d wav(s)" % _written)
	quit(0)


## One line per sound: NAME key=value ... See sounds.txt for the keys.
func _sound_effects() -> void:
	var lines := FileAccess.get_file_as_string(SOUNDS_PATH).split("\n")
	for i in lines.size():
		var line := lines[i].strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var words := line.split(" ", false)
		var where := "sounds.txt:%d" % (i + 1)
		var params := _params(words, 1, where)
		var samples := _voice(params, where)
		_save(samples, SFX_DIR.path_join(words[0] + ".wav"), false)


## music.txt: `tempo BPM`, then `track NAME key=value ...` followed by note lines NOTE:BEATS (`-` is a rest).
## Every track must add up to the same number of beats, so the loop closes without a seam.
func _music() -> void:
	var lines := FileAccess.get_file_as_string(MUSIC_PATH).split("\n")
	var tempo := 100.0
	var track_params: Array[Dictionary] = []
	var track_events: Array[Array] = []
	var song_name := "bed"
	for i in lines.size():
		var line := lines[i].strip_edges()
		var where := "music.txt:%d" % (i + 1)
		if line.is_empty() or line.begins_with("#"):
			continue
		var words := line.split(" ", false)
		match words[0]:
			"tempo":
				tempo = float(words[1])
			"name":
				song_name = words[1]
			"track":
				track_params.append(_params(words, 2, where))
				track_events.append([])
			_:
				if track_events.is_empty():
					_errors.append("%s: notes before the first track" % where)
					continue
				for word in words:
					track_events[-1].append(_note_event(word, where))
	if track_params.is_empty():
		return
	var beat_seconds := 60.0 / tempo
	var length := -1.0
	var mix := PackedFloat32Array()
	for t in track_params.size():
		var beats := 0.0
		for event: Dictionary in track_events[t]:
			beats += event["beats"]
		if length < 0.0:
			length = beats
			mix.resize(int(round(beats * beat_seconds * MIX_RATE)))
		elif not is_equal_approx(length, beats):
			_errors.append("music.txt: track %d has %s beats, the first has %s" % [t + 1, beats, length])
			return
		var cursor := 0.0
		for event: Dictionary in track_events[t]:
			var note_seconds: float = event["beats"] * beat_seconds
			if event["freq"] > 0.0:
				var params: Dictionary = track_params[t].duplicate()
				params["freq"] = event["freq"]
				params["freq_end"] = event["freq"]
				params["time"] = note_seconds
				var note := _voice(params, "music.txt")
				var start := int(round(cursor * MIX_RATE))
				for s in note.size():
					if start + s < mix.size():
						mix[start + s] += note[s]
			cursor += note_seconds
	_save(mix, MUSIC_DIR.path_join(song_name + ".wav"), true)


func _note_event(word: String, where: String) -> Dictionary:
	var pair := word.split(":")
	if pair.size() != 2:
		_errors.append("%s: '%s' is not NOTE:BEATS" % [where, word])
		return {"freq": 0.0, "beats": 1.0}
	return {"freq": 0.0 if pair[0] == "-" else _frequency(pair[0], where), "beats": float(pair[1])}


## Key=value words from `start` on, as a dictionary; numbers become floats, the rest stay text.
func _params(words: PackedStringArray, start: int, where: String) -> Dictionary:
	var out: Dictionary = {}
	for i in range(start, words.size()):
		var pair := words[i].split("=", true, 1)
		if pair.size() != 2:
			_errors.append("%s: '%s' is not key=value" % [where, words[i]])
			continue
		out[pair[0]] = float(pair[1]) if pair[1].is_valid_float() else pair[1]
	return out


## A pitch as Hz or as a note name such as C5, F#4 or Bb3 (A4 is 440).
func _frequency(text: Variant, where: String) -> float:
	if text is float:
		return text
	var s := String(text)
	if s.is_valid_float():
		return float(s)
	var semitone: int = SEMITONES.get(s.left(1), -1)
	if semitone < 0 or s.length() < 2:
		_errors.append("%s: '%s' is not a pitch" % [where, s])
		return 440.0
	var rest := s.substr(1)
	if rest.begins_with("#"):
		semitone += 1
		rest = rest.substr(1)
	elif rest.begins_with("b"):
		semitone -= 1
		rest = rest.substr(1)
	var midi := (int(rest) + 1) * 12 + semitone
	return 440.0 * pow(2.0, (midi - 69) / 12.0)


## Renders one voice: an oscillator with a pitch glide or a note sequence, a vibrato, an envelope and optional noise.
## Keys: wave (square, triangle, saw, sine, noise), duty, freq, freq_end, notes (comma list) with step (seconds each),
## time, attack, release, decay, vol, vibrato_rate, vibrato_depth, noise (0..1 mixed in), crush (bit depth), seed.
func _voice(params: Dictionary, where: String) -> PackedFloat32Array:
	var wave := String(params.get("wave", "square"))
	var seconds: float = params.get("time", 0.2)
	var notes: PackedStringArray = []
	var step: float = params.get("step", 0.06)
	if params.has("notes"):
		notes = String(params["notes"]).split(",", false)
		seconds = notes.size() * step
	var f0 := _frequency(params.get("freq", 440.0), where)
	var f1 := _frequency(params.get("freq_end", f0), where)
	var attack: float = params.get("attack", 0.004)
	var release: float = params.get("release", 0.04)
	var decay: float = params.get("decay", 0.0)
	var volume: float = params.get("vol", 0.5)
	var duty: float = params.get("duty", 0.5)
	var noise_mix: float = params.get("noise", 0.0)
	var crush: float = params.get("crush", 0.0)
	var vibrato_rate: float = params.get("vibrato_rate", 0.0)
	var vibrato_depth: float = params.get("vibrato_depth", 0.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = int(params.get("seed", 1))
	var note_hz: PackedFloat32Array = []
	for note in notes:
		note_hz.append(_frequency(note, where))
	var count := int(round(seconds * MIX_RATE))
	var out := PackedFloat32Array()
	out.resize(count)
	var phase := 0.0
	var held := rng.randf_range(-1.0, 1.0)
	for n in count:
		var t := float(n) / MIX_RATE
		var hz: float
		if not note_hz.is_empty():
			hz = note_hz[mini(int(t / step), note_hz.size() - 1)]
		else:
			hz = f0 * pow(f1 / f0, t / seconds) if f1 != f0 else f0
		if vibrato_depth > 0.0:
			hz *= 1.0 + vibrato_depth * sin(TAU * vibrato_rate * t)
		phase += hz / MIX_RATE
		if phase >= 1.0:
			phase -= floorf(phase)
			held = rng.randf_range(-1.0, 1.0)
		var value: float
		match wave:
			"square": value = 1.0 if phase < duty else -1.0
			"triangle": value = 4.0 * absf(phase - 0.5) - 1.0
			"saw": value = 2.0 * phase - 1.0
			"sine": value = sin(TAU * phase)
			"noise": value = held
			_:
				_errors.append("%s: unknown wave '%s'" % [where, wave])
				return out
		if noise_mix > 0.0:
			value = lerpf(value, rng.randf_range(-1.0, 1.0), noise_mix)
		var envelope := minf(1.0, t / attack) if attack > 0.0 else 1.0
		if release > 0.0:
			envelope = minf(envelope, (seconds - t) / release)
		envelope *= exp(-decay * t)
		value *= volume * maxf(envelope, 0.0)
		if crush > 0.0:
			var levels := pow(2.0, crush) / 2.0
			value = roundf(value * levels) / levels
		out[n] = value
	return out


func _save(samples: PackedFloat32Array, path: String, loops: bool) -> void:
	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	var peak := 0.0
	for n in samples.size():
		peak = maxf(peak, absf(samples[n]))
		bytes.encode_s16(n * 2, int(clampf(samples[n], -1.0, 1.0) * 32767.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.stereo = false
	stream.data = bytes
	if loops:
		stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
		stream.loop_begin = 0
		stream.loop_end = samples.size()
	if stream.save_to_wav(path) != OK:
		_errors.append("could not write %s" % path)
		return
	_written += 1
	print("generate_audio: %s  %.2f s  peak %.2f" % [path.trim_prefix("res://"), float(samples.size()) / MIX_RATE, peak])
