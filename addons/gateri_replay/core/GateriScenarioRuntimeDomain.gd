class_name GateriScenarioRuntimeDomain
extends RefCounted
## The runtime domain a process belongs to: what exact equality is qualified by.
##
## The engine answers its maths from the host: the pinned binary links the machine's `libm` (`sin`, `atan2`, `pow` and their
## float forms), and so does every native extension built against it. Two machines with the same sources and the same binary
## can therefore produce different floats, and a tape, fixture or label recorded on one is not evidence on the other. The
## domain is identified by what can change a result, measured, not by version labels: a C library's version string would
## split two machines that answer every input alike, and miss two that answer differently under one version.
##
## The identity is the SHA-256 of four labelled parts, cut to `ID_LENGTH` hex characters:
## - `engine`: the version string, commit hash, build features (`double`, `debug`, `editor`) and the 3D and 2D physics
##   engines the project selects. A different binary or physics engine is a different domain, whatever its maths. A debug
##   and a release build of one version are two domains, so a tape recorded in a shipped release is refused in the editor.
## - `platform`: the OS name and CPU architecture the binary runs as.
## - `extensions`: `<library file>=<sha256>` of every loaded GDExtension library, chosen from its `[libraries]` table the way
##   the engine chooses it (`_library_identity`). A rebuilt extension can move the numbers it feeds gameplay.
## - `maths`: the hash of a fixed table of inputs run through every path by which the C library reaches a result, as raw
##   result bytes (`maths_rows()` documents each row and why it is there).
##
## `CONTENT_KEY` is the domain's key in a tape's `content_hashes`, so a tape binds it both ways like any content domain
## (`GateriScenarioTape.compatibility_errors`), and `REFUSAL` names the refusal everywhere a recording meets another domain.
## `GateriScenarioRuntimeDomainProbe.gd` prints the identity for tools outside the engine.

const CONTENT_KEY := "runtime_domain"
const REFUSAL := "FOREIGN_DOMAIN"
## Bump when the table, a part or the hashing changes: every recorded domain then refuses, which is correct.
const SCHEMA := 2
const ID_LENGTH := 16
## Inputs per generated row. Sensitivity matters more than cost: a libm that rounds a few results differently must move
## the hash, and a correctly rounded implementation differs from an older one on a small fraction of inputs.
const SAMPLES := 2048
const WEYL := 2654435761
const TWO_32 := 4294967296.0

## PURE CACHE: the identity is a function of the binary, the host and the loaded libraries, measured once per process.
static var _identity_cache: Dictionary = {}


## `{"id", "schema", "engine", "platform", "extensions", "maths", "rows"}`; `rows` maps each table row to its own hash.
static func identity() -> Dictionary:
	_ensure()
	return _identity_cache.duplicate(true)


static func id() -> String:
	_ensure()
	return String(_identity_cache["id"])


## The refusal line for a recording made in `recorded` (an id, or empty when it records none) meeting this runtime.
static func refusal(what: String, recorded: String) -> String:
	return "%s %s was recorded in runtime domain %s; this runtime is %s (equality holds only inside one runtime domain; see docs/DETERMINISM_GUIDE.md, runtime domains)." % [
		REFUSAL, what, recorded if not recorded.is_empty() else "<none>", id()]


static func _ensure() -> void:
	if _identity_cache.is_empty():
		_identity_cache = measure()


## The identity, measured now. Pure: no cache read or written.
static func measure() -> Dictionary:
	var rows := maths_rows()
	var names: Array[String] = []
	for key: String in rows.keys():
		names.append(key)
	names.sort()
	var maths := HashingContext.new()
	maths.start(HashingContext.HASH_SHA256)
	for name: String in names:
		maths.update(("%s=%s\n" % [name, String(rows[name])]).to_utf8_buffer())
	var parts := {
		"schema": SCHEMA,
		"engine": engine_part(),
		"platform": "%s;%s" % [OS.get_name(), Engine.get_architecture_name()],
		"extensions": extensions_part(),
		"maths": maths.finish().hex_encode(),
	}
	var whole := HashingContext.new()
	whole.start(HashingContext.HASH_SHA256)
	for key: String in ["schema", "engine", "platform", "extensions", "maths"]:
		whole.update(("%s:%s\n" % [key, str(parts[key])]).to_utf8_buffer())
	parts["id"] = whole.finish().hex_encode().substr(0, ID_LENGTH)
	parts["rows"] = rows
	return parts


