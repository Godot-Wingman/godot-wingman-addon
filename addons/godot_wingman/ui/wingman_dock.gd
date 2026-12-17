@tool
extends VBoxContainer
## The "Godot Wingman" panel: a tab in the right dock, next to the Inspector.
##
## Three tabs:
## - Chat: a strip with the AIs that worked most recently (at most four, newest first)
##   and "Everyone". A click on one opens its conversation under the strip
##   (ui/chat_view.gd); Everyone writes to all AIs at once.
## - Changes: every change an AI made, newest first. The project can go back to how it
##   was before any of them.
## - Connections: one card per connected AI with what it is doing and its own permission
##   mode, then the mode for AIs that connect later and "Connect AI apps". Clicking a
##   card opens its conversation.

const AiAppsDialog := preload("ai_apps_dialog.gd")
const ConfirmationPrompt := preload("confirmation_prompt.gd")
const ChatView := preload("chat_view.gd")
const TelemetryConsent := preload("telemetry_consent.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const MODE_TOOLTIP := "Full access: the AI changes the project freely.\nAsk first: Godot asks you before every change.\nRead-only: the AI can only look.\nIf the AI's own --mode setting is stricter, that one applies."
const TELEMETRY_MENU_TOOLTIP := "Version, system, Godot version, AI app, and how often each tool ran. Never your project, files, prompts or IP address. See docs/TELEMETRY.md."
const TELEMETRY_OFF_BY_ENVIRONMENT_TOOLTIP := "Switched off on this computer by the environment variable GODOT_WINGMAN_NO_TELEMETRY or DO_NOT_TRACK. Nothing is sent."
const TAB_CHAT := 0
const TAB_CHANGES := 1
const TAB_CONNECTIONS := 2
const COLUMN_TIME := 0
const COLUMN_AI := 1
const COLUMN_CHANGE := 2
## The dock is never narrower than this, before the editor scale.
const MINIMUM_WIDTH := 240
## Under this width (before the editor scale) the strip shows a colored dot instead of
## the status badge and leaves out the time, so the names stay readable.
const COMPACT_STRIP_WIDTH := 420
const MAXIMUM_STRIP_AIS := 4
const STRIP_TIME_REFRESH_SECONDS := 30.0

var _session: RefCounted
var _addon_version: String
var _editor_scale: float
var _theme: Theme

var _version_banner: PanelContainer
var _version_label: Label
var _tab_bar: TabBar
var _chat_page: VBoxContainer
var _ai_strip: VBoxContainer
var _strip_rebuild_queued := false
var _strip_is_compact := false
var _has_default_conversation := false
var _connections_view: VBoxContainer
var _ai_card_list: VBoxContainer
var _no_ai_hint: Label
var _default_mode_menu: PopupMenu
var _telemetry_menu_index := -1
var _changes_view: VBoxContainer
var _activity_tree: Tree
var _no_changes_hint: Label
var _go_back_button: Button
var _chat_view: VBoxContainer
## connection id -> {"status": Label}, to update cards without rebuilding them.
var _card_parts: Dictionary = {}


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
	_build_tab_bar()
	add_child(_build_chat_page())
	add_child(_build_changes_view())
	add_child(_build_connections_view())
	# "4 min" in the strip needs to grow without any other event.
	var age_timer := Timer.new()
	age_timer.wait_time = STRIP_TIME_REFRESH_SECONDS
	age_timer.autostart = true
	age_timer.timeout.connect(_queue_strip_rebuild)
	add_child(age_timer)
	_session.activity_changed.connect(_refresh_activity)
	_session.activity_changed.connect(_queue_strip_rebuild)
	_session.connections_changed.connect(_rebuild_ai_cards)
	_session.connections_changed.connect(_queue_strip_rebuild)
	_session.messages_changed.connect(_queue_strip_rebuild)
	_session.settings_changed.connect(_refresh_default_mode)
	_session.listening_changed.connect(_refresh_ai_card_status)
	_session.listening_changed.connect(_queue_strip_rebuild)
	_rebuild_ai_cards()
	_refresh_default_mode()
	_refresh_activity()
	_rebuild_ai_strip()
	_show_tab(TAB_CHAT)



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


func _build_connections_view() -> Control:
	_connections_view = VBoxContainer.new()
	_connections_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_connections_view.add_theme_constant_override("separation", int(6 * _editor_scale))

	var title_row := HBoxContainer.new()
	_connections_view.add_child(title_row)
	var title := Label.new()
	title.text = "AI assistants"
	title.tooltip_text = "Godot Wingman %s" % _addon_version
	title.mouse_filter = Control.MOUSE_FILTER_PASS
	title.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_row.add_child(title)
	var connect_button := Button.new()
	connect_button.text = "Connect AI apps"
	connect_button.icon = _icon("Add")
	connect_button.flat = true
	connect_button.tooltip_text = "Add Godot Wingman to Claude, Codex, Cursor, Windsurf, Antigravity, Kimi Code, Qwen Code, Grok Build, Hermes Agent or VS Code."
	connect_button.pressed.connect(_open_ai_apps_dialog)
	title_row.add_child(connect_button)
	title_row.add_child(_build_settings_menu())

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_connections_view.add_child(scroll)
	_ai_card_list = VBoxContainer.new()
	_ai_card_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ai_card_list.add_theme_constant_override("separation", int(6 * _editor_scale))
	scroll.add_child(_ai_card_list)
	_no_ai_hint = Label.new()
	_no_ai_hint.text = "No AI is connected. Start your AI app and ask it to use Godot. Not set up yet? Click Connect AI apps."
	_no_ai_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_no_ai_hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_no_ai_hint.add_theme_color_override("font_color", _dim_text_color())
	_ai_card_list.add_child(_no_ai_hint)
	return _connections_view


## The menu behind the gear: the mode for AI apps that connect for the first time.
func _build_settings_menu() -> MenuButton:
	var settings_button := MenuButton.new()
	settings_button.icon = _icon("Tools")
	settings_button.flat = true
	settings_button.tooltip_text = "Settings"
	_default_mode_menu = settings_button.get_popup()
	_default_mode_menu.add_separator("New AIs start with")
	for mode: String in WingmanSession.MODES:
		_default_mode_menu.add_radio_check_item(WingmanSession.MODE_LABELS[mode])
	_default_mode_menu.add_separator("Privacy")
	_default_mode_menu.add_check_item("Share anonymous usage counts")
	_telemetry_menu_index = _default_mode_menu.item_count - 1
	_default_mode_menu.set_item_tooltip(_telemetry_menu_index, TELEMETRY_MENU_TOOLTIP)
	_default_mode_menu.add_separator("Godot Wingman %s" % _addon_version)
	_default_mode_menu.about_to_popup.connect(func() -> void:
		# An environment variable (GODOT_WINGMAN_NO_TELEMETRY, DO_NOT_TRACK) beats the answer, so the
		# item cannot promise anything then.
		var is_switched_off := TelemetryConsent.is_switched_off_by_environment()
		_default_mode_menu.set_item_disabled(_telemetry_menu_index, is_switched_off)
		_default_mode_menu.set_item_checked(_telemetry_menu_index, not is_switched_off and TelemetryConsent.read_choice() == TelemetryConsent.Choice.YES)
		_default_mode_menu.set_item_tooltip(_telemetry_menu_index, TELEMETRY_OFF_BY_ENVIRONMENT_TOOLTIP if is_switched_off else TELEMETRY_MENU_TOOLTIP)
	)
	_default_mode_menu.index_pressed.connect(func(index: int) -> void:
		if index == _telemetry_menu_index:
			var share := TelemetryConsent.read_choice() != TelemetryConsent.Choice.YES
			TelemetryConsent.write_choice(share)
			_default_mode_menu.set_item_checked(index, share)
			return
		var mode_index := index - 1
		if mode_index >= 0 and mode_index < WingmanSession.MODES.size():
			_session.set_default_mode(WingmanSession.MODES[mode_index])
	)
	return settings_button


func _open_ai_apps_dialog() -> void:
	var ai_apps_dialog := AiAppsDialog.new()
	EditorInterface.get_base_control().add_child(ai_apps_dialog)
	ai_apps_dialog.open()


func _build_tab_bar() -> void:
	_tab_bar = TabBar.new()
	_tab_bar.add_tab("Chat")
	_tab_bar.add_tab("Changes")
	_tab_bar.add_tab("Connections")
	_style_tab_bar()
	_tab_bar.tab_changed.connect(_show_tab)
	_tab_bar.clip_tabs = false
	add_child(_tab_bar)


## The AI strip on top and the conversation under it.
func _build_chat_page() -> Control:
	_chat_page = VBoxContainer.new()
	_chat_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_chat_page.add_theme_constant_override("separation", int(4 * _editor_scale))
	_ai_strip = VBoxContainer.new()
	_ai_strip.add_theme_constant_override("separation", int(2 * _editor_scale))
	_ai_strip.resized.connect(func() -> void:
		var is_compact := _ai_strip.size.x < COMPACT_STRIP_WIDTH * _editor_scale
		if is_compact != _strip_is_compact:
			_strip_is_compact = is_compact
			_queue_strip_rebuild()
	)
	_chat_page.add_child(_ai_strip)
	_chat_view = ChatView.new(_session)
	_chat_view.unread_count_changed.connect(func(_unread_count: int) -> void:
		_refresh_chat_tab_title()
		_queue_strip_rebuild()
	)
	_chat_view.conversation_changed.connect(func(_conversation_id: int) -> void: _queue_strip_rebuild())
	_chat_page.add_child(_chat_view)
	_refresh_chat_tab_title()
	return _chat_page


func _refresh_chat_tab_title() -> void:
	var unread_count: int = _chat_view.get_unread_count()
	_tab_bar.set_tab_title(TAB_CHAT, "Chat" if unread_count <= 0 else "Chat (%d new)" % unread_count)


# --- The AI strip ---------------------------------------------------------------------

func _queue_strip_rebuild() -> void:
	if _strip_rebuild_queued:
		return
	_strip_rebuild_queued = true
	_rebuild_ai_strip.call_deferred()


## The AIs that worked most recently, newest first, two to a row and at most four, then
## "Everyone". A click opens the conversation with that AI (or with every AI) below.
func _rebuild_ai_strip() -> void:
	_strip_rebuild_queued = false
	for child in _ai_strip.get_children():
		_ai_strip.remove_child(child)
		child.queue_free()
	var shown_ids: Array = _get_ranked_connection_ids().slice(0, MAXIMUM_STRIP_AIS)
	if shown_ids.is_empty():
		_ai_strip.add_child(_make_small_label("No AI is connected. Open Connections to set one up."))
		return
	# The first time an AI is there, its conversation opens, so the chat is not empty.
	if not _has_default_conversation:
		_has_default_conversation = true
		_chat_view.select_conversation(shown_ids[0], false)
	var selected_id: int = _chat_view.get_conversation_id()
	var row: HBoxContainer = null
	for rank in shown_ids.size():
		if rank % 2 == 0:
			row = HBoxContainer.new()
			row.add_theme_constant_override("separation", int(2 * _editor_scale))
			_ai_strip.add_child(row)
		row.add_child(_build_strip_chip(rank + 1, shown_ids[rank], selected_id))
	_ai_strip.add_child(_build_everyone_chip(selected_id))


func _build_strip_chip(rank: int, connection_id: int, selected_id: int) -> Control:
	var ai_name := String(_session.connections[connection_id]["name"])
	var chip := _make_strip_chip(connection_id == selected_id, "Chat with %s." % ai_name, func() -> void: _chat_view.select_conversation(connection_id))
	var row: HBoxContainer = chip.get_child(0)
	row.add_child(_make_small_label(str(rank)))
	var name_label := Label.new()
	name_label.text = ai_name
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	row.add_child(name_label)
	var state := _get_ai_state(connection_id)
	var is_compact := _ai_strip.size.x < COMPACT_STRIP_WIDTH * _editor_scale
	chip.tooltip_text += " %s." % state["badge_text"]
	if is_compact:
		row.add_child(_make_status_dot(state["badge_color"]))
	else:
		row.add_child(_make_status_badge(state["badge_text"], state["badge_color"]))
	var unread_count: int = _chat_view.get_unread_count_for(connection_id)
	if unread_count > 0:
		row.add_child(_make_unread_label(unread_count))
	var age_text := _describe_age(float(Dictionary(state["latest_entry"]).get("unix_time", 0.0)))
	if age_text != "":
		if is_compact:
			chip.tooltip_text += " Last change: %s." % age_text
		else:
			row.add_child(_make_small_label(age_text))
	return chip


func _build_everyone_chip(selected_id: int) -> Control:
	var chip := _make_strip_chip(selected_id == WingmanSession.EVERYONE, "One message to all AIs. What the AIs tell each other shows up here too.", func() -> void: _chat_view.select_conversation(WingmanSession.EVERYONE))
	var row: HBoxContainer = chip.get_child(0)
	var title := Label.new()
	title.text = "Everyone"
	title.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	row.add_child(title)
	var hint := _make_small_label("write to all AIs at once")
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(hint)
	var unread_count: int = _chat_view.get_unread_count_for(WingmanSession.EVERYONE)
	if unread_count > 0:
		row.add_child(_make_unread_label(unread_count))
	return chip


## One clickable line of the strip. The caller fills the row inside it.
func _make_strip_chip(is_selected: bool, tooltip: String, on_pressed: Callable) -> PanelContainer:
	var chip := PanelContainer.new()
	chip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chip.tooltip_text = tooltip
	chip.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var chip_box := _make_box(_card_color() if is_selected else _card_color().lerp(_color("base_color"), 0.5), 0, 6)
	chip_box.content_margin_top = 3 * _editor_scale
	chip_box.content_margin_bottom = 3 * _editor_scale
	chip_box.border_width_bottom = int(maxf(2.0, 2 * _editor_scale))
	chip_box.border_color = _color("accent_color") if is_selected else Color(0, 0, 0, 0)
	chip.add_theme_stylebox_override("panel", chip_box)
	chip.gui_input.connect(func(event: InputEvent) -> void:
		var click := event as InputEventMouseButton
		if click != null and click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
			on_pressed.call()
	)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(6 * _editor_scale))
	chip.add_child(row)
	return chip


