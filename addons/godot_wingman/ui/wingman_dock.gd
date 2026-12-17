@tool
extends VBoxContainer
## The "Godot Wingman" panel: a tab in the right dock, next to the Inspector.
##
## Three tabs and a gear:
## - My apps: the person's own AI apps. A chip per app and "Everyone"; under them the
##   conversation (ui/chat_view.gd), and the question of an app that waits for a yes.
## - Wingman AI: the AI built into the panel.
## - Changes: every change an AI made, newest first. The project can go back to how it
##   was before any of them.
## The gear opens the settings window (ui/settings_window.gd).

const ConfirmationPrompt := preload("confirmation_prompt.gd")
const ChatView := preload("chat_view.gd")
const PanelStyle := preload("panel_style.gd")
const SettingsWindow := preload("settings_window.gd")
const WingmanAiView := preload("wingman_ai_view.gd")
const WingmanAi := preload("../session/wingman_ai.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const TAB_MY_APPS := 0
const TAB_WINGMAN_AI := 1
const TAB_CHANGES := 2
const COLUMN_TIME := 0
const COLUMN_AI := 1
const COLUMN_CHANGE := 2
## The dock is never narrower than this, before the editor scale.
const MINIMUM_WIDTH := 240
const AGE_REFRESH_SECONDS := 30.0

var _session: RefCounted
var _addon_version: String
var _editor_scale: float
var _theme: Theme

var _version_banner: PanelContainer
var _version_label: Label
var _tab_bar: TabBar
var _settings_window: SettingsWindow
var _apps_page: VBoxContainer
var _chip_flow: HFlowContainer
var _chip_rebuild_queued := false
var _has_default_conversation := false
var _empty_state: VBoxContainer
var _empty_mode_button: OptionButton
var _approval_card: PanelContainer
var _approval_title: Label
var _approval_detail: Label
var _chat_view: VBoxContainer
var _wingman_ai: WingmanAi
var _wingman_page: WingmanAiView
var _changes_view: VBoxContainer
var _activity_tree: Tree
var _no_changes_hint: Label
var _go_back_button: Button


func _init(session: RefCounted, addon_version: String) -> void:
	# The tab title. Not "Godot Wingman": Godot remembers where a panel with that title was
	# (the bottom, in earlier versions) and would put it back there instead of in the right dock.
	name = "Wingman"
	_session = session
	_addon_version = addon_version
	_editor_scale = EditorInterface.get_editor_scale()
	_theme = EditorInterface.get_editor_theme()
	custom_minimum_size = Vector2(MINIMUM_WIDTH * _editor_scale, 0)
	add_theme_constant_override("separation", int(4 * _editor_scale))
	_build_version_banner()
	_build_tab_row()
	_wingman_ai = WingmanAi.new(_session)
	add_child(_wingman_ai)
	add_child(_build_apps_page())
	_wingman_page = WingmanAiView.new(_wingman_ai, _session)
	_wingman_page.settings_requested.connect(func() -> void: _settings_window.open(SettingsWindow.PAGE_WINGMAN_AI))
	add_child(_wingman_page)
	add_child(_build_changes_view())
	_settings_window = SettingsWindow.new(_session, _wingman_ai, addon_version)
	_settings_window.visible = false
	add_child(_settings_window)
	# The ages in the chips' tooltips grow without any other event.
	var age_timer := Timer.new()
	age_timer.wait_time = AGE_REFRESH_SECONDS
	age_timer.autostart = true
	age_timer.timeout.connect(_queue_chip_rebuild)
	add_child(age_timer)
	_session.activity_changed.connect(_refresh_activity)
	_session.activity_changed.connect(_queue_chip_rebuild)
	_session.connections_changed.connect(_on_connections_changed)
	_session.messages_changed.connect(_queue_chip_rebuild)
	_session.settings_changed.connect(_refresh_default_mode)
	_session.listening_changed.connect(_queue_chip_rebuild)
	_refresh_default_mode()
	_refresh_activity()
	_refresh_version_banner()
	_rebuild_chips()
	_show_tab(TAB_MY_APPS)


## Ends the programs Wingman AI started.
func shut_down() -> void:
	_wingman_ai.shut_down()


func _on_connections_changed() -> void:
	_queue_chip_rebuild()
	_refresh_version_banner()


# --- Building -------------------------------------------------------------------------

func _build_version_banner() -> void:
	_version_banner = PanelContainer.new()
	_version_banner.add_theme_stylebox_override("panel", _make_box(_color("warning_color").darkened(0.6), 0, 6))
	_version_label = Label.new()
	_version_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_version_label.add_theme_color_override("font_color", _color("warning_color"))
	_version_banner.add_child(_version_label)
	_version_banner.visible = false
	add_child(_version_banner)


## The tabs and the gear on one line.
func _build_tab_row() -> void:
	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", 0)
	add_child(tab_row)
	_tab_bar = TabBar.new()
	_tab_bar.add_tab("My apps")
	_tab_bar.add_tab("Wingman AI")
	_tab_bar.add_tab("Changes")
	_style_tab_bar()
	_tab_bar.tab_changed.connect(_show_tab)
	_tab_bar.clip_tabs = false
	_tab_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	tab_row.add_child(_tab_bar)
	var settings_button := Button.new()
	settings_button.name = "SettingsButton"
	settings_button.icon = _icon(PanelStyle.SETTINGS_ICON)
	settings_button.flat = true
	settings_button.tooltip_text = "Settings"
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		var box := StyleBoxEmpty.new()
		box.content_margin_left = 3 * _editor_scale
		box.content_margin_right = 3 * _editor_scale
		settings_button.add_theme_stylebox_override(state, box)
	settings_button.pressed.connect(func() -> void: _settings_window.open())
	tab_row.add_child(settings_button)


## The chips on top, then the question that waits for an answer, then the conversation.
## With no app connected and nothing said yet, only how to connect one.
func _build_apps_page() -> Control:
	_apps_page = VBoxContainer.new()
	_apps_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_apps_page.add_theme_constant_override("separation", int(4 * _editor_scale))
	_chip_flow = HFlowContainer.new()
	_chip_flow.add_theme_constant_override("h_separation", int(4 * _editor_scale))
	_chip_flow.add_theme_constant_override("v_separation", int(4 * _editor_scale))
	_apps_page.add_child(_chip_flow)
	_apps_page.add_child(_build_empty_state())
	_apps_page.add_child(_build_approval_card())
	_chat_view = ChatView.new(_session)
	_chat_view.unread_count_changed.connect(func(_unread_count: int) -> void:
		_refresh_apps_tab_title()
		_queue_chip_rebuild()
	)
	_chat_view.conversation_changed.connect(func(_conversation_id: int) -> void: _queue_chip_rebuild())
	_apps_page.add_child(_chat_view)
	_refresh_apps_tab_title()
	return _apps_page


func _build_empty_state() -> Control:
	_empty_state = VBoxContainer.new()
	_empty_state.add_theme_constant_override("separation", int(10 * _editor_scale))
	var title := PanelStyle.make_bold_label("No AI app connected yet")
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_empty_state.add_child(title)
	var hint := PanelStyle.make_hint("Use Claude Code, Codex, Cursor or another app you already have. It runs outside Godot.")
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_state.add_child(hint)
	var connect_button := Button.new()
	connect_button.text = "Connect AI apps"
	PanelStyle.make_primary(connect_button)
	connect_button.pressed.connect(func() -> void: _settings_window.open_ai_apps_dialog())
	_empty_state.add_child(connect_button)
	# The box goes under its label when the dock is narrow.
	var default_row := HFlowContainer.new()
	_empty_state.add_child(default_row)
	var default_label := PanelStyle.make_small_label("New apps start with")
	default_label.clip_text = false
	default_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	default_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	default_row.add_child(default_label)
	_empty_mode_button = SettingsWindow.make_mode_button()
	_empty_mode_button.tooltip_text = WingmanSession.MODE_TOOLTIP
	_empty_mode_button.item_selected.connect(func(index: int) -> void: _session.set_default_mode(WingmanSession.MODES[index]))
	default_row.add_child(_empty_mode_button)
	return _empty_state


## Shown while one of the apps waits for the person: answer right here, or open the dialog
## with every detail of the change.
func _build_approval_card() -> Control:
	_approval_card = PanelContainer.new()
	_approval_card.name = "ApprovalCard"
	var warning_color := PanelStyle.color("warning_color")
	_approval_card.add_theme_stylebox_override("panel", PanelStyle.make_card_box(warning_color, PanelStyle.card_color().lerp(warning_color, 0.08)))
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", int(5 * _editor_scale))
	_approval_card.add_child(rows)
	_approval_title = PanelStyle.make_bold_label("")
	_approval_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(_approval_title)
	_approval_detail = PanelStyle.make_hint("")
	rows.add_child(_approval_detail)
	var button_row := HBoxContainer.new()
	button_row.add_theme_constant_override("separation", int(6 * _editor_scale))
	rows.add_child(button_row)
	for button_text: String in ["Allow", "Deny", "Details"]:
		var approval_button := Button.new()
		approval_button.text = button_text
		approval_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		match button_text:
			"Allow":
				PanelStyle.make_primary(approval_button)
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_ALLOW))
			"Deny":
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_DENY))
			"Details":
				approval_button.tooltip_text = "Show the approval dialog with every argument of this change."
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.bring_open_dialog_to_front())
		button_row.add_child(approval_button)
	_approval_card.visible = false
	return _approval_card


