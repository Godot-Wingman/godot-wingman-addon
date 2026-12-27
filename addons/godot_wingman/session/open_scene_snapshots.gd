@tool
extends RefCounted
## The scenes that are open in the editor with changes not saved to disk yet, as the text
## saving them would write. Most changes of an AI only exist there, so without this a
## checkpoint would miss them.
##
## The text keeps the ids of the file on disk where it can, so that a scene nobody
## touched gives the same text every time.

const SceneDiff := preload("../utils/scene_diff.gd")

const TEMPORARY_PATH := "res://.godot/godot_wingman/open_scene.tscn"

## Only Godot 4.7 and newer say which scenes are unsaved. On older versions every open scene
## is compared with its file.
static var _can_ask_editor := EditorInterface.has_method("get_unsaved_scenes")

## Scene path -> {"hash": of its file when it was opened or saved here, "root_id": instance id of its
## root then, "change_count": see _get_change_count()}, to know a change from outside. The last two are
## missing while the scene was not on screen yet.
static var _known_files := {}


## Scene path -> its text (PackedByteArray), for the scenes among `wanted_paths`. Scenes that were never saved have no path and
## are left out; so are binary scenes (.scn).
static func read_unsaved_scenes(wanted_paths: Array[String]) -> Dictionary:
	var texts := {}
	var unsaved_paths := PackedStringArray(EditorInterface.call("get_unsaved_scenes") if _can_ask_editor else [])
	if _can_ask_editor and unsaved_paths.is_empty():
		return texts
	for scene_root in get_open_scene_roots():
		var scene_path := scene_root.scene_file_path
		if scene_path.get_extension() != "tscn" or not wanted_paths.has(scene_path):
			continue
		if _can_ask_editor and not unsaved_paths.has(scene_path):
			continue
		if not _can_ask_editor and scene_root == EditorInterface.get_edited_scene_root() and is_file_new(scene_path) and not _has_unsaved_changes(scene_root):
			continue  # Only the file is different: another program changed it.
		var text := _write_scene_text(scene_root)
		var saved_text := FileAccess.get_file_as_string(scene_path)
		if text != "" and (_can_ask_editor or not SceneDiff.compare(saved_text, text).is_empty()):
			texts[scene_path] = _keep_saved_ids(text, saved_text).to_utf8_buffer()
	return texts


## Paths of the open scenes with changes that are not on disk, also on Godot versions that do
## not list them. There a binary scene (.scn) cannot be compared, so it is left out.
static func get_unsaved_scene_paths() -> PackedStringArray:
	if _can_ask_editor:
		return PackedStringArray(EditorInterface.call("get_unsaved_scenes"))
	var open_scenes: Array[String] = []
	open_scenes.assign(EditorInterface.get_open_scenes())
	return PackedStringArray(read_unsaved_scenes(open_scenes).keys())


## True when the file of the scene on screen was changed by another program, and loading it again
## loses nothing: the scene has no unsaved changes.
static func is_file_changed_outside(scene_path: String) -> bool:
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null or scene_root.scene_file_path != scene_path or scene_path.get_extension() != "tscn":
		return false
	if not is_file_new(scene_path) or _has_unsaved_changes(scene_root):
		return false
	var text := _write_scene_text(scene_root)
	return text != "" and not SceneDiff.compare(FileAccess.get_file_as_string(scene_path), text).is_empty()


## Scenes with unsaved changes whose file was changed by another program too: Godot would write the
## open scene over it when it saves, also before a run.
static func find_conflicts() -> PackedStringArray:
	var conflicts := PackedStringArray()
	if _can_ask_editor:
		for scene_path in get_unsaved_scene_paths():
			if is_file_new(scene_path):
				conflicts.append(scene_path)
		return conflicts
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root != null and is_file_new(scene_root.scene_file_path) and _has_unsaved_changes(scene_root):
		conflicts.append(scene_root.scene_file_path)
	return conflicts


static func _has_unsaved_changes(scene_root: Node) -> bool:
	if _can_ask_editor:
		return get_unsaved_scene_paths().has(scene_root.scene_file_path)
	return _get_change_count(scene_root) != _known_files.get(scene_root.scene_file_path, {}).get("change_count", -1)


## Goes up with every change that can be undone. Godot compares it the same way to know what is unsaved.
static func _get_change_count(scene_root: Node) -> int:
	var undo_redo := EditorInterface.get_editor_undo_redo()
	return undo_redo.get_history_undo_redo(undo_redo.get_object_history_id(scene_root)).get_version()


## True when the file is another one than when the scene was opened or saved here.
static func is_file_new(scene_path: String) -> bool:
	_notice_reloaded_scene()
	return _known_files.has(scene_path) and FileAccess.file_exists(scene_path) and _known_files[scene_path]["hash"] != FileAccess.get_md5(scene_path)


