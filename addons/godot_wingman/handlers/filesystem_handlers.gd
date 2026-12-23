@tool
extends RefCounted
## Handlers of the "filesystem" toolset: listing, reading, writing, searching, moving and
## deleting project files, like the FileSystem dock.
##
## Moving keeps references working: Godot's .uid and .import companion files move along,
## and text references ("res://old/path") in scenes, resources and scripts are updated.
## Deleting moves files to the operating system's trash, so they can be restored.

const WingmanError := preload("../utils/wingman_error.gd")
const ProjectPath := preload("../utils/project_path.gd")
const OpenSceneSnapshots := preload("../session/open_scene_snapshots.gd")

const DEFAULT_LIST_LIMIT := 500
const DEFAULT_SEARCH_LIMIT := 100
## Files whose text may contain "res://" references.
const TEXT_FILE_EXTENSIONS := ["gd", "cs", "tscn", "tres", "gdshader", "gdshaderinc", "cfg", "godot", "json", "md", "txt", "import", "gdextension", "csv", "xml", "yaml", "yml", "ini"]
const BINARY_RESOURCE_EXTENSIONS := ["scn", "res"]
## Files that can name another file by a path relative to their own folder.
const SCRIPT_EXTENSIONS := ["gd", "gdshader", "gdshaderinc"]
static var UID_REFERENCE := RegEx.create_from_string("uid://[a-z0-9]+")
const COMPANION_SUFFIXES := [".uid", ".import"]

const MAXIMUM_SCAN_WAIT_SECONDS := 20.0
const SCAN_POLL_SECONDS := 0.1
const MAXIMUM_SCANS := 3
## For files Godot can import, which do get a type: now and then it needs a few more scans.
const MAXIMUM_SCANS_FOR_RESOURCES := 15

static var RELATIVE_REFERENCE := RegEx.create_from_string("(?:load\\(|extends|#include)\\s*[\"']((?!\\w+://|/)[^\"'\\n]+)[\"']")

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("list_files", _list_files)
	dispatcher.register_method("read_file", _read_file)
	dispatcher.register_method("write_file", _write_file)
	dispatcher.register_method("search_project", _search_project)
	dispatcher.register_method("move_file", _move_file)
	dispatcher.register_method("delete_file", _delete_file)
	dispatcher.register_method("create_folder", _create_folder)
	dispatcher.register_method("get_dependencies", _get_dependencies)
	dispatcher.register_method("reimport_files", _reimport_files)


#region Listing and reading

## Uses the editor's file index, so it is fast and knows each file's resource type.
func _list_files(params: Dictionary) -> Variant:
	var folder_path := String(params.get("path", "res://"))
	var file_system := EditorInterface.get_resource_filesystem()
	var folder := file_system.get_filesystem_path(folder_path)
	if folder == null:
		return WingmanError.new("FOLDER_NOT_FOUND", "No folder '%s' in the project." % folder_path)
	var name_filter := String(params.get("filter", "*"))
	var limit := int(params.get("limit", DEFAULT_LIST_LIMIT))
	var offset := int(params.get("offset", 0))
	var entries: Array[String] = []
	_collect_files(folder, bool(params.get("recursive", true)), name_filter, entries)
	var result := {"path": folder_path, "files": entries.slice(offset, offset + limit), "total": entries.size()}
	if entries.size() > offset + limit:
		result["next_offset"] = offset + limit
		result["note"] = "More entries follow: call again with offset %d, or use a narrower path or filter." % (offset + limit)
	return result


func _collect_files(folder: EditorFileSystemDirectory, recursive: bool, name_filter: String, entries: Array[String]) -> void:
	for file_index in folder.get_file_count():
		var file_name := folder.get_file(file_index)
		if file_name.matchn(name_filter):
			entries.append("%s (%s)" % [folder.get_file_path(file_index), folder.get_file_type(file_index)])
	if not recursive:
		for subfolder_index in folder.get_subdir_count():
			entries.append(folder.get_subdir(subfolder_index).get_path() + " (folder)")
		return
	for subfolder_index in folder.get_subdir_count():
		var subfolder := folder.get_subdir(subfolder_index)
		if subfolder.get_name() == ".godot":
			continue
		_collect_files(subfolder, recursive, name_filter, entries)


