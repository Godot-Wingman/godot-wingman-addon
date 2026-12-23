@tool
extends VBoxContainer
## The Wingman AI tab: the first screen (what it is, Start), then the conversation with the
## steps the AI takes in plain words, the questions it asks, and the composer with the model
## and the mode.

## The person wants a page of the settings window.
signal settings_requested

const WingmanAi := preload("../session/wingman_ai.gd")
const WingmanSession := preload("../session/wingman_session.gd")
const NoticeBoard := preload("../session/notice_board.gd")
const AiAppsDialog := preload("ai_apps_dialog.gd")
const ChangeRow := preload("change_row.gd")
const Composer := preload("composer.gd")
const ConfirmationPrompt := preload("confirmation_prompt.gd")
const MarkdownText := preload("markdown_text.gd")
const MessageBlocks := preload("message_blocks.gd")
const PanelStyle := preload("panel_style.gd")
const SettingsWindow := preload("settings_window.gd")

const PRIVACY_PAGE := "https://opencode.ai/docs/zen/"
## Id of the entry of the model select that opens the settings.
const MODEL_SETTINGS_ID := 100000
## Tool name -> [while it runs, when it is done].
const STEP_WORDS := {
	"get_editor_state": ["Looking at the editor", "Looked at the editor"],
	"get_scene_tree": ["Looking at the scene", "Looked at the scene"],
	"get_properties": ["Looking at a node", "Looked at a node"],
	"take_editor_screenshot": ["Looking at the screen", "Looked at the screen"],
	"render_view": ["Looking at the scene", "Looked at the scene"],
	"add_node": ["Adding a node", "Added a node"],
	"batch_edit": ["Changing the scene", "Changed the scene"],
	"delete_nodes": ["Removing nodes", "Removed nodes"],
	"set_properties": ["Changing a node", "Changed a node"],
	"create_scene": ["Creating a scene", "Created a scene"],
	"open_scene": ["Opening a scene", "Opened a scene"],
	"save_scene": ["Saving the scene", "Saved the scene"],
	"create_script": ["Writing a script", "Wrote a script"],
	"edit_script": ["Changing a script", "Changed a script"],
	"read_script": ["Reading a script", "Read a script"],
	"attach_script": ["Attaching a script", "Attached a script"],
	"validate_script": ["Checking a script", "Checked a script"],
	"run_game": ["Starting the game", "Started the game"],
	"stop_game": ["Stopping the game", "Stopped the game"],
	"take_game_screenshot": ["Looking at the game", "Looked at the game"],
	"get_logs": ["Reading the errors", "Read the errors"],
	"get_game_logs": ["Reading the game's output", "Read the game's output"],
	"search_docs": ["Reading the Godot docs", "Read the Godot docs"],
	"get_class_docs": ["Reading the Godot docs", "Read the Godot docs"],
	"read": ["Reading a file", "Read a file"],
	"read_file": ["Reading a file", "Read a file"],
	"write": ["Writing a file", "Wrote a file"],
	"write_file": ["Writing a file", "Wrote a file"],
	"edit": ["Changing a file", "Changed a file"],
	"apply_patch": ["Changing a file", "Changed a file"],
	"bash": ["Running a command", "Ran a command"],
	"glob": ["Looking for files", "Looked for files"],
	"grep": ["Searching the files", "Searched the files"],
	"list": ["Looking through the folders", "Looked through the folders"],
	"list_files": ["Looking through the project", "Looked through the project"],
	"search_project": ["Searching the project", "Searched the project"],
	"webfetch": ["Reading a web page", "Read a web page"],
	"todowrite": ["Planning", "Updated its plan"],
	"tell_other_ais": ["Telling the other AIs", "Told the other AIs"],
	"get_status": ["Checking the editor", "Checked the editor"],
	"get_guide": ["Reading a guide", "Read a guide"],
	"list_toolsets": ["Looking at its tools", "Looked at its tools"],
	"toggle_toolsets": ["Getting more tools", "Got more tools"],
	"reply_to_person": ["Answering you", "Answered you"],
	"execute_editor_script": ["Running code in the editor", "Ran code in the editor"],
	"get_tiles": ["Looking at the tiles", "Looked at the tiles"],
	"set_tiles": ["Placing tiles", "Placed tiles"],
	"connect_signal": ["Connecting a signal", "Connected a signal"],
	"move_node": ["Moving a node", "Moved a node"],
	"rename_node": ["Renaming a node", "Renamed a node"],
	"duplicate_node": ["Copying a node", "Copied a node"],
	"press_input": ["Playing the game", "Played the game"],
	"input_sequence": ["Playing the game", "Played the game"],
}
## What OpenCode asks about, as a question to the person.
const QUESTIONS := {
	"bash": "May I run this command on your computer?",
	"edit": "May I change this file?",
	"external_directory": "May I use this folder outside your project?",
}