func _make_status_badge(text: String, color: Color) -> PanelContainer:
	var badge := PanelContainer.new()
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	badge.add_theme_stylebox_override("panel", _make_badge_box(color))
	var badge_label := Label.new()
	badge_label.text = text
	badge_label.add_theme_font_size_override("font_size", _badge_font_size())
	badge_label.add_theme_color_override("font_color", color)
	badge.add_child(badge_label)
	return badge


func _make_status_dot(color: Color) -> Control:
	var dot := ColorRect.new()
	dot.color = color
	dot.custom_minimum_size = Vector2(8, 8) * _editor_scale
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return dot


func _make_unread_label(unread_count: int) -> Label:
	var unread_label := Label.new()
	unread_label.text = str(unread_count)
	unread_label.tooltip_text = "%d new" % unread_count
	unread_label.add_theme_color_override("font_color", _color("accent_color"))
	return unread_label


func _make_badge_box(color: Color) -> StyleBoxFlat:
	var badge_box := _make_box(Color(color, 0.16), 4, 0)
	badge_box.content_margin_left = 6 * _editor_scale
	badge_box.content_margin_right = 6 * _editor_scale
	badge_box.content_margin_top = 1 * _editor_scale
	badge_box.content_margin_bottom = 1 * _editor_scale
	return badge_box


