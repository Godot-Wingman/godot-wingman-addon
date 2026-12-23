@tool
extends VBoxContainer
## The conversation of the My apps tab: the person talks to their connected AI apps.
##
## Who the conversation is with (every AI app or one of them) is chosen above this view in the
## panel (ui/app_picker.gd). Here: the conversation. The person's messages are in a box on the
## right, and under it when the AI read it. AI answers are plain text over the whole width:
## formatted Markdown, code blocks with a Copy button. Between them, every change the AI made as
## one line that opens the old and the new code (change_row.gd). Bottom: what to do when an AI
## does not read a message by itself (it only does while it is listening,
## wait_for_person_message), then the message field with what the AI may do.
##
## Attachments: project files and folders, selected nodes, a screenshot of the editor,
## files from this computer. Files and nodes can be dragged in from the FileSystem and
## Scene docks.

signal unread_count_changed(unread_count: int)
## The conversation shown changed, by a click in the list or because an AI left.
signal conversation_changed(conversation_id: int)

const WingmanSession := preload("../session/wingman_session.gd")
const NoticeBoard := preload("../session/notice_board.gd")
const MarkdownText := preload("markdown_text.gd")
const SettingsWindow := preload("settings_window.gd")
const ChangeRuns := preload("change_runs.gd")
const Composer := preload("composer.gd")
const MessageBlocks := preload("message_blocks.gd")
const PanelStyle := preload("panel_style.gd")

const LISTEN_REQUEST := "Listen to me in the Godot Wingman chat."
## Widest a message bubble gets, before the editor scale.
const MAXIMUM_BUBBLE_WIDTH := 720.0
## Of changes that follow each other, only the newest ones are shown until the person asks.
const CHANGES_BEFORE_FOLDING := 3

var _session: RefCounted
var _editor_scale: float
var _theme: Theme

var _thread_scroll: ScrollContainer
var _thread_list: VBoxContainer
## Why a message may stay unread, and what to do about it.
var _reading_hint: VBoxContainer
var _reading_label: Label
var _copy_request_link: LinkButton
## What the app of this conversation may do; hidden for "Everyone".
var _mode_button: OptionButton
var _composer: Composer

var _conversation_id := WingmanSession.EVERYONE
## conversation id -> id of the newest message the person has seen in it.
var _seen_up_to: Dictionary = {}
## [bubble, wanted width], so bubbles can be fitted again when the panel is resized.
var _bubbles: Array = []
var _change_runs: ChangeRuns
## Activity ids of the changes of this conversation when it was drawn.
var _drawn_change_ids: Array = []
## The conversation changed while nobody saw it.
var _is_thread_outdated := false
var _is_rebuild_queued := false
var _should_scroll_to_bottom := true


func _init(session: RefCounted) -> void:
	_session = session
	_editor_scale = EditorInterface.get_editor_scale()
	_theme = EditorInterface.get_editor_theme()
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", int(4 * _editor_scale))
	_change_runs = ChangeRuns.new(session, CHANGES_BEFORE_FOLDING, false, _queue_rebuild)
	_build_thread()
	_build_reading_hint()
	_build_composer()
	_session.messages_changed.connect(refresh)
	_session.connections_changed.connect(refresh)
	_session.listening_changed.connect(_refresh_status)
	_session.activity_changed.connect(_on_activity_changed)
	visibility_changed.connect(func() -> void:
		if is_visible_in_tree():
			_mark_conversation_seen()
			if _is_thread_outdated:
				_rebuild_thread()
	)
	refresh()


## Opens the conversation with one AI (its connection id) or with every AI.
func select_conversation(conversation_id: int, take_focus: bool = true) -> void:
	_conversation_id = conversation_id
	_should_scroll_to_bottom = true
	refresh()
	conversation_changed.emit(conversation_id)
	if take_focus:
		_composer.text_edit.grab_focus.call_deferred()


func get_conversation_id() -> int:
	return _conversation_id


