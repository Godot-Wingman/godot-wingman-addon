@tool
extends AcceptDialog
## The "Godot Wingman settings" window behind the gear of the panel: the person's AI apps
## (name, mode, pictures), Wingman AI (model, own API key), and privacy. What is used all day stays in the panel; what is
## set once is here.

const AiAppsDialog := preload("ai_apps_dialog.gd")
const PanelStyle := preload("panel_style.gd")
const TelemetryConsent := preload("telemetry_consent.gd")
const WingmanSession := preload("../session/wingman_session.gd")
const WingmanAi := preload("../session/wingman_ai.gd")

const TELEMETRY_TEXT := "Version, system, Godot version, AI app, and how often each tool ran, failed or was refused. Never your project, files, prompts or IP address."
const ERROR_REASONS_TEXT := "The kind of error, as a fixed code like TEXT_NOT_FOUND. Never the text of the error: it could hold names from your project."
const TELEMETRY_OFF_BY_ENVIRONMENT_TEXT := "Switched off on this computer by the environment variable GODOT_WINGMAN_NO_TELEMETRY or DO_NOT_TRACK. Nothing is sent."
const TELEMETRY_PAGE := "https://github.com/Godot-Wingman/godot-wingman/blob/main/docs/TELEMETRY.md"
const PAGE_AI_APPS := 0
const PAGE_WINGMAN_AI := 1
const PAGE_PRIVACY := 2
const MODEL_PRIVACY_PAGE := "https://opencode.ai/docs/zen/"

var _session: RefCounted
var _ai: WingmanAi
var _model_button: OptionButton
var _model_note: Label
var _key_provider_button: OptionButton
var _key_field: LineEdit
var _key_note: Label
var _remove_key_link: LinkButton
var _page_list: VBoxContainer
var _page_holder: VBoxContainer
var _pages: Array[Control] = []
var _page_buttons: Array[Button] = []
var _page_group := ButtonGroup.new()
var _ai_card_list: VBoxContainer
var _no_ai_hint: Label
var _default_mode_button: OptionButton
var _telemetry_box: CheckBox
var _telemetry_hint: Label
var _error_reasons_box: CheckBox
## connection id -> the card's status dot, to update it without rebuilding the card.
var _status_dots: Dictionary = {}


func _init(session: RefCounted, ai: WingmanAi, addon_version: String) -> void:
	_session = session
	_ai = ai
	title = "Godot Wingman settings"
	ok_button_text = "Close"
	# Not exclusive: the approval dialog must be able to open while this window is up.
	exclusive = false
	min_size = Vector2i(PanelStyle.scaled(660), PanelStyle.scaled(380))

	var body := HBoxContainer.new()
	body.add_theme_constant_override("separation", PanelStyle.scaled(12))
	add_child(body)
	var side := VBoxContainer.new()
	side.custom_minimum_size.x = PanelStyle.scaled(130)
	body.add_child(side)
	_page_list = VBoxContainer.new()
	_page_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	side.add_child(_page_list)
	var version_label := PanelStyle.make_small_label("Godot Wingman %s" % addon_version)
	version_label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	side.add_child(version_label)
	body.add_child(VSeparator.new())
	_page_holder = VBoxContainer.new()
	_page_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_child(_page_holder)

	add_page("AI apps", _build_apps_page())
	add_page("Wingman AI", _build_wingman_page())
	add_page("Privacy", _build_privacy_page())
	show_page(PAGE_AI_APPS)

	_session.connections_changed.connect(_rebuild_ai_cards)
	_session.activity_changed.connect(_refresh_status_dots)
	_session.listening_changed.connect(_refresh_status_dots)
	_session.settings_changed.connect(_refresh_default_mode)
	_ai.state_changed.connect(_refresh_wingman)
	about_to_popup.connect(_refresh_privacy)
	_rebuild_ai_cards()
	_refresh_default_mode()
	_refresh_wingman()
	_refresh_privacy()


func open(page_index: int = PAGE_AI_APPS) -> void:
	show_page(page_index)
	popup_centered(min_size)


