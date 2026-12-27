@tool
extends RefCounted
## The text side of edit_script: finds what the AI wants to replace and puts the new text in.
##
## AIs often copy a piece of code almost right: with spaces instead of tabs, with the line numbers
## a reading tool put in front, or with spaces at the end of a line. When the exact text is not
## there, and exactly one place is the same apart from that, that place is meant.

const WingmanError := preload("wingman_error.gd")

const CLOSEST_LINE_SIMILARITY := 0.6
const LINES_AROUND_CLOSEST := 3


## Applies the edit in `params` to `source_code` (lines end with "\n"). Returns
## {"source": the new text, "adapted": what was read differently (may be empty)} or a WingmanError.
##
## AIs fill in fields they do not use, so an empty text, an empty list or line 0 means "not given".
## Empty `content` empties the file only when no other field is there at all.
static func apply(source_code: String, params: Dictionary, script_path: String) -> Variant:
	var edits: Array = params.get("edits") if params.get("edits") is Array else []
	if not edits.is_empty():
		return _replace_several(source_code, edits, script_path)
	if _read_text(params, "old_text") != "":
		return _replace_text(source_code, params, script_path)
	if params.get("start_line") != null and int(params["start_line"]) != 0:
		return _replace_lines(source_code, params)
	var content := _read_text(params, "content")
	var other_fields := ["edits", "old_text", "new_text", "start_line", "end_line"].filter(func(field: String) -> bool: return params.get(field) != null)
	if content != "" or (params.get("content") != null and other_fields.is_empty()):
		return {"source": content, "adapted": []}
	return WingmanError.new("NOTHING_TO_EDIT", "Nothing says what to change.", "Pass old_text + new_text, edits (several of them), start_line + end_line + new_text, or content.")


## All of them or none, so the file is never left half changed.
static func _replace_several(source_code: String, edits: Array, script_path: String) -> Variant:
	var adapted: Array[String] = []
	for edit_index in edits.size():
		var edit: Dictionary = edits[edit_index] if edits[edit_index] is Dictionary else {}
		var outcome: Variant = _replace_text(source_code, edit, script_path)
		if outcome is WingmanError:
			outcome.message = "edits[%d]: %s No edit was made." % [edit_index, outcome.message]
			return outcome
		source_code = outcome["source"]
		for change: String in outcome["adapted"]:
			adapted.append("edits[%d]: %s" % [edit_index, change])
	return {"source": source_code, "adapted": adapted}


static func _replace_text(source_code: String, edit: Dictionary, script_path: String) -> Variant:
	var old_text := _read_text(edit, "old_text")
	var new_text := _read_text(edit, "new_text")
	if old_text == "":
		return WingmanError.new("NOTHING_TO_EDIT", "old_text is empty.", "Pass the text to replace, or content to write the whole file.")
	var occurrence_count := source_code.count(old_text)
	if occurrence_count > 1 and not bool(edit.get("replace_all", false)):
		return WingmanError.new("TEXT_NOT_UNIQUE", "old_text appears %d times." % occurrence_count, "Include more surrounding lines to make it unique, or pass replace_all: true.")
	if occurrence_count > 0:
		var indented_text := _indent_like(new_text, source_code)
		return {
			"source": source_code.replace(old_text, indented_text),
			"adapted": [] if indented_text == new_text else ["new_text was indented with tabs, like the file"],
		}
	var similar_place := _find_similar_place(source_code, old_text, new_text)
	if similar_place.is_empty():
		return _describe_missing_text(source_code, old_text, new_text, script_path)
	var start: int = similar_place["start"]
	return {
		"source": source_code.left(start) + String(similar_place["new_text"]) + source_code.substr(start + int(similar_place["length"])),
		"adapted": similar_place["adapted"],
	}


static func _replace_lines(source_code: String, params: Dictionary) -> Variant:
	var lines := source_code.split("\n")
	var first_line := int(params["start_line"])
	var last_line := int(params["end_line"]) if params.get("end_line") != null else first_line
	if first_line < 1 or last_line < first_line - 1 or last_line > lines.size():
		return WingmanError.new("INVALID_RANGE", "Lines %d-%d are outside the file (%d lines)." % [first_line, last_line, lines.size()], "The file may have changed since you read it: read it again with read_script.")
	var new_text := _read_text(params, "new_text")
	var indented_text := _indent_like(new_text, source_code)
	return {
		"source": "\n".join(lines.slice(0, first_line - 1) + indented_text.split("\n") + lines.slice(last_line)),
		"adapted": [] if indented_text == new_text else ["new_text was indented with tabs, like the file"],
	}


static func _read_text(fields: Dictionary, name: String) -> String:
	return String(fields[name]).replace("\r\n", "\n") if fields.get(name) != null else ""


#region Text that is almost the same