## The binary's identity and the physics engine the project runs on: Jolt and GodotPhysics give different results under
## identical sources, and `project.godot` is in no tape domain, so the setting is part of the domain (gateri v1 cut 2.5.1).
static func engine_part() -> String:
	var version := Engine.get_version_info()
	var features := PackedStringArray()
	for feature: String in ["double", "debug", "editor"]:
		if OS.has_feature(feature):
			features.append(feature)
	return "%s;%s;%s;physics3d=%s;physics2d=%s" % [String(version.get("string", "")), String(version.get("hash", "")),
		",".join(features), str(ProjectSettings.get_setting("physics/3d/physics_engine", "DEFAULT")),
		str(ProjectSettings.get_setting("physics/2d/physics_engine", "DEFAULT"))]


## Every loaded GDExtension's library as `<file>=<sha256>`, sorted by text; `<descriptor>=unresolved` when its table names no
## library for this build or the file cannot be read, so the part stays defined and a changed answer still moves it.
static func extensions_part() -> String:
	var entries := PackedStringArray()
	for descriptor: String in GDExtensionManager.get_loaded_extensions():
		entries.append(_library_identity(descriptor))
	entries.sort()
	return ",".join(entries)


## The library the engine loads for `descriptor`, chosen as `GDExtensionLibraryLoader::find_extension_library` chooses it
## (core/extension/gdextension_library_loader.cpp of the pinned source): keys in file order, each dot-separated tag stripped
## and a feature of this build, and only a strictly larger tag set replaces the pick, so the first key wins a tie. A relative
## path is beside the descriptor. An export keeps the library beside the executable instead, where the OS loader finds it.
static func _library_identity(descriptor: String) -> String:
	var config := ConfigFile.new()
	if config.load(descriptor) != OK or not config.has_section("libraries"):
		return "%s=unresolved" % descriptor.get_file()
	var library := ""
	var best_tags := 0
	for key: String in config.get_section_keys("libraries"):
		var tags := key.split(".")
		var matches := true
		for tag: String in tags:
			if not OS.has_feature(tag.strip_edges()):
				matches = false
				break
		if matches and tags.size() > best_tags:
			library = String(config.get_value("libraries", key, ""))
			best_tags = tags.size()
	if library.is_empty():
		return "%s=unresolved" % descriptor.get_file()
	var path := descriptor.get_base_dir().path_join(library) if library.is_relative_path() else library
	var digest := FileAccess.get_sha256(path)
	if digest.is_empty():
		digest = FileAccess.get_sha256(OS.get_executable_path().get_base_dir().path_join(library.get_file()))
	return "%s=%s" % [library.get_file(), digest if not digest.is_empty() else "unresolved"]


