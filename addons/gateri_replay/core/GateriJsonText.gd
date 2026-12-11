class_name GateriJsonText
extends RefCounted
## Reads JSON text without the engine's own `ERROR: Parse JSON failed` line: `JSON.parse_string()` prints one to the console
## (a stack trace in a debug engine) for every damaged file, and a command line that refuses a file by name has no use for it.


## `{value, error}`: the parsed value and "" when `text` is JSON, else null and the parser's line and reason.
static func parse(text: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK:
		return {"value": null, "error": "%s (line %d)" % [json.get_error_message(), json.get_error_line()]}
	return {"value": json.data, "error": ""}