func _refresh_apps_tab_title() -> void:
	var unread_count: int = _chat_view.get_unread_count()
	_tab_bar.set_tab_title(TAB_MY_APPS, "My apps" if unread_count <= 0 else "My apps (%d)" % unread_count)


# --- The chips --------------------------------------------------------------------------

func _queue_chip_rebuild() -> void:
	if _chip_rebuild_queued:
		return
	_chip_rebuild_queued = true
	_rebuild_chips.call_deferred()


## "Everyone", one chip per connected app, and "+ Connect". A click on a chip opens that
## conversation below.
func _rebuild_chips() -> void:
	_chip_rebuild_queued = false
	for child in _chip_flow.get_children():
		_chip_flow.remove_child(child)
		child.queue_free()
	var connection_ids: Array = _session.get_app_connection_ids()
	var has_history: bool = _session.messages.any(func(message: Dictionary) -> bool: return not message["is_event"])
	var is_empty := connection_ids.is_empty() and not has_history
	_empty_state.visible = is_empty
	_chip_flow.visible = not is_empty
	_chat_view.visible = not is_empty
	_refresh_approval_card()
	if is_empty:
		return
	# The first time an app is there, its conversation opens, so the chat is not empty.
	if not _has_default_conversation and not connection_ids.is_empty():
		_has_default_conversation = true
		_chat_view.select_conversation(connection_ids[0], false)
	var selected_id: int = _chat_view.get_conversation_id()
	_chip_flow.add_child(_make_chip("Everyone", selected_id == WingmanSession.EVERYONE, null,
		_chat_view.get_unread_count_for(WingmanSession.EVERYONE),
		"One message to all your AI apps. What they tell each other shows up here too.",
		func() -> void: _chat_view.select_conversation(WingmanSession.EVERYONE)))
	for connection_id: int in connection_ids:
		var ai_name := String(_session.connections[connection_id]["name"])
		var status: String = _session.get_ai_status(connection_id)
		var tooltip := "Chat with %s. %s." % [ai_name, status.capitalize()]
		var latest_age := _describe_age(_get_latest_change_time(connection_id))
		if latest_age != "":
			tooltip += " Last change: %s." % latest_age
		_chip_flow.add_child(_make_chip(ai_name, connection_id == selected_id, _status_color(status),
			_chat_view.get_unread_count_for(connection_id), tooltip,
			_chat_view.select_conversation.bind(connection_id)))
	var connect_chip := _make_chip("+ Connect", false, null, 0, "Add Godot Wingman to one more AI app.",
		func() -> void: _settings_window.open_ai_apps_dialog())
	connect_chip.add_theme_color_override("font_color", PanelStyle.color("accent_color").lightened(0.25))
	_chip_flow.add_child(connect_chip)


