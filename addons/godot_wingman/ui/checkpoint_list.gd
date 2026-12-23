@tool
extends VBoxContainer
## The Checkpoints tab. Like the list of saves in a game: a name and Save on top, then the
## checkpoints and, between them, what the AIs changed, newest first. Every day is a folder: today
## is open, and a closed one still shows the checkpoints with a name. A click on a checkpoint shows
## what can be done with it (go back, compare, rename, delete), a click on a change shows the old
## and the new code.

const ChangeRuns := preload("change_runs.gd")
const CheckpointComparison := preload("checkpoint_comparison.gd")
const DayText := preload("day_text.gd")
const GoBackDialog := preload("go_back_dialog.gd")
const PanelStyle := preload("panel_style.gd")
const CheckpointStore := preload("../session/checkpoint_store.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const DEFAULT_NAME := "My checkpoint"
const NONE := -1
## Of the changes between two checkpoints, only the newest are shown until the person asks.
const CHANGES_BEFORE_FOLDING := 5

var _session: RefCounted
## Everything but the comparison, which takes its place.
var _overview: VBoxContainer
var _comparison: CheckpointComparison
var _name_field: LineEdit
## What happened last, when the list alone does not say it.
var _note: Label
var _empty_hint: Label
var _scroll: ScrollContainer
var _list: VBoxContainer
var _compare_menu: PopupMenu
var _comparing_id := NONE
var _change_runs: ChangeRuns
## Day ("2026-12-22") -> whether the person opened or closed it.
var _chosen_days: Dictionary = {}
var _selected_id := NONE
var _should_show_selected := false
var _renaming_id := NONE
## There while a checkpoint is being renamed.
var _rename_field: LineEdit
var _is_refresh_queued := false


func _init(session: RefCounted) -> void:
	_session = session
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_change_runs = ChangeRuns.new(session, CHANGES_BEFORE_FOLDING, true, _queue_refresh)
	_overview = VBoxContainer.new()
	_overview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_overview.add_theme_constant_override("separation", PanelStyle.scaled(4))
	add_child(_overview)
	_comparison = CheckpointComparison.new(session)
	_comparison.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_comparison.visible = false
	_comparison.closed.connect(func() -> void:
		_comparison.visible = false
		_overview.visible = true)
	add_child(_comparison)
	_compare_menu = PopupMenu.new()
	_compare_menu.id_pressed.connect(func(other_id: int) -> void:
		# A menu has no negative ids.
		_compare(_comparing_id, CheckpointStore.PROJECT_NOW if other_id == 0 else other_id))
	add_child(_compare_menu)

	var save_row := HBoxContainer.new()
	_overview.add_child(save_row)
	_name_field = LineEdit.new()
	_name_field.placeholder_text = "Name (optional)"
	_name_field.max_length = CheckpointStore.MAXIMUM_NAME_LENGTH
	_name_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_name_field.text_submitted.connect(func(_text: String) -> void: _save())
	save_row.add_child(_name_field)
	var save_button := Button.new()
	save_button.text = "Save"
	save_button.tooltip_text = "Saves the project as it is now, like in a game. It stays until you delete it.\nScripts, scenes, resources and settings are in it. Images, sounds and models are not."
	PanelStyle.make_light(save_button)
	save_button.pressed.connect(_save)
	save_row.add_child(save_button)
	_note = PanelStyle.make_hint("")
	_note.visible = false
	_overview.add_child(_note)

	_empty_hint = PanelStyle.make_hint("Nothing here yet. Save a checkpoint when something works, and you can always come back to it. Every change an AI makes is listed here too.")
	_overview.add_child(_empty_hint)
	_scroll = ScrollContainer.new()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_overview.add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 0)
	_scroll.add_child(_list)
	_overview.add_child(PanelStyle.make_line())
	var auto_hint := PanelStyle.make_hint("Saves itself every %d minutes while something changes, and before the game runs. Yours are never deleted." % roundi(WingmanSession.AUTO_CHECKPOINT_SECONDS / 60.0))
	auto_hint.mouse_filter = Control.MOUSE_FILTER_PASS
	auto_hint.tooltip_text = "The newest %d of each kind stay. The ones with a name stay until you delete them.\nThe list of changes goes back %d days." % [CheckpointStore.MAXIMUM_AUTO_CHECKPOINTS, _session.ChangeHistory.DAYS_KEPT]
	auto_hint.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	_overview.add_child(auto_hint)

	_session.checkpoints.saved_changed.connect(_queue_refresh)
	_session.history.changed.connect(_queue_refresh)
	# Another editor with this project open may have saved one.
	visibility_changed.connect(_queue_refresh)


func _queue_refresh() -> void:
	if not _is_refresh_queued:
		_is_refresh_queued = true
		_refresh.call_deferred()


