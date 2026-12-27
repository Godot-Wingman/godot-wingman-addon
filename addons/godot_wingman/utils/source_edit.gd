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
## How many spaces AIs use for one level.
const SPACE_INDENTS := [4, 2, 3, 8]


## Applies the edit in `params` to `source_code` (lines end with "\n"). Returns
## {"source": the new text, "adapted": what was read differently (may be empty)} or a WingmanError.
##
## AIs fill in fields they do not use, so an empty text, an empty list or line 0 means "not given".
## Empty `content` empties the file only when no other field is there at all.
static func apply(source_code: String, params: Dictionary, script_path: String) -> Variant:
	var edits: Array = params.get("edits") if params.get("edits") is Array else []
	var old_text := _read_text(params, "old_text")
	var content := _read_text(params, "content")
	var has_lines: bool = params.get("start_line") != null and int(params["start_line"]) != 0
	var is_repeated: bool = not edits.is_empty() and edits[0] is Dictionary and _read_text(edits[0], "old_text") == old_text
	var ways := [not edits.is_empty(), old_text != "" and not is_repeated, content != "", has_lines and old_text == "" and _read_text(params, "new_text") != ""]
	if ways.count(true) > 1:
		return WingmanError.new("SEVERAL_WAYS_TO_EDIT", "The call has several kinds of edits, so it is not clear which one is meant. Nothing was changed.", "Pass only one of: old_text + new_text, edits, start_line + end_line + new_text, or content. Several replacements go in edits.")
	if not edits.is_empty():
		return _replace_several(source_code, edits, script_path)
	if old_text != "":
		return _replace_text(source_code, params, script_path)
	if content != "":
		return {"source": content, "adapted": []}
	if has_lines:
		return _replace_lines(source_code, params)
	var other_fields := ["edits", "old_text", "new_text", "start_line", "end_line"].filter(func(field: String) -> bool: return params.get(field) != null)
	if params.get("content") != null and other_fields.is_empty():
		return {"source": "", "adapted": []}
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
		var result := ""
		var is_adapted := false
		var position := 0
		var start := source_code.find(old_text)
		while start >= 0:
			var indented_text := _indent_like(new_text, source_code, start)
			is_adapted = is_adapted or indented_text != new_text
			result += source_code.substr(position, start - position) + indented_text
			position = start + old_text.length()
			start = source_code.find(old_text, position)
		return {"source": result + source_code.substr(position), "adapted": ["new_text was indented like the file"] if is_adapted else []}
	var similar_place := _find_similar_place(source_code, old_text, new_text)
	if similar_place.is_empty():
		return _describe_missing_text(source_code, old_text, new_text, script_path)
	var place_start: int = similar_place["start"]
	return {
		"source": source_code.left(place_start) + String(similar_place["new_text"]) + source_code.substr(place_start + int(similar_place["length"])),
		"adapted": similar_place["adapted"],
	}


static func _replace_lines(source_code: String, params: Dictionary) -> Variant:
	var lines := source_code.split("\n")
	var first_line := int(params["start_line"])
	var last_line := int(params["end_line"]) if params.get("end_line") != null else first_line
	if first_line < 1 or last_line < first_line - 1 or last_line > lines.size():
		return WingmanError.new("INVALID_RANGE", "Lines %d-%d are outside the file (%d lines)." % [first_line, last_line, lines.size()], "The file may have changed since you read it: read it again with read_script.")
	var new_text := _read_text(params, "new_text")
	# The end of the file when the lines are added after the last one.
	var line_start := mini("\n".join(lines.slice(0, first_line - 1)).length() + (1 if first_line > 1 else 0), source_code.length())
	var indented_text := _indent_like(new_text, source_code, line_start)
	return {
		"source": "\n".join(lines.slice(0, first_line - 1) + indented_text.split("\n") + lines.slice(last_line)),
		"adapted": [] if indented_text == new_text else ["new_text was indented like the file"],
	}


static func _read_text(fields: Dictionary, name: String) -> String:
	return String(fields[name]).replace("\r\n", "\n") if fields.get(name) != null else ""


#region Text that is almost the same

## The only place that is the same apart from line numbers, indentation characters and spaces at the
## end of lines: {"start", "length", "new_text", "adapted"}. Empty when there is none or several.
static func _find_similar_place(source_code: String, old_text: String, new_text: String) -> Dictionary:
	# First as it is: "1: x" is also how a match branch and a dictionary look.
	var place := _find_place_with_other_spaces(source_code, old_text, new_text)
	if not place.is_empty():
		return place
	var plain_old_text := _remove_line_numbers(old_text)
	if plain_old_text == old_text:
		return {}
	place = _find_place_with_other_spaces(source_code, plain_old_text, _remove_line_numbers(new_text))
	if place.is_empty():
		return {}
	var copied_number := RegEx.create_from_string("^\\s*(\\d+):").search(old_text)
	if copied_number != null and copied_number.get_string(1).to_int() != source_code.left(place["start"]).count("\n") + 1:
		return {}
	place["adapted"].push_front("the line numbers in old_text were left out")
	return place


