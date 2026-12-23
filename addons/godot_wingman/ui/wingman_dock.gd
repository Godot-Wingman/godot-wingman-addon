@tool
extends VBoxContainer
## The "Godot Wingman" panel: a tab in the right dock, next to the Inspector.
##
## Three tabs and a gear:
## - My apps: the person's own AI apps. The app they talk to (ui/app_picker.gd), the conversation
##   (ui/chat_view.gd), and the question of an app that waits for a yes.
## - Wingman AI: the AI built into the panel.
## - Checkpoints: the saved states of the project and what the AIs changed, by date
##   (ui/checkpoint_list.gd).
## The gear opens the settings window (ui/settings_window.gd).

const AiAppsDialog := preload("ai_apps_dialog.gd")
const ConfirmationPrompt := preload("confirmation_prompt.gd")
const AppPicker := preload("app_picker.gd")
const ChatView := preload("chat_view.gd")
const CheckpointList := preload("checkpoint_list.gd")
const PanelStyle := preload("panel_style.gd")
const SettingsWindow := preload("settings_window.gd")
const VersionNotice := preload("version_notice.gd")
const WingmanAiView := preload("wingman_ai_view.gd")
const WingmanAi := preload("../session/wingman_ai.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const TAB_MY_APPS := 0
const TAB_WINGMAN_AI := 1
const TAB_CHECKPOINTS := 2
const TAB_NAMES: Array[String] = ["My apps", "Wingman AI", "Checkpoints"]
## The dock is never narrower than this, before the editor scale.
const MINIMUM_WIDTH := 240
const PROGRAM_CHECK_SECONDS := 2.0

var _session: RefCounted
var _addon_version: String
var _editor_scale: float
var _theme: Theme

var _version_banner: PanelContainer
var _version_label: Label
var _update_program_button: Button
## Runs after the person started an update, to notice when it is done.
var _program_check_timer: Timer
var _tab_buttons: Array[Button] = []
var _settings_window: SettingsWindow
var _apps_page: VBoxContainer
var _app_picker: AppPicker
var _is_apps_refresh_queued := false
var _has_default_conversation := false
var _empty_state: VBoxContainer
var _empty_mode_button: OptionButton
var _approval_card: PanelContainer
var _approval_title: Label
var _approval_detail: Label
var _chat_view: VBoxContainer
var _wingman_ai: WingmanAi
var _wingman_page: WingmanAiView
var _checkpoint_list: CheckpointList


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
	_checkpoint_list = CheckpointList.new(_session)
	add_child(_checkpoint_list)
	_settings_window = SettingsWindow.new(_session, _wingman_ai, addon_version)
	_settings_window.visible = false
	add_child(_settings_window)
	_session.activity_changed.connect(_queue_apps_refresh)
	_session.connections_changed.connect(_on_connections_changed)
	_session.messages_changed.connect(_queue_apps_refresh)
	_session.settings_changed.connect(_refresh_default_mode)
	_session.listening_changed.connect(_queue_apps_refresh)
	_refresh_default_mode()
	_refresh_version_banner()
	_refresh_apps_page()
	open_tab(TAB_MY_APPS)


## Ends the programs Wingman AI started.
func shut_down() -> void:
	_wingman_ai.shut_down()


func _on_connections_changed() -> void:
	_queue_apps_refresh()
	_refresh_version_banner()


# --- Building -------------------------------------------------------------------------

func _build_version_banner() -> void:
	_version_banner = PanelContainer.new()
	_version_banner.add_theme_stylebox_override("panel", _make_box(_color("warning_color").darkened(0.6), 0, 6))
	_version_label = Label.new()
	_version_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_version_label.add_theme_color_override("font_color", _color("warning_color"))
	var banner_rows := VBoxContainer.new()
	_version_banner.add_child(banner_rows)
	banner_rows.add_child(_version_label)
	_update_program_button = Button.new()
	_update_program_button.text = "Update the program" if AiAppsDialog.can_run_installer() else "Copy the update command"
	_update_program_button.pressed.connect(_update_program)
	banner_rows.add_child(_update_program_button)
	_program_check_timer = Timer.new()
	_program_check_timer.wait_time = PROGRAM_CHECK_SECONDS
	_program_check_timer.timeout.connect(_refresh_version_banner)
	add_child(_program_check_timer)
	_version_banner.visible = false
	add_child(_version_banner)


## The tabs and the gear on one line. Not a TabBar: it cannot show the open tab in bold.
func _build_tab_row() -> void:
	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", int(3 * _editor_scale))
	add_child(tab_row)
	for tab_index in TAB_NAMES.size():
		var tab_button := Button.new()
		tab_button.text = TAB_NAMES[tab_index]
		tab_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		# Small, so that the three tabs and the gear fit a narrow dock.
		tab_button.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
		for state: String in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
			var box := StyleBoxEmpty.new()
			box.set_content_margin_all(0)
			box.content_margin_top = 4 * _editor_scale
			box.content_margin_bottom = 4 * _editor_scale
			tab_button.add_theme_stylebox_override(state, box)
		tab_button.pressed.connect(open_tab.bind(tab_index))
		tab_row.add_child(tab_button)
		_tab_buttons.append(tab_button)
		# The tabs move apart as far as the dock has room.
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tab_row.add_child(spacer)
	var settings_button := Button.new()
	settings_button.name = "SettingsButton"
	settings_button.icon = _icon(PanelStyle.SETTINGS_ICON)
	settings_button.flat = true
	settings_button.tooltip_text = "Settings"
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		var box := StyleBoxEmpty.new()
		box.set_content_margin_all(0)
		settings_button.add_theme_stylebox_override(state, box)
	settings_button.pressed.connect(func() -> void: _settings_window.open())
	tab_row.add_child(settings_button)


## The app the person talks to, then the question that waits for an answer, then the
## conversation. With no app connected and nothing said yet, only how to connect one.
func _build_apps_page() -> Control:
	_apps_page = VBoxContainer.new()
	_apps_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_apps_page.add_theme_constant_override("separation", int(4 * _editor_scale))
	_app_picker = AppPicker.new(_session)
	_app_picker.connect_pressed.connect(func() -> void: _settings_window.open_ai_apps_dialog())
	_apps_page.add_child(_app_picker)
	_apps_page.add_child(_build_empty_state())
	_apps_page.add_child(_build_approval_card())
	_chat_view = ChatView.new(_session)
	_chat_view.unread_count_changed.connect(func(_unread_count: int) -> void: _queue_apps_refresh())
	_chat_view.conversation_changed.connect(func(_conversation_id: int) -> void: _queue_apps_refresh())
	_app_picker.conversation_picked.connect(_chat_view.select_conversation)
	_apps_page.add_child(_chat_view)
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


# --- Refreshing -----------------------------------------------------------------------

func _queue_apps_refresh() -> void:
	if not _is_apps_refresh_queued:
		_is_apps_refresh_queued = true
		_refresh_apps_page.call_deferred()


func _refresh_apps_page() -> void:
	_is_apps_refresh_queued = false
	var unread_count: int = _chat_view.get_unread_count()
	# Only a dot: a number does not fit a narrow dock. The list of apps has the numbers.
	_tab_buttons[TAB_MY_APPS].text = TAB_NAMES[TAB_MY_APPS] + (" •" if unread_count > 0 else "")
	_tab_buttons[TAB_MY_APPS].tooltip_text = "" if unread_count <= 0 else "%d new answer%s" % [unread_count, "" if unread_count == 1 else "s"]
	_refresh_approval_card()
	var connection_ids: Array = _session.get_app_connection_ids()
	var has_history: bool = _session.messages.any(func(message: Dictionary) -> bool: return not message["is_event"])
	var is_empty := connection_ids.is_empty() and not has_history
	_empty_state.visible = is_empty
	_app_picker.visible = not is_empty
	_chat_view.visible = not is_empty
	if is_empty:
		return
	# The first time an app is there, its conversation opens, so the chat is not empty.
	if not _has_default_conversation and not connection_ids.is_empty():
		_has_default_conversation = true
		_chat_view.select_conversation(connection_ids[0], false)
	var unread_counts := {}
	for conversation_id: int in connection_ids + [WingmanSession.EVERYONE]:
		unread_counts[conversation_id] = _chat_view.get_unread_count_for(conversation_id)
	_app_picker.refresh(_chat_view.get_conversation_id(), unread_counts)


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


func _refresh_default_mode() -> void:
	_empty_mode_button.select(WingmanSession.MODES.find(_session.default_mode))


func _refresh_version_banner() -> void:
	var running_versions := PackedStringArray()
	for connection: Dictionary in _session.connections.values():
		running_versions.append(String(connection["server_version"]))
	var installed_version := String(AiAppsDialog.read_installation().get("version", ""))
	var notice := VersionNotice.describe(_addon_version, installed_version, running_versions)
	_version_banner.visible = notice["text"] != ""
	_version_label.text = notice["text"]
	_update_program_button.visible = notice["is_program_old"]
	if not notice["is_program_old"]:
		_program_check_timer.stop()


## Runs the installer, which also updates, and looks until the new version is there.
func _update_program() -> void:
	if AiAppsDialog.can_run_installer():
		AiAppsDialog.run_installer_in_terminal()
	else:
		DisplayServer.clipboard_set(AiAppsDialog.get_install_command())
		_update_program_button.text = "Copied. Paste it in a terminal"
	_program_check_timer.start()


func open_tab(tab_index: int) -> void:
	_apps_page.visible = tab_index == TAB_MY_APPS
	_wingman_page.visible = tab_index == TAB_WINGMAN_AI
	_checkpoint_list.visible = tab_index == TAB_CHECKPOINTS
	for index in _tab_buttons.size():
		var is_open := index == tab_index
		_tab_buttons[index].add_theme_font_override("font", _theme.get_font("bold" if is_open else "main", "EditorFonts"))
		_tab_buttons[index].add_theme_color_override("font_color", _color("font_color") if is_open else _dim_text_color())


## Shows the My apps tab with the conversation with one AI app.
func open_chat_with(connection_id: int) -> void:
	open_tab(TAB_MY_APPS)
	_chat_view.select_conversation(connection_id)


# --- Look -----------------------------------------------------------------------------

func _make_box(background: Color, corner_radius: int, padding: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = background
	box.set_corner_radius_all(int(corner_radius * _editor_scale) if corner_radius < 99 else 99)
	box.set_content_margin_all(padding * _editor_scale)
	box.anti_aliasing = true
	return box


func _color(color_name: String) -> Color:
	return _theme.get_color(color_name, "Editor")


func _dim_text_color() -> Color:
	return PanelStyle.dim_text_color()


func _icon(icon_name: String) -> Texture2D:
	return _theme.get_icon(icon_name, "EditorIcons")