## A rounded button; `dot_color` (a Color or null) puts the app's state before its name.
func _make_chip(text: String, is_selected: bool, dot_color: Variant, unread_count: int, tooltip: String, on_pressed: Callable) -> Button:
	var chip := Button.new()
	chip.text = text if unread_count <= 0 else "%s  %d" % [text, unread_count]
	chip.tooltip_text = tooltip
	chip.focus_mode = Control.FOCUS_NONE
	chip.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	chip.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	chip.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	var accent_color := PanelStyle.color("accent_color")
	var box := PanelStyle.make_box(Color(accent_color, 0.18) if is_selected else Color(0, 0, 0, 0), 99, 2)
	box.content_margin_left = 9 * _editor_scale
	box.content_margin_right = 9 * _editor_scale
	box.set_border_width_all(int(maxf(1.0, _editor_scale)))
	box.border_color = accent_color if is_selected else Color(PanelStyle.color("font_color"), 0.18)
	var hover_box := box.duplicate()
	if not is_selected:
		hover_box.bg_color = Color(PanelStyle.color("font_color"), 0.06)
	chip.add_theme_stylebox_override("normal", box)
	chip.add_theme_stylebox_override("pressed", box)
	chip.add_theme_stylebox_override("hover", hover_box)
	chip.pressed.connect(on_pressed)
	if dot_color != null:
		chip.icon = _make_dot_texture(dot_color)
		chip.add_theme_constant_override("h_separation", int(5 * _editor_scale))
	return chip


