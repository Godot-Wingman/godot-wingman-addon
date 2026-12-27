@tool
extends RefCounted
## Files that changed without Godot: an AI's own file tools, another editor, git. Godot looks for
## them only when its window gets the focus, which does not happen while an AI works. Until then it
## knows no new classes and runs scripts and scenes as they were before.

const SCAN_TIMEOUT_MILLISECONDS := 30_000


## Loads the script again when its file has other text than the script in memory. Exported values of
## nodes that use it stay.
static func refresh_script(script_path: String) -> void:
	if script_path.get_extension() != "gd" or not ResourceLoader.has_cached(script_path) or not FileAccess.file_exists(script_path):
		return
	var script := load(script_path) as GDScript
	var text_on_disk := FileAccess.get_file_as_string(script_path)
	if script == null or _is_same_text(script.source_code, text_on_disk):
		return
	var text_before := script.source_code
	script.source_code = text_on_disk
	script.reload(true)
	_show_in_script_editor(script_path, text_before, text_on_disk)


## The script of the object and the scripts it extends.
static func refresh_scripts_of(object: Object) -> void:
	var script: Script = object.get_script()
	while script != null:
		var base_script := script.get_base_script()
		refresh_script(script.resource_path)
		script = base_script


## Makes Godot look through the project for new files and classes, and waits for it.
static func scan_project(tree: SceneTree) -> void:
	var file_system := EditorInterface.get_resource_filesystem()
	var deadline := Time.get_ticks_msec() + SCAN_TIMEOUT_MILLISECONDS
	# A scan that is already running may have passed the new file.
	while file_system.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	file_system.scan()
	await tree.process_frame
	while file_system.is_scanning() and Time.get_ticks_msec() < deadline:
		await tree.process_frame
	# Godot adds the new classes in the frame after the scan.
	for frame in 2:
		await tree.process_frame


## True when the scene's file has a node at `node_path` that the open scene does not have.
static func has_node_in_file(scene_root: Node, node_path: String) -> bool:
	if scene_root.scene_file_path == "" or not FileAccess.file_exists(scene_root.scene_file_path):
		return false
	var scene_on_disk := ResourceLoader.load(scene_root.scene_file_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if scene_on_disk == null:
		return false
	var state := scene_on_disk.get_state()
	for node_index in state.get_node_count():
		if String(state.get_node_path(node_index)).trim_prefix("./") == node_path:
			return true
	return false


static func _is_same_text(first: String, second: String) -> bool:
	return first == second or first.replace("\r\n", "\n") == second.replace("\r\n", "\n")


## Not when the person typed something there that is not saved yet.
static func _show_in_script_editor(script_path: String, text_before: String, new_text: String) -> void:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null:
		return
	var open_scripts := script_editor.get_open_scripts()
	var open_editors := script_editor.get_open_script_editors()
	for editor_index in mini(open_scripts.size(), open_editors.size()):
		var code_editor := open_editors[editor_index].get_base_editor()
		if open_scripts[editor_index].resource_path == script_path and code_editor is TextEdit and _is_same_text(code_editor.text, text_before):
			code_editor.text = new_text
			code_editor.tag_saved_version()