func add_page(page_name: String, page: Control) -> void:
	var page_index := _pages.size()
	var page_button := Button.new()
	page_button.text = page_name
	page_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	page_button.flat = false
	page_button.toggle_mode = true
	page_button.button_group = _page_group
	page_button.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	var selected_box := PanelStyle.make_box(Color(PanelStyle.color("accent_color"), 0.18), 4, 6)
	page_button.add_theme_stylebox_override("pressed", selected_box)
	page_button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	page_button.pressed.connect(show_page.bind(page_index))
	_page_list.add_child(page_button)
	_page_buttons.append(page_button)
	# Scrolls, so that no page can make the window taller: wrapping text reports a huge height
	# before it knows how wide it will be, and the window grew to fit that.
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	page.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(page)
	_page_holder.add_child(scroll)
	_pages.append(scroll)


func show_page(page_index: int) -> void:
	for index in _pages.size():
		_pages[index].visible = index == page_index
		_page_buttons[index].set_pressed_no_signal(index == page_index)
	if page_index == PAGE_WINGMAN_AI:
		_refresh_wingman()


# --- AI apps --------------------------------------------------------------------------

func _build_apps_page() -> Control:
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", PanelStyle.scaled(8))
	var title_row := HBoxContainer.new()
	page.add_child(title_row)
	var title_label := PanelStyle.make_bold_label("Connected apps")
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_row.add_child(title_label)
	var connect_button := Button.new()
	connect_button.text = "Connect AI apps"
	connect_button.tooltip_text = "Add Godot Wingman to Claude, Codex, Cursor, Windsurf, Antigravity, Kimi Code, Qwen Code, Grok Build, Hermes Agent or VS Code."
	PanelStyle.make_primary(connect_button)
	connect_button.pressed.connect(open_ai_apps_dialog)
	title_row.add_child(connect_button)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	page.add_child(scroll)
	_ai_card_list = VBoxContainer.new()
	_ai_card_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ai_card_list.add_theme_constant_override("separation", PanelStyle.scaled(6))
	scroll.add_child(_ai_card_list)
	_no_ai_hint = PanelStyle.make_hint("No AI app is connected. Start your AI app and ask it to use Godot. Not set up yet? Click Connect AI apps.")
	_ai_card_list.add_child(_no_ai_hint)

	var default_row := HBoxContainer.new()
	default_row.add_theme_constant_override("separation", PanelStyle.scaled(8))
	page.add_child(default_row)
	var default_label := Label.new()
	default_label.text = "New apps start with"
	default_row.add_child(default_label)
	_default_mode_button = make_mode_button()
	_default_mode_button.tooltip_text = "The mode of AI apps that connect to this project for the first time.\n\n%s" % WingmanSession.MODE_TOOLTIP
	_default_mode_button.item_selected.connect(func(index: int) -> void: _session.set_default_mode(WingmanSession.MODES[index]))
	default_row.add_child(_default_mode_button)
	return page


func open_ai_apps_dialog() -> void:
	var ai_apps_dialog := AiAppsDialog.new()
	# A child of this window while it is open, so the two windows stay in order.
	if visible:
		add_child(ai_apps_dialog)
	else:
		EditorInterface.get_base_control().add_child(ai_apps_dialog)
	ai_apps_dialog.open()


static func make_mode_button() -> OptionButton:
	var mode_button := OptionButton.new()
	for mode: String in WingmanSession.MODES:
		mode_button.add_item(WingmanSession.MODE_LABELS[mode])
	mode_button.fit_to_longest_item = true
	return mode_button


## One card per connected AI app. Rebuilt only when apps connect, leave or change, so an
## open mode menu is not closed while the AI works.
func _rebuild_ai_cards() -> void:
	for child in _ai_card_list.get_children():
		if child != _no_ai_hint:
			child.queue_free()
	_status_dots.clear()
	var connection_ids: Array = _session.get_app_connection_ids()
	_no_ai_hint.visible = connection_ids.is_empty()
	for connection_id: int in connection_ids:
		_ai_card_list.add_child(_build_ai_card(connection_id, _session.connections[connection_id]))
	_refresh_status_dots()