## A small filled circle as a button icon.
func _make_dot_texture(dot_color: Color) -> Texture2D:
	var size := int(maxf(7.0, 7.0 * _editor_scale))
	var image := Image.create_empty(size, size, false, Image.FORMAT_RGBA8)
	var center := (size - 1) / 2.0
	for x in size:
		for y in size:
			var coverage := clampf(size / 2.0 - Vector2(x - center, y - center).length(), 0.0, 1.0)
			image.set_pixel(x, y, Color(dot_color, coverage))
	return ImageTexture.create_from_image(image)


func _status_color(status: String) -> Color:
	match status:
		WingmanSession.AI_WORKING:
			return PanelStyle.color("accent_color")
		WingmanSession.AI_NEEDS_YOU:
			return PanelStyle.color("warning_color")
	return PanelStyle.color("success_color")


func _get_latest_change_time(connection_id: int) -> float:
	for entry_index in range(_session.activity.size() - 1, -1, -1):
		var entry: Dictionary = _session.activity[entry_index]
		if int(entry["connection_id"]) == connection_id:
			return float(entry.get("unix_time", 0.0))
	return 0.0


## The question of the app whose approval dialog is open now; the ones behind it are counted.
func _refresh_approval_card() -> void:
	var entry: Dictionary = _session.find_entry(_session.open_approval_entry_id) if _session.open_approval_entry_id != -1 else {}
	var is_for_an_app: bool = not entry.is_empty() and not _session.is_wingman_ai(int(entry["connection_id"]))
	_approval_card.visible = is_for_an_app
	if not is_for_an_app:
		return
	_approval_title.text = "%s asks before it changes something" % entry["client"]
	var waiting_behind := 0
	for other: Dictionary in _session.activity:
		if other["status"] == WingmanSession.STATUS_WAITING and int(other["id"]) != int(entry["id"]):
			waiting_behind += 1
	_approval_detail.text = String(entry["title"])
	if waiting_behind > 0:
		_approval_detail.text += "\n%d more in line after this one." % waiting_behind


## "now", "4 min" or "2 h" since the time given; empty when it is not known.
static func _describe_age(unix_time: float) -> String:
	if unix_time <= 0.0:
		return ""
	var seconds_ago := Time.get_unix_time_from_system() - unix_time
	if seconds_ago < 60.0:
		return "now"
	if seconds_ago < 3600.0:
		return "%d min ago" % floori(seconds_ago / 60.0)
	return "%d h ago" % floori(seconds_ago / 3600.0)