var _ai: WingmanAi
var _session: RefCounted
var _first_screen: VBoxContainer
var _start_button: Button
var _start_note: Label
var _program_screen: VBoxContainer
var _program_text: Label
var _program_button: Button
var _chat: VBoxContainer
var _thread_scroll: ScrollContainer
## The newest text is not in view yet, but should be.
var _is_scroll_pending := false
var _thread_list: VBoxContainer
var _approval_holder: VBoxContainer
var _composer: Composer
var _model_button: OptionButton
var _mode_button: OptionButton
## One control per item of the conversation, in the same order.
var _item_controls: Array[Control] = []
## Items whose control is drawn again at the end of this frame: index -> true.
var _changed_items: Dictionary = {}
var _shown_model_ids: PackedStringArray = []


func _init(ai: WingmanAi, session: RefCounted) -> void:
	_ai = ai
	_session = session
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_build_first_screen())
	add_child(_build_program_screen())
	add_child(_build_chat())
	_ai.reset.connect(_rebuild_thread)
	_ai.item_added.connect(_on_item_added)
	_ai.item_changed.connect(_on_item_changed)
	_ai.state_changed.connect(_refresh)
	_session.activity_changed.connect(_refresh_approval)
	visibility_changed.connect(_refresh)
	visibility_changed.connect(func() -> void:
		if _is_scroll_pending and is_visible_in_tree():
			_scroll_to_bottom()
	)
	_rebuild_thread()
	_refresh()


# --- Building -------------------------------------------------------------------------

func _build_first_screen() -> Control:
	_first_screen = VBoxContainer.new()
	_first_screen.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_first_screen.add_theme_constant_override("separation", PanelStyle.scaled(8))
	var title := PanelStyle.make_bold_label("The AI built into Godot")
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_first_screen.add_child(title)

	var card := PanelContainer.new()
	var accent_color := PanelStyle.color("accent_color")
	card.add_theme_stylebox_override("panel", PanelStyle.make_card_box(accent_color, PanelStyle.card_color().lerp(accent_color, 0.12)))
	var card_rows := VBoxContainer.new()
	card.add_child(card_rows)
	card_rows.add_child(PanelStyle.make_bold_label("Free, over the internet"))
	# Checked against OpenCode's page for this model on 2026-12-17 (PRIVACY_PAGE).
	card_rows.add_child(PanelStyle.make_hint("DeepSeek V4.1 Flash. No account. Your messages go to OpenCode's service; OpenCode says they are not kept or used for training."))
	var privacy_link := PanelStyle.make_link("OpenCode's privacy page", func() -> void: OS.shell_open(PRIVACY_PAGE))
	privacy_link.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	card_rows.add_child(privacy_link)
	_first_screen.add_child(card)

	_start_button = Button.new()
	PanelStyle.make_primary(_start_button)
	_start_button.pressed.connect(_ai.start)
	_first_screen.add_child(_start_button)
	_start_note = PanelStyle.make_hint("")
	_first_screen.add_child(_start_note)
	var key_link := PanelStyle.make_link("Use my own API key", func() -> void: settings_requested.emit())
	key_link.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_first_screen.add_child(key_link)
	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_first_screen.add_child(spacer)
	_first_screen.add_child(PanelStyle.make_hint("Powered by OpenCode (open source)."))
	return _first_screen