func _badge_font_size() -> int:
	return int(_theme.get_font_size("main_size", "EditorFonts") * 0.85)


## The AI connections, the one with the newest change first. AIs that have not changed
## anything yet come after, the most recently connected first.
func _get_ranked_connection_ids() -> Array:
	var latest_entry_ids := {}
	for entry: Dictionary in _session.activity:
		latest_entry_ids[int(entry["connection_id"])] = int(entry["id"])
	var ranked_ids: Array = _session.connections.keys()
	ranked_ids.sort_custom(func(first_id: int, second_id: int) -> bool:
		var first_latest: int = latest_entry_ids.get(first_id, -1)
		var second_latest: int = latest_entry_ids.get(second_id, -1)
		if first_latest != second_latest:
			return first_latest > second_latest
		return first_id > second_id
	)
	return ranked_ids


## "now", "4 min" or "2 h" since the time given; empty when it is not known.
static func _describe_age(unix_time: float) -> String:
	if unix_time <= 0.0:
		return ""
	var seconds_ago := Time.get_unix_time_from_system() - unix_time
	if seconds_ago < 60.0:
		return "now"
	if seconds_ago < 3600.0:
		return "%d min" % floori(seconds_ago / 60.0)
	return "%d h" % floori(seconds_ago / 3600.0)