## How many answers in one conversation the person has not seen yet.
func get_unread_count_for(conversation_id: int) -> int:
	return _count_unread(conversation_id)


func get_unread_count() -> int:
	var unread_count := 0
	for conversation_id: int in _get_conversation_ids():
		unread_count += _count_unread(conversation_id)
	return unread_count


func refresh() -> void:
	if _conversation_id != WingmanSession.EVERYONE and not _session.connections.has(_conversation_id) and _session.get_conversation(_conversation_id).is_empty():
		_conversation_id = WingmanSession.EVERYONE
		conversation_changed.emit(_conversation_id)
	if is_visible_in_tree():
		_mark_conversation_seen()
	_rebuild_thread()
	_refresh_status()
	unread_count_changed.emit(get_unread_count())


# --- Building -------------------------------------------------------------------------

func _build_thread() -> void:
	_thread_scroll = ScrollContainer.new()
	_thread_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_thread_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_thread_scroll.add_theme_stylebox_override("panel", _make_box(Color(0, 0, 0, 0), 0, 4))
	_thread_scroll.resized.connect(_fit_bubbles)
	add_child(_thread_scroll)
	_thread_list = VBoxContainer.new()
	_thread_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_thread_list.add_theme_constant_override("separation", int(10 * _editor_scale))
	_thread_scroll.add_child(_thread_list)


func _build_reading_hint() -> void:
	_reading_hint = VBoxContainer.new()
	_reading_hint.add_theme_constant_override("separation", 0)
	add_child(_reading_hint)
	_reading_label = PanelStyle.make_hint("")
	_reading_label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	_reading_hint.add_child(_reading_label)
	_copy_request_link = PanelStyle.make_link("Copy what to tell it", func() -> void:
		DisplayServer.clipboard_set(LISTEN_REQUEST)
		_copy_request_link.text = "Copied")
	_copy_request_link.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	_copy_request_link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_copy_request_link.tooltip_text = "\"%s\"" % LISTEN_REQUEST
	_reading_hint.add_child(_copy_request_link)


func _build_composer() -> void:
	_composer = Composer.new()
	_composer.send_pressed.connect(_send)
	add_child(_composer)
	_mode_button = SettingsWindow.make_mode_button()
	PanelStyle.make_text_select(_mode_button)
	_mode_button.item_selected.connect(func(index: int) -> void: _session.set_connection_mode(_conversation_id, WingmanSession.MODES[index]))
	_composer.tool_row.add_child(_mode_button)


## Comparing the old and new code of every change takes time, so nothing is drawn while
## nobody sees it.
func _rebuild_thread() -> void:
	_is_rebuild_queued = false
	_is_thread_outdated = not is_visible_in_tree()
	if _is_thread_outdated:
		return
	# A person who reads further up stays there.
	var scroll_bar := _thread_scroll.get_v_scroll_bar()
	var is_at_bottom := scroll_bar.value + scroll_bar.page >= scroll_bar.max_value - 8 * _editor_scale
	var scroll_position := _thread_scroll.scroll_vertical
	_change_runs.begin()
	for child in _thread_list.get_children():
		_thread_list.remove_child(child)
		child.queue_free()
	_bubbles.clear()

	var conversation: Array[Dictionary] = _session.get_conversation(_conversation_id)
	var steps := _get_steps()
	_drawn_change_ids = _get_ids(steps)
	if conversation.is_empty() and steps.is_empty():
		_thread_list.add_child(_make_hint(_empty_conversation_text()))
	var next_step := 0
	for message in conversation:
		var steps_before: Array = []
		while next_step < steps.size() and float(steps[next_step]["unix_time"]) < float(message["unix_time"]):
			steps_before.append(steps[next_step])
			next_step += 1
		_add_change_rows(steps_before)
		_thread_list.add_child(_build_event_row(message) if message["is_event"] else _build_message_row(message))
	_add_change_rows(steps.slice(next_step))
	_change_runs.finish()
	_fit_bubbles()
	if is_at_bottom or _should_scroll_to_bottom:
		_scroll_to_bottom.call_deferred()
	else:
		_scroll_to.call_deferred(scroll_position)
	_should_scroll_to_bottom = false


