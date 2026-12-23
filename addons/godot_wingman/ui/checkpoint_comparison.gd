@tool
extends VBoxContainer
## What is different between two checkpoints, or between one and the project now: every file as
## one line that opens the old and the new code (change_row.gd). Takes the place of the list in
## the Checkpoints tab until the person goes back to it.

signal closed

const ChangeRow := preload("change_row.gd")
const DayText := preload("day_text.gd")
const PanelStyle := preload("panel_style.gd")

## Comparing the files of a big difference takes a while: the editor draws in between.
const MILLISECONDS_PER_FRAME := 20

var _session: RefCounted
var _title: Label
var _summary: Label
var _scroll: ScrollContainer
var _list: VBoxContainer
## Goes up with every comparison, so an older one that is still being drawn stops.
var _comparison_number := 0


func _init(session: RefCounted) -> void:
	_session = session
	add_theme_constant_override("separation", PanelStyle.scaled(4))
	var back_link := PanelStyle.make_link("Back to the list", close)
	back_link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	add_child(back_link)
	_title = PanelStyle.make_bold_label("")
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_title)
	_summary = PanelStyle.make_hint("")
	_summary.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	add_child(_summary)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 0)
	_scroll.add_child(_list)


func close() -> void:
	_comparison_number += 1
	_clear()
	closed.emit()


## The ids of two checkpoints, in any order, or CheckpointStore.PROJECT_NOW.
func compare(first_id: int, second_id: int) -> void:
	_comparison_number += 1
	var number := _comparison_number
	_clear()
	_scroll.scroll_vertical = 0
	var differences: Dictionary = _session.compare_checkpoints(first_id, second_id)
	if differences.is_empty():
		_title.text = "These two cannot be compared any more"
		_summary.text = "The saved files of one of them are gone."
		return
	_title.text = "From %s to %s" % [_describe(differences["older"]), _describe(differences["newer"])]
	var total := int(differences["total"])
	var changes: Array = differences["changes"]
	if total == 0:
		_summary.text = "Nothing is different."
		return
	_summary.text = "%d file%s different. Red was there before, green came later." % [total, " is" if total == 1 else "s are"]
	var frame_started_at := Time.get_ticks_msec()
	for change: Dictionary in changes:
		_list.add_child(PanelStyle.make_line())
		_list.add_child(ChangeRow.new(_session, {}, [_session.describe_file_change(change)]))
		if Time.get_ticks_msec() - frame_started_at > MILLISECONDS_PER_FRAME and is_inside_tree():
			await get_tree().process_frame
			if number != _comparison_number:
				return
			frame_started_at = Time.get_ticks_msec()
	if total > changes.size():
		_list.add_child(PanelStyle.make_hint("and %d more files" % (total - changes.size())))


func _clear() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()


static func _describe(checkpoint: Dictionary) -> String:
	if checkpoint.is_empty():
		return "the project now"
	return "\"%s\" (%s)" % [checkpoint["name"], DayText.describe_time(checkpoint["unix_time"])]
