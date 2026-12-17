@tool
extends VBoxContainer
## The message field both chats of the panel write in: what goes above it (the selects),
## the attachments and the text in one box, and under it the attach button, a place for a
## status line, and Send (Stop while an answer is being written).
##
## Attachments: project files and folders, selected nodes, a screenshot of the editor, files
## from this computer. Files and nodes can be dragged in from the FileSystem and Scene docks.

## The person pressed Send or Enter and there is something to send.
signal send_pressed
signal stop_pressed

const MessageBlocks := preload("message_blocks.gd")
const PanelStyle := preload("panel_style.gd")

const ATTACHMENT_DIRECTORY := "res://.godot/godot_wingman/attachments"
const IMAGE_EXTENSIONS := ["png", "jpg", "jpeg", "webp", "bmp", "svg"]
const MENU_PROJECT_FILE := 0
const MENU_SELECTED_NODES := 1
const MENU_SCREENSHOT := 2
const MENU_COMPUTER_FILE := 3
const MINIMUM_LINES := 1
const MAXIMUM_LINES := 8

## Selects that belong to the next message go here.
var top_row: HBoxContainer
## Between the attach button and Send.
var status_row: HFlowContainer
var text_edit: TextEdit
var attachments: Array[Dictionary] = []

var _attachment_row: HFlowContainer
var _send_button: Button
var _stop_button: Button
var _file_dialog: EditorFileDialog
var _is_busy := false


func _init() -> void:
	add_theme_constant_override("separation", PanelStyle.scaled(4))
	top_row = HBoxContainer.new()
	top_row.add_theme_constant_override("separation", PanelStyle.scaled(4))
	add_child(top_row)

	var box := PanelContainer.new()
	var box_style := PanelStyle.make_box(_field_color(), 6, 6)
	box_style.set_border_width_all(int(maxf(1.0, EditorInterface.get_editor_scale())))
	box_style.border_color = Color(PanelStyle.color("font_color"), 0.12)
	var focused_box_style := box_style.duplicate()
	focused_box_style.border_color = PanelStyle.color("accent_color")
	box.add_theme_stylebox_override("panel", box_style)
	add_child(box)
	var box_column := VBoxContainer.new()
	box_column.add_theme_constant_override("separation", PanelStyle.scaled(2))
	box.add_child(box_column)

	_attachment_row = HFlowContainer.new()
	_attachment_row.add_theme_constant_override("h_separation", PanelStyle.scaled(4))
	_attachment_row.visible = false
	box_column.add_child(_attachment_row)

	text_edit = TextEdit.new()
	text_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	for style_name: String in ["normal", "focus", "read_only"]:
		text_edit.add_theme_stylebox_override(style_name, StyleBoxEmpty.new())
	text_edit.gui_input.connect(_on_text_input)
	text_edit.text_changed.connect(_fit_height)
	text_edit.text_changed.connect(_refresh_send_button)
	text_edit.focus_entered.connect(func() -> void: box.add_theme_stylebox_override("panel", focused_box_style))
	text_edit.focus_exited.connect(func() -> void: box.add_theme_stylebox_override("panel", box_style))
	text_edit.set_drag_forwarding(Callable(), _can_drop, _drop)
	box_column.add_child(text_edit)

	var toolbar := HBoxContainer.new()
	toolbar.add_theme_constant_override("separation", PanelStyle.scaled(4))
	box_column.add_child(toolbar)
	var add_button := MenuButton.new()
	add_button.icon = PanelStyle.icon("Add")
	add_button.flat = true
	add_button.tooltip_text = "Attach files, folders, nodes or a screenshot. You can also drag files and nodes onto the text field."
	var add_menu := add_button.get_popup()
	add_menu.add_icon_item(PanelStyle.icon("Load"), "File or folder of the project...", MENU_PROJECT_FILE)
	add_menu.add_icon_item(PanelStyle.icon("Node"), "Selected nodes", MENU_SELECTED_NODES)
	add_menu.add_icon_item(PanelStyle.icon("Image"), "Screenshot of the editor", MENU_SCREENSHOT)
	add_menu.add_icon_item(PanelStyle.icon("Folder"), "File from this computer...", MENU_COMPUTER_FILE)
	add_menu.id_pressed.connect(_on_add_menu_pressed)
	toolbar.add_child(add_button)

	# Wraps: in a narrow dock a button here goes under the text beside it.
	status_row = HFlowContainer.new()
	status_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	toolbar.add_child(status_row)

	_send_button = Button.new()
	_send_button.text = "Send"
	_send_button.icon = PanelStyle.icon("ArrowRight")
	_send_button.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_send_button.pressed.connect(_submit)
	PanelStyle.make_primary(_send_button)
	toolbar.add_child(_send_button)
	_stop_button = Button.new()
	_stop_button.text = "Stop"
	_stop_button.icon = PanelStyle.icon("Stop")
	_stop_button.tooltip_text = "Stop the answer. The conversation stays."
	_stop_button.visible = false
	_stop_button.pressed.connect(func() -> void: stop_pressed.emit())
	toolbar.add_child(_stop_button)
	_fit_height()
	_refresh_send_button()


func get_message_text() -> String:
	return text_edit.text.strip_edges()


## Empties the field and the attachments after a message was taken.
func clear() -> void:
	text_edit.clear()
	attachments.clear()
	_refresh_attachment_row()
	_fit_height()


