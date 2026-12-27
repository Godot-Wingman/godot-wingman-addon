@tool
extends RefCounted
## Handlers of the "scene" toolset: reading the scene tree, opening and saving scenes,
## and adding, removing, moving, renaming and duplicating nodes.
##
## Every change goes through the editor's undo history, so Ctrl+Z works, and new nodes
## get the scene root as owner, so they are saved with the scene.

const WingmanError := preload("../utils/wingman_error.gd")
const ValueCodec := preload("../utils/value_codec.gd")
const NodePathUpdates := preload("../utils/node_path_updates.gd")
const ProjectPath := preload("../utils/project_path.gd")
const PropertyEditing := preload("../utils/property_editing.gd")
const OutsideChanges := preload("../utils/outside_changes.gd")
const OpenSceneSnapshots := preload("../session/open_scene_snapshots.gd")

const DEFAULT_TREE_DEPTH := 8
const MAX_TREE_NODES := 600

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("get_scene_tree", _get_scene_tree)
	dispatcher.register_method("open_scene", _open_scene)
	dispatcher.register_method("save_scene", _save_scene)
	dispatcher.register_method("create_scene", _create_scene)
	dispatcher.register_method("close_scene", _close_scene)
	dispatcher.register_method("add_node", _add_node)
	dispatcher.register_method("delete_nodes", _delete_nodes)
	dispatcher.register_method("duplicate_node", _duplicate_node)
	dispatcher.register_method("move_node", _move_node)
	dispatcher.register_method("rename_node", _rename_node)
	dispatcher.register_method("select_nodes", _select_nodes)
	dispatcher.register_method("batch_edit", _batch_edit)


#region Reading

func _get_scene_tree(params: Dictionary) -> Variant:
	var start_node: Variant = _context.find_node_in_edited_scene(String(params.get("node_path", ".")))
	if start_node is WingmanError:
		return start_node
	var scene_root: Node = _context.get_edited_scene_root()
	var max_depth := int(params.get("max_depth", DEFAULT_TREE_DEPTH))
	var tree_lines: Array[String] = []
	var node_counts := {"shown": 0, "total": 0}
	_append_tree_lines(start_node, scene_root, 0, max_depth, tree_lines, node_counts)
	var is_truncated: bool = node_counts["shown"] < node_counts["total"]
	var result := {
		"scene": scene_root.scene_file_path,
		"tree": "\n".join(tree_lines),
		"total_nodes": node_counts["total"],
		"shown_nodes": node_counts["shown"],
		"truncated": is_truncated,
	}
	if is_truncated:
		result["note"] = "Not every node is listed. Pass node_path to see one branch, or raise max_depth."
	return result


## Writes one line per node, indented by depth: "Name (Class) script=... instance=...",
## up to the depth and size limits. Counts every node, listed or not.
func _append_tree_lines(node: Node, scene_root: Node, depth: int, max_depth: int, tree_lines: Array[String], node_counts: Dictionary, shown_parent_path := "") -> void:
	node_counts["total"] += 1
	var is_listed: bool = depth <= max_depth and node_counts["shown"] < MAX_TREE_NODES
	if is_listed:
		node_counts["shown"] += 1
		tree_lines.append("  ".repeat(depth) + shown_parent_path + _describe_node_line(node, scene_root))

	var visible_children := _find_children_in_scene(node, scene_root)
	if is_listed and depth == max_depth and not visible_children.is_empty():
		tree_lines.append("  ".repeat(depth + 1) + "... %d children not shown" % visible_children.size())
	for child in visible_children:
		var hidden_parent_path := "" if child.get_parent() == node else "%s/" % node.get_path_to(child.get_parent())
		_append_tree_lines(child, scene_root, depth + 1, max_depth, tree_lines, node_counts, hidden_parent_path)


## The children a person sees in the Scene dock. Also what was added here under a node that is
## hidden inside an instanced scene, which the scene file does contain.
func _find_children_in_scene(node: Node, scene_root: Node) -> Array[Node]:
	var children_in_scene: Array[Node] = []
	for child in node.get_children():
		if _belongs_to_scene(child, scene_root):
			children_in_scene.append(child)
		else:
			children_in_scene.append_array(_find_children_in_scene(child, scene_root))
	return children_in_scene