func _read_file(params: Dictionary) -> Variant:
	var file_path := String(params.get("path", ""))
	if not FileAccess.file_exists(file_path):
		return WingmanError.new("FILE_NOT_FOUND", "No file at '%s'." % file_path)
	if not TEXT_FILE_EXTENSIONS.has(file_path.get_extension().to_lower()):
		return WingmanError.new("NOT_TEXT", "'%s' is not a text file." % file_path, "Images and other binary files cannot be read as text. Use get_resource_properties for resources.")
	return {"path": file_path, "content": FileAccess.get_file_as_string(file_path)}


func _write_file(params: Dictionary) -> Variant:
	var file_path := String(params.get("path", ""))
	if not file_path.begins_with("res://"):
		return WingmanError.new("INVALID_PATH", "Paths must start with res://.")
	if file_path.get_extension() in ["gd", "cs"]:
		return WingmanError.new("USE_SCRIPT_TOOLS", "Use create_script or edit_script for scripts; they also check for errors.")
	if ProjectPath.is_protected(file_path, _context.addon_directory):
		return WingmanError.new("PROTECTED", "'%s' cannot be written with this tool." % file_path, "For project settings use set_project_settings.")
	if OpenSceneSnapshots.get_unsaved_scene_paths().has(file_path):
		return WingmanError.new("UNSAVED_CHANGES", "'%s' is open with unsaved changes." % file_path, "Save it with save_scene or close it first, or change it with the scene tools.")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(file_path.get_base_dir()))
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		return WingmanError.new("WRITE_FAILED", "Could not write '%s': %s." % [file_path, error_string(FileAccess.get_open_error())])
	file.store_string(String(params.get("content", "")))
	file.close()
	await _make_files_known(PackedStringArray([file_path]))
	# Godot keeps loaded resources and open scenes in memory, and would write those back.
	if EditorInterface.get_open_scenes().has(file_path) or ResourceLoader.has_cached(file_path):
		await _context.session.refresh_editor_after_file_changes([file_path])
	return {"written": file_path}


## Searches the text of project files. `query` is plain text unless `regex` is true.
func _search_project(params: Dictionary) -> Variant:
	var query := String(params.get("query", ""))
	if query == "":
		return WingmanError.new("EMPTY_QUERY", "query is empty.")
	var pattern: RegEx = null
	if bool(params.get("regex", false)):
		pattern = RegEx.create_from_string(query)
		if pattern == null or not pattern.is_valid():
			return WingmanError.new("INVALID_REGEX", "'%s' is not a valid regular expression." % query)
	var file_filter := String(params.get("file_filter", "*"))
	var limit := int(params.get("limit", DEFAULT_SEARCH_LIMIT))
	var lowercase_query := query.to_lower()

	var matches: Array[String] = []
	for file_path in _list_text_files("res://", file_filter):
		var lines := FileAccess.get_file_as_string(file_path).split("\n")
		for line_index in lines.size():
			var line := lines[line_index]
			var is_match := pattern.search(line) != null if pattern != null else line.to_lower().contains(lowercase_query)
			if is_match:
				matches.append("%s:%d: %s" % [file_path, line_index + 1, line.strip_edges().left(200)])
				if matches.size() >= limit:
					return {"matches": matches, "note": "Stopped at %d matches." % limit}
	return {"matches": matches}


func _list_text_files(folder_path: String, file_filter: String) -> Array[String]:
	return _list_files_with_extensions(folder_path, TEXT_FILE_EXTENSIONS, file_filter)


func _list_files_with_extensions(folder_path: String, extensions: Array, file_filter := "*") -> Array[String]:
	var files: Array[String] = []
	var folder := DirAccess.open(folder_path)
	if folder == null:
		return files
	for file_name in folder.get_files():
		if extensions.has(file_name.get_extension().to_lower()) and file_name.matchn(file_filter) and file_name.get_extension() != "import":
			files.append(folder_path.path_join(file_name))
	for subfolder_name in folder.get_directories():
		if subfolder_name.begins_with("."):
			continue
		files.append_array(_list_files_with_extensions(folder_path.path_join(subfolder_name), extensions, file_filter))
	return files