## Changes that follow each other without a message between them.
func _add_change_rows(steps: Array) -> void:
	if not steps.is_empty():
		_thread_list.add_child(_change_runs.build(steps.map(func(step: Dictionary) -> Dictionary: return {"key": step["id"], "entry": step})))


## The changes of the AI this conversation is with. The chat with everyone has only messages.
func _get_steps() -> Array:
	return [] if _conversation_id == WingmanSession.EVERYONE else _session.get_steps_with_changes(_conversation_id)


static func _get_ids(steps: Array) -> Array:
	return steps.map(func(step: Dictionary) -> int: return int(step["id"]))


func _on_activity_changed() -> void:
	_refresh_status()
	if _get_ids(_get_steps()) != _drawn_change_ids:
		_queue_rebuild()


func _queue_rebuild() -> void:
	if not _is_rebuild_queued:
		_is_rebuild_queued = true
		_rebuild_thread.call_deferred()


func _build_event_row(message: Dictionary) -> Control:
	var event_label := Label.new()
	event_label.text = "%s   %s" % [message["time"], message["text"]]
	event_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	event_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	event_label.add_theme_color_override("font_color", _dim_text_color())
	event_label.add_theme_font_size_override("font_size", _small_font_size())
	return event_label


func _build_message_row(message: Dictionary) -> Control:
	return _build_own_message(message) if int(message["from_id"]) == NoticeBoard.PERSON else _build_ai_message(message)


## Text over the whole width, without a box. The AIs write Markdown.
func _build_ai_message(message: Dictionary) -> Control:
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", int(4 * _editor_scale))
	if _conversation_id == WingmanSession.EVERYONE:
		column.add_child(_build_message_header(message))
	var colors := {"dim": _dim_text_color(), "code_background": MessageBlocks.code_background_color(), "link": _color("accent_color").lightened(0.2)}
	for part in MarkdownText.to_parts(String(message["text"]), colors, _theme.get_font_size("main_size", "EditorFonts")):
		if part["type"] == MarkdownText.PART_CODE:
			column.add_child(MessageBlocks.build_code_block(String(part["code"]), String(part["language"])))
		else:
			column.add_child(MessageBlocks.build_text_block(String(part["bbcode"])))
	if not Array(message["attachments"]).is_empty():
		column.add_child(MessageBlocks.build_attachment_list(message["attachments"]))
	return column


## A box on the right, with the text as it was written.
func _build_own_message(message: Dictionary) -> Control:
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", int(3 * _editor_scale))
	var bubble := PanelContainer.new()
	bubble.size_flags_horizontal = Control.SIZE_SHRINK_END
	bubble.add_theme_stylebox_override("panel", PanelStyle.make_bubble_box())
	rows.add_child(bubble)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", int(4 * _editor_scale))
	bubble.add_child(column)

	var wanted_width := 0.0
	var font: Font = _theme.get_font("main", "EditorFonts")
	var font_size := _theme.get_font_size("main_size", "EditorFonts")
	var text := String(message["text"])
	column.add_child(MessageBlocks.build_text_block(_escape_bbcode(text)))
	for line in text.split("\n"):
		wanted_width = maxf(wanted_width, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x * 1.08)
	if not Array(message["attachments"]).is_empty():
		column.add_child(MessageBlocks.build_attachment_list(message["attachments"]))
		wanted_width = maxf(wanted_width, 260 * _editor_scale)
	var read_label := Label.new()
	read_label.text = _describe_read_state(message)
	read_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	read_label.add_theme_color_override("font_color", _dim_text_color())
	read_label.add_theme_font_size_override("font_size", _small_font_size())
	read_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	read_label.mouse_filter = Control.MOUSE_FILTER_PASS
	read_label.tooltip_text = "Sent %s" % message["time"]
	PanelStyle.remove_padding(read_label)
	rows.add_child(read_label)
	_bubbles.append([bubble, wanted_width])
	return rows