## The editor's own tab look makes the open tab the same grey as the panel, so it looks
## like the closed one. Here the open tab gets an accent line and bright text, and the
## other tab stays flat and dim.
func _style_tab_bar() -> void:
	var tab_padding := 10.0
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

	var footer := HBoxContainer.new()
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


## One card per connected AI. Rebuilt only when AIs connect, leave or change mode, so an
## open mode menu is not closed while the AI works.
func _rebuild_ai_cards() -> void:
	for child in _ai_card_list.get_children():
		if child != _no_ai_hint:
			child.queue_free()
	_card_parts.clear()
	var connection_ids: Array = _session.connections.keys()
	connection_ids.sort()
	_no_ai_hint.visible = connection_ids.is_empty()
	for connection_id: int in connection_ids:
		_ai_card_list.add_child(_build_ai_card(connection_id, _session.connections[connection_id]))
	_refresh_ai_card_status()
	_refresh_version_banner()


func _build_ai_card(connection_id: int, connection: Dictionary) -> Control:
	var card := PanelContainer.new()
	var card_box := _make_box(_card_color(), 6, 8)
	card_box.set_border_width_all(1)
	card_box.border_color = Color(_color("font_color"), 0.08)
	card.add_theme_stylebox_override("panel", card_box)
	card.tooltip_text = "Click to chat with %s." % connection["name"]
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	card.gui_input.connect(func(event: InputEvent) -> void:
		var click := event as InputEventMouseButton
		if click != null and click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
			open_chat_with(connection_id)
	)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", int(3 * _editor_scale))
	card.add_child(rows)

	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", int(8 * _editor_scale))
	rows.add_child(name_row)
	name_row.add_child(_build_name_field(connection_id, connection))
	var mode_button := _make_mode_button()
	mode_button.select(WingmanSession.MODES.find(connection["mode"]))
	mode_button.tooltip_text = "What %s may do in this editor. %s keeps this choice in this project.\n\n%s" % [connection["name"], WingmanSession.get_app_display_name(connection["ai_client"]), MODE_TOOLTIP]
	mode_button.item_selected.connect(func(index: int) -> void: _session.set_connection_mode(connection_id, WingmanSession.MODES[index]))
	name_row.add_child(mode_button)
	var images_box := CheckBox.new()
	images_box.text = "Images"
	images_box.button_pressed = bool(connection["send_images"])
	images_box.tooltip_text = "Send screenshots and pictures from the chat to %s. Turn this off when its model cannot see pictures; it then reads the scene as text. %s keeps this choice in this project." % [connection["name"], WingmanSession.get_app_display_name(connection["ai_client"])]
	images_box.toggled.connect(func(is_on: bool) -> void: _session.set_connection_send_images(connection_id, is_on))

	var details_row := HBoxContainer.new()
	rows.add_child(details_row)
	var details_label := _make_small_label("")
	details_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	details_row.add_child(details_label)
	details_row.add_child(images_box)

	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", int(6 * _editor_scale))
	rows.add_child(status_row)
	var status_badge := PanelContainer.new()
	status_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	status_row.add_child(status_badge)
	var badge_label := Label.new()
	var badge_font_size := int(_theme.get_font_size("main_size", "EditorFonts") * 0.85)
	badge_label.add_theme_font_size_override("font_size", badge_font_size)
	badge_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# As wide as the longest badge text, so the text after it does not move when the
	# status changes.
	var badge_font: Font = _theme.get_font("main", "EditorFonts")
	var widest_badge := 0.0
	for badge_text: String in ["Ready", "Working", "Needs you", "Listening"]:
		widest_badge = maxf(widest_badge, badge_font.get_string_size(badge_text, HORIZONTAL_ALIGNMENT_LEFT, -1, badge_font_size).x)
	badge_label.custom_minimum_size.x = ceilf(widest_badge)
	status_badge.add_child(badge_label)
	var status_label := _make_small_label("")
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_row.add_child(status_label)

	var effective_mode := WingmanSession.stricter_mode(connection["server_mode"], connection["mode"])
	if effective_mode != connection["mode"]:
		var limit_label := _make_small_label("Limited to %s by its own --mode setting." % String(WingmanSession.MODE_LABELS[effective_mode]).to_lower())
		limit_label.add_theme_color_override("font_color", _color("warning_color"))
		rows.add_child(limit_label)

	# Shown while this AI waits for the person: answer right here, or open the dialog
	# with every detail of the change.
	var approval_row := HBoxContainer.new()
	approval_row.add_theme_constant_override("separation", int(6 * _editor_scale))
	approval_row.visible = false
	rows.add_child(approval_row)
	for approval_button_text: String in ["Allow", "Deny", "Details"]:
		var approval_button := Button.new()
		approval_button.text = approval_button_text
		approval_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		match approval_button_text:
			"Allow":
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_ALLOW))
			"Deny":
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_DENY))
			"Details":
				approval_button.tooltip_text = "Show the approval dialog with every argument of this change."
				approval_button.pressed.connect(func() -> void: ConfirmationPrompt.bring_open_dialog_to_front())
		approval_row.add_child(approval_button)

	# Tools the person allowed for the rest of the session ("Allow ... for this session"
	# in the approval dialog). One line however many there are; the names are in the
	# tooltip.
	var allowed_tools: Array = connection["tools_allowed"].keys()
	if not allowed_tools.is_empty():
		var approvals_row := HBoxContainer.new()
		rows.add_child(approvals_row)
		var approvals_label := _make_small_label("%d %s allowed without asking" % [allowed_tools.size(), "tool" if allowed_tools.size() == 1 else "tools"])
		approvals_label.tooltip_text = "Allowed for this session without asking:
%s" % "
".join(PackedStringArray(allowed_tools))
		approvals_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		approvals_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		approvals_row.add_child(approvals_label)
		var ask_again_button := Button.new()
		ask_again_button.text = "Ask again"
		ask_again_button.flat = true
		ask_again_button.tooltip_text = "Forget these permissions: Godot asks before every change again."
		ask_again_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		ask_again_button.pressed.connect(func() -> void: _session.forget_session_approvals(connection_id))
		approvals_row.add_child(ask_again_button)

	_card_parts[connection_id] = {"details": details_label, "badge": status_badge, "badge_label": badge_label, "status": status_label, "approval": approval_row}
	return card


## The name looks like a title and becomes a text field when clicked, so the person can
## call each AI after the model it uses.
func _build_name_field(connection_id: int, connection: Dictionary) -> LineEdit:
	var name_field := LineEdit.new()
	name_field.text = connection["name"]
	name_field.flat = true
	name_field.max_length = 40
	name_field.select_all_on_focus = true
	name_field.tooltip_text = "%s. Click to rename, for example after the model this AI uses.
The other AIs see this name too." % WingmanSession.get_app_display_name(connection["ai_client"])
	# A long name must not make the whole dock wider.
	name_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_field.custom_minimum_size.x = 60 * _editor_scale
	name_field.add_theme_font_override("font", _theme.get_font("bold", "EditorFonts"))
	var save_name := func() -> void:
		if name_field.text.strip_edges().is_empty():
			name_field.text = connection["name"]
		else:
			_session.rename_connection(connection_id, name_field.text)
	name_field.text_submitted.connect(func(_text: String) -> void: name_field.release_focus())
	name_field.focus_exited.connect(save_name)
	return name_field


