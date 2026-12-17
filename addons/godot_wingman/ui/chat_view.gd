@tool
extends VBoxContainer
## The conversation of the My apps tab: the person talks to their connected AI apps.
##
## Who the conversation is with (every AI app or one of them) is chosen by the chips above
## this view in the panel (ui/wingman_dock.gd). Here: the conversation as message
## bubbles, the person's on the right, with who wrote to whom, when, and whether the AI
## has read it. AI answers are shown as formatted Markdown, code blocks with a Copy
## button. Bottom: whether the AI gets the message right away (it is listening,
## wait_for_person_message) or with its next step, then the attachments and the text
## field.
##
## Attachments: project files and folders, selected nodes, a screenshot of the editor,
## files from this computer. Files and nodes can be dragged in from the FileSystem and
## Scene docks.

signal unread_count_changed(unread_count: int)
## The conversation shown changed, by a click in the strip or because an AI left.
signal conversation_changed(conversation_id: int)

const WingmanSession := preload("../session/wingman_session.gd")
const NoticeBoard := preload("../session/notice_board.gd")
const MarkdownText := preload("markdown_text.gd")
const SettingsWindow := preload("settings_window.gd")
const Composer := preload("composer.gd")
const MessageBlocks := preload("message_blocks.gd")
const PanelStyle := preload("panel_style.gd")

const LISTEN_REQUEST := "Listen to me in the Godot Wingman chat."
## Widest a message bubble gets, before the editor scale.
const MAXIMUM_BUBBLE_WIDTH := 720.0

var _session: RefCounted
var _editor_scale: float
var _theme: Theme

var _thread_scroll: ScrollContainer
var _thread_list: VBoxContainer
var _status_label: Label
var _copy_request_button: Button
## What the app of this conversation may do; hidden for "Everyone".
var _mode_button: OptionButton
var _composer: Composer

var _conversation_id := WingmanSession.EVERYONE
## conversation id -> id of the newest message the person has seen in it.
var _seen_up_to: Dictionary = {}
## [bubble, wanted width], so bubbles can be fitted again when the panel is resized.
var _bubbles: Array = []


func _init(session: RefCounted) -> void:
	_session = session
	_editor_scale = EditorInterface.get_editor_scale()
	_theme = EditorInterface.get_editor_theme()
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", int(4 * _editor_scale))
	_build_thread()
	_build_composer()
	_session.messages_changed.connect(refresh)
	_session.connections_changed.connect(refresh)
	_session.listening_changed.connect(_refresh_status)
	_session.activity_changed.connect(_refresh_status)
	visibility_changed.connect(func() -> void:
		if is_visible_in_tree():
			_mark_conversation_seen()
	)
	refresh()


## Opens the conversation with one AI (its connection id) or with every AI.
func select_conversation(conversation_id: int, take_focus: bool = true) -> void:
	_conversation_id = conversation_id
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
	_thread_scroll.add_theme_stylebox_override("panel", _make_box(_thread_color(), 4, 10))
	_thread_scroll.resized.connect(_fit_bubbles)
	add_child(_thread_scroll)
	_thread_list = VBoxContainer.new()
	_thread_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_thread_list.add_theme_constant_override("separation", int(10 * _editor_scale))
	_thread_scroll.add_child(_thread_list)


func _build_composer() -> void:
	_composer = Composer.new()
	_composer.send_pressed.connect(_send)
	add_child(_composer)
	_mode_button = SettingsWindow.make_mode_button()
	_mode_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_mode_button.item_selected.connect(func(index: int) -> void: _session.set_connection_mode(_conversation_id, WingmanSession.MODES[index]))
	_composer.top_row.add_child(_mode_button)

	_status_label = Label.new()
	_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_label.custom_minimum_size.x = 110 * _editor_scale
	_status_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_status_label.clip_text = true
	_status_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status_label.mouse_filter = Control.MOUSE_FILTER_PASS
	_status_label.add_theme_font_size_override("font_size", _small_font_size())
	_composer.status_row.add_child(_status_label)
	_copy_request_button = Button.new()
	_copy_request_button.text = "Copy request"
	_copy_request_button.icon = _icon("ActionCopy")
	_copy_request_button.flat = true
	_copy_request_button.add_theme_font_size_override("font_size", _small_font_size())
	_copy_request_button.tooltip_text = "Copies \"%s\" to paste into the AI's own app." % LISTEN_REQUEST
	_copy_request_button.pressed.connect(func() -> void: DisplayServer.clipboard_set(LISTEN_REQUEST))
	_composer.status_row.add_child(_copy_request_button)