func _build_ai_card(connection_id: int, connection: Dictionary) -> Control:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", PanelStyle.make_card_box(Color(PanelStyle.color("font_color"), 0.1)))
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", PanelStyle.scaled(3))
	card.add_child(rows)
	var app_name := WingmanSession.get_app_display_name(connection["ai_client"])

	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", PanelStyle.scaled(8))
	rows.add_child(name_row)
	var status_dot := PanelStyle.make_dot(PanelStyle.color("success_color"))
	name_row.add_child(status_dot)
	_status_dots[connection_id] = status_dot
	name_row.add_child(_build_name_field(connection_id, connection))
	var since_label := PanelStyle.make_small_label("since %s" % connection["connected_time"])
	since_label.clip_text = false
	since_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	since_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_row.add_child(since_label)
	var mode_button := make_mode_button()
	mode_button.select(WingmanSession.MODES.find(connection["mode"]))
	mode_button.tooltip_text = "What %s may do in this editor. %s keeps this choice in this project.\n\n%s" % [connection["name"], app_name, WingmanSession.MODE_TOOLTIP]
	mode_button.item_selected.connect(func(index: int) -> void: _session.set_connection_mode(connection_id, WingmanSession.MODES[index]))
	name_row.add_child(mode_button)
	var images_box := CheckBox.new()
	images_box.text = "Images"
	images_box.button_pressed = bool(connection["send_images"])
	images_box.tooltip_text = "Send screenshots and pictures from the chat to %s. Turn this off when its model cannot see pictures; it then reads the scene as text. %s keeps this choice in this project." % [connection["name"], app_name]
	images_box.toggled.connect(func(is_on: bool) -> void: _session.set_connection_send_images(connection_id, is_on))
	name_row.add_child(images_box)

	var effective_mode := WingmanSession.stricter_mode(connection["server_mode"], connection["mode"])
	if effective_mode != connection["mode"]:
		var limit_label := PanelStyle.make_small_label("Limited to %s by its own --mode setting." % String(WingmanSession.MODE_LABELS[effective_mode]).to_lower())
		limit_label.add_theme_color_override("font_color", PanelStyle.color("warning_color"))
		rows.add_child(limit_label)

	# Tools the person allowed for the rest of the session ("Allow ... for this session" in
	# the approval dialog). One line however many there are; the names are in the tooltip.
	var allowed_tools: Array = connection["tools_allowed"].keys()
	if not allowed_tools.is_empty():
		var approvals_row := HBoxContainer.new()
		approvals_row.add_theme_constant_override("separation", PanelStyle.scaled(8))
		rows.add_child(approvals_row)
		var approvals_label := PanelStyle.make_small_label("%d %s allowed without asking" % [allowed_tools.size(), "tool" if allowed_tools.size() == 1 else "tools"])
		approvals_label.clip_text = false
		approvals_label.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
		approvals_label.tooltip_text = "Allowed for this session without asking:\n%s" % "\n".join(PackedStringArray(allowed_tools))
		approvals_row.add_child(approvals_label)
		var ask_again_link := PanelStyle.make_link("Ask again", func() -> void: _session.forget_session_approvals(connection_id))
		ask_again_link.tooltip_text = "Forget these permissions: Godot asks before every change again."
		approvals_row.add_child(ask_again_link)
	return card


## The name looks like a title and becomes a text field when clicked, so the person can
## call each AI after the model it uses.
func _build_name_field(connection_id: int, connection: Dictionary) -> LineEdit:
	var name_field := LineEdit.new()
	name_field.text = connection["name"]
	name_field.max_length = 40
	name_field.select_all_on_focus = true
	name_field.tooltip_text = "%s. Click to rename, for example after the model this AI uses.\nThe other AIs see this name too." % WingmanSession.get_app_display_name(connection["ai_client"])
	name_field.custom_minimum_size.x = PanelStyle.scaled(140)
	name_field.add_theme_font_override("font", PanelStyle.font("bold"))
	var save_name := func() -> void:
		if name_field.text.strip_edges().is_empty():
			name_field.text = connection["name"]
		else:
			_session.rename_connection(connection_id, name_field.text)
	name_field.text_submitted.connect(func(_text: String) -> void: name_field.release_focus())
	name_field.focus_exited.connect(save_name)
	return name_field


