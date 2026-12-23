@tool
extends RefCounted
## The pieces both chats of the panel are made of: formatted text, code blocks with a Copy
## button, attachments as small buttons, and what a click on a link or attachment opens.

const PanelStyle := preload("panel_style.gd")


static func build_text_block(bbcode: String) -> RichTextLabel:
	var text_block := RichTextLabel.new()
	text_block.bbcode_enabled = true
	text_block.fit_content = true
	text_block.scroll_active = false
	text_block.selection_enabled = true
	text_block.context_menu_enabled = true
	text_block.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	# The editor theme gives rich text a dark box; in a chat the text sits on what is behind it.
	text_block.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	text_block.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	text_block.add_theme_font_override("mono_font", PanelStyle.font("source"))
	text_block.add_theme_font_override("bold_font", PanelStyle.font("bold"))
	text_block.add_theme_constant_override("line_separation", PanelStyle.scaled(2))
	text_block.meta_clicked.connect(open_link)
	# A new control has no width at first. Every letter would get a line of its own then, which
	# takes over half a second for a long answer, each time more of it arrives.
	text_block.custom_minimum_size.x = PanelStyle.scaled(100)
	text_block.text = bbcode
	return text_block


static func build_code_block(code: String, language: String) -> Control:
	var code_panel := PanelContainer.new()
	code_panel.add_theme_stylebox_override("panel", PanelStyle.make_box(code_background_color(), 4, 8))
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", PanelStyle.scaled(2))
	code_panel.add_child(column)
	var header := HBoxContainer.new()
	column.add_child(header)
	var language_label := PanelStyle.make_small_label(language if language != "" else "code")
	language_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	language_label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	header.add_child(language_label)
	var copy_button := Button.new()
	copy_button.text = "Copy"
	copy_button.icon = PanelStyle.icon("ActionCopy")
	copy_button.flat = true
	copy_button.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	copy_button.pressed.connect(func() -> void:
		DisplayServer.clipboard_set(code)
		copy_button.text = "Copied"
	)
	header.add_child(copy_button)
	var code_scroll := ScrollContainer.new()
	code_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(code_scroll)
	var code_label := Label.new()
	# A Label draws tabs without width.
	code_label.text = code.replace(char(9), "    ")
	code_label.mouse_filter = Control.MOUSE_FILTER_PASS
	code_label.add_theme_font_override("font", PanelStyle.font("source"))
	code_scroll.add_child(code_label)
	return code_panel


static func code_background_color() -> Color:
	return Color(0, 0, 0, 0.28) if PanelStyle.is_dark_theme() else Color(0, 0, 0, 0.06)


## Attachments as small buttons that open them. With on_remove (called with the index) they
## have a remove button too.
static func build_attachment_list(attachments: Array, on_remove: Callable = Callable()) -> Control:
	var attachment_flow := HFlowContainer.new()
	attachment_flow.add_theme_constant_override("h_separation", PanelStyle.scaled(4))
	attachment_flow.add_theme_constant_override("v_separation", PanelStyle.scaled(4))
	for attachment_index in attachments.size():
		var attachment: Dictionary = attachments[attachment_index]
		var chip := HBoxContainer.new()
		chip.add_theme_constant_override("separation", 0)
		var open_button := Button.new()
		open_button.text = describe_attachment(attachment)
		open_button.icon = attachment_icon(attachment)
		open_button.tooltip_text = String(attachment["path"]) if attachment["kind"] != "node" else "%s in %s" % [attachment["path"], attachment.get("scene", "")]
		open_button.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
		open_button.focus_mode = Control.FOCUS_NONE
		open_button.pressed.connect(open_attachment.bind(attachment))
		chip.add_child(open_button)
		if on_remove.is_valid():
			var remove_button := Button.new()
			remove_button.icon = PanelStyle.icon("Close")
			remove_button.tooltip_text = "Remove"
			remove_button.focus_mode = Control.FOCUS_NONE
			remove_button.pressed.connect(on_remove.bind(attachment_index))
			chip.add_child(remove_button)
		attachment_flow.add_child(chip)
	return attachment_flow


static func describe_attachment(attachment: Dictionary) -> String:
	if attachment.has("label"):
		return String(attachment["label"])
	var path := String(attachment["path"])
	match String(attachment["kind"]):
		"node":
			return path.get_file() if path != "." else "Scene root"
		"folder":
			return path.trim_suffix("/").get_file() + "/"
	return path.get_file()


static func attachment_icon(attachment: Dictionary) -> Texture2D:
	match String(attachment["kind"]):
		"folder":
			return PanelStyle.icon("Folder")
		"node":
			return PanelStyle.icon("Node")
		"image":
			return PanelStyle.icon("Image")
	var extension := String(attachment["path"]).get_extension().to_lower()
	match extension:
		"gd":
			return PanelStyle.icon("GDScript")
		"tscn", "scn":
			return PanelStyle.icon("PackedScene")
	return PanelStyle.icon("File")


static func open_attachment(attachment: Dictionary) -> void:
	var path := String(attachment["path"])
	match String(attachment["kind"]):
		"node":
			var scene_root := EditorInterface.get_edited_scene_root()
			if scene_root != null and scene_root.scene_file_path != attachment.get("scene", ""):
				EditorInterface.open_scene_from_path(String(attachment["scene"]))
				scene_root = EditorInterface.get_edited_scene_root()
			var node := scene_root.get_node_or_null(path) if scene_root != null else null
			if node != null:
				EditorInterface.get_selection().clear()
				EditorInterface.get_selection().add_node(node)
				EditorInterface.edit_node(node)
		_:
			open_link(path)


## Project paths open in the editor; web links in the browser. Other files are only shown in
## the file manager, so nothing on the computer runs from a click in the chat.
static func open_link(link: Variant) -> void:
	var target := String(link)
	if target.begins_with("http://") or target.begins_with("https://"):
		OS.shell_open(target)
	elif target.begins_with("res://"):
		var extension := target.get_extension().to_lower()
		if target.ends_with("/") or DirAccess.dir_exists_absolute(target):
			EditorInterface.select_file(target)
		elif not FileAccess.file_exists(target):
			return
		elif extension in ["tscn", "scn"]:
			EditorInterface.open_scene_from_path(target)
		elif extension in ["gd", "cs", "gdshader", "txt", "md", "json", "cfg"]:
			var resource := load(target)
			if resource is Script:
				EditorInterface.edit_script(resource)
			else:
				EditorInterface.select_file(target)
		else:
			EditorInterface.select_file(target)
	elif FileAccess.file_exists(target) or DirAccess.dir_exists_absolute(target):
		OS.shell_show_in_file_manager(target)
