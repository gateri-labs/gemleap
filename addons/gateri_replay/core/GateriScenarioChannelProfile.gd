class_name GateriScenarioChannelProfile
extends RefCounted
## Declares the input channels one scenario actor accepts, and their lifecycle class.
##
## An adapter publishes a profile; the compiler and editor read it. Nothing else in the scenario
## core knows what "light" or "guard" mean, which is what keeps the tool from being welded to the
## current combat contract: renaming or replacing an action changes one profile and one adapter.

const Schema := preload("res://addons/gateri_replay/core/GateriScenarioSchema.gd")

var _kinds: Dictionary = {}
var _order: Array[StringName] = []
var _labels: Dictionary = {}
var _tap_durations: Dictionary = {}


## `label` is editor text only. `default_tap_duration_s` lets a channel override the shared tap
## default (a pulse channel always occupies exactly one authoritative tick).
func declare(channel_id: StringName, kind: int, label := "", default_tap_duration_s := -1.0) -> GateriScenarioChannelProfile:
	if not Schema.is_identifier(channel_id):
		push_error("Scenario channel id %s is not a valid identifier." % String(channel_id))
		return self
	if not Schema.CHANNEL_KIND_NAMES.has(kind):
		push_error("Scenario channel %s declared with unknown kind %d." % [String(channel_id), kind])
		return self
	if not _kinds.has(channel_id):
		_order.append(channel_id)
	_kinds[channel_id] = kind
	_labels[channel_id] = label if not label.is_empty() else String(channel_id)
	if default_tap_duration_s >= 0.0:
		_tap_durations[channel_id] = clampf(default_tap_duration_s, 0.0, Schema.MAX_DURATION_S)
	return self


func has_channel(channel_id: StringName) -> bool:
	return _kinds.has(channel_id)


func kind_of(channel_id: StringName) -> int:
	return int(_kinds.get(channel_id, -1))


func label_of(channel_id: StringName) -> String:
	return String(_labels.get(channel_id, String(channel_id)))


func channel_ids() -> Array[StringName]:
	return _order.duplicate()


func is_empty() -> bool:
	return _order.is_empty()


## Default held duration for `Tap` on this channel, in gameplay seconds. Pulse channels report
## 0.0 because their tap is defined as exactly one authoritative tick.
func tap_duration_for(channel_id: StringName) -> float:
	if kind_of(channel_id) == Schema.ChannelKind.PULSE:
		return 0.0
	return float(_tap_durations.get(channel_id, Schema.DEFAULT_TAP_DURATION_S))


## The explicit neutral baseline for every declared channel. The compiler starts each tick from
## this, so a channel nobody wrote is provably neutral rather than whatever a constructor chose.
func neutral_state() -> Dictionary:
	var state: Dictionary = {}
	for channel_id: StringName in _order:
		state[channel_id] = Schema.neutral_channel_value(int(_kinds[channel_id]))
	return state


func describe() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for channel_id: StringName in _order:
		rows.append({
			"channel": String(channel_id),
			"kind": String(Schema.channel_kind_name(int(_kinds[channel_id]))),
			"label": label_of(channel_id),
			"tap_duration_s": tap_duration_for(channel_id),
		})
	return rows