func _refresh_status_dots() -> void:
	for connection_id: int in _status_dots:
		var dot: Panel = _status_dots[connection_id]
		var status: String = _session.get_ai_status(connection_id)
		var dot_color := PanelStyle.color("success_color")
		if status == WingmanSession.AI_WORKING:
			dot_color = PanelStyle.color("accent_color")
		elif status == WingmanSession.AI_NEEDS_YOU:
			dot_color = PanelStyle.color("warning_color")
		dot.add_theme_stylebox_override("panel", PanelStyle.make_box(dot_color, 99, 0))


func _refresh_default_mode() -> void:
	_default_mode_button.select(WingmanSession.MODES.find(_session.default_mode))


# --- Wingman AI -----------------------------------------------------------------------

func _build_wingman_page() -> Control:
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", PanelStyle.scaled(8))
	var model_row := HBoxContainer.new()
	page.add_child(model_row)
	var model_label := PanelStyle.make_bold_label("Model")
	model_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	model_row.add_child(model_label)
	_model_button = OptionButton.new()
	_model_button.fit_to_longest_item = false
	_model_button.clip_text = true
	_model_button.custom_minimum_size.x = PanelStyle.scaled(300)
	_model_button.item_selected.connect(func(index: int) -> void: _ai.set_model(String(_model_button.get_item_metadata(index))))
	_model_button.get_popup().about_to_popup.connect(_ai.load_models)
	model_row.add_child(_model_button)
	_model_note = PanelStyle.make_hint("")
	page.add_child(_model_note)
	var privacy_link := PanelStyle.make_link("What happens to your messages", func() -> void: OS.shell_open(MODEL_PRIVACY_PAGE))
	privacy_link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	page.add_child(privacy_link)

	var key_card := PanelContainer.new()
	key_card.add_theme_stylebox_override("panel", PanelStyle.make_card_box(Color(PanelStyle.color("font_color"), 0.1)))
	page.add_child(key_card)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", PanelStyle.scaled(5))
	key_card.add_child(rows)
	rows.add_child(PanelStyle.make_bold_label("My own API key"))
	var key_row := HBoxContainer.new()
	key_row.add_theme_constant_override("separation", PanelStyle.scaled(6))
	rows.add_child(key_row)
	_key_provider_button = OptionButton.new()
	for provider: Dictionary in WingmanAi.KEY_PROVIDERS:
		_key_provider_button.add_item(provider["name"])
	key_row.add_child(_key_provider_button)
	_key_field = LineEdit.new()
	_key_field.secret = true
	_key_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_key_field.text_submitted.connect(func(_text: String) -> void: _save_key())
	key_row.add_child(_key_field)
	var save_button := Button.new()
	save_button.text = "Save"
	save_button.pressed.connect(_save_key)
	key_row.add_child(save_button)
	var note_row := HBoxContainer.new()
	rows.add_child(note_row)
	_key_note = PanelStyle.make_hint("")
	note_row.add_child(_key_note)
	_remove_key_link = PanelStyle.make_link("Remove the key", func() -> void: _ai.save_api_key("", ""))
	note_row.add_child(_remove_key_link)
	return page


func _save_key() -> void:
	if _key_field.text.strip_edges().is_empty():
		return
	var provider: Dictionary = WingmanAi.KEY_PROVIDERS[_key_provider_button.selected]
	var error := _ai.save_api_key(provider["id"], _key_field.text)
	_key_field.clear()
	if error != OK:
		_key_note.text = "The key could not be saved (%s)." % error_string(error)


