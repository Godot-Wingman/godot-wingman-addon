@tool
extends RefCounted
## What the AIs changed, by date, with the old and the new code: the list in the Checkpoints
## tab. Kept after a restart, unlike the steps in checkpoint_store.gd.
##
## One file per day (2026-12-22.jsonl) with one JSON object per line:
## {"unix_time", "client", "tool", "title", "status", "result", "file_count", "files"}. "files" is
## what WingmanSession.describe_file_change() says, cut to what the panel shows. In memory a
## change of this editor session also has its "activity_id". That number starts again in every
## session, so it is never written.

## A change was added.
signal changed

const DAYS_KEPT := 30
const MAXIMUM_FILES := 20
const MAXIMUM_LINES := 80
const MAXIMUM_NODES := 100
const MAXIMUM_TEXT_LENGTH := 400
const FILE_EXTENSION := "jsonl"

var _directory: String
## Day -> its changes, oldest first. Only the days somebody looked at.
var _days: Dictionary = {}


func _init(directory: String) -> void:
	_directory = directory
	_delete_old_days()


## "2026-12-22", newest first.
func list_days() -> Array[String]:
	var days: Array[String] = []
	if DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(_directory)):
		for file_name in DirAccess.get_files_at(_directory):
			if file_name.get_extension() == FILE_EXTENSION:
				days.append(file_name.get_basename())
	for day: String in _days:
		if not days.has(day) and not _days[day].is_empty():
			days.append(day)
	days.sort()
	days.reverse()
	return days


## The changes of one day, oldest first.
func read_day(day: String) -> Array:
	if _days.has(day):
		return _days[day]
	var records := []
	var file_path := _get_file_path(day)
	if FileAccess.file_exists(file_path):
		for line in FileAccess.get_file_as_string(file_path).split("\n", false):
			# Not JSON.parse_string: that prints an error for a line that was only half written.
			var json := JSON.new()
			if json.parse(line) == OK and json.data is Dictionary and json.data.has_all(["unix_time", "client", "title", "status", "files"]):
				records.append(_restore_numbers(json.data))
	_days[day] = records
	return records


func add(day: String, record: Dictionary, activity_id: int) -> void:
	var shortened := _shorten(record)
	# Read first: it must not come back a second time from the file.
	var records := read_day(day)
	if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory)) == OK:
		var file_path := _get_file_path(day)
		var file := FileAccess.open(file_path, FileAccess.READ_WRITE if FileAccess.file_exists(file_path) else FileAccess.WRITE)
		if file != null:
			file.seek_end()
			file.store_line(JSON.stringify(shortened))
			file.close()
	shortened["activity_id"] = activity_id
	records.append(shortened)
	changed.emit()


func _get_file_path(day: String) -> String:
	return _directory.path_join("%s.%s" % [day, FILE_EXTENSION])


func _delete_old_days() -> void:
	var oldest_kept := Time.get_date_string_from_unix_time(int(Time.get_unix_time_from_system()) - DAYS_KEPT * 24 * 60 * 60)
	for day in list_days():
		if day < oldest_kept:
			DirAccess.remove_absolute(ProjectSettings.globalize_path(_get_file_path(day)))


static func _shorten(record: Dictionary) -> Dictionary:
	var shortened := record.duplicate()
	var files := []
	for file: Dictionary in Array(record["files"]).slice(0, MAXIMUM_FILES):
		var kept_file := file.duplicate()
		kept_file["lines"] = Array(file["lines"]).slice(0, MAXIMUM_LINES).map(func(line: Dictionary) -> Dictionary:
			var kept_line := line.duplicate()
			kept_line["text"] = String(line["text"]).left(MAXIMUM_TEXT_LENGTH)
			return kept_line)
		kept_file["is_cut"] = file["is_cut"] or Array(file["lines"]).size() > MAXIMUM_LINES
		kept_file["nodes"] = Array(file["nodes"]).slice(0, MAXIMUM_NODES).map(func(part: Dictionary) -> Dictionary:
			var kept_part := part.duplicate()
			kept_part["properties"] = Array(part.get("properties", [])).map(func(text: String) -> String: return text.left(MAXIMUM_TEXT_LENGTH))
			return kept_part)
		files.append(kept_file)
	shortened["files"] = files
	return shortened


## JSON gives every number back as a float: line 4 would be shown as "4.0".
static func _restore_numbers(record: Dictionary) -> Dictionary:
	record["file_count"] = int(record.get("file_count", 0))
	for file: Dictionary in record["files"]:
		for key: String in ["added_lines", "removed_lines"]:
			file[key] = int(file.get(key, 0))
		for line: Dictionary in file.get("lines", []):
			line["old_line"] = int(line["old_line"])
			line["new_line"] = int(line["new_line"])
	return record