## The behavioural table: row name to the SHA-256 of its raw result bytes. Inputs come from an integer Weyl sequence scaled by
## exact operations (a power-of-two divide, then one multiply and add), so no input itself goes through the C library. A NaN
## result is written as one canonical NaN: its payload is not behaviour a game reads.
##
## Rows and why each is in:
## - `f64.*`: the double functions GDScript's built-ins call (`sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `atan2`, `exp`,
##   `log`, `pow`, `sqrt`, `fmod`, `sinh`, `cosh`, `tanh`). Every one of them in game code is answered by the host `libm`.
##   `trig_wide` adds large arguments, where range reduction differs between implementations.
## - `f32.*`: the float forms (`sinf`, `cosf`, `atan2f`, `asinf`, `acosf`, `powf`, `fmodf`, `sqrtf`) as the engine's own types
##   reach them in a single-precision build (`real_t` is `float`): `Vector2.from_angle`, `Vector2.angle`, `Vector3.angle_to`,
##   `Quaternion(axis, angle)`, `get_angle`, `slerp`, `Basis.from_euler`, `get_euler`, `Color.srgb_to_linear`, `posmod`.
##   These are the functions a correctly rounded C library changed (glibc 2.43: `atan2f`, `asinf`, `acosf`), and the ones
##   every rotation, look-at and interpolation in the engine and in a native extension goes through.
## - `text.*`: float to text. Channel hashes are hashes of text: `JSON.stringify(value, "", false, true)` is the stream
##   writer's form; `str()` and `String.num` are the other engine paths (one of them formats through the C library's
##   `snprintf`).
static func maths_rows() -> Dictionary:
	var rows := {}
	rows["f64.sin"] = _hash_doubles(_map(_doubles(-8.0 * PI, 8.0 * PI, 1), func(x: float) -> float: return sin(x)))
	rows["f64.cos"] = _hash_doubles(_map(_doubles(-8.0 * PI, 8.0 * PI, 2), func(x: float) -> float: return cos(x)))
	rows["f64.tan"] = _hash_doubles(_map(_doubles(-1.5, 1.5, 3), func(x: float) -> float: return tan(x)))
	var wide := _doubles(1.0e5, 1.0e22, 4)
	rows["f64.trig_wide"] = _hash_doubles(_map(wide, func(x: float) -> float: return sin(x)) + _map(wide, func(x: float) -> float: return cos(x)))
	rows["f64.asin"] = _hash_doubles(_map(_doubles(-1.0, 1.0, 5), func(x: float) -> float: return asin(x)))
	rows["f64.acos"] = _hash_doubles(_map(_doubles(-1.0, 1.0, 6), func(x: float) -> float: return acos(x)))
	rows["f64.atan"] = _hash_doubles(_map(_doubles(-50.0, 50.0, 7), func(x: float) -> float: return atan(x)))
	var ys := _doubles(-10.0, 10.0, 8)
	var xs := _doubles(-10.0, 10.0, 9)
	var atan2s := PackedFloat64Array()
	for i: int in SAMPLES:
		atan2s.append(atan2(ys[i], xs[i]))
	rows["f64.atan2"] = _hash_doubles(atan2s)
	rows["f64.exp"] = _hash_doubles(_map(_doubles(-50.0, 50.0, 10), func(x: float) -> float: return exp(x)))
	rows["f64.log"] = _hash_doubles(_map(_doubles(1.0e-6, 1.0e6, 11) + _doubles(0.5, 2.0, 12), func(x: float) -> float: return log(x)))
	var bases := _doubles(0.0, 10.0, 13)
	var powers := _doubles(-8.0, 8.0, 14)
	var pows := PackedFloat64Array()
	var fmods := PackedFloat64Array()
	var divisors := _doubles(0.1, 7.0, 15)
	var dividends := _doubles(-1000.0, 1000.0, 16)
	for i: int in SAMPLES:
		pows.append(pow(bases[i], powers[i]))
		fmods.append(fmod(dividends[i], divisors[i]))
	rows["f64.pow"] = _hash_doubles(pows)
	rows["f64.fmod"] = _hash_doubles(fmods)
	rows["f64.sqrt"] = _hash_doubles(_map(_doubles(0.0, 1.0e6, 17), func(x: float) -> float: return sqrt(x)))
	var hyperbolic := _doubles(-10.0, 10.0, 18)
	rows["f64.hyperbolic"] = _hash_doubles(_map(hyperbolic, func(x: float) -> float: return sinh(x))
		+ _map(hyperbolic, func(x: float) -> float: return cosh(x)) + _map(hyperbolic, func(x: float) -> float: return tanh(x)))
	rows["f64.special"] = _hash_doubles(_special_doubles())
	_add_float_rows(rows)
	_add_text_rows(rows)
	return rows


