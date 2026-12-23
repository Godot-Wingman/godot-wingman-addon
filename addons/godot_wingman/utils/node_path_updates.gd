@tool
extends RefCounted
## Keeps paths right when a node is renamed or moved, like the Scene dock does: animation
## tracks and NodePath properties (remote_path, focus neighbours, exported paths...) hold the
## way to a node as text, and would otherwise point at nothing.


## Adds the new paths to an open undo action, together with the old ones for undo.
## `new_name` and `new_parent` are what the node will have; call this before the change.
static func add_to_action(undo_redo: EditorUndoRedoManager, scene_root: Node, changed_node: Node, new_name: String, new_parent: Node) -> int:
	var updated_count := 0
	var nodes: Array[Node] = [scene_root]
	nodes.append_array(scene_root.find_children("*", "", true, false))
	for node in nodes:
		for property in node.get_property_list():
			if property["type"] != TYPE_NODE_PATH or int(property["usage"]) & PROPERTY_USAGE_STORAGE == 0:
				continue
			var old_path: NodePath = node.get(property["name"])
			var new_path := _update_path(node, old_path, scene_root, changed_node, new_name, new_parent)
			if new_path != old_path:
				undo_redo.add_do_property(node, property["name"], new_path)
				undo_redo.add_undo_property(node, property["name"], old_path)
				updated_count += 1
		if node is AnimationPlayer:
			updated_count += _update_tracks(undo_redo, node, scene_root, changed_node, new_name, new_parent)
	return updated_count


static func _update_tracks(undo_redo: EditorUndoRedoManager, player: AnimationPlayer, scene_root: Node, changed_node: Node, new_name: String, new_parent: Node) -> int:
	var track_root := player.get_node_or_null(player.root_node)
	if track_root == null:
		return 0
	var updated_count := 0
	for animation_name in player.get_animation_list():
		var animation := player.get_animation(animation_name)
		for track_index in animation.get_track_count():
			var old_path := animation.track_get_path(track_index)
			var new_path := _update_path(track_root, old_path, scene_root, changed_node, new_name, new_parent)
			if new_path != old_path:
				undo_redo.add_do_method(animation, "track_set_path", track_index, new_path)
				undo_redo.add_undo_method(animation, "track_set_path", track_index, old_path)
				updated_count += 1
	return updated_count


## The same path after the change, or the old one when nothing about it changes.
static func _update_path(from_node: Node, path: NodePath, scene_root: Node, changed_node: Node, new_name: String, new_parent: Node) -> NodePath:
	# Unique names (%Name) and absolute paths do not depend on the way there.
	if path.is_empty() or path.is_absolute() or path.get_name_count() == 0 or String(path).begins_with("%"):
		return path
	var target := from_node.get_node_or_null(NodePath(path.get_concatenated_names()))
	if target == null or not (_is_inside(target, scene_root) and _is_inside(from_node, scene_root)):
		return path
	if not (_is_inside(target, changed_node) or _is_inside(from_node, changed_node)):
		return path
	if _is_inside(target, changed_node) and _is_inside(from_node, changed_node) and target != changed_node and from_node != changed_node:
		return path
	var way_to_source := _get_ancestors_after_change(from_node, scene_root, changed_node, new_parent)
	var way_to_target := _get_ancestors_after_change(target, scene_root, changed_node, new_parent)
	var common_count := 0
	while common_count < mini(way_to_source.size(), way_to_target.size()) and way_to_source[common_count] == way_to_target[common_count]:
		common_count += 1
	var names := PackedStringArray()
	for step in way_to_source.size() - common_count:
		names.append("..")
	for ancestor in way_to_target.slice(common_count):
		names.append(new_name if ancestor == changed_node else String(ancestor.name))
	var new_path := "/".join(names) if not names.is_empty() else "."
	if path.get_subname_count() > 0:
		new_path += ":" + String(path.get_concatenated_subnames())
	return NodePath(new_path)


## From the scene root down to the node itself.
static func _get_ancestors_after_change(node: Node, scene_root: Node, changed_node: Node, new_parent: Node) -> Array[Node]:
	var ancestors: Array[Node] = []
	var current := node
	while current != null:
		ancestors.push_front(current)
		if current == scene_root:
			break
		current = new_parent if current == changed_node else current.get_parent()
	return ancestors


static func _is_inside(node: Node, ancestor: Node) -> bool:
	return node == ancestor or ancestor.is_ancestor_of(node)