func _refresh() -> void:
	_is_refresh_queued = false
	# The field the person types the new name in stays until they are done.
	if not is_visible_in_tree() or (_renaming_id != NONE and is_instance_valid(_rename_field)):
		return
	var scroll_position := _scroll.scroll_vertical
	_change_runs.begin()
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_rename_field = null
	var checkpoints_by_day := {}
	for checkpoint: Dictionary in _session.checkpoints.list_saved():
		var day := DayText.get_day(checkpoint["unix_time"])
		if not checkpoints_by_day.has(day):
			checkpoints_by_day[day] = []
		checkpoints_by_day[day].append(checkpoint)
	var days: Array[String] = _session.history.list_days()
	for day: String in checkpoints_by_day:
		if not days.has(day):
			days.append(day)
	days.sort()
	days.reverse()
	for day in days:
		var is_open: bool = _chosen_days.get(day, day == days[0])
		_list.add_child(_build_day_heading(day, is_open))
		if is_open:
			_add_open_day(day, checkpoints_by_day.get(day, []))
		else:
			_add_named_checkpoints(checkpoints_by_day.get(day, []))
	_change_runs.finish()
	_empty_hint.visible = days.is_empty()
	_scroll.visible = not days.is_empty()
	# The rows know their height only after they were laid out.
	await get_tree().process_frame
	_scroll.scroll_vertical = scroll_position
	if _should_show_selected:
		_should_show_selected = false
		for row in _list.get_children():
			if row.get_meta("checkpoint_id", NONE) == _selected_id:
				_scroll.ensure_control_visible(row)


# --- One day --------------------------------------------------------------------------

func _build_day_heading(day: String, is_open: bool) -> Control:
	var heading := Button.new()
	PanelStyle.make_plain(heading)
	heading.text = DayText.describe_day(day)
	heading.icon = PanelStyle.icon("GuiTreeArrowDown" if is_open else "GuiTreeArrowRight")
	heading.add_theme_font_override("font", PanelStyle.font("bold"))
	heading.add_theme_color_override("font_color", PanelStyle.dim_text_color())
	heading.tooltip_text = "Close this day." if is_open else "Show everything from this day."
	heading.pressed.connect(func() -> void:
		_chosen_days[day] = not is_open
		_queue_refresh())
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_top", PanelStyle.scaled(8))
	margin.add_theme_constant_override("margin_bottom", PanelStyle.scaled(4))
	margin.add_child(heading)
	return margin


## The checkpoints of a day (newest first), and before each one the changes made after it.
func _add_open_day(day: String, checkpoints: Array) -> void:
	var records: Array = _session.history.read_day(day)
	var next_record := records.size() - 1
	for index in checkpoints.size() + 1:
		var checkpoint: Dictionary = checkpoints[index] if index < checkpoints.size() else {}
		var changes := []
		while next_record >= 0 and (checkpoint.is_empty() or float(records[next_record]["unix_time"]) > float(checkpoint["unix_time"])):
			changes.push_front(_make_change("%s/%d" % [day, next_record], records[next_record]))
			next_record -= 1
		if not changes.is_empty():
			_list.add_child(_change_runs.build(changes))
		if not checkpoint.is_empty():
			_list.add_child(PanelStyle.make_line())
			_list.add_child(_build_row(checkpoint, _find_paths_before(records, next_record, checkpoints, index)))


func _add_named_checkpoints(checkpoints: Array) -> void:
	for checkpoint: Dictionary in checkpoints:
		if checkpoint["kind"] == CheckpointStore.KIND_MANUAL:
			_list.add_child(PanelStyle.make_line())
			_list.add_child(_build_row(checkpoint, {}))


## For change_runs.gd. A step of this editor session is shown as it is now: with its new name
## when the AI was renamed, and with "Go back to before this".
func _make_change(key: String, record: Dictionary) -> Dictionary:
	var entry: Dictionary = _session.find_entry(int(record.get("activity_id", -1)))
	return {"key": key, "entry": record if entry.is_empty() else entry, "files": record["files"]}


## The files the AIs changed between a checkpoint and the one before it -> true. They have rows
## of their own.
static func _find_paths_before(records: Array, last_record: int, checkpoints: Array, checkpoint_index: int) -> Dictionary:
	var paths := {}
	var previous_time := float(checkpoints[checkpoint_index + 1]["unix_time"]) if checkpoint_index + 1 < checkpoints.size() else 0.0
	for index in range(last_record, -1, -1):
		if float(records[index]["unix_time"]) <= previous_time:
			break
		for file: Dictionary in records[index]["files"]:
			paths[file["path"]] = true
	return paths


# --- One checkpoint -------------------------------------------------------------------