#endregion


#region Moving and deleting

func _move_file(params: Dictionary) -> Variant:
	var old_path := ProjectPath.to_real_case(String(params.get("from", "")))
	var new_path := String(params.get("to", ""))
	if not FileAccess.file_exists(old_path) and not DirAccess.dir_exists_absolute(old_path):
		return WingmanError.new("FILE_NOT_FOUND", "Nothing at '%s'." % old_path)
	if FileAccess.file_exists(new_path) or DirAccess.dir_exists_absolute(new_path):
		return WingmanError.new("ALREADY_EXISTS", "'%s' already exists." % new_path)
	if not old_path.begins_with("res://") or not new_path.begins_with("res://"):
		return WingmanError.new("INVALID_PATH", "Both paths must start with res://.")
	if ProjectPath.holds_protected(old_path, _context.addon_directory) or ProjectPath.is_protected(new_path, _context.addon_directory):
		return WingmanError.new("PROTECTED", "The project file, the addon and Godot's own folder cannot be moved or replaced.")

	var is_folder := DirAccess.dir_exists_absolute(old_path)
	var unsaved_scene := _find_unsaved_scene_using(old_path, is_folder)
	if unsaved_scene != "":
		return WingmanError.new("UNSAVED_CHANGES", "The open scene '%s' uses '%s' and has unsaved changes." % [unsaved_scene, old_path], "Save it with save_scene (or close it) first.")
	# Taken before the move: afterwards nothing can be loaded from the old path.
	var loaded_resources := _get_loaded_resources(old_path)

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(new_path.get_base_dir()))
	var move_error := DirAccess.rename_absolute(old_path, new_path)
	if move_error != OK:
		return WingmanError.new("MOVE_FAILED", "Could not move '%s': %s." % [old_path, error_string(move_error)])
	for companion_suffix in COMPANION_SUFFIXES:
		if FileAccess.file_exists(old_path + companion_suffix):
			DirAccess.rename_absolute(old_path + companion_suffix, new_path + companion_suffix)

	# What the editor has in memory must know the new path too, or the next save would write
	# the old one again (or, for an open scene, the old file).
	for loaded_path: String in loaded_resources:
		loaded_resources[loaded_path].take_over_path(new_path + loaded_path.trim_prefix(old_path))
	for scene_root in OpenSceneSnapshots.get_open_scene_roots():
		if scene_root.scene_file_path == old_path or scene_root.scene_file_path.begins_with(old_path + "/"):
			scene_root.scene_file_path = new_path + scene_root.scene_file_path.trim_prefix(old_path)

	var project_file_before := FileAccess.get_file_as_string("res://project.godot")
	var updated_files := _replace_references(old_path, new_path, is_folder)
	if updated_files.has("res://project.godot"):
		_context.session.apply_changed_project_settings(project_file_before, FileAccess.get_file_as_string("res://project.godot"))
	await _context.session.refresh_editor_after_file_changes(updated_files.filter(func(file_path: String) -> bool:
		return file_path.get_extension() != "import" and file_path != "res://project.godot"))
	return {"moved": old_path, "to": new_path, "references_updated_in": updated_files}


## An open scene with changes that are not on disk yet, that is the moved file or uses it.
func _find_unsaved_scene_using(path: String, is_folder: bool) -> String:
	var open_scenes: Array[String] = []
	open_scenes.assign(EditorInterface.get_open_scenes())
	var unsaved_texts := OpenSceneSnapshots.read_unsaved_scenes(open_scenes)
	var reference := _reference_pattern(path, is_folder)
	for scene_path: String in unsaved_texts:
		if scene_path == path or scene_path.begins_with(path + "/"):
			return scene_path
		if not _find_references(unsaved_texts[scene_path].get_string_from_utf8(), path, reference).is_empty():
			return scene_path
	return ""