func _refresh_wingman() -> void:
	fill_model_button(_model_button, _ai)
	var note := "Your messages go over the internet to the service of the model you pick."
	if _ai.model == WingmanAi.DEFAULT_MODEL:
		# Checked against MODEL_PRIVACY_PAGE on 2026-12-17.
		note = "Your messages go over the internet to OpenCode's service. For this model OpenCode says they are not kept or used for training."
	elif _ai.model.begins_with("opencode/"):
		note += " Free models may keep your messages or train on them."
	if _ai.models_problem != "":
		note += "\nThe list of models could not be read: %s" % _ai.models_problem
	elif _ai.is_loading_models:
		note += "\nReading the list of models..."
	_model_note.text = note
	var saved := WingmanAi.read_api_key()
	var has_key: bool = saved["key"] != ""
	for index in WingmanAi.KEY_PROVIDERS.size():
		if WingmanAi.KEY_PROVIDERS[index]["id"] == saved["provider"]:
			_key_provider_button.select(index)
	_key_field.placeholder_text = "A key is saved. Paste another to replace it." if has_key else "Paste your key"
	_key_note.text = "Kept on this computer, never in your project."
	_key_note.tooltip_text = WingmanAi.get_key_file_path()
	_key_note.mouse_filter = Control.MOUSE_FILTER_PASS
	_remove_key_link.visible = has_key


## The models of a model select: the free ones first; the chosen one selected.
static func fill_model_button(model_button: OptionButton, ai: WingmanAi) -> void:
	model_button.clear()
	var listed: Array = ai.models.duplicate()
	listed.sort_custom(func(first: Dictionary, second: Dictionary) -> bool:
		if bool(first.get("isFree", false)) != bool(second.get("isFree", false)):
			return bool(first.get("isFree", false))
		return String(first.get("name", "")) < String(second.get("name", ""))
	)
	if not listed.any(func(known: Dictionary) -> bool: return known.get("id", "") == ai.model):
		listed.push_front({"id": ai.model, "name": ai.get_model_name()})
	for known: Dictionary in listed:
		var index := model_button.item_count
		model_button.add_item(String(known.get("name", known.get("id", ""))))
		model_button.set_item_metadata(index, known.get("id", ""))
		model_button.set_item_tooltip(index, String(known.get("providerName", "")))
		if known.get("id", "") == ai.model:
			model_button.select(index)


# --- Privacy --------------------------------------------------------------------------

func _build_privacy_page() -> Control:
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", PanelStyle.scaled(8))
	_telemetry_box = CheckBox.new()
	_telemetry_box.text = "Share anonymous usage counts"
	_telemetry_box.toggled.connect(func(is_on: bool) -> void:
		TelemetryConsent.write_choice(is_on, false)
		_refresh_privacy())
	page.add_child(_telemetry_box)
	_telemetry_hint = PanelStyle.make_hint(TELEMETRY_TEXT)
	page.add_child(_telemetry_hint)
	_error_reasons_box = CheckBox.new()
	_error_reasons_box.text = "Also share why tools failed"
	_error_reasons_box.toggled.connect(func(is_on: bool) -> void: TelemetryConsent.write_choice(TelemetryConsent.read_choice() == TelemetryConsent.Choice.YES, is_on))
	page.add_child(_error_reasons_box)
	page.add_child(PanelStyle.make_hint(ERROR_REASONS_TEXT))
	var details_link := PanelStyle.make_link("Exactly what is sent", func() -> void: OS.shell_open(TELEMETRY_PAGE))
	details_link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	page.add_child(details_link)
	return page


## An environment variable (GODOT_WINGMAN_NO_TELEMETRY, DO_NOT_TRACK) beats the answer, so
## the box cannot promise anything then.
func _refresh_privacy() -> void:
	var is_switched_off := TelemetryConsent.is_switched_off_by_environment()
	_telemetry_box.disabled = is_switched_off
	_telemetry_box.set_pressed_no_signal(not is_switched_off and TelemetryConsent.read_choice() == TelemetryConsent.Choice.YES)
	# Reasons without counts would say nothing.
	_error_reasons_box.disabled = is_switched_off or not _telemetry_box.button_pressed
	_error_reasons_box.set_pressed_no_signal(not is_switched_off and TelemetryConsent.are_error_reasons_shared())
	_telemetry_hint.text = TELEMETRY_OFF_BY_ENVIRONMENT_TEXT if is_switched_off else TELEMETRY_TEXT
