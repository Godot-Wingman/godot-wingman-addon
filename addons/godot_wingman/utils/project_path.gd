@tool
extends RefCounted
## Cleans the file paths the AI passes, so no tool reaches outside the project, and says
## which project files the file tools must leave alone.


## The same file as a clean "res://..." path (uid:// paths are looked up), or "" when the
## path does not point inside the project.
static func resolve(path: String) -> String:
	if path.begins_with("uid://"):
		var uid := ResourceUID.text_to_id(path)
		return ResourceUID.get_id_path(uid) if ResourceUID.has_id(uid) else path

	var cleaned := path.replace("\\", "/")
	if not cleaned.begins_with("res://"):
		if cleaned.contains("://"):
			return ""
		if cleaned.is_absolute_path():
			cleaned = ProjectSettings.localize_path(cleaned)
			if not cleaned.begins_with("res://"):
				return ""
		else:
			cleaned = "res://" + cleaned

	# "res://scene.tscn::Resource_1" names a resource stored inside a file.
	var inner_resource := ""
	var separator_index := cleaned.find("::")
	if separator_index != -1:
		inner_resource = cleaned.substr(separator_index)
		cleaned = cleaned.left(separator_index)
		if RegEx.create_from_string("^::[A-Za-z0-9_]+$").search(inner_resource) == null:
			return ""

	var parts := PackedStringArray()
	for part in cleaned.trim_prefix("res://").split("/", false):
		if part == ".":
			continue
		# "..", and names Windows reads as another file: "project.godot." or "name:stream".
		if part.ends_with(".") or part.ends_with(" ") or part.contains(":"):
			return ""
		parts.append(part)
	return "res://" + "/".join(parts) + inner_resource


## The path with the letters the file really has. Windows and macOS also find "Player.gd" as
## "player.gd", but the scenes and scripts that use it name it one way.
static func to_real_case(path: String) -> String:
	if not path.begins_with("res://") or not (FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)):
		return path
	var real_path := "res://"
	for part in path.trim_prefix("res://").split("/", false):
		var names := DirAccess.get_files_at(real_path) + DirAccess.get_directories_at(real_path)
		var real_name := part
		if not names.has(part):
			for name in names:
				if name.to_lower() == part.to_lower():
					real_name = name
		real_path = real_path.path_join(real_name)
	return real_path


## True for what no file tool may change: the project file, this addon, its checkpoints
## and Godot's own folder. Case is ignored, as Windows and macOS do.
static func is_protected(path: String, addon_directory: String) -> bool:
	var lowercase_path := path.to_lower()
	var lowercase_addon := addon_directory.to_lower().trim_suffix("/")
	if lowercase_path == "res://project.godot":
		return true
	for folder in ["res://.godot", "res://.wingman", lowercase_addon]:
		if lowercase_path == folder or lowercase_path.begins_with(folder + "/"):
			return true
	return false


## Also true for a folder with the addon somewhere inside, so it is not moved or deleted.
static func holds_protected(path: String, addon_directory: String) -> bool:
	if path == "res://" or is_protected(path, addon_directory):
		return true
	return addon_directory.to_lower().begins_with(path.to_lower().trim_suffix("/") + "/")