static func _find_place_with_other_spaces(source_code: String, plain_old_text: String, new_text: String) -> Dictionary:
	var adapted: Array[String] = []
	var ends_with_newline := plain_old_text.ends_with("\n")
	var wanted_lines := plain_old_text.trim_suffix("\n").split("\n")
	if plain_old_text.strip_edges() == "":
		return {}
	var source_lines := source_code.split("\n")
	var source_shapes := _describe_lines(source_lines, _find_space_indent(source_code))
	var found_line := -1
	var found_indent := 0
	for space_indent: int in SPACE_INDENTS:
		var wanted_shapes := _describe_lines(wanted_lines, space_indent)
		for line_index in source_lines.size() - wanted_lines.size() + 1:
			if source_shapes.slice(line_index, line_index + wanted_shapes.size()) == wanted_shapes:
				if found_line >= 0 and found_line != line_index:
					return {}
				if found_line < 0:
					found_indent = space_indent
				found_line = line_index
	if found_line < 0:
		return {}

	var start := 0
	for line_index in found_line:
		start += source_lines[line_index].length() + 1
	var length := "\n".join(source_lines.slice(found_line, found_line + wanted_lines.size())).length()
	if ends_with_newline and start + length < source_code.length():
		length += 1
	if source_code.substr(start, length) != plain_old_text:
		adapted.append("old_text differed from the file only in spaces and tabs")
	# The indentation of old_text says how many spaces a level is, when it has any.
	var known_indent := found_indent if RegEx.create_from_string("(?m)^ +\\S").search(plain_old_text) != null else 0
	return {"start": start, "length": length, "new_text": _indent_like(new_text, source_code, start, known_indent), "adapted": adapted}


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


## `text` with tabs where the file uses tabs and the text only spaces, or the other way around: Godot
## does not accept both in one file. The text goes to `start` in the file. Left alone inside or with a
## multi-line string, because the spaces may belong to it, and when it is not clear how deep a line is
## meant: Godot then says that the file mixes tabs and spaces, which is better than code that silently
## left its block.
static func _indent_like(text: String, source_code: String, start: int, space_indent := 0) -> String:
	var file_uses_tabs := RegEx.create_from_string("(?m)^\\t").search(source_code) != null
	var file_uses_spaces := RegEx.create_from_string("(?m)^ +\\S").search(source_code) != null
	var text_uses_tabs := RegEx.create_from_string("(?m)^ *\\t").search(text) != null
	var code_before := source_code.left(start)
	for quotes: String in ["\"\"\"", "'''"]:
		if text.contains(quotes) or code_before.count(quotes) % 2 == 1:
			return text
	if file_uses_tabs == file_uses_spaces or text_uses_tabs == file_uses_tabs:
		return text
	var lines := text.split("\n")
	# In the middle of a line, spaces at the beginning of the text are not indentation.
	var begins_inside_line := start > 0 and source_code[start - 1] != "\n"
	if file_uses_spaces:
		var spaces := " ".repeat(_find_space_indent(source_code))
		for line_index in range(1 if begins_inside_line else 0, lines.size()):
			var tab_count := lines[line_index].length() - lines[line_index].lstrip("\t").length()
			lines[line_index] = spaces.repeat(tab_count) + lines[line_index].substr(tab_count)
		return "\n".join(lines)
	if space_indent == 0:
		space_indent = _find_meant_indent(text, source_code, start)
	if space_indent == 0:
		return text
	for line_index in range(1 if begins_inside_line else 0, lines.size()):
		var line := lines[line_index]
		var space_count := line.length() - line.lstrip(" ").length()
		if space_count % space_indent != 0:
			return text  # Lined up by hand; tabs would change what it means.
		lines[line_index] = "\t".repeat(space_count / space_indent) + line.substr(space_count)
	return "\n".join(lines)


## How many spaces one level is in `text`, judged by the depth of the place it goes to. 0 when no way
## or more than one way of reading it makes sense.
static func _find_meant_indent(text: String, source_code: String, start: int) -> int:
	var line_start := source_code.rfind("\n", start - 1) + 1 if start > 0 else 0
	var place_line := source_code.substr(line_start).get_slice("\n", 0)
	var place_depth := place_line.length() - place_line.lstrip("\t").length()
	# In the middle of a line the first line of the text has no indentation of its own.
	var begins_inside_line := start > line_start
	var fitting_indents := SPACE_INDENTS.filter(func(space_indent: int) -> bool:
		var previous_depth := place_depth
		var may_go_deeper := false
		var is_first := true
		for line in text.split("\n"):
			if line.strip_edges() == "":
				continue
			var space_count := line.length() - line.lstrip(" ").length()
			var depth := space_count / space_indent
			if is_first:
				if not begins_inside_line and (space_count % space_indent != 0 or depth != place_depth):
					return false
				is_first = false
				depth = place_depth
			elif space_count % space_indent != 0 or depth > previous_depth + (1 if may_go_deeper else 0):
				return false
			previous_depth = depth
			var code := line.get_slice("#", 0).strip_edges()
			may_go_deeper = code == "" or code[-1] in [":", "(", "[", "{", ",", "\\"]
		return true)
	return fitting_indents[0] if fitting_indents.size() == 1 else 0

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