## Path -> resource, for the file (or every file in the folder) that Godot has in memory.
func _get_loaded_resources(path: String) -> Dictionary:
	var loaded_resources := {}
	var file_paths: Array[String] = [path]
	if DirAccess.dir_exists_absolute(path):
		file_paths.clear()
		var folders: Array[String] = [path]
		while not folders.is_empty():
			var folder: String = folders.pop_back()
			for file_name in DirAccess.get_files_at(folder):
				file_paths.append(folder.path_join(file_name))
			for subfolder_name in DirAccess.get_directories_at(folder):
				folders.append(folder.path_join(subfolder_name))
	for file_path in file_paths:
		if ResourceLoader.has_cached(file_path):
			loaded_resources[file_path] = load(file_path)
	return loaded_resources


## Replaces "res://old" with "res://new" in every text file that mentions it.
func _replace_references(old_path: String, new_path: String, is_folder: bool) -> Array[String]:
	var updated_files: Array[String] = []
	var reference := _reference_pattern(old_path, is_folder)
	for file_path in _list_text_files("res://", "*"):
		var content := FileAccess.get_file_as_string(file_path)
		var references := _find_references(content, old_path, reference)
		var new_content := ""
		var copied_up_to := 0
		for found in references:
			new_content += content.substr(copied_up_to, found.get_start() - copied_up_to) + new_path
			copied_up_to = found.get_end()
		new_content = _update_relative_references(new_content + content.substr(copied_up_to), file_path, old_path, new_path)
		if new_content == content:
			continue
		var file := FileAccess.open(file_path, FileAccess.WRITE)
		if file == null:
			continue
		file.store_string(new_content)
		file.close()
		updated_files.append(file_path)
	return updated_files


## The places in a text that really mean `path`. "res://a.txt" is also the start of
## "res://a.txt copy.txt", another file with a space in its name.
func _find_references(content: String, path: String, reference: RegEx) -> Array[RegExMatch]:
	var references: Array[RegExMatch] = []
	for found in reference.search_all(content):
		if content.substr(found.get_end(), 1) == " ":
			var rest := content.substr(found.get_end(), 200)
			for closing_character in ["\"", "'", "\n", "\r", "`", "]", "<"]:
				rest = rest.get_slice(closing_character, 0)
			if FileAccess.file_exists(path + rest):
				continue
		references.append(found)
	return references


## Relative paths in scripts that would point at nothing after a move become full paths:
## in files that name the moved one, and in the moved files themselves.
func _update_relative_references(content: String, file_path: String, old_path: String, new_path: String) -> String:
	if not SCRIPT_EXTENSIONS.has(file_path.get_extension()):
		return content
	var path_before := file_path
	if file_path == new_path or file_path.begins_with(new_path + "/"):
		path_before = old_path + file_path.trim_prefix(new_path)
	var new_content := ""
	var copied_up_to := 0
	for found in RELATIVE_REFERENCE.search_all(content):
		var target_path := path_before.get_base_dir().path_join(found.get_string(1)).simplify_path()
		if target_path == old_path or target_path.begins_with(old_path + "/"):
			target_path = new_path + target_path.trim_prefix(old_path)
		var still_right := file_path.get_base_dir().path_join(found.get_string(1)).simplify_path() == target_path
		if still_right or not FileAccess.file_exists(target_path):
			continue
		new_content += content.substr(copied_up_to, found.get_start(1) - copied_up_to) + target_path
		copied_up_to = found.get_end(1)
	return new_content + content.substr(copied_up_to)


## Matches references to a file or folder, but not to another one whose name only starts
## the same: moving "res://zone" must leave "res://zone_old" alone.
func _reference_pattern(path: String, is_folder: bool) -> RegEx:
	var escaped_path := path
	for special_character in ["\\", ".", "^", "$", "|", "?", "*", "+", "(", ")", "[", "]", "{", "}"]:
		escaped_path = escaped_path.replace(special_character, "\\" + special_character)
	# A folder name is followed by "/", or by what closes a path in text. A file name ends
	# where no name character or further extension follows, so "[img]res://a.png[/img]"
	# counts and "res://a.png.bak" does not.
	var ending := "(?=/|[\"'`\\\\\\[\\]<>]|::|\\r|\\n|$)" if is_folder else "(?![\\w~-]|\\.\\w)"
	return RegEx.create_from_string(escaped_path + ending)