## The editor's own tab look makes the open tab the same grey as the panel, so it looks
## like the closed one. Here the open tab gets an accent line and bright text, and the
## other tab stays flat and dim.
func _style_tab_bar() -> void:
	# Small, so that the three tabs and the gear fit a narrow dock.
	var tab_padding := 3.0
	var selected_box := _make_box(_card_color(), 0, tab_padding)
	selected_box.border_width_bottom = int(maxf(2.0, 2 * _editor_scale))
	selected_box.border_color = _color("accent_color")
	selected_box.content_margin_top = 4 * _editor_scale
	selected_box.content_margin_bottom = 4 * _editor_scale
	var unselected_box := _make_box(Color(0, 0, 0, 0), 0, tab_padding)
	unselected_box.content_margin_top = 4 * _editor_scale
	unselected_box.content_margin_bottom = 4 * _editor_scale + selected_box.border_width_bottom
	var hovered_box := unselected_box.duplicate()
	hovered_box.bg_color = Color(_color("font_color"), 0.05)
	_tab_bar.add_theme_stylebox_override("tab_selected", selected_box)
	_tab_bar.add_theme_stylebox_override("tab_focus", StyleBoxEmpty.new())
	_tab_bar.add_theme_stylebox_override("tab_unselected", unselected_box)
	_tab_bar.add_theme_stylebox_override("tab_hovered", hovered_box)
	_tab_bar.add_theme_color_override("font_selected_color", _color("font_color"))
	_tab_bar.add_theme_color_override("font_hovered_color", _color("font_color"))
	_tab_bar.add_theme_color_override("font_unselected_color", _dim_text_color())


func _build_changes_view() -> Control:
	_changes_view = VBoxContainer.new()
	_changes_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_activity_tree = Tree.new()
	_activity_tree.columns = 3
	_activity_tree.hide_root = true
	_activity_tree.select_mode = Tree.SELECT_ROW
	_activity_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_activity_tree.set_column_expand(COLUMN_TIME, false)
	_activity_tree.set_column_custom_minimum_width(COLUMN_TIME, int(96 * _editor_scale))
	_activity_tree.set_column_expand(COLUMN_AI, false)
	_activity_tree.set_column_custom_minimum_width(COLUMN_AI, int(80 * _editor_scale))
	_activity_tree.set_column_expand_ratio(COLUMN_CHANGE, 1)
	for column_index in _activity_tree.columns:
		_activity_tree.set_column_clip_content(column_index, true)
	_activity_tree.item_selected.connect(_update_go_back_button)
	_changes_view.add_child(_activity_tree)
	_no_changes_hint = _make_empty_hint("No changes yet. Every change an AI makes is listed here, and you can take the project back to how it was before any of them.")
	_changes_view.add_child(_no_changes_hint)

	# The second button goes to its own line when the dock is narrow.
	var footer := HFlowContainer.new()
	_changes_view.add_child(footer)
	_go_back_button = Button.new()
	_go_back_button.text = "Go back to before this step"
	_go_back_button.icon = _icon("Reload")
	_go_back_button.tooltip_text = "Puts scripts, scenes, resources and settings back as they were before the selected change.\nFiles created after it are deleted. Images and sounds are not covered."
	_go_back_button.disabled = true
	_go_back_button.pressed.connect(_on_go_back_pressed)
	footer.add_child(_go_back_button)
	_go_back_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_go_back_button.tooltip_text += "\nSelect a change first. Ctrl+Z also undoes single changes, and the AIs are told."
	var clear_button := Button.new()
	clear_button.text = "Clear list"
	clear_button.flat = true
	clear_button.pressed.connect(func() -> void: _session.clear_activity())
	footer.add_child(clear_button)
	return _changes_view


# --- Refreshing -----------------------------------------------------------------------

func _refresh_default_mode() -> void:
	_empty_mode_button.select(WingmanSession.MODES.find(_session.default_mode))