func _describe_node_line(node: Node, scene_root: Node) -> String:
	var line := "%s (%s)" % [node.name, node.get_class()]
	var script: Script = node.get_script()
	if script != null:
		line += " script=%s" % (script.resource_path if script.resource_path != "" else "<built-in>")
	if node != scene_root and node.scene_file_path != "":
		line += " instance=%s" % node.scene_file_path
	var persistent_groups := node.get_groups().filter(func(group_name: StringName) -> bool: return not String(group_name).begins_with("_"))
	if not persistent_groups.is_empty():
		line += " groups=[%s]" % ", ".join(persistent_groups)
	if "visible" in node and node.get("visible") == false:
		line += " hidden"
	return line


## Nodes created internally by other nodes (or inside instanced scenes) are not part of
## the scene a person edits.
func _belongs_to_scene(node: Node, scene_root: Node) -> bool:
	return node.owner == scene_root or (node.owner != null and scene_root.is_editable_instance(node.owner))

#endregion


#region Scenes

func _open_scene(params: Dictionary) -> Variant:
	var scene_path := String(params.get("path", ""))
	if not ResourceLoader.exists(scene_path):
		return WingmanError.new("SCENE_NOT_FOUND", "No scene at '%s'." % scene_path, "Use list_files with filter \"*.tscn\" to find scenes.")
	if not load(scene_path) is PackedScene:
		return WingmanError.new("NOT_A_SCENE", "'%s' is not a scene." % scene_path, "Scripts are read with read_script; use list_files with filter \"*.tscn\" to find scenes.")
	var was_reloaded := false
	EditorInterface.open_scene_from_path(scene_path)
	await _context.get_scene_tree().process_frame
	if OpenSceneSnapshots.is_file_changed_outside(scene_path):
		ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_REPLACE)
		EditorInterface.reload_scene_from_path(scene_path)
		await _context.get_scene_tree().process_frame
		OpenSceneSnapshots.remember_file(scene_path)
		was_reloaded = true
	_show_matching_view()
	var result := {"opened": scene_path, "root": _describe_root()}
	if was_reloaded:
		result["note"] = "The scene was loaded again from its file."
	return result


## Shows the 2D view for a 2D scene and the 3D view for a 3D one, so the person sees what is being
## built. Only when the other view is on screen: a person who is in Script or Game stays there.
func _show_matching_view() -> void:
	var scene_root: Node = _context.get_edited_scene_root()
	var is_showing_2d: bool = EditorInterface.get_editor_viewport_2d().get_parent().is_visible_in_tree()
	var is_showing_3d: bool = EditorInterface.get_editor_viewport_3d(0).get_parent().is_visible_in_tree()
	if scene_root is CanvasItem and is_showing_3d:
		EditorInterface.set_main_screen_editor("2D")
	elif scene_root is Node3D and is_showing_2d:
		EditorInterface.set_main_screen_editor("3D")