func _build_row(checkpoint: Dictionary, paths_with_rows: Dictionary) -> Control:
	var checkpoint_id := int(checkpoint["id"])
	var is_selected := checkpoint_id == _selected_id
	var is_manual: bool = checkpoint["kind"] == CheckpointStore.KIND_MANUAL
	var row := PanelContainer.new()
	row.set_meta("checkpoint_id", checkpoint_id)
	row.add_theme_stylebox_override("panel", PanelStyle.make_row_box(is_selected))
	row.gui_input.connect(func(event: InputEvent) -> void:
		var click := event as InputEventMouseButton
		if click != null and click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
			_select(checkpoint_id)
	)
	var lines := VBoxContainer.new()
	lines.mouse_filter = Control.MOUSE_FILTER_PASS
	lines.add_theme_constant_override("separation", PanelStyle.scaled(2))
	row.add_child(lines)

	var top_line := HBoxContainer.new()
	top_line.mouse_filter = Control.MOUSE_FILTER_PASS
	lines.add_child(top_line)
	if checkpoint_id == _renaming_id:
		_rename_field = _build_rename_field(checkpoint)
		top_line.add_child(_rename_field)
	else:
		var name_button := Button.new()
		PanelStyle.make_plain(name_button)
		name_button.text = checkpoint["name"]
		name_button.icon = PanelStyle.icon("Save")
		if is_manual:
			name_button.add_theme_font_override("font", PanelStyle.font("bold"))
		name_button.tooltip_text = _describe_fully(checkpoint)
		name_button.pressed.connect(_select.bind(checkpoint_id))
		top_line.add_child(name_button)
	var time_label := Label.new()
	time_label.text = DayText.get_clock_time(checkpoint["unix_time"])
	time_label.add_theme_color_override("font_color", PanelStyle.dim_text_color())
	PanelStyle.remove_padding(time_label)
	top_line.add_child(time_label)

	var second_line := PanelStyle.make_small_label("Saved by %s" % _describe_maker(checkpoint) if is_manual else _describe_other_files(checkpoint, paths_with_rows))
	second_line.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	second_line.tooltip_text = _describe_fully(checkpoint)
	second_line.visible = second_line.text != ""
	PanelStyle.remove_padding(second_line)
	lines.add_child(second_line)
	if is_selected and checkpoint_id != _renaming_id:
		lines.add_child(_build_links(checkpoint))
	return row


func _build_links(checkpoint: Dictionary) -> Control:
	var checkpoint_id := int(checkpoint["id"])
	var links := HFlowContainer.new()
	links.add_theme_constant_override("h_separation", PanelStyle.scaled(10))
	var go_back_link := PanelStyle.make_link("Go back here", _go_back.bind(checkpoint_id))
	go_back_link.tooltip_text = "Puts the project back to how it was then. You see the files first."
	links.add_child(go_back_link)
	var compare_link := PanelStyle.make_link("Compare", _open_compare_menu.bind(checkpoint_id))
	compare_link.tooltip_text = "Shows what is different in the project now, or in another checkpoint."
	links.add_child(compare_link)
	var rename_link := PanelStyle.make_link("Rename", _start_renaming.bind(checkpoint_id))
	if checkpoint["kind"] != CheckpointStore.KIND_MANUAL:
		rename_link.tooltip_text = "With a name of its own it stays until you delete it."
	links.add_child(rename_link)
	links.add_child(PanelStyle.make_link("Delete", _delete.bind(checkpoint_id)))
	# So that all of them fit on one line in a narrow dock.
	for link: LinkButton in links.get_children():
		link.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	return links


func _build_rename_field(checkpoint: Dictionary) -> LineEdit:
	var checkpoint_id := int(checkpoint["id"])
	var rename_field := LineEdit.new()
	rename_field.text = checkpoint["name"]
	rename_field.max_length = CheckpointStore.MAXIMUM_NAME_LENGTH
	rename_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rename_field.text_submitted.connect(func(new_name: String) -> void: _finish_renaming(checkpoint_id, new_name))
	rename_field.focus_exited.connect(func() -> void: _finish_renaming(checkpoint_id, rename_field.text))
	rename_field.gui_input.connect(func(event: InputEvent) -> void:
		if event.is_action_pressed("ui_cancel"):
			_finish_renaming(checkpoint_id, "")
	)
	rename_field.tree_entered.connect(func() -> void:
		rename_field.grab_focus()
		rename_field.select_all()
	, CONNECT_ONE_SHOT | CONNECT_DEFERRED)
	return rename_field


# --- What the person does -------------------------------------------------------------

