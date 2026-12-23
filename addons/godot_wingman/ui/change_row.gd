@tool
extends PanelContainer
## One change as one line: the file and how many lines or nodes are different. Used in the chats,
## in the Checkpoints tab (there with who made it and when) and for the difference between two
## checkpoints. A click opens the old and the new lines (for a scene: its nodes) and what the
## person can do: open the file, or go back to before this change.

const GoBackDialog := preload("go_back_dialog.gd")
const MessageBlocks := preload("message_blocks.gd")
const DayText := preload("day_text.gd")
const PanelStyle := preload("panel_style.gd")
const WingmanSession := preload("../session/wingman_session.gd")

const MAXIMUM_SHOWN_LINES := 80
const MAXIMUM_SHOWN_NODES := 40
## Half of what the Script editor shows: the panel is narrow.
const TAB_WIDTH := 2
## The real minus sign: as wide as the plus.
const MINUS := "−"

var _session: RefCounted
## Of the step in this editor session, or -1.
var _activity_id: int
## An entry of WingmanSession.activity or of the history (change_history.gd); {} for a file that
## is different between two checkpoints.
var _entry: Dictionary
## See WingmanSession.describe_file_change(). Empty when the change is too long ago, or when the
## step changed no text file.
var _files: Array = []
var _shows_maker: bool
var _rows: VBoxContainer
var _name_button: Button
var _went_back_label: Label
## Built when the person opens the line for the first time.
var _details: VBoxContainer


func _init(session: RefCounted, entry: Dictionary, files: Array, shows_maker: bool = false) -> void:
	_session = session
	_entry = entry
	_activity_id = int(entry.get("id", -1))
	_files = files
	_shows_maker = shows_maker
	add_theme_stylebox_override("panel", PanelStyle.make_row_box())
	gui_input.connect(_on_gui_input)
	_rows = VBoxContainer.new()
	_rows.mouse_filter = Control.MOUSE_FILTER_PASS
	_rows.add_theme_constant_override("separation", PanelStyle.scaled(4))
	add_child(_rows)
	_rows.add_child(_build_header())
	if shows_maker:
		_rows.add_child(_build_maker_line())
	_went_back_label = PanelStyle.make_hint("")
	_went_back_label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	_rows.add_child(_went_back_label)
	_refresh_went_back()
	_session.activity_changed.connect(_refresh_went_back)


## Whether the person has it open to read.
func is_open() -> bool:
	return _details != null and _details.visible


# --- The line -------------------------------------------------------------------------

func _build_header() -> Control:
	var header := HBoxContainer.new()
	header.mouse_filter = Control.MOUSE_FILTER_PASS
	header.add_theme_constant_override("separation", PanelStyle.scaled(5))
	var file_paths := _get_file_paths()
	var file_count := maxi(file_paths.size(), int(_entry.get("file_count", 0)))
	_name_button = Button.new()
	PanelStyle.make_plain(_name_button)
	_name_button.icon = PanelStyle.icon("GuiTreeArrowRight")
	var tooltip_lines := PackedStringArray()
	if not _entry.is_empty():
		tooltip_lines.append("%s, %s" % [_entry["title"], DayText.get_clock_time(_entry["unix_time"])])
	tooltip_lines.append_array(PackedStringArray(file_paths.slice(0, 12)))
	_name_button.tooltip_text = "\n".join(tooltip_lines)
	if file_paths.is_empty():
		_name_button.text = _entry["title"]
	else:
		_name_button.text = String(file_paths[0]).get_file()
		_name_button.add_theme_font_override("font", PanelStyle.font("source"))
	if file_count > 1:
		_name_button.text += " and %d more" % (file_count - 1)
	_name_button.pressed.connect(_toggle)
	header.add_child(_name_button)
	if _files.size() == 1:
		for part: Array in _summarize(_files[0]):
			header.add_child(_make_colored_label(part[0], part[1]))
	return header