## Shown when the Godot Wingman program on this computer cannot run Wingman AI.
func _build_program_screen() -> Control:
	_program_screen = VBoxContainer.new()
	_program_screen.add_theme_constant_override("separation", PanelStyle.scaled(8))
	_program_text = PanelStyle.make_hint("")
	_program_screen.add_child(_program_text)
	_program_button = Button.new()
	PanelStyle.make_primary(_program_button)
	_program_button.pressed.connect(_on_program_button_pressed)
	_program_screen.add_child(_program_button)
	var check_button := Button.new()
	check_button.text = "Check again"
	check_button.flat = true
	check_button.pressed.connect(_refresh)
	_program_screen.add_child(check_button)
	return _program_screen


func _build_chat() -> Control:
	_chat = VBoxContainer.new()
	_chat.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_chat.add_theme_constant_override("separation", PanelStyle.scaled(4))
	_thread_scroll = ScrollContainer.new()
	_thread_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_thread_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_thread_scroll.add_theme_stylebox_override("panel", PanelStyle.make_box(Color(0, 0, 0, 0), 0, 4))
	_chat.add_child(_build_name_line())
	_chat.add_child(PanelStyle.make_line())
	_chat.add_child(_thread_scroll)
	var thread_column := VBoxContainer.new()
	thread_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	thread_column.add_theme_constant_override("separation", PanelStyle.scaled(8))
	_thread_scroll.add_child(thread_column)
	_thread_list = VBoxContainer.new()
	_thread_list.add_theme_constant_override("separation", PanelStyle.scaled(8))
	thread_column.add_child(_thread_list)
	_approval_holder = VBoxContainer.new()
	thread_column.add_child(_approval_holder)

	_composer = Composer.new()
	_composer.send_pressed.connect(_send)
	_composer.stop_pressed.connect(_ai.stop_answer)
	_chat.add_child(_composer)
	_mode_button = SettingsWindow.make_mode_button()
	PanelStyle.make_text_select(_mode_button)
	_mode_button.item_selected.connect(func(index: int) -> void: _ai.set_mode(WingmanSession.MODES[index]))
	_composer.tool_row.add_child(_mode_button)
	return _chat


## The model that answers, like the name of the app in the My apps tab, and New chat.
func _build_name_line() -> Control:
	var name_line := HBoxContainer.new()
	_model_button = OptionButton.new()
	PanelStyle.make_text_select(_model_button)
	_model_button.add_theme_font_override("font", PanelStyle.font("bold"))
	_model_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_model_button.clip_text = true
	_model_button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_model_button.tooltip_text = "The model that answers."
	_model_button.item_selected.connect(_on_model_selected)
	_model_button.get_popup().about_to_popup.connect(_ai.load_models)
	name_line.add_child(_model_button)
	var new_chat_link := PanelStyle.make_link("New chat", _ai.new_chat)
	new_chat_link.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	new_chat_link.tooltip_text = "Forgets this conversation and starts over."
	name_line.add_child(new_chat_link)
	return name_line


# --- Refreshing -----------------------------------------------------------------------

func _refresh() -> void:
	var problem := _ai.get_program_problem()
	_program_screen.visible = problem != ""
	# Also after it was started once, when OpenCode is gone from the computer since.
	var is_engine_missing: bool = _ai.engine.get("installed", true) == false
	_first_screen.visible = problem == "" and (not _ai.is_started or is_engine_missing)
	_chat.visible = problem == "" and not _first_screen.visible
	if problem == "" and is_visible_in_tree():
		_ai.check_engine.call_deferred()
	if problem == WingmanAi.PROGRAM_MISSING:
		_program_text.text = "Wingman AI needs the Godot Wingman program on this computer. The addon alone cannot run an AI."
		_program_button.text = "Show how to install it"
	elif problem == WingmanAi.PROGRAM_TOO_OLD:
		_program_text.text = "Wingman AI needs Godot Wingman %s or newer. This computer has %s." % [WingmanAi.MINIMUM_PROGRAM_VERSION, _ai.get_program().get("version", "an older one")]
		_program_button.text = "Update the program" if AiAppsDialog.can_run_installer() else "Copy the update command"
	if _first_screen.visible:
		_refresh_start_button()
	if not _chat.visible:
		return
	_composer.set_busy(_ai.is_working)
	_composer.text_edit.placeholder_text = "Wingman AI is working..." if _ai.is_working else "Message Wingman AI"
	_mode_button.select(WingmanSession.MODES.find(_ai.get_mode()))
	_mode_button.tooltip_text = "What Wingman AI may do.\n\n%s" % WingmanSession.MODE_TOOLTIP
	_refresh_model_button()
	_refresh_approval()