func _save_scene(params: Dictionary) -> Variant:
	if _context.get_edited_scene_root() == null:
		return WingmanError.new("NO_OPEN_SCENE", "No scene is open.")
	var new_path := String(params.get("path", ""))
	if new_path != "":
		var scene_root: Node = _context.get_edited_scene_root()
		if not (new_path.ends_with(".tscn") or new_path.ends_with(".scn")):
			return WingmanError.new("INVALID_PATH", "The scene path must end with .tscn.", "For example \"res://levels/level_1.tscn\".")
		if new_path == scene_root.scene_file_path and OpenSceneSnapshots.is_file_new(new_path) and not bool(params.get("overwrite", false)):
			return _context.describe_scene_conflict(new_path)
		var is_another_file := new_path != scene_root.scene_file_path and FileAccess.file_exists(new_path)
		if is_another_file and not bool(params.get("overwrite", false)):
			return WingmanError.new("ALREADY_EXISTS", "'%s' already exists." % new_path, "Choose another path, or pass overwrite: true.")
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(new_path.get_base_dir()))
		EditorInterface.save_scene_as(new_path)
		# save_scene_as reports nothing, so look at what happened.
		if not FileAccess.file_exists(new_path) or scene_root.scene_file_path != new_path:
			return WingmanError.new("SAVE_FAILED", "The editor did not save the scene as '%s'." % new_path, "Read get_logs with levels [\"error\"] to see why.")
		return {"saved_as": new_path}
	var open_path: String = _context.get_edited_scene_root().scene_file_path
	if OpenSceneSnapshots.is_file_new(open_path) and not bool(params.get("overwrite", false)):
		return _context.describe_scene_conflict(open_path)
	var written_paths: Array[String] = []
	var note_written_path := func(written_path: String) -> void: written_paths.append(written_path)
	_context.plugin.scene_saved.connect(note_written_path)
	var save_error := EditorInterface.save_scene()
	_context.plugin.scene_saved.disconnect(note_written_path)
	if save_error != OK:
		return WingmanError.new("SAVE_FAILED", "Saving failed: %s." % error_string(save_error), "A new scene needs a path: pass path, for example \"res://levels/level_1.tscn\".")
	var saved_path: String = _context.get_edited_scene_root().scene_file_path
	# save_scene() also says OK when Godot refused to write the scene.
	if not written_paths.has(saved_path) or OpenSceneSnapshots.is_known_unsaved(saved_path):
		return WingmanError.new("SAVE_FAILED", "Godot could not save '%s'; the file still has the old scene." % saved_path, "Read get_logs with levels [\"error\"] to see why.")
	return {"saved": saved_path}


func _create_scene(params: Dictionary) -> Variant:
	var scene_path := String(params.get("path", ""))
	if not scene_path.begins_with("res://") or not (scene_path.ends_with(".tscn") or scene_path.ends_with(".scn")):
		return WingmanError.new("INVALID_PATH", "The scene path must start with res:// and end with .tscn.")
	if FileAccess.file_exists(scene_path) and not bool(params.get("overwrite", false)):
		return WingmanError.new("ALREADY_EXISTS", "'%s' already exists." % scene_path, "Open it with open_scene, or pass overwrite: true.")
	if OpenSceneSnapshots.get_unsaved_scene_paths().has(scene_path):
		return WingmanError.new("UNSAVED_CHANGES", "'%s' is open with unsaved changes." % scene_path, "Save it with save_scene, or close it with close_scene (discard_changes: true) first.")

	var root_type := String(params.get("root_type", "Node2D"))
	var root_node: Variant = instantiate_node_type(root_type)
	if root_node is WingmanError:
		return root_node
	root_node.name = String(params.get("root_name", scene_path.get_file().get_basename().to_pascal_case()))
	if root_type == "Control":
		# Like "User Interface" in the Scene dock. Without it the root is 0 x 0 pixels, and everything
		# that is centered in it ends up in the corner of the screen.
		root_node.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(scene_path.get_base_dir()))
	var packed_scene := PackedScene.new()
	packed_scene.pack(root_node)
	var save_error := ResourceSaver.save(packed_scene, scene_path)
	root_node.free()
	if save_error != OK:
		return WingmanError.new("SAVE_FAILED", "Could not save '%s': %s." % [scene_path, error_string(save_error)])

	EditorInterface.get_resource_filesystem().update_file(scene_path)
	if EditorInterface.get_open_scenes().has(scene_path):
		# Its tab still shows the old scene, and would save it over the new one.
		ResourceLoader.load(scene_path, "", ResourceLoader.CACHE_MODE_REPLACE)
		EditorInterface.reload_scene_from_path(scene_path)
		await _context.get_scene_tree().process_frame
	EditorInterface.open_scene_from_path(scene_path)
	await _context.get_scene_tree().process_frame
	_show_matching_view()
	return {"created": scene_path, "root": _describe_root()}