## "Claude Code, 14:08", and what went wrong when it did.
func _build_maker_line() -> Control:
	var maker_line := PanelStyle.make_small_label("%s, %s" % [_entry["client"], DayText.get_clock_time(_entry["unix_time"])])
	maker_line.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	PanelStyle.remove_padding(maker_line)
	var problem: String = {
		WingmanSession.STATUS_FAILED: "failed",
		WingmanSession.STATUS_DENIED: "you said no",
		WingmanSession.STATUS_BLOCKED: "blocked, it is read-only",
	}.get(_entry["status"], "")
	if problem != "":
		maker_line.text += ", %s" % problem
		maker_line.add_theme_color_override("font_color", PanelStyle.color("warning_color"))
	return maker_line


func _get_file_paths() -> Array:
	var file_paths: Array = _files.map(func(file: Dictionary) -> String: return file["path"])
	return file_paths if not file_paths.is_empty() else Array(_entry.get("changed_files", []))


## [[text, color], ...]: "+3" and "−1", "2 nodes", "new" or "deleted".
static func _summarize(file: Dictionary) -> Array:
	var added_color := PanelStyle.color("success_color")
	var removed_color := PanelStyle.color("error_color")
	if file["change"] == "added":
		return [["new", added_color]]
	if file["change"] == "deleted":
		return [["deleted", removed_color]]
	var parts: Array = file["nodes"]
	if not parts.is_empty():
		var node_count := parts.filter(func(part: Dictionary) -> bool: return not part["type"] in ["resource", "signal"]).size()
		var count := node_count if node_count > 0 else parts.size()
		var noun := "node" if node_count > 0 else "change"
		var color := PanelStyle.dim_text_color()
		if parts.all(func(part: Dictionary) -> bool: return part["change"] == "added"):
			color = added_color
		elif parts.all(func(part: Dictionary) -> bool: return part["change"] == "removed"):
			color = removed_color
		return [["%d %s%s" % [count, noun, "" if count == 1 else "s"], color]]
	var summary := []
	if int(file["added_lines"]) > 0:
		summary.append(["+%d" % file["added_lines"], added_color])
	if int(file["removed_lines"]) > 0:
		summary.append(["%s%d" % [MINUS, file["removed_lines"]], removed_color])
	return summary


func _on_gui_input(event: InputEvent) -> void:
	var click := event as InputEventMouseButton
	if click != null and click.pressed and click.button_index == MOUSE_BUTTON_LEFT:
		_toggle()
		accept_event()


func _toggle() -> void:
	if _details == null:
		_details = _build_details()
		_details.visible = false
		_rows.add_child(_details)
	_details.visible = not _details.visible
	_name_button.icon = PanelStyle.icon("GuiTreeArrowDown" if _details.visible else "GuiTreeArrowRight")


func _refresh_went_back() -> void:
	var went_back_time := String(_entry.get("went_back_time", ""))
	_went_back_label.text = "You went back to before this at %s." % went_back_time
	_went_back_label.visible = went_back_time != ""


# --- What is behind it ----------------------------------------------------------------