## "Start", or what has to be downloaded first and how far that is.
func _refresh_start_button() -> void:
	var needs_download: bool = _ai.engine.get("installed", true) == false
	var megabytes := roundi(float(_ai.engine.get("downloadBytes", 0)) / 1000000.0)
	var is_checking: bool = _ai.engine.get("is_asked", false)
	_start_button.disabled = _ai.is_installing_engine or is_checking
	if _ai.is_installing_engine:
		_start_button.text = "Downloading... %d%%" % _ai.downloaded_percent
	elif is_checking:
		_start_button.text = "Checking..."
	elif _ai.engine.get("is_unreachable", false):
		_start_button.text = "Try again"
	elif needs_download:
		_start_button.text = "Download and start (%d MB)" % megabytes
	else:
		_start_button.text = "Start"
	var note := "Wingman AI runs on OpenCode, a free open source program. It is downloaded once from OpenCode's GitHub releases and checked before it runs." if needs_download else ""
	if _ai.engine_problem != "":
		note = _ai.engine_problem
	_start_note.text = note
	_start_note.visible = note != ""


func _refresh_model_button() -> void:
	var model_ids := PackedStringArray()
	for known: Dictionary in _ai.models:
		model_ids.append(String(known.get("id", "")))
	model_ids.append(_ai.model)
	if model_ids == _shown_model_ids:
		return
	_shown_model_ids = model_ids
	SettingsWindow.fill_model_button(_model_button, _ai)
	_model_button.add_separator()
	_model_button.add_item("My own API key...", MODEL_SETTINGS_ID)


func _on_model_selected(index: int) -> void:
	if _model_button.get_item_id(index) == MODEL_SETTINGS_ID:
		_shown_model_ids = []
		_refresh_model_button()
		settings_requested.emit()
		return
	_ai.set_model(String(_model_button.get_item_metadata(index)))


func _rebuild_thread() -> void:
	for child in _thread_list.get_children():
		_thread_list.remove_child(child)
		child.queue_free()
	_item_controls.clear()
	_changed_items.clear()
	if _ai.items.is_empty():
		var hint := PanelStyle.make_hint("Ask for something in this project, for example: add a camera that follows the player.")
		hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_thread_list.add_child(hint)
		return
	for index in _ai.items.size():
		var control := _build_item(index)
		_item_controls.append(control)
		_thread_list.add_child(control)
	_scroll_to_bottom.call_deferred()


func _on_item_added(_index: int) -> void:
	if _item_controls.is_empty():
		_rebuild_thread()
		return
	# The person's own message and a question to them are always shown.
	var should_scroll: bool = _is_at_end() or _ai.items[_item_controls.size()]["type"] in ["person", "question"]
	var control := _build_item(_item_controls.size())
	_item_controls.append(control)
	_thread_list.add_child(control)
	if should_scroll:
		_scroll_to_bottom.call_deferred()


## Text arrives in many small pieces: each changed item is drawn once per frame.
func _on_item_changed(index: int) -> void:
	if _changed_items.is_empty():
		_redraw_changed_items.call_deferred()
	_changed_items[index] = true


func _redraw_changed_items() -> void:
	var should_scroll := _is_at_end()
	for index: int in _changed_items:
		if index >= _item_controls.size() or index >= _ai.items.size():
			continue
		var old_control := _item_controls[index]
		var control := _build_item(index)
		old_control.add_sibling(control)
		_thread_list.remove_child(old_control)
		old_control.queue_free()
		_item_controls[index] = control
	_changed_items.clear()
	if should_scroll:
		_scroll_to_bottom.call_deferred()


