@tool
extends RefCounted
## Changes that follow each other, as rows (change_row.gd) with thin lines between them. Only the
## newest are shown until the person asks for the others. The rows are kept when the list around
## them is drawn again, so an open one stays open: call begin(), build() for every run, finish().

const ChangeRow := preload("change_row.gd")
const PanelStyle := preload("panel_style.gd")

var _session: RefCounted
var _maximum_shown: int
## The list with who made a change and when, newest first. Otherwise oldest first, as in a chat.
var _is_list: bool
## Called when the person unfolded a run: the list has to be drawn again.
var _on_unfolded: Callable
## Key of the change -> its row.
var _rows: Dictionary = {}
var _rows_before: Dictionary = {}
## Key of the oldest change of a run the person unfolded -> true.
var _unfolded_runs: Dictionary = {}


func _init(session: RefCounted, maximum_shown: int, is_list: bool, on_unfolded: Callable) -> void:
	_session = session
	_maximum_shown = maximum_shown
	_is_list = is_list
	_on_unfolded = on_unfolded


## Takes the rows out of the old list, before that is deleted.
func begin() -> void:
	_rows_before = _rows
	_rows = {}
	for row: Control in _rows_before.values():
		if row.get_parent() != null:
			row.get_parent().remove_child(row)


## `changes`, oldest first: [{"key", "entry", "files"}], see change_row.gd. Without "files" they
## are read from the session.
func build(changes: Array) -> Control:
	var run := VBoxContainer.new()
	run.add_theme_constant_override("separation", 0)
	var run_key: Variant = changes[0]["key"]
	var hidden_count := changes.size() - _maximum_shown
	# One the person is reading does not go away because the AI makes more changes.
	for change: Dictionary in changes.slice(0, maxi(hidden_count, 0)):
		if _rows_before.has(change["key"]) and _rows_before[change["key"]].is_open():
			_unfolded_runs[run_key] = true
	var is_folded := hidden_count > 0 and not _unfolded_runs.has(run_key)
	var shown_changes := changes.slice(hidden_count) if is_folded else changes.duplicate()
	if _is_list:
		shown_changes.reverse()
	if is_folded and not _is_list:
		run.add_child(_build_unfold_link(run_key, hidden_count))
	for change: Dictionary in shown_changes:
		run.add_child(PanelStyle.make_line())
		run.add_child(_get_row(change))
	if is_folded and _is_list:
		run.add_child(PanelStyle.make_line())
		run.add_child(_build_unfold_link(run_key, hidden_count))
	if not _is_list:
		run.add_child(PanelStyle.make_line())
	return run


## Deletes the rows that are not in the list any more.
func finish() -> void:
	for key: Variant in _rows_before:
		if not _rows.has(key):
			_rows_before[key].queue_free()
	_rows_before = {}


func _get_row(change: Dictionary) -> Control:
	var key: Variant = change["key"]
	var entry: Dictionary = change["entry"]
	_rows[key] = _rows_before[key] if _rows_before.has(key) else ChangeRow.new(_session, entry,
		change["files"] if change.has("files") else _session.get_step_changes(entry["id"]), _is_list)
	return _rows[key]


func _build_unfold_link(run_key: Variant, hidden_count: int) -> Control:
	var link := PanelStyle.make_link("Show %d earlier change%s" % [hidden_count, "" if hidden_count == 1 else "s"], func() -> void:
		_unfolded_runs[run_key] = true
		_on_unfolded.call())
	var margin := MarginContainer.new()
	for side: String in ["margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(side, PanelStyle.scaled(5))
	margin.add_theme_constant_override("margin_left", PanelStyle.scaled(4))
	link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN if _is_list else Control.SIZE_SHRINK_CENTER
	margin.add_child(link)
	return margin