## "Claude Code to every AI  14:02" over an AI's text, where more than one AI writes.
func _build_message_header(message: Dictionary) -> Control:
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", int(6 * _editor_scale))
	var sender_label := Label.new()
	sender_label.text = String(message["sender"])
	sender_label.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	sender_label.add_theme_font_size_override("font_size", _small_font_size())
	header.add_child(sender_label)
	var receiver_label := Label.new()
	if int(message["to_id"]) != NoticeBoard.PERSON:
		receiver_label.text = "to %s" % ("every AI" if int(message["to_id"]) == WingmanSession.EVERYONE else String(message["receiver"]))
	receiver_label.add_theme_color_override("font_color", _dim_text_color())
	receiver_label.add_theme_font_size_override("font_size", _small_font_size())
	receiver_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(receiver_label)
	var time_label := Label.new()
	time_label.text = String(message["time"])
	time_label.add_theme_color_override("font_color", _dim_text_color())
	time_label.add_theme_font_size_override("font_size", _small_font_size())
	header.add_child(time_label)
	for label: Label in header.get_children():
		PanelStyle.remove_padding(label)
	return header


# --- Refreshing -----------------------------------------------------------------------

func _refresh_status() -> void:
	var has_ai: bool = not _session.get_app_connection_ids().is_empty()
	_composer.set_editable(has_ai)
	_mode_button.visible = _session.connections.has(_conversation_id)
	if _mode_button.visible:
		var connection: Dictionary = _session.connections[_conversation_id]
		_mode_button.select(WingmanSession.MODES.find(connection["mode"]))
		_mode_button.tooltip_text = "What %s may do in this editor.\n\n%s" % [connection["name"], WingmanSession.MODE_TOOLTIP]
	var ai_name := _get_name(_conversation_id)
	var hint := ""
	_copy_request_link.visible = false
	_composer.text_edit.tooltip_text = "Shift+Enter for a new line."
	if not has_ai:
		hint = "No AI is connected. Start your AI app and ask it to use Godot."
		_composer.text_edit.placeholder_text = ""
	elif _conversation_id == WingmanSession.EVERYONE:
		_composer.text_edit.placeholder_text = "Message every AI"
	elif not _session.connections.has(_conversation_id):
		hint = "%s has left. Start it again and ask it to use Godot." % ai_name
		_composer.text_edit.placeholder_text = ""
		_composer.set_editable(false)
	else:
		_composer.text_edit.placeholder_text = "Message %s" % ai_name
		if _is_message_unread() and _session.get_ai_status(_conversation_id) == WingmanSession.AI_READY:
			hint = "%s reads this the next time it uses Godot. To talk to it from here, tell it once in its own app to listen." % ai_name
			_copy_request_link.visible = true
			_copy_request_link.text = "Copy what to tell it"
	_reading_label.text = hint
	_reading_hint.visible = hint != ""


## Whether the newest message of the person waits to be read.
func _is_message_unread() -> bool:
	var conversation: Array[Dictionary] = _session.get_conversation(_conversation_id)
	conversation.reverse()
	for message in conversation:
		if int(message["from_id"]) == NoticeBoard.PERSON:
			return message["read_by"].is_empty()
	return false


func _fit_bubbles() -> void:
	var available_width := _thread_scroll.size.x - 12 * _editor_scale
	var maximum_width := minf(available_width * 0.85, MAXIMUM_BUBBLE_WIDTH * _editor_scale)
	for bubble_entry: Array in _bubbles:
		var bubble: PanelContainer = bubble_entry[0]
		if is_instance_valid(bubble):
			bubble.custom_minimum_size.x = clampf(float(bubble_entry[1]) + 20 * _editor_scale, 40 * _editor_scale, maxf(maximum_width, 120 * _editor_scale))