func _build_item(index: int) -> Control:
	var item: Dictionary = _ai.items[index]
	match String(item["type"]):
		"person":
			return _build_person_message(String(item["text"]))
		"ai":
			return _build_answer(String(item["text"]))
		"tool":
			return _build_step(item)
		"question":
			return _build_question(index, item)
	var error_label := PanelStyle.make_hint(String(item.get("text", "")))
	error_label.add_theme_color_override("font_color", PanelStyle.color("warning_color"))
	return error_label


func _build_person_message(text: String) -> Control:
	var row := HBoxContainer.new()
	var spacer := Control.new()
	spacer.custom_minimum_size.x = PanelStyle.scaled(24)
	row.add_child(spacer)
	var bubble := PanelContainer.new()
	bubble.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bubble.add_theme_stylebox_override("panel", PanelStyle.make_bubble_box())
	row.add_child(bubble)
	bubble.add_child(MessageBlocks.build_text_block(text.replace("[", "[lb]")))
	return row


func _build_answer(text: String) -> Control:
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", PanelStyle.scaled(3))
	var font_size := EditorInterface.get_editor_theme().get_font_size("main_size", "EditorFonts")
	var colors := {"dim": PanelStyle.dim_text_color(), "code_background": MessageBlocks.code_background_color(), "link": PanelStyle.color("accent_color").lightened(0.2)}
	for part: Dictionary in MarkdownText.to_parts(text, colors, font_size):
		if part["type"] == MarkdownText.PART_CODE:
			column.add_child(MessageBlocks.build_code_block(String(part["code"]), String(part["language"])))
		else:
			column.add_child(MessageBlocks.build_text_block(String(part["bbcode"])))
	return column


## What a step changed (change_row.gd), or the step in words when it changed nothing. A step
## that failed after it changed something shows both.
func _build_step(item: Dictionary) -> Control:
	var activity_id := int(item.get("activity_id", -1))
	if activity_id == -1 or Array(_session.find_entry(activity_id).get("changed_files", [])).is_empty():
		return _build_step_line(item)
	var change_row := ChangeRow.new(_session, _session.find_entry(activity_id), _session.get_step_changes(activity_id))
	if String(item["status"]) == "completed":
		return change_row
	var column := VBoxContainer.new()
	column.add_child(_build_step_line(item))
	column.add_child(change_row)
	return column


## One line per step: a tick or a dot, what it did in plain words, and on what.
func _build_step_line(item: Dictionary) -> Control:
	var box := PanelContainer.new()
	box.add_theme_stylebox_override("panel", PanelStyle.make_row_box())
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", PanelStyle.scaled(5))
	box.add_child(row)
	var status := String(item["status"])
	var icon := TextureRect.new()
	icon.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	icon.texture = PanelStyle.icon("StatusSuccess" if status == "completed" else ("StatusError" if status == "failed" else "StatusWarning"))
	row.add_child(icon)
	var label := PanelStyle.make_small_label(describe_step(String(item["tool"]), status == "started"))
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var detail := String(item.get("detail", ""))
	if detail != "":
		label.text += ": %s" % detail
		label.tooltip_text = label.text
	row.add_child(label)
	return box


static func describe_step(tool_name: String, is_running: bool) -> String:
	var short_name := tool_name.trim_prefix(WingmanAi.WINGMAN_TOOL_PREFIX)
	if STEP_WORDS.has(short_name):
		return STEP_WORDS[short_name][0 if is_running else 1]
	return short_name.replace("_", " ").capitalize()


func _build_question(index: int, item: Dictionary) -> Control:
	var tool_name := String(item["tool"])
	var tool_input: Dictionary = item["input"]
	var patterns := "\n".join(PackedStringArray(Array(tool_input.get("patterns", []))))
	var answer := String(item["answer"])
	if answer != "":
		var said: String = {"yes": "You said yes", "always": "You said always", "no": "You said no"}.get(answer, "Not answered")
		var line := PanelStyle.make_small_label("%s: %s" % [said, patterns.get_slice("\n", 0)])
		line.tooltip_text = patterns
		return line
	var card := _make_ask_card(QUESTIONS.get(tool_name, "May I use \"%s\"?" % tool_name), patterns)
	var button_row: HBoxContainer = card.get_child(0).get_child(-1)
	_add_answer_button(button_row, "Yes", func() -> void: _ai.answer_question(index, true), true)
	_add_answer_button(button_row, "Always", func() -> void: _ai.answer_question(index, true, true))
	_add_answer_button(button_row, "No", func() -> void: _ai.answer_question(index, false))
	return card