func _refresh_version_banner() -> void:
	var older_versions := PackedStringArray()
	var newer_versions := PackedStringArray()
	for connection: Dictionary in _session.connections.values():
		var server_version := String(connection["server_version"])
		if server_version == "" or server_version == _addon_version:
			continue
		var target := older_versions if _is_version_older(server_version, _addon_version) else newer_versions
		if not target.has(server_version):
			target.append(server_version)
	_version_banner.visible = not (older_versions.is_empty() and newer_versions.is_empty())
	var lines := PackedStringArray()
	if not older_versions.is_empty():
		lines.append("This addon is version %s, but an AI is still running the older Godot Wingman %s. Restart that AI app so it starts the new one." % [_addon_version, ", ".join(older_versions)])
	if not newer_versions.is_empty():
		lines.append("This addon is version %s, but an AI uses the newer Godot Wingman %s. Ask the AI to run install_addon, then restart the editor." % [_addon_version, ", ".join(newer_versions)])
	_version_label.text = "\n".join(lines)


## True when version `first` (like "0.4.6") is lower than `second`.
static func _is_version_older(first: String, second: String) -> bool:
	var first_parts := first.split(".")
	var second_parts := second.split(".")
	for index in maxi(first_parts.size(), second_parts.size()):
		var first_number := int(first_parts[index]) if index < first_parts.size() else 0
		var second_number := int(second_parts[index]) if index < second_parts.size() else 0
		if first_number != second_number:
			return first_number < second_number
	return false


func _refresh_activity() -> void:
	var selected_id := _get_selected_activity_id()
	_activity_tree.clear()
	var root := _activity_tree.create_item()
	# Newest first: the latest change is what people look for.
	for entry_index in range(_session.activity.size() - 1, -1, -1):
		var entry: Dictionary = _session.activity[entry_index]
		var row := _activity_tree.create_item(root)
		var status := String(entry["status"])
		row.set_icon(COLUMN_TIME, _status_icon(status))
		row.set_icon_max_width(COLUMN_TIME, int(16 * _editor_scale))
		row.set_text(COLUMN_TIME, String(entry["time"]).get_slice(" ", 1).left(5))
		row.set_custom_color(COLUMN_TIME, _dim_text_color())
		row.set_text(COLUMN_AI, entry["client"])
		# The result only matters when something went wrong or is still open.
		var result_text := _describe_result(entry) if status != WingmanSession.STATUS_DONE else ""
		row.set_text(COLUMN_CHANGE, "%s  (%s)" % [entry["title"], result_text] if result_text != "" else String(entry["title"]))
		if status != WingmanSession.STATUS_DONE:
			row.set_custom_color(COLUMN_CHANGE, _result_color(status))
		var details := "%s\nTool: %s\nStatus: %s" % [entry["title"], entry["tool"], status]
		if String(entry["result"]) != "":
			details += "\nResult: %s" % entry["result"]
		if not (String(entry["input"]) in ["", "{}"]):
			details += "\n\nInput: %s" % String(entry["input"]).left(2000)
		for column_index in _activity_tree.columns:
			row.set_tooltip_text(column_index, details)
		row.set_metadata(0, entry["id"])
		if int(entry["id"]) == selected_id:
			row.select(0)
	var has_changes: bool = not _session.activity.is_empty()
	_activity_tree.visible = has_changes
	_no_changes_hint.visible = not has_changes
	_update_go_back_button()
	_refresh_approval_card()


func _show_tab(tab_index: int) -> void:
	_apps_page.visible = tab_index == TAB_MY_APPS
	_wingman_page.visible = tab_index == TAB_WINGMAN_AI
	_changes_view.visible = tab_index == TAB_CHANGES


## Shows the My apps tab with the conversation with one AI app.
func open_chat_with(connection_id: int) -> void:
	_tab_bar.current_tab = TAB_MY_APPS
	_show_tab(TAB_MY_APPS)
	_chat_view.select_conversation(connection_id)


# --- Actions --------------------------------------------------------------------------

func _get_selected_activity_id() -> int:
	var selected_row := _activity_tree.get_selected()
	return int(selected_row.get_metadata(0)) if selected_row != null else -1