# --- Refreshing -----------------------------------------------------------------------

func _refresh_default_mode() -> void:
	for mode_index in WingmanSession.MODES.size():
		_default_mode_menu.set_item_checked(mode_index + 1, WingmanSession.MODES[mode_index] == _session.default_mode)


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


## What one AI is doing: the text and color of its badge (Ready, Working, Needs you,
## Listening), its newest entry in the activity list and how many changes it has made.
func _get_ai_state(connection_id: int) -> Dictionary:
	var latest_entry := {}
	var change_count := 0
	for entry: Dictionary in _session.activity:
		if int(entry["connection_id"]) != connection_id:
			continue
		latest_entry = entry
		if entry["status"] == WingmanSession.STATUS_DONE:
			change_count += 1
	var status := String(latest_entry.get("status", ""))
	var badge_text := "Ready"
	var badge_color := _color("success_color")
	if _session.listening.has(connection_id):
		badge_text = "Listening"
	elif status == WingmanSession.STATUS_RUNNING:
		badge_text = "Working"
		badge_color = _color("accent_color")
	elif status == WingmanSession.STATUS_WAITING:
		badge_text = "Needs you"
		badge_color = _color("warning_color")
	return {"latest_entry": latest_entry, "change_count": change_count, "status": status, "badge_text": badge_text, "badge_color": badge_color}