## A Godot tool of Wingman AI waits for the person (mode "Ask first"): the same card.
func _refresh_approval() -> void:
	for child in _approval_holder.get_children():
		_approval_holder.remove_child(child)
		child.queue_free()
	var entry: Dictionary = _session.find_entry(_session.open_approval_entry_id) if _session.open_approval_entry_id != -1 else {}
	if entry.is_empty() or not _session.is_wingman_ai(int(entry["connection_id"])):
		return
	var card := _make_ask_card("May I change this in your project?", "")
	var rows: VBoxContainer = card.get_child(0)
	var what := PanelStyle.make_hint(String(entry["title"]))
	rows.add_child(what)
	rows.move_child(what, 1)
	var button_row: HBoxContainer = rows.get_child(-1)
	_add_answer_button(button_row, "Yes", func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_ALLOW), true)
	_add_answer_button(button_row, "No", func() -> void: ConfirmationPrompt.answer_open_dialog(ConfirmationPrompt.ANSWER_DENY))
	_add_answer_button(button_row, "Details", ConfirmationPrompt.bring_open_dialog_to_front)
	_approval_holder.add_child(card)
	_scroll_to_bottom.call_deferred()


## The card of a question: a PanelContainer whose column ends in an empty row for buttons.
func _make_ask_card(question: String, details: String) -> PanelContainer:
	var card := PanelContainer.new()
	var warning_color := PanelStyle.color("warning_color")
	card.add_theme_stylebox_override("panel", PanelStyle.make_card_box(warning_color, PanelStyle.card_color().lerp(warning_color, 0.08)))
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", PanelStyle.scaled(5))
	card.add_child(rows)
	var title := PanelStyle.make_bold_label(question)
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(title)
	if details != "":
		rows.add_child(MessageBlocks.build_code_block(details, ""))
	var button_row := HBoxContainer.new()
	button_row.add_theme_constant_override("separation", PanelStyle.scaled(6))
	rows.add_child(button_row)
	return card


func _add_answer_button(button_row: HBoxContainer, text: String, on_pressed: Callable, is_primary: bool = false) -> void:
	var button := Button.new()
	button.text = text
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if is_primary:
		PanelStyle.make_primary(button)
	button.pressed.connect(on_pressed)
	button_row.add_child(button)


# --- Actions --------------------------------------------------------------------------

func _send() -> void:
	var text := _composer.get_message_text()
	if text.is_empty():
		text = "(see the attachments)"
	text += NoticeBoard.describe_attachments(_composer.attachments).replace(" (shown below)", "")
	_composer.clear()
	_ai.send(text)


func _on_program_button_pressed() -> void:
	if _ai.get_program_problem() == WingmanAi.PROGRAM_TOO_OLD:
		if AiAppsDialog.can_run_installer():
			AiAppsDialog.run_installer_in_terminal()
		else:
			DisplayServer.clipboard_set(AiAppsDialog.get_install_command())
			_program_button.text = "Copied. Paste it in a terminal"
		return
	var ai_apps_dialog := AiAppsDialog.new()
	EditorInterface.get_base_control().add_child(ai_apps_dialog)
	ai_apps_dialog.open()


## A person who reads further up stays there when more text arrives.
func _is_at_end() -> bool:
	var scroll_bar := _thread_scroll.get_v_scroll_bar()
	return _is_scroll_pending or scroll_bar.value + scroll_bar.page >= scroll_bar.max_value - PanelStyle.scaled(8)


## While the view is hidden, its texts have no height yet: it scrolls when it is shown.
func _scroll_to_bottom() -> void:
	_is_scroll_pending = true
	if not is_inside_tree() or not is_visible_in_tree():
		return
	await get_tree().process_frame
	_thread_scroll.scroll_vertical = int(_thread_scroll.get_v_scroll_bar().max_value)
	_is_scroll_pending = false