func _close_scene(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	if scene_root == null:
		return WingmanError.new("NO_OPEN_SCENE", "No scene is open.")
	var has_unsaved_changes := scene_root.scene_file_path == "" or OpenSceneSnapshots.get_unsaved_scene_paths().has(scene_root.scene_file_path)
	if has_unsaved_changes and not bool(params.get("discard_changes", false)):
		return WingmanError.new("UNSAVED_CHANGES", "The scene has unsaved changes.", "Save it with save_scene first, or pass discard_changes: true.")
	var closed_path := scene_root.scene_file_path
	if not EditorInterface.has_method("close_scene"):
		return WingmanError.new("NOT_SUPPORTED", "This Godot version cannot close scenes from a plugin.", "Close the tab by hand, or update Godot.")
	_context.call_editor_interface("close_scene")
	await _context.get_scene_tree().process_frame
	return {"closed": closed_path}


func _describe_root() -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	if scene_root == null:
		return null
	return {"name": scene_root.name, "class": scene_root.get_class(), "child_count": scene_root.get_child_count()}

#endregion


#region Changing nodes

func _add_node(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var parent: Variant = _context.find_node_to_change(String(params.get("parent_path", ".")))
	if parent is WingmanError:
		return parent

	var node_type := String(params.get("type", ""))
	var new_node: Variant = instantiate_node_type(node_type)
	if new_node is WingmanError and new_node.code == "UNKNOWN_TYPE":
		# The class may be in a file written a moment ago, outside Godot.
		await OutsideChanges.find_new_classes([node_type], _context.get_scene_tree())
		new_node = instantiate_node_type(node_type)
	if new_node is WingmanError:
		return new_node
	if String(params.get("name", "")) != "":
		new_node.name = String(params["name"])

	# Initial properties are set before the node enters the tree, so they need no undo step.
	var given_properties: Dictionary = params.get("properties", {}) if params.get("properties") is Dictionary else {}
	var initial_properties := PropertyEditing.clean_property_names(new_node, given_properties)
	var anchors_preset := -1
	var values_in_world := {}  # "global_position" means something only when the node has its parent.
	for property_path in initial_properties:
		var conversion := PropertyEditing.convert_for_property(new_node, String(property_path), initial_properties[property_path], scene_root)
		if not conversion["ok"]:
			new_node.free()
			return WingmanError.new("INVALID_PROPERTY", String(conversion["error"])).with_kind(conversion["kind"])
		if PropertyEditing.is_anchors_preset(new_node, String(property_path)):
			anchors_preset = int(conversion["value"])
			continue
		if String(property_path).begins_with("global_"):
			values_in_world[String(property_path)] = conversion["value"]
			continue
		new_node.set_indexed(NodePath(String(property_path)), conversion["value"])

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Add %s" % new_node.name)
	undo_redo.add_do_method(parent, "add_child", new_node, true)
	if params.has("index"):
		undo_redo.add_do_method(parent, "move_child", new_node, int(params["index"]))
	undo_redo.add_do_property(new_node, "owner", scene_root)
	if anchors_preset >= 0:
		PropertyEditing.add_anchors_preset(undo_redo, new_node, anchors_preset, initial_properties.has("size"))
	for property_path: String in values_in_world:
		undo_redo.add_do_method(new_node, "set_indexed", NodePath(property_path), values_in_world[property_path])
	undo_redo.add_do_reference(new_node)
	undo_redo.add_undo_method(parent, "remove_child", new_node)
	undo_redo.commit_action()

	return {"added": _context.describe_node_path(new_node), "class": new_node.get_class()}


## Creates a node from a class name ("Sprite2D"), a script class ("Player") or a scene
## file ("res://enemy.tscn", which becomes an instance of that scene).
## Shared with the ui handlers (build_ui).
static func instantiate_node_type(node_type: String) -> Variant:
	if node_type == "":
		return WingmanError.new("MISSING_TYPE", "No node type given.", "Use a class like \"Sprite2D\" or a scene path like \"res://enemy.tscn\".")

	if node_type.begins_with("res://") or node_type.begins_with("uid://"):
		if not ResourceLoader.exists(node_type):
			return WingmanError.new("SCENE_NOT_FOUND", "No file at '%s'." % node_type)
		var packed_scene := load(node_type) as PackedScene
		if packed_scene == null:
			return WingmanError.new("NOT_A_SCENE", "'%s' is not a scene." % node_type)
		var open_scene_path := EditorInterface.get_edited_scene_root().scene_file_path if EditorInterface.get_edited_scene_root() != null else ""
		if open_scene_path != "" and _scene_uses(packed_scene.resource_path, open_scene_path, {}):
			return WingmanError.new("SCENE_INSIDE_ITSELF", "'%s' is or contains the open scene, so it cannot be placed in it: the scene would contain itself, and Godot could not save it." % node_type)
		return packed_scene.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)

	if ClassDB.class_exists(node_type):
		if not ClassDB.is_parent_class(node_type, "Node"):
			return WingmanError.new("NOT_A_NODE", "%s is not a node class." % node_type, "Resources like materials are created with create_resource.")
		if not ClassDB.can_instantiate(node_type):
			return WingmanError.new("ABSTRACT_CLASS", "%s cannot be created directly (it is a base class)." % node_type, "Use get_class_docs to find classes that inherit from it.")
		return ClassDB.instantiate(node_type)

	for global_class in ProjectSettings.get_global_class_list():
		if String(global_class["class"]) == node_type:
			var script: Script = load(String(global_class["path"]))
			var native_base_class := script.get_instance_base_type()
			if not ClassDB.is_parent_class(native_base_class, "Node"):
				return WingmanError.new("NOT_A_NODE", "%s is not a node class." % node_type)
			var script_node: Node = ClassDB.instantiate(native_base_class)
			script_node.set_script(script)
			script_node.name = node_type
			return script_node

	return WingmanError.new("UNKNOWN_TYPE", "Unknown node type '%s'." % node_type, "Class names are case-sensitive, for example \"CharacterBody2D\". Use search_docs to find the right class.")


## True when a scene is `wanted_path` or has it somewhere inside.
static func _scene_uses(scene_path: String, wanted_path: String, checked_paths: Dictionary) -> bool:
	if scene_path == wanted_path:
		return true
	checked_paths[scene_path] = true
	for dependency in ResourceLoader.get_dependencies(scene_path):
		var used_path := ProjectPath.resolve(dependency.get_slice("::", 0))
		if not used_path.begins_with("res://"):
			used_path = dependency.get_slice("::", dependency.get_slice_count("::") - 1)
		if used_path.get_extension() in ["tscn", "scn"] and not checked_paths.has(used_path) and _scene_uses(used_path, wanted_path, checked_paths):
			return true
	return false


func _delete_nodes(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var nodes_to_delete: Array[Node] = []
	for node_path in params.get("node_paths", []):
		var node: Variant = _context.find_node_to_restructure(String(node_path))
		if node is WingmanError:
			return node
		if node == scene_root:
			return WingmanError.new("CANNOT_DELETE_ROOT", "The scene root cannot be deleted.", "Create a new scene with create_scene instead.")
		if not nodes_to_delete.has(node):
			nodes_to_delete.append(node)
	if nodes_to_delete.is_empty():
		return WingmanError.new("NOTHING_TO_DELETE", "node_paths is empty.")

	var deleted_paths: Array[String] = []
	for node in nodes_to_delete:
		deleted_paths.append(_context.describe_node_path(node))
	# What is inside a deleted node goes with it. From first to last in the scene, so that undo
	# finds every place as it was.
	nodes_to_delete = nodes_to_delete.filter(func(node: Node) -> bool: return not nodes_to_delete.any(func(other: Node) -> bool: return other.is_ancestor_of(node)))
	nodes_to_delete.sort_custom(func(first: Node, second: Node) -> bool: return second.is_greater_than(first))
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Delete %d node(s)" % nodes_to_delete.size())
	for node in nodes_to_delete:
		var parent := node.get_parent()
		undo_redo.add_do_method(parent, "remove_child", node)
		undo_redo.add_undo_method(parent, "add_child", node, true)
		undo_redo.add_undo_method(parent, "move_child", node, node.get_index())
		# Removing a node clears the owner of everything inside it; undo must restore them.
		# Without its owner a node is in the scene but missing from the saved file.
		for owned_node in [node] + _collect_owned_nodes(node, scene_root):
			undo_redo.add_undo_property(owned_node, "owner", scene_root)
		undo_redo.add_undo_reference(node)
	undo_redo.commit_action()
	return {"deleted": deleted_paths}


func _duplicate_node(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var original: Variant = _context.find_node_in_edited_scene(String(params.get("node_path", "")))
	if original is WingmanError:
		return original
	var saving_problem: Variant = _context.find_saving_problem(original.get_parent()) if original != scene_root else null
	if saving_problem != null:
		return saving_problem
	if original == scene_root:
		return WingmanError.new("CANNOT_DUPLICATE_ROOT", "The scene root cannot be duplicated.")

	var copy: Node = original.duplicate(Node.DUPLICATE_SIGNALS | Node.DUPLICATE_GROUPS | Node.DUPLICATE_SCRIPTS | Node.DUPLICATE_USE_INSTANTIATION)
	if params.has("new_name"):
		copy.name = String(params["new_name"])
	var parent: Node = original.get_parent()

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Duplicate %s" % original.name)
	undo_redo.add_do_method(parent, "add_child", copy, true)
	undo_redo.add_do_method(parent, "move_child", copy, original.get_index() + 1)
	undo_redo.add_do_property(copy, "owner", scene_root)
	for copied_node in _find_copies_of_owned_nodes(original, copy, scene_root):
		undo_redo.add_do_property(copied_node, "owner", scene_root)
	undo_redo.add_do_reference(copy)
	undo_redo.add_undo_method(parent, "remove_child", copy)
	undo_redo.commit_action()
	return {"duplicate": _context.describe_node_path(copy)}


func _move_node(params: Dictionary) -> Variant:
	var scene_root: Node = _context.get_edited_scene_root()
	var node: Variant = _context.find_node_to_restructure(String(params.get("node_path", "")))
	if node is WingmanError:
		return node
	if node == scene_root:
		return WingmanError.new("CANNOT_MOVE_ROOT", "The scene root cannot be moved.")

	var old_parent: Node = node.get_parent()
	var old_index: int = node.get_index()
	var new_parent: Node = old_parent
	if params.has("new_parent_path"):
		var found_parent: Variant = _context.find_node_to_change(String(params["new_parent_path"]))
		if found_parent is WingmanError:
			return found_parent
		new_parent = found_parent
		if new_parent == node or node.is_ancestor_of(new_parent):
			return WingmanError.new("INVALID_PARENT", "A node cannot be moved inside itself.")

	var owned_nodes := _collect_owned_nodes(node, scene_root)
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Move %s" % node.name)
	if new_parent != old_parent:
		# Godot would replace a name that is taken there with one like "@Node2D@19800".
		var new_name := _find_free_name(String(node.name), new_parent)
		NodePathUpdates.add_to_action(undo_redo, scene_root, node, new_name, new_parent)
		if new_name != node.name:
			undo_redo.add_do_property(node, "name", new_name)
		undo_redo.add_do_method(node, "reparent", new_parent, bool(params.get("keep_global_transform", true)))
		undo_redo.add_undo_method(node, "reparent", old_parent, bool(params.get("keep_global_transform", true)))
		if new_name != node.name:
			undo_redo.add_undo_property(node, "name", node.name)
		undo_redo.add_undo_method(old_parent, "move_child", node, old_index)
		for owned_node in [node] + owned_nodes:
			undo_redo.add_do_property(owned_node, "owner", scene_root)
			undo_redo.add_undo_property(owned_node, "owner", scene_root)
	if params.has("index"):
		undo_redo.add_do_method(new_parent, "move_child", node, int(params["index"]))
		if new_parent == old_parent:
			undo_redo.add_undo_method(old_parent, "move_child", node, old_index)
	undo_redo.commit_action()
	return {"moved": _context.describe_node_path(node), "index": node.get_index()}


## "Coin", or "Coin2" when the parent already has a "Coin".
func _find_free_name(wanted_name: String, parent: Node) -> String:
	var base_name := wanted_name.rstrip("0123456789")
	var free_name := wanted_name
	var number := maxi(int(wanted_name.trim_prefix(base_name)), 1)
	while parent.has_node(NodePath(free_name)):
		number += 1
		free_name = base_name + str(number)
	return free_name


func _rename_node(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_restructure(String(params.get("node_path", "")))
	if node is WingmanError:
		return node
	var new_name := String(params.get("new_name", "")).validate_node_name()
	if new_name == "":
		return WingmanError.new("INVALID_NAME", "The new name is empty or only has characters that names cannot contain (. : @ / \" %).")
	var parent: Node = node.get_parent()
	if parent != null and parent.has_node(NodePath(new_name)) and parent.get_node(NodePath(new_name)) != node:
		return WingmanError.new("NAME_TAKEN", "'%s' already has a child named '%s'." % [parent.name, new_name])

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Rename %s to %s" % [node.name, new_name])
	NodePathUpdates.add_to_action(undo_redo, _context.get_edited_scene_root(), node, new_name, parent)
	undo_redo.add_do_property(node, "name", new_name)
	undo_redo.add_undo_property(node, "name", node.name)
	undo_redo.commit_action()
	return {"renamed": _context.describe_node_path(node)}


func _select_nodes(params: Dictionary) -> Variant:
	var selected_paths: Array[String] = []
	var nodes: Array[Node] = []
	for node_path in params.get("node_paths", []):
		var node: Variant = _context.find_node_in_edited_scene(String(node_path))
		if node is WingmanError:
			return node
		nodes.append(node)
		selected_paths.append(_context.describe_node_path(node))
	# edit_node() also selects that one node only, so it comes first.
	if not nodes.is_empty():
		EditorInterface.edit_node(nodes.back())
	var selection := EditorInterface.get_selection()
	selection.clear()
	for node in nodes:
		selection.add_node(node)
	return {"selected": selected_paths}


## Owned descendants of `node` (not `node` itself).
func _collect_owned_nodes(node: Node, scene_root: Node) -> Array[Node]:
	var owned_nodes: Array[Node] = []
	for child in node.get_children():
		if child.owner == scene_root:
			owned_nodes.append(child)
		owned_nodes.append_array(_collect_owned_nodes(child, scene_root))
	return owned_nodes


## Walks the original and its copy side by side and returns the copies of nodes that
## were owned by the scene root, because duplicates do not keep that owner.
func _find_copies_of_owned_nodes(original: Node, copy: Node, scene_root: Node) -> Array[Node]:
	var copies: Array[Node] = []
	var child_count := mini(original.get_child_count(), copy.get_child_count())
	for child_index in child_count:
		var original_child := original.get_child(child_index)
		var copied_child := copy.get_child(child_index)
		if original_child.owner == scene_root:
			copies.append(copied_child)
		copies.append_array(_find_copies_of_owned_nodes(original_child, copied_child, scene_root))
	return copies

#endregion


#region Batch

## Runs several scene operations in order. Each one is its own undo step.
func _batch_edit(params: Dictionary) -> Variant:
	var handlers_by_action := {
		"add_node": _add_node,
		"delete_nodes": _delete_nodes,
		"duplicate_node": _duplicate_node,
		"move_node": _move_node,
		"rename_node": _rename_node,
		"set_properties": _set_properties_for_batch,
	}
	var stop_on_error := bool(params.get("stop_on_error", true))
	var operations: Array = params.get("operations", [])
	var results: Array = []
	var failed_count := 0
	for operation in operations:
		if not operation is Dictionary or not handlers_by_action.has(operation.get("action")):
			results.append({"error": "Unknown action %s. Use one of: %s." % [JSON.stringify(operation.get("action") if operation is Dictionary else operation), ", ".join(handlers_by_action.keys())]})
			failed_count += 1
			if stop_on_error:
				break
			continue
		var result: Variant = await handlers_by_action[operation["action"]].call(operation)
		if result == null:
			result = WingmanError.broke_down(String(operation["action"]))
		if result is WingmanError:
			results.append({"action": operation["action"], "error": result.to_dictionary()})
			failed_count += 1
			if stop_on_error:
				break
		else:
			results.append({"action": operation["action"], "result": result})
	var summary := {
		"completed": results.size() - failed_count,
		"failed": failed_count,
		"skipped": operations.size() - results.size(),
		"results": results,
	}
	if failed_count > 0:
		summary["note"] = "Not everything ran. The completed operations stay in the scene (Ctrl+Z undoes them one by one)."
	return summary


func _set_properties_for_batch(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", "")))
	if node is WingmanError:
		return node
	OutsideChanges.refresh_scripts_of(node)
	var outcome := PropertyEditing.set_properties_with_undo(node, params.get("properties", {}), _context.get_undo_redo(), _context.get_edited_scene_root(), "Set properties of %s" % node.name)
	if outcome.has("errors"):
		return WingmanError.new("INVALID_PROPERTY", "; ".join(outcome["errors"])).with_kind(outcome["kinds"][0])
	return outcome

#endregion