func _rebuild_thread() -> void:
	for child in _thread_list.get_children():
		child.queue_free()
	_bubbles.clear()
	var conversation: Array[Dictionary] = _session.get_conversation(_conversation_id)
	if conversation.is_empty():
		_thread_list.add_child(_make_hint(_empty_conversation_text()))
	for message in conversation:
		_thread_list.add_child(_build_event_row(message) if message["is_event"] else _build_message_row(message))
	_fit_bubbles()
	_scroll_to_bottom.call_deferred()


func _build_event_row(message: Dictionary) -> Control:
	var event_label := Label.new()
	event_label.text = "%s   %s" % [message["time"], message["text"]]
	event_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	event_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	event_label.add_theme_color_override("font_color", _dim_text_color())
	event_label.add_theme_font_size_override("font_size", _small_font_size())
	return event_label


func _build_message_row(message: Dictionary) -> Control:
	var is_mine := int(message["from_id"]) == NoticeBoard.PERSON
	var row := HBoxContainer.new()
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var bubble := PanelContainer.new()
	var bubble_box := _make_box(Color(_color("accent_color"), 0.2) if is_mine else _bubble_color(), 8, 10)
	bubble_box.content_margin_top = 7 * _editor_scale
	bubble_box.content_margin_bottom = 7 * _editor_scale
	bubble.add_theme_stylebox_override("panel", bubble_box)
	if is_mine:
		row.add_child(spacer)
		row.add_child(bubble)
	else:
		row.add_child(bubble)
		row.add_child(spacer)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", int(4 * _editor_scale))
	bubble.add_child(column)
	column.add_child(_build_message_header(message))

	var wanted_width := 0.0
	var font: Font = _theme.get_font("main", "EditorFonts")
	var font_size := _theme.get_font_size("main_size", "EditorFonts")
	var text := String(message["text"])
	# The person's messages are shown as written; the AIs write Markdown.
	var parts: Array[Dictionary] = []
	if is_mine:
		parts.append({"type": MarkdownText.PART_TEXT, "bbcode": _escape_bbcode(text)})
	else:
		parts = MarkdownText.to_parts(text, {"dim": _dim_text_color(), "code_background": MessageBlocks.code_background_color(), "link": _color("accent_color").lightened(0.2)}, font_size)
	for part in parts:
		if part["type"] == MarkdownText.PART_CODE:
			column.add_child(MessageBlocks.build_code_block(String(part["code"]), String(part["language"])))
			wanted_width = INF
		else:
			column.add_child(MessageBlocks.build_text_block(String(part["bbcode"])))
			if String(part["bbcode"]).contains("[table="):
				wanted_width = INF
	var plain_text := text if is_mine else MarkdownText.to_plain_text(text)
	for line in plain_text.split("\n"):
		wanted_width = maxf(wanted_width, font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x * 1.08)
	if not Array(message["attachments"]).is_empty():
		column.add_child(MessageBlocks.build_attachment_list(message["attachments"]))
		wanted_width = maxf(wanted_width, 260 * _editor_scale)
	if is_mine:
		var read_label := Label.new()
		read_label.text = _describe_read_state(message)
		read_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		read_label.add_theme_color_override("font_color", _dim_text_color())
		read_label.add_theme_font_size_override("font_size", _small_font_size())
		column.add_child(read_label)
	var header_width := font.get_string_size("%s to %s   %s" % [message["sender"], message["receiver"], message["time"]], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	_bubbles.append([bubble, maxf(wanted_width, header_width + 24 * _editor_scale)])
	return row


## "Claude Code to You · 14:02" in the AI's bubble, "You to Claude Code" in the person's.
func _build_message_header(message: Dictionary) -> Control:
	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", int(6 * _editor_scale))
	var sender_label := Label.new()
	sender_label.text = String(message["sender"])
	sender_label.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	sender_label.add_theme_font_size_override("font_size", _small_font_size())
	header.add_child(sender_label)
	var receiver_label := Label.new()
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
	_copy_request_button.visible = false
	var status_color := _dim_text_color()
	var status_text := ""
	var status_tooltip := ""
	if not has_ai:
		status_text = "No AI connected. Start your AI app and ask it to use Godot."
		_composer.text_edit.placeholder_text = ""
	elif _conversation_id == WingmanSession.EVERYONE:
		var listening_names := PackedStringArray()
		for connection_id: int in _session.listening:
			listening_names.append(_get_name(connection_id))
		if listening_names.is_empty():
			status_text = "Each AI reads it with its next step"
		else:
			status_text = "Listening: %s. The others read it with their next step" % ", ".join(listening_names)
			status_color = _color("success_color")
		_composer.text_edit.placeholder_text = "Write to every AI. Shift+Enter for a new line."
	elif not _session.connections.has(_conversation_id):
		status_text = "%s has left" % _get_name(_conversation_id)
		_composer.set_editable(false)
	else:
		var ai_name := _get_name(_conversation_id)
		_composer.text_edit.placeholder_text = "Write to %s. Shift+Enter for a new line." % ai_name
		if _session.listening.has(_conversation_id):
			status_text = "%s is listening" % ai_name
			status_tooltip = "%s gets your message right away." % ai_name
			status_color = _color("success_color")
		elif _is_working(_conversation_id):
			status_text = "%s reads it after its current step" % ai_name
		else:
			status_text = "%s reads it with its next step" % ai_name
			status_tooltip = "%s reads your message the next time it uses Godot. To talk to it from here, ask it once in its own app: \"%s\"" % [ai_name, LISTEN_REQUEST]
			_copy_request_button.visible = true
	_status_label.text = status_text
	_status_label.tooltip_text = status_tooltip if not status_tooltip.is_empty() else status_text
	_status_label.add_theme_color_override("font_color", status_color)


func _fit_bubbles() -> void:
	var available_width := _thread_scroll.size.x - 24 * _editor_scale
	var maximum_width := minf(available_width * 0.8, MAXIMUM_BUBBLE_WIDTH * _editor_scale)
	for bubble_entry: Array in _bubbles:
		var bubble: PanelContainer = bubble_entry[0]
		if is_instance_valid(bubble):
			bubble.custom_minimum_size.x = clampf(float(bubble_entry[1]) + 20 * _editor_scale, 120 * _editor_scale, maxf(maximum_width, 120 * _editor_scale))


func _scroll_to_bottom() -> void:
	await get_tree().process_frame
	_thread_scroll.scroll_vertical = int(_thread_scroll.get_v_scroll_bar().max_value)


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
	if _session.connections.has(connection_id):
		return String(_session.connections[connection_id]["name"])
	for message: Dictionary in _session.messages:
		if int(message["from_id"]) == connection_id:
			return String(message["sender"])
		if int(message["to_id"]) == connection_id:
			return String(message["receiver"])
	return "AI"


func _is_working(connection_id: int) -> bool:
	for entry: Dictionary in _session.activity:
		if int(entry["connection_id"]) == connection_id and entry["status"] in [WingmanSession.STATUS_RUNNING, WingmanSession.STATUS_WAITING]:
			return true
	return false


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
	return "Write to %s below. Its answers show up here." % _get_name(_conversation_id)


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


func _is_dark_theme() -> bool:
	return _color("base_color").get_luminance() < 0.5


func _thread_color() -> Color:
	return _color("dark_color_1") if _is_dark_theme() else _color("base_color").darkened(0.04)


func _bubble_color() -> Color:
	return _color("base_color").lerp(_color("font_color"), 0.08)


func _dim_text_color() -> Color:
	return Color(_color("font_color"), 0.6)


func _small_font_size() -> int:
	return int(_theme.get_font_size("main_size", "EditorFonts") * 0.88)


func _icon(icon_name: String) -> Texture2D:
	return _theme.get_icon(icon_name, "EditorIcons")


static func _escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")