## The lower lines of every card: app, connection time and changes, then a colored
## badge (Ready, Working, Needs you) with the AI's current or last step.
func _refresh_ai_card_status() -> void:
	for connection_id: int in _card_parts:
		var parts: Dictionary = _card_parts[connection_id]
		var state := _get_ai_state(connection_id)
		var latest_entry: Dictionary = state["latest_entry"]
		var change_count: int = state["change_count"]
		var connection: Dictionary = _session.connections.get(connection_id, {})
		var details_label: Label = parts["details"]
		details_label.text = "%s  ·  since %s  ·  %d %s" % [
			WingmanSession.get_app_display_name(String(connection.get("ai_client", ""))),
			connection.get("connected_time", ""),
			change_count, "change" if change_count == 1 else "changes"]
		var status: String = state["status"]
		var badge_color: Color = state["badge_color"]
		var status_text := "Nothing done yet" if latest_entry.is_empty() else "Last: %s" % latest_entry["title"]
		if _session.listening.has(connection_id):
			status_text = "Waiting for your message in the chat"
		elif status == WingmanSession.STATUS_RUNNING or status == WingmanSession.STATUS_WAITING:
			status_text = latest_entry["title"]
		var badge: PanelContainer = parts["badge"]
		badge.add_theme_stylebox_override("panel", _make_badge_box(badge_color))
		var badge_label: Label = parts["badge_label"]
		badge_label.text = state["badge_text"]
		badge_label.add_theme_color_override("font_color", badge_color)
		var approval_row: HBoxContainer = parts["approval"]
		var is_dialog_open_for_it: bool = status == WingmanSession.STATUS_WAITING and int(latest_entry["id"]) == _session.open_approval_entry_id
		approval_row.visible = is_dialog_open_for_it
		if status == WingmanSession.STATUS_WAITING and not is_dialog_open_for_it:
			status_text = "In line for approval: %s" % latest_entry["title"]
		var status_label: Label = parts["status"]
		status_label.text = status_text
		status_label.tooltip_text = status_text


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
	_refresh_ai_card_status()


func _show_tab(tab_index: int) -> void:
	_chat_page.visible = tab_index == TAB_CHAT
	_changes_view.visible = tab_index == TAB_CHANGES
	_connections_view.visible = tab_index == TAB_CONNECTIONS


## Shows the Chat tab with the conversation with one AI.
func open_chat_with(connection_id: int) -> void:
	_tab_bar.current_tab = TAB_CHAT
	_show_tab(TAB_CHAT)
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

func _make_mode_button() -> OptionButton:
	var mode_button := OptionButton.new()
	for mode: String in WingmanSession.MODES:
		mode_button.add_item(WingmanSession.MODE_LABELS[mode])
	mode_button.fit_to_longest_item = true
	return mode_button


func _make_small_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.add_theme_color_override("font_color", _dim_text_color())
	return label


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


func _is_dark_theme() -> bool:
	return _color("base_color").get_luminance() < 0.5


func _card_color() -> Color:
	return _color("base_color").lerp(_color("font_color"), 0.06)


func _dim_text_color() -> Color:
	return Color(_color("font_color"), 0.6)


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
