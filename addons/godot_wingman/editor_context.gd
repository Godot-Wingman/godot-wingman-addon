@tool
extends RefCounted
## Shared objects and helpers that every request handler needs.
##
## One instance is created by the plugin and passed to each handler group, so the
## handlers do not need to know how the plugin is put together.

const WingmanError := preload("utils/wingman_error.gd")
const ValueCodec := preload("utils/value_codec.gd")
const NodeSearch := preload("utils/node_search.gd")
const OutsideChanges := preload("utils/outside_changes.gd")
const OpenSceneSnapshots := preload("session/open_scene_snapshots.gd")

var plugin: EditorPlugin
## Collects editor output. Null on Godot versions older than 4.5 (no Logger class).
var log_capture: Object
var addon_version: String
## Folder of the addon, for example "res://addons/godot_wingman".
var addon_directory: String
## Connection to the running game (bridge/game_debugger_bridge.gd). Set by the plugin.
var game_bridge: EditorDebuggerPlugin
## Permissions, activity list and checkpoints (session/wingman_session.gd). Set by the plugin.
var session: RefCounted


func _init(owning_plugin: EditorPlugin, captured_logs: Object, version: String, directory: String) -> void:
	plugin = owning_plugin
	log_capture = captured_logs
	addon_version = version
	addon_directory = directory


func get_edited_scene_root() -> Node:
	return EditorInterface.get_edited_scene_root()


func get_undo_redo() -> EditorUndoRedoManager:
	return EditorInterface.get_editor_undo_redo()


func get_scene_tree() -> SceneTree:
	return plugin.get_tree()


## Finds a node in the edited scene. `node_path` is relative to the scene root;
## "." or "" means the root itself. Returns a WingmanError when the node is missing.
func find_node_in_edited_scene(node_path: String) -> Variant:
	var scene_root := get_edited_scene_root()
	if scene_root == null:
		return WingmanError.new("NO_OPEN_SCENE", "No scene is open in the editor.", "Open a scene first.")
	var found_node := NodeSearch.find_node(scene_root, node_path)
	if found_node == null and OpenSceneSnapshots.is_file_new(scene_root.scene_file_path) and OutsideChanges.has_node_in_file(scene_root, node_path):
		return WingmanError.new(
			"SCENE_CHANGED_OUTSIDE",
			"The file '%s' has a node at '%s', but the scene open in the editor does not: the file was changed outside Godot." % [scene_root.scene_file_path, node_path],
			"Call open_scene with this path to load a changed file, then repeat the call. If the node is still missing, the open scene has unsaved changes: close_scene with discard_changes: true loses them, so ask the person first. save_scene would write the open scene over the file."
		)
	if found_node == null:
		var similar_paths := NodeSearch.find_similar_node_paths(scene_root, node_path)
		var hint := "Paths are relative to the scene root, for example \"Player/Sprite2D\". Use get_scene_tree to see the paths."
		if not similar_paths.is_empty():
			hint = "Did you mean: %s? " % ", ".join(similar_paths) + hint
		return WingmanError.new(
			"NODE_NOT_FOUND",
			"No node at '%s' in the scene '%s'." % [node_path, scene_root.scene_file_path],
			hint
		)
	return found_node


## An error when saving would write an open scene over a file that another program changed.
func check_scene_conflicts() -> Variant:
	var conflicts := OpenSceneSnapshots.find_conflicts()
	if conflicts.is_empty():
		return null
	return describe_scene_conflict(conflicts[0])


func describe_scene_conflict(scene_path: String) -> WingmanError:
	return WingmanError.new(
		"SCENE_CHANGED_OUTSIDE",
		"The file '%s' was changed outside Godot since the scene was opened, so saving would undo that change." % scene_path,
		"Keep the file: close_scene with discard_changes: true (loses the unsaved changes, so ask the person first), then open_scene. Keep the open scene: save_scene with overwrite: true."
	)


## Like find_node_in_edited_scene(), for tools that change the node: also an error when the
## change would look right now but be gone after saving and opening the scene.
func find_node_to_change(node_path: String) -> Variant:
	var node: Variant = find_node_in_edited_scene(node_path)
	if node is WingmanError:
		return node
	var problem: Variant = find_saving_problem(node)
	return problem if problem != null else node


## For deleting, moving and renaming: those are also lost for nodes that come from another
## scene, even with Editable Children on.
func find_node_to_restructure(node_path: String) -> Variant:
	var node: Variant = find_node_in_edited_scene(node_path)
	if node is WingmanError:
		return node
	var scene_root := get_edited_scene_root()
	if node == scene_root:
		return node
	var source_scene := ""
	if node.owner != null and node.owner != scene_root:
		source_scene = node.owner.scene_file_path
	else:
		var base_scene := get_origin_state(scene_root)
		if base_scene != null and _find_in_scene_state(base_scene, scene_root.get_path_to(node)) >= 0:
			source_scene = get_base_scene_path(scene_root)
	if source_scene == "":
		return node
	return WingmanError.new(
		"NODE_FROM_OTHER_SCENE",
		"%s comes from %s, so it cannot be deleted, moved or renamed here: it would be back after saving." % [describe_node_path(node), source_scene],
		"Do it in that scene (open_scene, this changes every copy), or hide the node here with set_properties."
	)