func _scroll_to_bottom() -> void:
	await get_tree().process_frame
	_thread_scroll.scroll_vertical = int(_thread_scroll.get_v_scroll_bar().max_value)


## Texts know their height only after they were laid out.
func _scroll_to(scroll_position: int) -> void:
	await get_tree().process_frame
	_thread_scroll.scroll_vertical = scroll_position


func _mark_conversation_seen() -> void:
	var conversation: Array[Dictionary] = _session.get_conversation(_conversation_id)
	if not conversation.is_empty():
		_seen_up_to[_conversation_id] = int(conversation.back()["id"])
	unread_count_changed.emit(get_unread_count())


# --- Actions --------------------------------------------------------------------------

func _send() -> void:
	var text := _composer.get_message_text()
	if text.is_empty():
		text = "(see the attachments)"
	_should_scroll_to_bottom = true
	_session.send_from_person(_conversation_id, text, _composer.attachments.duplicate(true))
	_composer.clear()
	_scroll_to_bottom.call_deferred()


# --- Helpers --------------------------------------------------------------------------

## Every AI first, then the connected AIs, then AIs that left but have messages here.
func _get_conversation_ids() -> Array[int]:
	var conversation_ids: Array[int] = [WingmanSession.EVERYONE]
	for connection_id: int in _session.get_app_connection_ids():
		conversation_ids.append(connection_id)
	for message: Dictionary in _session.messages:
		for connection_id: int in [int(message["from_id"]), int(message["to_id"])]:
			var is_ai := connection_id > 0 or connection_id <= WingmanSession.PAST_ID_BASE
			if is_ai and not message["is_event"] and not conversation_ids.has(connection_id):
				conversation_ids.append(connection_id)
	return conversation_ids


func _count_unread(conversation_id: int) -> int:
	var seen_id := int(_seen_up_to.get(conversation_id, 0))
	var unread_count := 0
	for message in _session.get_conversation(conversation_id):
		if int(message["id"]) > seen_id and not message["is_event"] and int(message["from_id"]) != NoticeBoard.PERSON:
			unread_count += 1
	return unread_count


func _get_name(connection_id: int) -> String:
	return _session.get_conversation_name(connection_id)


func _describe_read_state(message: Dictionary) -> String:
	var read_by: Dictionary = message["read_by"]
	if int(message["to_id"]) != WingmanSession.EVERYONE:
		return "Read %s" % read_by.values()[0] if not read_by.is_empty() else "Not read yet"
	if read_by.is_empty():
		return "Not read yet"
	var reader_names := PackedStringArray()
	for connection_id: int in read_by:
		reader_names.append(_get_name(connection_id))
	return "Read by %s" % ", ".join(reader_names)


func _empty_conversation_text() -> String:
	if _session.get_app_connection_ids().is_empty():
		return "No AI is connected yet."
	if _conversation_id == WingmanSession.EVERYONE:
		return "Messages to every AI, and what the AIs tell each other, show up here."
	return "Write to %s below. Its answers and its changes show up here." % _get_name(_conversation_id)


func _make_hint(text: String) -> Label:
	var hint := Label.new()
	hint.text = text
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_color_override("font_color", _dim_text_color())
	return hint


func _make_box(background: Color, corner_radius: int, padding: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = background
	box.set_corner_radius_all(int(corner_radius * _editor_scale))
	box.set_content_margin_all(padding * _editor_scale)
	box.anti_aliasing = true
	return box


func _color(color_name: String) -> Color:
	return _theme.get_color(color_name, "Editor")


func _dim_text_color() -> Color:
	return Color(_color("font_color"), 0.6)


func _small_font_size() -> int:
	return int(_theme.get_font_size("main_size", "EditorFonts") * 0.88)


static func _escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")