func _build_details() -> VBoxContainer:
	var details := VBoxContainer.new()
	details.add_theme_constant_override("separation", PanelStyle.scaled(4))
	if _entry.get("status", "") == WingmanSession.STATUS_FAILED:
		var problem := PanelStyle.make_hint("This step ended with an error: %s" % _entry["result"])
		problem.add_theme_color_override("font_color", PanelStyle.color("warning_color"))
		details.add_child(problem)
	if _entry.get("is_binary_scene", false):
		details.add_child(PanelStyle.make_hint("This scene is a binary file (.scn), so what changed cannot be shown, and going back does not undo it. Save it as .tscn for that."))
	elif _files.is_empty() and _get_file_paths().is_empty():
		details.add_child(PanelStyle.make_hint("%s\nNo script, scene or other text file changed." % _entry["title"]))
	elif _files.is_empty():
		details.add_child(PanelStyle.make_hint("The old and new code is only kept here for the newest %d changes. The Checkpoints tab has the older ones." % WingmanSession.CheckpointStore.MAXIMUM_STEP_CHECKPOINTS))
	for file in _files:
		if _files.size() > 1:
			details.add_child(_build_file_heading(file))
		if not Array(file["nodes"]).is_empty():
			details.add_child(_build_nodes(file["nodes"]))
		elif not Array(file["lines"]).is_empty():
			details.add_child(_build_lines(file))
		else:
			details.add_child(PanelStyle.make_hint("The file is too big to compare." if file.get("is_too_big", false) else "No different lines to show: the file is empty."))
	if int(_entry.get("file_count", 0)) > _files.size() and not _files.is_empty():
		details.add_child(PanelStyle.make_hint("and %d more files" % (int(_entry["file_count"]) - _files.size())))
	# The second link goes to its own line when the dock is narrow.
	var links := HFlowContainer.new()
	links.add_theme_constant_override("h_separation", PanelStyle.scaled(14))
	if _files.size() == 1 and _files[0]["change"] != "deleted":
		links.add_child(PanelStyle.make_link("Open file", _open_file.bind(_files[0])))
	if _session.checkpoints.has_checkpoint(int(_entry.get("checkpoint_id", -1))):
		var go_back_link := PanelStyle.make_link("Go back to before this", GoBackDialog.go_back_to_step.bind(_session, _activity_id))
		go_back_link.tooltip_text = "Puts the whole project back to how it was before this change: later changes go too.\nYou see the files first. How it is now is saved as a checkpoint."
		links.add_child(go_back_link)
	details.add_child(links)
	return details


func _build_file_heading(file: Dictionary) -> Control:
	var heading := HBoxContainer.new()
	var file_name := String(file["path"]).get_file()
	if file["change"] == "deleted":
		var name_label := PanelStyle.make_small_label(file_name)
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		heading.add_child(name_label)
	else:
		var open_button := Button.new()
		PanelStyle.make_plain(open_button)
		open_button.text = file_name
		open_button.tooltip_text = "Open %s" % file["path"]
		open_button.add_theme_color_override("font_color", PanelStyle.color("accent_color").lightened(0.25))
		open_button.pressed.connect(_open_file.bind(file))
		heading.add_child(open_button)
	for part: Array in _summarize(file):
		heading.add_child(_make_colored_label(part[0], part[1]))
	return heading


## The added, removed and changed nodes, with what changed in them.
static func _build_nodes(parts: Array) -> Control:
	var node_list := VBoxContainer.new()
	node_list.add_theme_constant_override("separation", PanelStyle.scaled(2))
	for part: Dictionary in parts.slice(0, MAXIMUM_SHOWN_NODES):
		var sign: String = {"added": "+ ", "removed": MINUS + " "}.get(part["change"], "")
		var sign_color: Color = {"added": PanelStyle.color("success_color"), "removed": PanelStyle.color("error_color")}.get(part["change"], PanelStyle.color("font_color"))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", PanelStyle.scaled(6))
		var name_label := _make_colored_label(sign + ("Scene root" if part["path"] == "." else String(part["path"])), sign_color)
		name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.tooltip_text = part["path"]
		name_label.mouse_filter = Control.MOUSE_FILTER_PASS
		row.add_child(name_label)
		row.add_child(_make_colored_label(part["type"], PanelStyle.dim_text_color()))
		node_list.add_child(row)
		if part["change"] == "changed":
			for property_text: String in part["properties"]:
				var property_label := PanelStyle.make_hint(property_text)
				PanelStyle.remove_padding(property_label)
				property_label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
				node_list.add_child(property_label)
	if parts.size() > MAXIMUM_SHOWN_NODES:
		node_list.add_child(PanelStyle.make_hint("and %d more" % (parts.size() - MAXIMUM_SHOWN_NODES)))
	return node_list