static func _add_float_rows(rows: Dictionary) -> void:
	var angles := _doubles(-4.0 * PI, 4.0 * PI, 21)
	var unit := _doubles(-1.0, 1.0, 22)
	var other := _doubles(-1.0, 1.0, 23)
	var third := _doubles(-1.0, 1.0, 24)
	var from_angle := PackedFloat64Array()
	var angle := PackedFloat64Array()
	var angle_to := PackedFloat64Array()
	var quaternion := PackedFloat64Array()
	var slerp := PackedFloat64Array()
	var euler := PackedFloat64Array()
	var srgb := PackedFloat64Array()
	var posmod := PackedFloat64Array()
	for i: int in SAMPLES:
		var heading := Vector2.from_angle(angles[i])
		from_angle.append_array([heading.x, heading.y])
		angle.append(Vector2(unit[i] * 10.0, other[i] * 10.0).angle())
		angle_to.append(Vector3(unit[i], other[i], third[i]).angle_to(Vector3(other[i], third[i], unit[i] + 0.25)))
		var axis := Vector3(unit[i], other[i], third[i] + 1.5).normalized()
		var rotation := Quaternion(axis, angles[i])
		quaternion.append_array([rotation.x, rotation.y, rotation.z, rotation.w, rotation.get_angle()])
		var target := Quaternion(Vector3(other[i], third[i] + 1.5, unit[i]).normalized(), angles[(i + 7) % SAMPLES])
		var mid := rotation.slerp(target, (third[i] + 1.0) * 0.5)
		slerp.append_array([mid.x, mid.y, mid.z, mid.w])
		var basis := Basis.from_euler(Vector3(unit[i] * 3.0, other[i] * 3.0, third[i] * 3.0))
		var back := basis.get_euler()
		euler.append_array([basis.x.x, basis.y.z, basis.z.y, back.x, back.y, back.z])
		var linear := Color((unit[i] + 1.0) * 0.5, (other[i] + 1.0) * 0.5, (third[i] + 1.0) * 0.5).srgb_to_linear()
		var gamma := linear.linear_to_srgb()
		srgb.append_array([linear.r, linear.g, linear.b, gamma.r])
		var wrapped := Vector3(angles[i] * 37.0, unit[i] * 1000.0, -other[i] * 513.0).posmod(PI)
		posmod.append_array([wrapped.x, wrapped.y, wrapped.z])
	rows["f32.from_angle"] = _hash_doubles(from_angle)
	rows["f32.angle"] = _hash_doubles(angle)
	rows["f32.angle_to"] = _hash_doubles(angle_to)
	rows["f32.quaternion"] = _hash_doubles(quaternion)
	rows["f32.slerp"] = _hash_doubles(slerp)
	rows["f32.euler"] = _hash_doubles(euler)
	rows["f32.srgb"] = _hash_doubles(srgb)
	rows["f32.posmod"] = _hash_doubles(posmod)


static func _add_text_rows(rows: Dictionary) -> void:
	var values := _doubles(-1.0e4, 1.0e4, 31) + _doubles(-1.0, 1.0, 32) + _special_doubles()
	var json := PackedStringArray()
	var plain := PackedStringArray()
	var fixed := PackedStringArray()
	for value: float in values:
		# JSON has no NaN or infinity; the engine warns and writes `null`, which is not a formatting path worth a row.
		if not is_finite(value):
			continue
		var narrowed := Vector2(value, 0.0).x
		json.append(JSON.stringify([value, narrowed], "", false, true))
		plain.append(str(value))
		fixed.append(String.num(value, 6))
	rows["text.json_full_precision"] = "\n".join(json).sha256_text()
	rows["text.str"] = "\n".join(plain).sha256_text()
	rows["text.num"] = "\n".join(fixed).sha256_text()


## `SAMPLES` doubles in [low, high), the `stream`-th integer Weyl sequence scaled by exact operations.
static func _doubles(low: float, high: float, stream: int) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	out.resize(SAMPLES)
	var span := high - low
	for i: int in SAMPLES:
		var k := ((i + 1) * WEYL + stream * 40503) % 4294967296
		out[i] = low + span * (float(k) / TWO_32)
	return out


static func _map(inputs: PackedFloat64Array, function: Callable) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	out.resize(inputs.size())
	for i: int in inputs.size():
		out[i] = float(function.call(inputs[i]))
	return out


## The edges every implementation must decide: signed zeros, tiny and huge values, the ends of each domain, infinities.
static func _special_doubles() -> PackedFloat64Array:
	var inputs := [0.0, -0.0, 1.0e-310, -1.0e-310, 1.0e-12, 1.0, -1.0, 0.5, PI, PI / 2.0, 1.0e300, -1.0e300, INF, -INF]
	var out := PackedFloat64Array()
	for x: float in inputs:
		out.append_array([sin(x), cos(x), tan(x), asin(clampf(x, -1.0, 1.0)), acos(clampf(x, -1.0, 1.0)), atan(x),
			atan2(x, -1.0), exp(x), log(absf(x)), pow(absf(x), 0.5), sqrt(absf(x)), fmod(x, 3.0), tanh(x)])
	return out


static func _hash_doubles(values: PackedFloat64Array) -> String:
	for i: int in values.size():
		if is_nan(values[i]):
			values[i] = NAN
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(values.to_byte_array())
	return context.finish().hex_encode()