func _save() -> void:
	while _session.is_going_back:
		await get_tree().process_frame
	var checkpoint_name := _name_field.text.strip_edges()
	var checkpoint: Dictionary = _session.save_checkpoint(checkpoint_name if checkpoint_name != "" else DEFAULT_NAME, WingmanSession.PERSON_AS_MAKER)
	if checkpoint.is_empty():
		_show_note("It could not be saved. Is the disk full?")
		return
	_name_field.clear()
	_selected_id = NONE
	_scroll.scroll_vertical = 0
	_show_note("\n".join(_session.describe_what_checkpoints_miss()))


func _select(checkpoint_id: int) -> void:
	_selected_id = NONE if checkpoint_id == _selected_id else checkpoint_id
	_should_show_selected = _selected_id != NONE
	_queue_refresh()


func _go_back(checkpoint_id: int) -> void:
	var checkpoint_name := String(_session.checkpoints.find_saved(checkpoint_id).get("name", ""))
	if await GoBackDialog.go_back_to_checkpoint(_session, checkpoint_id):
		_selected_id = NONE
		_show_note("The project is back at \"%s\"." % checkpoint_name)
		_queue_refresh()


## Asks what to compare a checkpoint with.
func _open_compare_menu(checkpoint_id: int) -> void:
	_comparing_id = checkpoint_id
	_compare_menu.clear()
	_compare_menu.add_separator("Compare with")
	_compare_menu.add_item("The project now", 0)
	for checkpoint: Dictionary in _session.checkpoints.list_saved():
		if int(checkpoint["id"]) != checkpoint_id:
			_compare_menu.add_item("%s, %s" % [checkpoint["name"], DayText.describe_time(checkpoint["unix_time"])], int(checkpoint["id"]))
	_compare_menu.reset_size()
	_compare_menu.popup(Rect2i(DisplayServer.mouse_get_position(), Vector2i.ZERO))


func _compare(first_id: int, second_id: int) -> void:
	_overview.visible = false
	_comparison.visible = true
	_comparison.compare(first_id, second_id)


func _start_renaming(checkpoint_id: int) -> void:
	_renaming_id = checkpoint_id
	_queue_refresh()


## An empty name leaves the checkpoint as it is.
func _finish_renaming(checkpoint_id: int, new_name: String) -> void:
	if _renaming_id != checkpoint_id:
		return
	_renaming_id = NONE
	var old_name := String(_session.checkpoints.find_saved(checkpoint_id).get("name", ""))
	if new_name.strip_edges() != "" and new_name.strip_edges() != old_name:
		_session.checkpoints.rename_saved(checkpoint_id, new_name)
	_queue_refresh()


func _delete(checkpoint_id: int) -> void:
	var checkpoint_name := String(_session.checkpoints.find_saved(checkpoint_id).get("name", ""))
	if await GoBackDialog.ask("Delete checkpoint", "Delete the checkpoint \"%s\"? You cannot get it back. The project itself stays as it is." % checkpoint_name, "Delete"):
		_session.checkpoints.delete_saved(checkpoint_id)
		_show_note("")


func _show_note(text: String) -> void:
	_note.text = text
	_note.visible = text != ""


# --- Words ----------------------------------------------------------------------------

static func _describe_maker(checkpoint: Dictionary) -> String:
	return "you" if checkpoint["made_by"] == WingmanSession.PERSON_AS_MAKER else String(checkpoint["made_by"])


## "Also changed: player.gd, main.tscn and 3 more": what is different from the checkpoint before
## it, apart from the changes of the AIs. By the person, or by a program outside the editor.
static func _describe_other_files(checkpoint: Dictionary, paths_with_rows: Dictionary) -> String:
	var changed_files := Array(checkpoint["changed_files"])
	var other_files := changed_files.filter(func(file_path: String) -> bool: return not paths_with_rows.has(file_path))
	var other_count := other_files.size() + int(checkpoint["changed_count"]) - changed_files.size()
	if other_files.is_empty():
		return ""
	var file_names := other_files.slice(0, 2).map(func(file_path: String) -> String: return file_path.get_file())
	var description := "%s: %s" % ["Changed" if paths_with_rows.is_empty() else "Also changed", ", ".join(PackedStringArray(file_names))]
	return "%s and %d more" % [description, other_count - file_names.size()] if other_count > file_names.size() else description


static func _describe_fully(checkpoint: Dictionary) -> String:
	var description := "%s\n%s, saved by %s" % [checkpoint["name"], WingmanSession.format_time(checkpoint["unix_time"]), _describe_maker(checkpoint)]
	var file_paths := PackedStringArray(checkpoint["changed_files"])
	if not file_paths.is_empty():
		description += "\n\nChanged since the one before it (%d files):\n%s" % [checkpoint["changed_count"], "\n".join(file_paths.slice(0, 12))]
	return description