func _delete_file(params: Dictionary) -> Variant:
	var file_path := ProjectPath.to_real_case(String(params.get("path", "")))
	if not FileAccess.file_exists(file_path) and not DirAccess.dir_exists_absolute(file_path):
		return WingmanError.new("FILE_NOT_FOUND", "Nothing at '%s'." % file_path)
	if ProjectPath.holds_protected(file_path, _context.addon_directory):
		return WingmanError.new("PROTECTED", "'%s' cannot be deleted with this tool." % file_path)

	var users := _find_files_referencing(file_path)
	if not users.is_empty() and not bool(params.get("force", false)):
		return WingmanError.new("STILL_USED", "'%s' is still used by: %s" % [file_path, ", ".join(users)], "Remove those references first, or pass force: true.")

	var trash_error := OS.move_to_trash(ProjectSettings.globalize_path(file_path))
	if trash_error != OK:
		return WingmanError.new("DELETE_FAILED", "Could not move '%s' to the trash: %s." % [file_path, error_string(trash_error)])
	for companion_suffix in COMPANION_SUFFIXES:
		if FileAccess.file_exists(file_path + companion_suffix):
			OS.move_to_trash(ProjectSettings.globalize_path(file_path + companion_suffix))
	EditorInterface.get_resource_filesystem().scan()
	return {"moved_to_trash": file_path, "note": "The file can be restored from the operating system's trash."}


func _find_files_referencing(file_path: String) -> Array[String]:
	var users: Array[String] = []
	var uids := _find_uids(file_path)
	var reference := _reference_pattern(file_path, DirAccess.dir_exists_absolute(file_path))
	for candidate_path in _list_text_files("res://", "*"):
		if candidate_path == file_path or candidate_path.begins_with(_context.addon_directory + "/"):
			continue
		var content := FileAccess.get_file_as_string(candidate_path)
		if _mentions_uid(content, uids) or not _find_references(content, file_path, reference).is_empty() or _has_relative_reference(content, candidate_path, file_path):
			users.append(candidate_path)
	# Binary scenes and resources have no text to search.
	for candidate_path in _list_files_with_extensions("res://", BINARY_RESOURCE_EXTENSIONS):
		for dependency in ResourceLoader.get_dependencies(candidate_path):
			var used_path := dependency.get_slice("::", dependency.get_slice_count("::") - 1)
			if candidate_path != file_path and (used_path == file_path or used_path.begins_with(file_path + "/")):
				users.append(candidate_path)
				break
	return users


## The "uid://..." names of a file, or of every file in a folder. Godot stores autoloads and the
## main scene that way.
func _find_uids(path: String) -> PackedStringArray:
	var uids := PackedStringArray()
	if DirAccess.dir_exists_absolute(path):
		for file_name in DirAccess.get_files_at(path):
			uids.append_array(_find_uids(path.path_join(file_name)))
		for folder_name in DirAccess.get_directories_at(path):
			uids.append_array(_find_uids(path.path_join(folder_name)))
		return uids
	var uid := ResourceLoader.get_resource_uid(path) if ResourceLoader.exists(path) else ResourceUID.INVALID_ID
	if uid != ResourceUID.INVALID_ID:
		uids.append(ResourceUID.id_to_text(uid))
	return uids


func _mentions_uid(content: String, uids: PackedStringArray) -> bool:
	if uids.is_empty() or not content.contains("uid://"):
		return false
	for found in UID_REFERENCE.search_all(content):
		if uids.has(found.get_string()):
			return true
	return false