func set_editable(is_editable: bool) -> void:
	text_edit.editable = is_editable
	_refresh_send_button()


## While busy, Stop takes the place of Send and Enter sends nothing.
func set_busy(is_busy: bool) -> void:
	_is_busy = is_busy
	_send_button.visible = not is_busy
	_stop_button.visible = is_busy


func _submit() -> void:
	if _is_busy or not text_edit.editable or (get_message_text().is_empty() and attachments.is_empty()):
		return
	send_pressed.emit()


func _refresh_send_button() -> void:
	_send_button.disabled = not text_edit.editable or (get_message_text().is_empty() and attachments.is_empty())


func _fit_height() -> void:
	var line_count := clampi(text_edit.get_total_visible_line_count(), MINIMUM_LINES, MAXIMUM_LINES)
	text_edit.custom_minimum_size.y = line_count * text_edit.get_line_height() + PanelStyle.scaled(6)


func _on_text_input(event: InputEvent) -> void:
	var key_event := event as InputEventKey
	if key_event != null and key_event.pressed and not key_event.echo and key_event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not key_event.shift_pressed:
		_submit()
		text_edit.accept_event()


func _refresh_attachment_row() -> void:
	for child in _attachment_row.get_children():
		child.queue_free()
	_attachment_row.visible = not attachments.is_empty()
	_refresh_send_button()
	if not attachments.is_empty():
		_attachment_row.add_child(MessageBlocks.build_attachment_list(attachments, _remove_attachment))


func _remove_attachment(attachment_index: int) -> void:
	attachments.remove_at(attachment_index)
	_refresh_attachment_row()


func _add_attachment(attachment: Dictionary) -> void:
	for existing in attachments:
		if existing["path"] == attachment["path"] and existing["kind"] == attachment["kind"]:
			return
	attachments.append(attachment)
	_refresh_attachment_row()


func _on_add_menu_pressed(menu_id: int) -> void:
	match menu_id:
		MENU_PROJECT_FILE:
			_open_file_dialog(EditorFileDialog.ACCESS_RESOURCES)
		MENU_COMPUTER_FILE:
			_open_file_dialog(EditorFileDialog.ACCESS_FILESYSTEM)
		MENU_SELECTED_NODES:
			_attach_selected_nodes()
		MENU_SCREENSHOT:
			_attach_screenshot()


func _open_file_dialog(access: EditorFileDialog.Access) -> void:
	if _file_dialog == null:
		_file_dialog = EditorFileDialog.new()
		_file_dialog.title = "Attach"
		_file_dialog.file_selected.connect(_attach_path)
		_file_dialog.files_selected.connect(func(paths: PackedStringArray) -> void:
			for path in paths:
				_attach_path(path)
		)
		_file_dialog.dir_selected.connect(_attach_path)
		EditorInterface.get_base_control().add_child(_file_dialog)
	_file_dialog.access = access
	_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_ANY if access == EditorFileDialog.ACCESS_RESOURCES else EditorFileDialog.FILE_MODE_OPEN_FILES
	_file_dialog.popup_file_dialog()


func _notification(what: int) -> void:
	# The dialog is a child of the editor, not of this box.
	if what == NOTIFICATION_PREDELETE and is_instance_valid(_file_dialog):
		_file_dialog.queue_free()


func _attach_path(path: String) -> void:
	var is_folder := DirAccess.dir_exists_absolute(path)
	var kind := "folder" if is_folder else ("image" if path.get_extension().to_lower() in IMAGE_EXTENSIONS else "file")
	if is_folder and not path.ends_with("/"):
		path += "/"
	# Pictures reach the AI as images, so the MCP server needs a path it can read.
	if kind == "image" and path.begins_with("res://"):
		path = ProjectSettings.globalize_path(path)
	_add_attachment({"kind": kind, "path": path})


func _attach_selected_nodes() -> void:
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null:
		return
	for node in EditorInterface.get_selection().get_top_selected_nodes():
		_add_attachment({"kind": "node", "path": String(scene_root.get_path_to(node)), "scene": scene_root.scene_file_path})


func _attach_screenshot() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ATTACHMENT_DIRECTORY))
	var image := EditorInterface.get_base_control().get_viewport().get_texture().get_image()
	var file_name := "screenshot-%s.png" % Time.get_datetime_string_from_system().replace(":", "-")
	var path := ProjectSettings.globalize_path(ATTACHMENT_DIRECTORY.path_join(file_name))
	if image.save_png(path) == OK:
		_add_attachment({"kind": "image", "path": path, "label": "Editor screenshot"})


func _can_drop(_position: Vector2, data: Variant) -> bool:
	return data is Dictionary and String(data.get("type", "")) in ["files", "files_and_dirs", "nodes"]


func _drop(_position: Vector2, data: Variant) -> void:
	var drag_data: Dictionary = data
	if drag_data["type"] == "nodes":
		var scene_root := EditorInterface.get_edited_scene_root()
		for node_path: NodePath in drag_data.get("nodes", []):
			var node := get_tree().root.get_node_or_null(node_path)
			if scene_root != null and node != null:
				_add_attachment({"kind": "node", "path": String(scene_root.get_path_to(node)), "scene": scene_root.scene_file_path})
		return
	for path: String in drag_data.get("files", []):
		_attach_path(path)


func _field_color() -> Color:
	return PanelStyle.color("dark_color_2") if PanelStyle.is_dark_theme() else PanelStyle.color("base_color").lightened(0.6)