## Called when a scene was opened, loaded again or saved.
static func remember_file(scene_path: String) -> void:
	if scene_path == "":
		return
	_known_files[scene_path] = {"hash": FileAccess.get_md5(scene_path)}
	_notice_reloaded_scene()


## Godot and other tools load a scene again without a word, but then it has another root. The scene
## is as its file then.
static func _notice_reloaded_scene() -> void:
	var scene_root := EditorInterface.get_edited_scene_root()
	if scene_root == null or not _known_files.has(scene_root.scene_file_path):
		return
	var known_file: Dictionary = _known_files[scene_root.scene_file_path]
	if known_file.get("root_id") == scene_root.get_instance_id():
		return
	if known_file.has("root_id"):
		known_file["hash"] = FileAccess.get_md5(scene_root.scene_file_path)
	known_file["root_id"] = scene_root.get_instance_id()
	known_file["change_count"] = _get_change_count(scene_root)


## Called when another scene tab is shown: remembers the scenes that were just opened.
static func remember_opened_files() -> void:
	var open_scenes := EditorInterface.get_open_scenes()
	for scene_path: String in _known_files.keys():
		if not open_scenes.has(scene_path):
			_known_files.erase(scene_path)
	for scene_path in open_scenes:
		if not _known_files.has(scene_path):
			remember_file(scene_path)
	_notice_reloaded_scene()


## True only when Godot itself says so (4.7 and newer), never from comparing the text.
static func is_known_unsaved(scene_path: String) -> bool:
	return _can_ask_editor and get_unsaved_scene_paths().has(scene_path)


## Open scenes that were never saved, by the name of their root: no checkpoint has them.
static func get_never_saved_scenes() -> PackedStringArray:
	var root_names := PackedStringArray()
	for scene_root in get_open_scene_roots():
		if scene_root.scene_file_path == "":
			root_names.append(String(scene_root.name))
	return root_names


## Files with text typed in the Script editor that is not saved yet: no checkpoint has it.
static func get_unsaved_scripts() -> PackedStringArray:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null or not script_editor.has_method("get_unsaved_files"):
		return PackedStringArray()
	return PackedStringArray(script_editor.call("get_unsaved_files"))


static func get_open_scene_roots() -> Array[Node]:
	var scene_roots: Array[Node] = []
	if EditorInterface.has_method("get_open_scene_roots"):
		for scene_root: Variant in EditorInterface.call("get_open_scene_roots"):
			if is_instance_valid(scene_root):
				scene_roots.append(scene_root)
	elif EditorInterface.get_edited_scene_root() != null:
		scene_roots.append(EditorInterface.get_edited_scene_root())
	return scene_roots


static func _write_scene_text(scene_root: Node) -> String:
	var packed_scene := PackedScene.new()
	if packed_scene.pack(scene_root) != OK:
		return ""
	if ResourceSaver.save(packed_scene, TEMPORARY_PATH) != OK:
		return ""
	var text := FileAccess.get_file_as_string(TEMPORARY_PATH)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEMPORARY_PATH))
	return text


## Godot gives the scene no uid (it was written to a temporary path) and new random ids to
## the files it uses. Put back the uid and the ids from the file on disk; files that are not
## in there get an id made from their path.
static func _keep_saved_ids(text: String, saved_text: String) -> String:
	var header_end := text.find("]")
	var saved_uid := RegEx.create_from_string("^\\[gd_scene[^\\]]* uid=\"([^\"]+)\"").search(saved_text)
	if saved_uid != null and not text.left(header_end).contains(" uid=\""):
		text = text.insert(header_end, " uid=\"%s\"" % saved_uid.get_string(1))

	var saved_ids := {}
	for external in _find_external_resources(saved_text):
		saved_ids[external["path"]] = external["id"]
	for external in _find_external_resources(text):
		var old_id: String = external["id"]
		var new_id: String = saved_ids.get(external["path"], "w_" + String(external["path"]).md5_text().left(8))
		if new_id != old_id:
			text = text.replace(external["line"], String(external["line"]).replace(" id=\"%s\"" % old_id, " id=\"%s\"" % new_id))
			text = text.replace("ExtResource(\"%s\")" % old_id, "ExtResource(\"%s\")" % new_id)
	return text


static func _find_external_resources(text: String) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var path_attribute := RegEx.create_from_string(" path=\"([^\"]+)\"")
	var id_attribute := RegEx.create_from_string(" id=\"([^\"]+)\"")
	for line_match in RegEx.create_from_string("(?m)^\\[ext_resource [^\\n]*\\]").search_all(text):
		var line := line_match.get_string()
		var path := path_attribute.search(line)
		var id := id_attribute.search(line)
		if path != null and id != null:
			found.append({"line": line, "path": path.get_string(1), "id": id.get_string(1)})
	return found