## Scripts and shaders can also name a file next to them: preload("player.gd"), extends "../unit.gd".
func _has_relative_reference(content: String, candidate_path: String, file_path: String) -> bool:
	if not SCRIPT_EXTENSIONS.has(candidate_path.get_extension()):
		return false
	for found in RELATIVE_REFERENCE.search_all(content):
		var target_path := candidate_path.get_base_dir().path_join(found.get_string(1)).simplify_path()
		if target_path == file_path or target_path.begins_with(file_path + "/"):
			return true
	return false


func _create_folder(params: Dictionary) -> Variant:
	var folder_path := String(params.get("path", ""))
	if not folder_path.begins_with("res://"):
		return WingmanError.new("INVALID_PATH", "Paths must start with res://.")
	var create_error := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(folder_path))
	if create_error != OK:
		return WingmanError.new("CREATE_FAILED", "Could not create '%s': %s." % [folder_path, error_string(create_error)])
	EditorInterface.get_resource_filesystem().scan()
	return {"created": folder_path}

#endregion


func _get_dependencies(params: Dictionary) -> Variant:
	var file_path := ProjectPath.to_real_case(String(params.get("path", "")))
	if not ResourceLoader.exists(file_path):
		return WingmanError.new("FILE_NOT_FOUND", "No resource at '%s'." % file_path)
	var dependencies: Array[String] = []
	for dependency in ResourceLoader.get_dependencies(file_path):
		# Entries look like "uid://...::Type::res://path"; the path is the last part.
		dependencies.append(dependency.get_slice("::", dependency.get_slice_count("::") - 1))
	return {"path": file_path, "uses": dependencies, "used_by": _find_files_referencing(file_path)}


func _reimport_files(params: Dictionary) -> Variant:
	var file_paths := PackedStringArray(params.get("paths", []))
	if file_paths.is_empty():
		return WingmanError.new("NO_FILES", "paths is empty.")
	for file_path in file_paths:
		if not FileAccess.file_exists(file_path):
			return WingmanError.new("FILE_NOT_FOUND", "No file at '%s'." % file_path)
	var file_system := EditorInterface.get_resource_filesystem()
	var newly_found := await _make_files_known(file_paths)
	var known_files := PackedStringArray()
	for file_path in file_paths:
		if not newly_found.has(file_path):
			known_files.append(file_path)
	if not known_files.is_empty():
		file_system.reimport_files(known_files)
	var types := {}
	for file_path in file_paths:
		var file_type := file_system.get_file_type(file_path)
		types[file_path] = file_type if file_type != "" else "not a resource (not importable)"
	return {"imported": types}


## Tells the editor about new or changed files. Files in folders it has not scanned yet
## (for example a folder just created by a script) need a full scan, which also imports
## new assets. Returns the files that were found by that scan.
func _make_files_known(file_paths: PackedStringArray) -> PackedStringArray:
	var file_system := EditorInterface.get_resource_filesystem()
	var unknown_files := PackedStringArray()
	for file_path in file_paths:
		if file_system.get_filesystem_path(file_path.get_base_dir()) == null or file_system.get_file_type(file_path) == "":
			unknown_files.append(file_path)
	for file_path in file_paths:
		if not unknown_files.has(file_path):
			file_system.update_file(file_path)
	if unknown_files.is_empty():
		return unknown_files
	var scene_tree: SceneTree = _context.get_scene_tree()
	# A scan already running (move_file starts one) may be past the new files, and scan()
	# does nothing during it, so ask again once it ends. Some kinds of file never get a
	# type: after a few scans they are not worth waiting for.
	var waited_seconds := 0.0
	var scan_count := 0
	var is_resource := ResourceLoader.get_recognized_extensions_for_type("Resource").has(unknown_files[0].get_extension().to_lower())
	var maximum_scans := MAXIMUM_SCANS_FOR_RESOURCES if is_resource else MAXIMUM_SCANS
	while waited_seconds < MAXIMUM_SCAN_WAIT_SECONDS:
		if not file_system.is_scanning():
			if file_system.get_file_type(unknown_files[0]) != "" or scan_count == maximum_scans:
				break
			file_system.scan()
			scan_count += 1
		await scene_tree.create_timer(SCAN_POLL_SECONDS).timeout
		waited_seconds += SCAN_POLL_SECONDS
	return unknown_files
