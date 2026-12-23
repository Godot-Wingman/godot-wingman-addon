@tool
extends VBoxContainer
## The line on top of the My apps tab: the app the person talks to and what it is doing. A click
## opens the list with every connected app, "Everyone" and "Connect another app".

signal conversation_picked(conversation_id: int)
signal connect_pressed

const PanelStyle := preload("panel_style.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const EVERYONE_NAME := "Everyone"
const MAXIMUM_NAME_LENGTH := 22
## An AI's status -> the word for it, see WingmanSession.get_ai_status().
const STATUS_WORDS := {
	WingmanSession.AI_READY: "Ready",
	WingmanSession.AI_LISTENING: "Listening",
	WingmanSession.AI_WORKING: "Working",
	WingmanSession.AI_NEEDS_YOU: "Needs your yes",
}
const STATUS_TOOLTIPS := {
	WingmanSession.AI_READY: "It reads your message the next time it uses Godot.",
	WingmanSession.AI_LISTENING: "It gets your message right away.",
	WingmanSession.AI_WORKING: "It is doing something in the editor. It reads your message after that.",
	WingmanSession.AI_NEEDS_YOU: "It waits until you allow or deny a change.",
}
## Clicking the name while the list is open closes the list first, before the button hears of it.
const REOPEN_PAUSE_MILLISECONDS := 250

var _session: RefCounted
var _name_button: Button
var _state_label: Label
var _popup: PopupPanel
var _list: VBoxContainer
var _selected_id := WingmanSession.EVERYONE
## conversation id -> number of answers the person has not seen.
var _unread_counts: Dictionary = {}
var _closed_at := -REOPEN_PAUSE_MILLISECONDS


func _init(session: RefCounted) -> void:
	_session = session
	add_theme_constant_override("separation", PanelStyle.scaled(4))
	var line := HBoxContainer.new()
	add_child(line)
	_name_button = Button.new()
	PanelStyle.make_plain(_name_button)
	# As wide as the name, so the arrow stands right behind it.
	_name_button.clip_text = false
	_name_button.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	_name_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_name_button.icon = PanelStyle.icon("GuiOptionArrow")
	_name_button.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_name_button.add_theme_font_override("font", PanelStyle.font("bold"))
	_name_button.tooltip_text = "Choose who you talk to."
	_name_button.pressed.connect(open_list)
	line.add_child(_name_button)
	_state_label = PanelStyle.make_small_label("")
	_state_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_state_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	line.add_child(_state_label)
	add_child(PanelStyle.make_line())

	_popup = PopupPanel.new()
	_popup.add_theme_stylebox_override("panel", PanelStyle.make_box(PanelStyle.card_color(), 0, 4))
	_popup.popup_hide.connect(func() -> void: _closed_at = Time.get_ticks_msec())
	add_child(_popup)
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 0)
	_popup.add_child(_list)


func refresh(selected_id: int, unread_counts: Dictionary) -> void:
	_selected_id = selected_id
	_unread_counts = unread_counts
	_name_button.text = _shorten(_get_name(selected_id))
	var state := _describe_state(selected_id)
	_state_label.text = state["text"]
	_state_label.tooltip_text = state["tooltip"]
	_state_label.add_theme_color_override("font_color", state["color"])
	if _popup.visible:
		_fill_list()


func open_list() -> void:
	if Time.get_ticks_msec() - _closed_at < REOPEN_PAUSE_MILLISECONDS:
		return
	_fill_list()
	var place := _name_button.get_screen_position() + Vector2(0, _name_button.size.y)
	_popup.popup(Rect2i(Vector2i(place), Vector2i(int(size.x), 0)))


func _fill_list() -> void:
	for child in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	for connection_id: int in _session.get_app_connection_ids():
		_list.add_child(_build_choice(connection_id))
	_list.add_child(_build_choice(WingmanSession.EVERYONE))
	var connect_button := _make_choice_button("+ Connect another app", false)
	connect_button.tooltip_text = "Add Godot Wingman to one more AI app."
	connect_button.add_theme_color_override("font_color", PanelStyle.color("accent_color").lightened(0.25))
	connect_button.pressed.connect(func() -> void:
		_popup.hide()
		connect_pressed.emit())
	_list.add_child(connect_button)


func _build_choice(conversation_id: int) -> Control:
	var button := _make_choice_button(_shorten(_get_name(conversation_id)), conversation_id == _selected_id)
	button.add_theme_font_override("font", PanelStyle.font("bold"))
	button.pressed.connect(func() -> void:
		_popup.hide()
		conversation_picked.emit(conversation_id))
	var state := _describe_state(conversation_id)
	button.tooltip_text = state["tooltip"]
	var state_label := PanelStyle.make_small_label(state["text"])
	state_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	state_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	state_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	state_label.add_theme_color_override("font_color", state["color"])
	state_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	state_label.offset_left = button.get_combined_minimum_size().x
	state_label.offset_right = -PanelStyle.scaled(8)
	button.add_child(state_label)
	return button


func _make_choice_button(text: String, is_selected: bool) -> Button:
	var button := Button.new()
	button.text = text
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var font_color := PanelStyle.color("font_color")
	for state: String in ["normal", "hover", "pressed", "focus"]:
		var opacity := 0.14 if state in ["hover", "pressed"] else 0.08 if is_selected and state == "normal" else 0.0
		var box := PanelStyle.make_box(Color(font_color, opacity), 5, 8)
		box.content_margin_top = PanelStyle.scaled(6)
		box.content_margin_bottom = PanelStyle.scaled(6)
		button.add_theme_stylebox_override(state, box)
	return button


## {"text", "color", "tooltip"}
func _describe_state(conversation_id: int) -> Dictionary:
	var dim_color := PanelStyle.dim_text_color()
	var unread_count := int(_unread_counts.get(conversation_id, 0))
	var status: String = _session.get_ai_status(conversation_id)
	if status == WingmanSession.AI_NEEDS_YOU:
		return {"text": STATUS_WORDS[status], "color": PanelStyle.color("warning_color"), "tooltip": STATUS_TOOLTIPS[status]}
	if unread_count > 0:
		return {"text": "%d new" % unread_count, "color": PanelStyle.color("accent_color").lightened(0.25), "tooltip": "Answers you have not seen."}
	if conversation_id == WingmanSession.EVERYONE:
		return {"text": "One message to all", "color": dim_color, "tooltip": "What the AIs tell each other shows up here too."}
	if not _session.connections.has(conversation_id):
		return {"text": "Has left", "color": dim_color, "tooltip": "Start it again and ask it to use Godot."}
	return {"text": STATUS_WORDS[status], "color": dim_color, "tooltip": STATUS_TOOLTIPS[status]}


func _get_name(conversation_id: int) -> String:
	return EVERYONE_NAME if conversation_id == WingmanSession.EVERYONE else _session.get_conversation_name(conversation_id)


static func _shorten(text: String) -> String:
	return text if text.length() <= MAXIMUM_NAME_LENGTH else text.left(MAXIMUM_NAME_LENGTH - 1) + "…"
