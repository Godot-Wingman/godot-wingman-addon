@tool
extends RefCounted
## Compares two texts line by line, for showing what a step changed.

## Unchanged lines shown before and after a change.
const CONTEXT_LINES := 3
const MAXIMUM_SHOWN_LINES := 400
## Bigger changes are shown as "everything removed, everything added": comparing every old
## line with every new one would take too long.
const MAXIMUM_COMPARISONS := 250_000


## {"added_lines": int, "removed_lines": int, "is_cut": bool, "lines": [{"kind": "same" |
## "added" | "removed", "old_line": int, "new_line": int, "text": String}]}. Line numbers
## start at 1; 0 means the line is not in that text. null means the file did not exist.
static func compare(before: Variant, after: Variant) -> Dictionary:
	var old_lines := _split(before)
	var new_lines := _split(after)
	var start := 0
	while start < old_lines.size() and start < new_lines.size() and old_lines[start] == new_lines[start]:
		start += 1
	var old_end := old_lines.size()
	var new_end := new_lines.size()
	while old_end > start and new_end > start and old_lines[old_end - 1] == new_lines[new_end - 1]:
		old_end -= 1
		new_end -= 1

	var lines: Array[Dictionary] = []
	for index in range(maxi(0, start - CONTEXT_LINES), start):
		lines.append(_make_line("same", index + 1, index + 1, old_lines[index]))
	lines.append_array(_compare_middle(old_lines, new_lines, start, old_end, new_end))
	for offset in mini(CONTEXT_LINES, old_lines.size() - old_end):
		lines.append(_make_line("same", old_end + offset + 1, new_end + offset + 1, old_lines[old_end + offset]))

	var added_count := lines.filter(func(line: Dictionary) -> bool: return line["kind"] == "added").size()
	var removed_count := lines.filter(func(line: Dictionary) -> bool: return line["kind"] == "removed").size()
	if added_count + removed_count == 0:
		lines.clear()
	var shown := _keep_near_changes(lines)
	return {
		"added_lines": added_count,
		"removed_lines": removed_count,
		"is_cut": shown.size() > MAXIMUM_SHOWN_LINES,
		"lines": shown.slice(0, MAXIMUM_SHOWN_LINES),
	}


static func _split(text: Variant) -> PackedStringArray:
	if not text is String or text == "":
		return PackedStringArray()
	return String(text).replace("\r\n", "\n").trim_suffix("\n").split("\n")


static func _make_line(kind: String, old_line: int, new_line: int, text: String) -> Dictionary:
	return {"kind": kind, "old_line": old_line, "new_line": new_line, "text": text}


## The part between the equal start and the equal end, by their longest common subsequence.
static func _compare_middle(old_lines: PackedStringArray, new_lines: PackedStringArray, start: int, old_end: int, new_end: int) -> Array[Dictionary]:
	var old_count := old_end - start
	var new_count := new_end - start
	var lines: Array[Dictionary] = []
	var common_lengths := PackedInt32Array()
	var row_length := new_count + 1
	if old_count * new_count <= MAXIMUM_COMPARISONS:
		common_lengths.resize((old_count + 1) * row_length)
		for old_offset in range(old_count - 1, -1, -1):
			for new_offset in range(new_count - 1, -1, -1):
				var position := old_offset * row_length + new_offset
				if old_lines[start + old_offset] == new_lines[start + new_offset]:
					common_lengths[position] = common_lengths[position + row_length + 1] + 1
				else:
					common_lengths[position] = maxi(common_lengths[position + row_length], common_lengths[position + 1])
	var old_index := 0
	var new_index := 0
	while old_index < old_count or new_index < new_count:
		var has_both := old_index < old_count and new_index < new_count and not common_lengths.is_empty()
		if has_both and old_lines[start + old_index] == new_lines[start + new_index]:
			lines.append(_make_line("same", start + old_index + 1, start + new_index + 1, old_lines[start + old_index]))
			old_index += 1
			new_index += 1
		elif old_index < old_count and (not has_both or common_lengths[(old_index + 1) * row_length + new_index] >= common_lengths[old_index * row_length + new_index + 1]):
			lines.append(_make_line("removed", start + old_index + 1, 0, old_lines[start + old_index]))
			old_index += 1
		else:
			lines.append(_make_line("added", 0, start + new_index + 1, new_lines[start + new_index]))
			new_index += 1
	return lines


static func _keep_near_changes(lines: Array[Dictionary]) -> Array[Dictionary]:
	var is_shown := PackedByteArray()
	is_shown.resize(lines.size())
	for index in lines.size():
		if lines[index]["kind"] != "same":
			for near_index in range(maxi(0, index - CONTEXT_LINES), mini(lines.size(), index + CONTEXT_LINES + 1)):
				is_shown[near_index] = 1
	var shown: Array[Dictionary] = []
	for index in lines.size():
		if is_shown[index] == 1:
			shown.append(lines[index])
	return shown
