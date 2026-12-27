@tool
extends RefCounted
## Turns a snippet of GDScript written by the AI into a complete script, and makes the
## errors Godot reports about it easy to read. Used by execute_editor_script (in the
## editor) and execute_game_script (in the running game).


## A project can turn these warnings into errors for its own scripts. Short code written for one
## call must still run there.
const IGNORED_WARNINGS: Array[String] = [
	"untyped_declaration", "inferred_declaration", "unsafe_property_access", "unsafe_method_access",
	"unsafe_cast", "unsafe_call_argument", "return_value_discarded", "unused_variable",
]


## Wraps `code` into a script that extends `base_script_path`. Unless the code defines
## `func run():` itself, it becomes the body of run(). Returns the source and how many
## lines were added before the AI's first line (to correct error line numbers).
static func prepare(code: String, base_script_path: String, needs_tool_annotation: bool) -> Dictionary:
	code = _remove_code_fence(code.replace("\r\n", "\n"))
	# Godot does not accept tabs and spaces in one file, so added lines get what the code uses.
	var uses_tabs := RegEx.create_from_string("(?m)^ *\\t").search(code) != null
	var uses_spaces := RegEx.create_from_string("(?m)^ +\\S").search(code) != null
	var indentation := "    " if uses_spaces and not uses_tabs else "\t"
	var has_run_function := RegEx.create_from_string("(?m)^func\\s+run\\s*\\(").search(code) != null
	if not has_run_function and RegEx.create_from_string("(?m)^func\\s+_run\\s*\\(").search(code) != null:
		# An EditorScript, the way Godot's own documentation shows it.
		code = code.rstrip("\n") + "\n\nfunc run():\n%sawait _run()" % indentation
		has_run_function = true
	var has_extends_line := RegEx.create_from_string("(?m)^extends\\s").search(code) != null
	var has_tool_annotation := RegEx.create_from_string("(?m)^@tool").search(code) != null

	var header_lines: Array[String] = []
	# Without @tool, Godot does not run scripts inside the editor.
	if needs_tool_annotation and not has_tool_annotation:
		header_lines.append("@tool")
	if not has_extends_line:
		header_lines.append("extends \"%s\"" % base_script_path)
		# Not before an "extends" line of the code itself: that one has to come first. Ignoring a
		# warning twice is an error.
		if not code.contains("@warning_ignore_start"):
			header_lines.append("@warning_ignore_start(\"%s\")" % "\", \"".join(IGNORED_WARNINGS))

	var body := code
	if not has_run_function:
		header_lines.append("func run():")
		var indented_lines: Array[String] = []
		for code_line in code.split("\n"):
			indented_lines.append(indentation + code_line)
		body = "\n".join(indented_lines)

	return {"source": "\n".join(header_lines) + "\n" + body + "\n", "line_offset": header_lines.size()}


## Code between ``` lines, as in a chat message.
static func _remove_code_fence(code: String) -> String:
	var fence := RegEx.create_from_string("(?s)^\\s*```\\w*\\n(.*?)\\n?```\\s*$").search(code)
	return fence.get_string(1) if fence != null else code


## Makes log entries about the AI's code easy to read:
## - errors of the in-memory script ("gdscript://...") report lines of the wrapped
##   source, so they are shifted to match the lines the AI wrote;
## - the in-memory file name and the addon's own stack frames are noise, so they go.
static func clean_log_entries(entries: Array, line_offset: int) -> Array:
	for entry in entries:
		var file_name := String(entry.get("file", ""))
		if file_name == "" or file_name.begins_with("gdscript://"):
			entry["file"] = "<your code>"
			if entry.has("line") and int(entry["line"]) > line_offset:
				entry["line"] = int(entry["line"]) - line_offset
		if entry.has("stack"):
			var useful_frames: Array[String] = []
			for frame in entry["stack"]:
				if String(frame).contains("addons/godot_wingman/"):
					continue
				if String(frame).begins_with("gdscript://"):
					var frame_line := int(String(frame).get_slice(":", 2).get_slice(" ", 0))
					useful_frames.append("<your code>:%d" % (frame_line - line_offset))
				else:
					useful_frames.append(frame)
			if useful_frames.is_empty():
				entry.erase("stack")
			else:
				entry["stack"] = useful_frames
		entry.erase("function")
	return entries


## Splits log entries into printed lines and problems (errors and warnings).
static func split_printed_and_problems(entries: Array) -> Dictionary:
	var printed_lines: Array[String] = []
	var problems: Array = []
	for entry in entries:
		if entry["level"] == "info":
			printed_lines.append(entry["message"])
		else:
			problems.append(entry)
	return {"printed": printed_lines, "problems": problems}