func _update_go_back_button() -> void:
	var selected_id := _get_selected_activity_id()
	var entry: Dictionary = _session.find_entry(selected_id) if selected_id != -1 else {}
	_go_back_button.disabled = not _session.checkpoints.has_checkpoint(int(entry.get("checkpoint_id", -1)))


func _on_go_back_pressed() -> void:
	var activity_id := _get_selected_activity_id()
	var planned_changes: Dictionary = _session.preview_going_back(activity_id)
	if planned_changes.is_empty():
		return
	var changed_paths: Array = planned_changes["changed"]
	var removed_paths: Array = planned_changes["removed"]
	if changed_paths.is_empty() and removed_paths.is_empty():
		_show_message("Nothing to change: the files are already as they were before this step.")
		return
	var description := "Put the project back to how it was before step %d?\n\n" % activity_id
	if not changed_paths.is_empty():
		description += "Restored:\n  %s\n\n" % "\n  ".join(_shorten_list(changed_paths))
	if not removed_paths.is_empty():
		description += "Deleted (created after this step):\n  %s\n\n" % "\n  ".join(_shorten_list(removed_paths))
	description += "Open scenes are reloaded from disk; their unsaved changes are lost."
	var allowed: bool = await ConfirmationPrompt.ask("Go back to before this step", description, 600.0)
	if allowed:
		var outcome: Dictionary = await _session.go_back_to_before(activity_id)
		if not Array(outcome.get("failed", [])).is_empty():
			_show_message("These files could not be restored:\n%s" % "\n".join(outcome["failed"]))


func _show_message(text: String) -> void:
	var message_dialog := AcceptDialog.new()
	message_dialog.title = "Godot Wingman"
	message_dialog.dialog_text = text
	message_dialog.confirmed.connect(message_dialog.queue_free)
	message_dialog.canceled.connect(message_dialog.queue_free)
	EditorInterface.get_base_control().add_child(message_dialog)
	message_dialog.popup_centered()


# --- Look -----------------------------------------------------------------------------

func _make_empty_hint(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.size_flags_vertical = Control.SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color", _dim_text_color())
	return label


func _make_box(background: Color, corner_radius: int, padding: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = background
	box.set_corner_radius_all(int(corner_radius * _editor_scale) if corner_radius < 99 else 99)
	box.set_content_margin_all(padding * _editor_scale)
	box.anti_aliasing = true
	return box


func _color(color_name: String) -> Color:
	return _theme.get_color(color_name, "Editor")


func _card_color() -> Color:
	return PanelStyle.card_color()


func _dim_text_color() -> Color:
	return PanelStyle.dim_text_color()


func _icon(icon_name: String) -> Texture2D:
	return _theme.get_icon(icon_name, "EditorIcons")


func _status_icon(status: String) -> Texture2D:
	match status:
		WingmanSession.STATUS_DONE:
			return _icon("StatusSuccess")
		WingmanSession.STATUS_FAILED:
			return _icon("StatusError")
		WingmanSession.STATUS_DENIED, WingmanSession.STATUS_BLOCKED:
			return _icon("StatusWarning")
		WingmanSession.STATUS_WAITING:
			return _icon("Time")
	return _icon("Progress1")


func _describe_result(entry: Dictionary) -> String:
	var result := String(entry["result"])
	match String(entry["status"]):
		WingmanSession.STATUS_RUNNING:
			return "Running..."
		WingmanSession.STATUS_WAITING:
			return "Waiting for your approval"
		WingmanSession.STATUS_DENIED:
			return "Denied" + (": " + result if result != "" else " by you")
		WingmanSession.STATUS_BLOCKED:
			return "Blocked: this AI is read-only"
	return result


func _result_color(status: String) -> Color:
	match status:
		WingmanSession.STATUS_FAILED:
			return _color("error_color")
		WingmanSession.STATUS_DENIED, WingmanSession.STATUS_BLOCKED, WingmanSession.STATUS_WAITING:
			return _color("warning_color")
	return _dim_text_color()


static func _shorten_list(paths: Array, maximum_count: int = 15) -> Array:
	if paths.size() <= maximum_count:
		return paths
	return paths.slice(0, maximum_count) + ["... and %d more" % (paths.size() - maximum_count)]