## A node inside an instanced scene is only saved with this scene when Editable Children is on.
## Returns null when a change to `node` will be saved.
func find_saving_problem(node: Node) -> WingmanError:
	var scene_root := get_edited_scene_root()
	var instance_root := node.owner
	while node != scene_root and instance_root != null and instance_root != scene_root:
		if not scene_root.is_editable_instance(instance_root):
			var instance_path := describe_node_path(instance_root)
			return WingmanError.new(
				"NOT_SAVED_HERE",
				"%s is part of %s, which is placed here as %s. A change to it would be lost when this scene is saved." % [describe_node_path(node), instance_root.scene_file_path, instance_path],
				"To change every copy, open_scene %s and change it there. To change only this copy, first turn on Editable Children with execute_editor_script: scene_root.set_editable_instance(node(%s), true)" % [instance_root.scene_file_path, JSON.stringify(instance_path)]
			)
		instance_root = instance_root.owner
	return null


## What the scene file says that a node comes from: its own file for an instance, the scene it
## inherits for the root of the open scene. Null when there is none.
func get_origin_state(node: Node) -> SceneState:
	var origin_path := get_base_scene_path(node) if node == get_edited_scene_root() else node.scene_file_path
	var packed_scene := load(origin_path) as PackedScene if origin_path != "" and ResourceLoader.exists(origin_path) else null
	return packed_scene.get_state() if packed_scene != null else null


## The scene that the open scene inherits from, or "".
func get_base_scene_path(scene_root: Node) -> String:
	if scene_root.scene_file_path == "" or not ResourceLoader.exists(scene_root.scene_file_path):
		return ""
	var packed_scene := load(scene_root.scene_file_path) as PackedScene
	if packed_scene == null or packed_scene.get_state().get_node_count() == 0:
		return ""
	var base_scene := packed_scene.get_state().get_node_instance(0)
	return base_scene.resource_path if base_scene != null else ""


## Index of a node in a packed scene, or -1. `path` is relative to the scene root.
func _find_in_scene_state(state: SceneState, path: NodePath) -> int:
	var wanted_path := String(path).trim_prefix("./")
	for node_index in state.get_node_count():
		if String(state.get_node_path(node_index)).trim_prefix("./") == wanted_path:
			return node_index
	return -1


## The groups a node gets from the scene it comes from (an instance or the inherited scene).
## A scene file can add groups to such a node but not take these away.
func get_groups_from_other_scene(node: Node) -> PackedStringArray:
	var groups := PackedStringArray()
	for origin in _find_origins(node):
		groups.append_array(origin[0].get_node_groups(origin[1]))
	return groups


## The value a property has in the scene a node comes from, as [value], or [] when that scene
## does not set it.
func find_value_from_other_scene(node: Node, property_name: String) -> Array:
	var values := []
	for origin in _find_origins(node):
		var state: SceneState = origin[0]
		for property_index in state.get_node_property_count(origin[1]):
			if state.get_node_property_name(origin[1], property_index) == property_name:
				values = [state.get_node_property_value(origin[1], property_index)]
	return values


## Where a node comes from besides the open scene, as [scene state, index of the node in it].
func _find_origins(node: Node) -> Array:
	var scene_root := get_edited_scene_root()
	var origins := []
	var found_origins := []
	if node == scene_root or node.owner == scene_root:
		origins.append([scene_root, get_origin_state(scene_root)])
	elif node.owner != null:
		origins.append([node.owner, get_origin_state(node.owner)])
	if node != scene_root and node.scene_file_path != "":
		origins.append([node, get_origin_state(node)])
	for origin in origins:
		var state: SceneState = origin[1]
		if state == null:
			continue
		var node_index := _find_in_scene_state(state, origin[0].get_path_to(node))
		if node_index >= 0:
			found_origins.append([state, node_index])
	return found_origins


## Calls an EditorInterface method that may not exist in older Godot versions.
## Calling it directly would stop the whole addon from compiling there.
func call_editor_interface(method_name: String, arguments: Array = [], fallback: Variant = null) -> Variant:
	if EditorInterface.has_method(method_name):
		return EditorInterface.callv(method_name, arguments)
	return fallback


func describe_node_path(node: Node) -> String:
	return ValueCodec.describe_node_path(node, get_edited_scene_root())


## Id of the next log entry, or 0 when logs are not captured.
func get_next_log_id() -> int:
	if log_capture == null:
		return 0
	return log_capture.get_next_entry_id()


## Entries logged since `from_id`, filtered by level. Empty when logs are not captured.
func get_logs_since(from_id: int, levels: Array = []) -> Array:
	if log_capture == null:
		return []
	return log_capture.get_entries(from_id, levels, "", 0)


## For tools that save a new resource file: an error when the file is already there.
func find_overwrite_problem(save_path: String, params: Dictionary) -> WingmanError:
	if save_path == "" or not FileAccess.file_exists(save_path) or bool(params.get("overwrite", false)):
		return null
	return WingmanError.new("ALREADY_EXISTS", "'%s' already exists." % save_path, "Choose another path, change it with set_resource_properties, or pass overwrite: true to replace it everywhere it is used.")


## After a resource file was replaced: open scenes still hold the old one, which no longer
## belongs to the file, and would save it inside themselves.
func replace_in_open_scenes(old_resource: Resource, new_resource: Resource) -> void:
	if old_resource == null:
		return
	var seen_resources := {}
	for scene_root in OpenSceneSnapshots.get_open_scene_roots():
		for node in [scene_root] + scene_root.find_children("*", "", true, false):
			_replace_in_object(node, old_resource, new_resource, seen_resources)


func _replace_in_object(object: Object, old_resource: Resource, new_resource: Resource, seen_resources: Dictionary) -> void:
	for property in object.get_property_list():
		if property["type"] != TYPE_OBJECT or int(property["usage"]) & PROPERTY_USAGE_STORAGE == 0:
			continue
		var value: Variant = object.get(property["name"])
		if value == old_resource:
			object.set(property["name"], new_resource)
		elif value is Resource and not value is Script and not seen_resources.has(value):
			seen_resources[value] = true
			_replace_in_object(value, old_resource, new_resource, seen_resources)