## The only place that is the same apart from line numbers, indentation characters and spaces at the
## end of lines: {"start", "length", "new_text", "adapted"}. Empty when there is none or several.
static func _find_similar_place(source_code: String, old_text: String, new_text: String) -> Dictionary:
	var adapted: Array[String] = []
	var plain_old_text := _remove_line_numbers(old_text)
	if plain_old_text != old_text:
		adapted.append("the line numbers in old_text were left out")
		new_text = _remove_line_numbers(new_text)
		if source_code.count(plain_old_text) == 1:
			return {"start": source_code.find(plain_old_text), "length": plain_old_text.length(), "new_text": _indent_like(new_text, source_code), "adapted": adapted}

	var ends_with_newline := plain_old_text.ends_with("\n")
	var wanted_lines := plain_old_text.trim_suffix("\n").split("\n")
	var wanted_indent := _find_space_indent(plain_old_text + "\n" + new_text)
	var wanted_shapes := _describe_lines(wanted_lines, wanted_indent)
	if "".join(wanted_shapes).strip_edges() == "":
		return {}
	var source_lines := source_code.split("\n")
	var source_shapes := _describe_lines(source_lines, _find_space_indent(source_code))
	var found_line := -1
	for line_index in source_lines.size() - wanted_lines.size() + 1:
		if source_shapes.slice(line_index, line_index + wanted_shapes.size()) == wanted_shapes:
			if found_line >= 0:
				return {}
			found_line = line_index
	if found_line < 0:
		return {}

	var start := 0
	for line_index in found_line:
		start += source_lines[line_index].length() + 1
	var length := "\n".join(source_lines.slice(found_line, found_line + wanted_lines.size())).length()
	if ends_with_newline and start + length < source_code.length():
		length += 1
	adapted.append("old_text differed from the file only in spaces and tabs")
	return {"start": start, "length": length, "new_text": _indent_like(new_text, source_code, wanted_indent), "adapted": adapted}


## Lines as "how deep|text", so that tabs and spaces can be compared.
static func _describe_lines(lines: PackedStringArray, space_indent: int) -> PackedStringArray:
	var descriptions := PackedStringArray()
	for line in lines:
		var text := line.strip_edges()
		if text == "":
			descriptions.append("")
			continue
		var indentation := line.left(line.length() - line.strip_edges(true, false).length())
		var depth := float(indentation.count("\t")) + float(indentation.count(" ")) / space_indent
		descriptions.append("%s|%s" % [depth, text])
	return descriptions


## "12<tab>text" (read_script), "12: text" and "00012| text" (readers of other tools). Only when
## every line has a number and the numbers go up by one.
static func _remove_line_numbers(text: String) -> String:
	var number_pattern := RegEx.create_from_string("^\\s*(\\d+)(?:\\t|: ?|\\| ?)(.*)$")
	var lines := text.trim_suffix("\n").split("\n")
	var plain_lines := PackedStringArray()
	var previous_number := -1
	for line in lines:
		var line_match := number_pattern.search(line)
		if line_match == null:
			return text
		var number := line_match.get_string(1).to_int()
		if previous_number >= 0 and number != previous_number + 1:
			return text
		previous_number = number
		plain_lines.append(line_match.get_string(2))
	return "\n".join(plain_lines) + ("\n" if text.ends_with("\n") else "")


## How many spaces one level is: the smallest indentation that is there. 4 when there is none.
static func _find_space_indent(text: String) -> int:
	var smallest := 0
	for line in text.split("\n"):
		var space_count := line.length() - line.lstrip(" ").length()
		if space_count > 1 and line.strip_edges() != "" and (smallest == 0 or space_count < smallest):
			smallest = space_count
	return smallest if smallest > 0 else 4


## `text` with tabs where the file uses tabs and the text only spaces: Godot does not accept both in
## one file. Text with a multi-line string is left alone, because the spaces may belong to it.
static func _indent_like(text: String, source_code: String, space_indent := 0) -> String:
	var file_uses_tabs := RegEx.create_from_string("(?m)^\\t").search(source_code) != null
	var file_uses_spaces := RegEx.create_from_string("(?m)^ +\\S").search(source_code) != null
	var text_uses_tabs := RegEx.create_from_string("(?m)^ *\\t").search(text) != null
	if not file_uses_tabs or file_uses_spaces or text_uses_tabs or text.contains("\"\"\"") or text.contains("'''"):
		return text
	if space_indent == 0:
		space_indent = _find_space_indent(text)
	var lines := text.split("\n")
	for line_index in lines.size():
		var line := lines[line_index]
		var space_count := line.length() - line.lstrip(" ").length()
		if space_count % space_indent != 0:
			return text  # Lined up by hand; tabs would change what it means.
		lines[line_index] = "\t".repeat(space_count / space_indent) + line.substr(space_count)
	return "\n".join(lines)

#endregion


## TEXT_NOT_FOUND with what helps next: the lines that look most like it.
static func _describe_missing_text(source_code: String, old_text: String, new_text: String, script_path: String) -> WingmanError:
	var message := "old_text was not found in '%s'." % script_path
	if new_text.strip_edges() != "" and source_code.contains(new_text):
		return WingmanError.new("TEXT_NOT_FOUND", message, "new_text is already in the file, so this edit may have been made before.")
	var wanted_line := ""
	for line in _remove_line_numbers(old_text).split("\n"):
		if line.strip_edges() != "":
			wanted_line = line.strip_edges()
			break
	var source_lines := source_code.split("\n")
	var closest_line := -1
	var best_similarity := CLOSEST_LINE_SIMILARITY
	for line_index in source_lines.size():
		var similarity := source_lines[line_index].strip_edges().similarity(wanted_line)
		if similarity > best_similarity:
			best_similarity = similarity
			closest_line = line_index
	if closest_line < 0:
		return WingmanError.new("TEXT_NOT_FOUND", message, "The file has nothing like it. Read it with read_script first; it may have changed.")
	var shown_lines := PackedStringArray()
	for line_index in range(maxi(0, closest_line - LINES_AROUND_CLOSEST), mini(source_lines.size(), closest_line + LINES_AROUND_CLOSEST + 1)):
		shown_lines.append("%d\t%s" % [line_index + 1, source_lines[line_index]])
	return WingmanError.new("TEXT_NOT_FOUND", message, "The closest lines of the file are in the details (number, tab, line). Copy the text from there without the numbers.", {"closest_lines": "\n".join(shown_lines)})