## The old lines in red and the new ones in green, with a few lines around them. Long lines
## wrap: in a narrow panel the end of a line, often the part that changed, would not be seen.
static func _build_lines(file: Dictionary) -> Control:
	var code_panel := PanelContainer.new()
	code_panel.mouse_filter = Control.MOUSE_FILTER_PASS
	code_panel.add_theme_stylebox_override("panel", PanelStyle.make_box(MessageBlocks.code_background_color(), 4, 0))
	var line_list := VBoxContainer.new()
	line_list.add_theme_constant_override("separation", 0)
	code_panel.add_child(line_list)
	var lines: Array = file["lines"]
	var shown_lines := lines.slice(0, MAXIMUM_SHOWN_LINES)
	var number_width := 1
	for line: Dictionary in shown_lines:
		number_width = maxi(number_width, str(maxi(line["old_line"], line["new_line"])).length())
	var last_old_line := 0
	var last_new_line := 0
	for line: Dictionary in shown_lines:
		var is_gap: bool = (line["old_line"] > last_old_line + 1 or line["new_line"] > last_new_line + 1) and line_list.get_child_count() > 0
		if is_gap:
			line_list.add_child(_build_line("same", " ".repeat(number_width), "..."))
		var number := str(line["old_line"] if line["kind"] == "removed" else line["new_line"])
		line_list.add_child(_build_line(line["kind"], number.lpad(number_width), line["text"]))
		last_old_line = maxi(last_old_line, line["old_line"])
		last_new_line = maxi(last_new_line, line["new_line"])
	if lines.size() > MAXIMUM_SHOWN_LINES or file["is_cut"]:
		line_list.add_child(PanelStyle.make_hint("The change goes on. Open the file to see all of it."))
	return code_panel


## The line number with a plus or a minus, then the code. The indentation is a space of its
## own, so the rest of a wrapped line starts below its beginning.
static func _build_line(kind: String, number: String, code: String) -> Control:
	var row := PanelContainer.new()
	var code_color := PanelStyle.color("font_color")
	var background := Color(0, 0, 0, 0)
	if kind != "same":
		var kind_color := PanelStyle.color("success_color" if kind == "added" else "error_color")
		code_color = code_color.lerp(kind_color, 0.4)
		background = Color(kind_color, 0.16)
	var box := PanelStyle.make_box(background, 0, 0)
	box.content_margin_left = PanelStyle.scaled(5)
	box.content_margin_right = PanelStyle.scaled(5)
	row.add_theme_stylebox_override("panel", box)
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 0)
	row.add_child(columns)
	var number_label := _make_code_label("%s %s " % [number, {"added": "+", "removed": MINUS}.get(kind, " ")], PanelStyle.dim_text_color() if kind == "same" else code_color)
	number_label.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	columns.add_child(number_label)
	var spaces := code.replace("\t", " ".repeat(TAB_WIDTH))
	var stripped_code := spaces.lstrip(" ")
	var indentation := Control.new()
	indentation.custom_minimum_size.x = PanelStyle.font("source").get_string_size(" ", HORIZONTAL_ALIGNMENT_LEFT, -1, PanelStyle.small_font_size()).x * (spaces.length() - stripped_code.length())
	columns.add_child(indentation)
	var code_label := _make_code_label(stripped_code, code_color)
	code_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	code_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(code_label)
	return row


static func _make_code_label(text: String, text_color: Color) -> Label:
	var label := _make_colored_label(text, text_color)
	label.add_theme_font_override("font", PanelStyle.font("source"))
	label.add_theme_font_size_override("font_size", PanelStyle.small_font_size())
	return label


## A script opens at the first changed line.
static func _open_file(file: Dictionary) -> void:
	var file_path := String(file["path"])
	var script: Script = load(file_path) if file_path.get_extension() in ["gd", "cs"] and FileAccess.file_exists(file_path) else null
	if script == null:
		MessageBlocks.open_link(file_path)
		return
	var first_line := 1
	for line: Dictionary in file["lines"]:
		if line["kind"] != "same":
			first_line = maxi(1, line["new_line"] if line["kind"] == "added" else line["old_line"])
			break
	EditorInterface.edit_script(script, first_line)
	EditorInterface.set_main_screen_editor("Script")


static func _make_colored_label(text: String, text_color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_color_override("font_color", text_color)
	PanelStyle.remove_padding(label)
	return label
