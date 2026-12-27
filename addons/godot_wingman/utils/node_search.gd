@tool
extends RefCounted
## Finding nodes by name, shared by the editor and the running game (no editor classes here).

## Shorter names would match almost everything when looking for names that contain them.
const MINIMUM_PARTIAL_NAME_LENGTH := 3


## The node at `node_path`, or null. The path starts at the root ("Player/Sprite2D"), but the ways a
## running game and other tools write it are understood too: "./Player", "/root/Main/Player" and
## "Main/Player". A real child with the name of the root comes first.
static func find_node(scene_root: Node, node_path: String) -> Node:
	if node_path == "" or node_path == ".":
		return scene_root
	if node_path.begins_with("/"):
		# From the top of the tree, so the first name is the root itself and never a child.
		var absolute_path := node_path.trim_prefix("/root/")
		if absolute_path == String(scene_root.name):
			return scene_root
		if absolute_path.begins_with(String(scene_root.name) + "/"):
			return scene_root.get_node_or_null(NodePath(absolute_path.trim_prefix(String(scene_root.name) + "/")))
		return scene_root.get_node_or_null(NodePath(absolute_path)) if not absolute_path.begins_with("/") else null
	var plain_path := node_path.trim_prefix("./")
	if plain_path == "":
		return null
	var found_node := scene_root.get_node_or_null(NodePath(plain_path))
	if found_node != null:
		return found_node
	if plain_path == String(scene_root.name):
		return scene_root
	var path_below_root := plain_path.trim_prefix(String(scene_root.name) + "/")
	return scene_root.get_node_or_null(NodePath(path_below_root)) if path_below_root != plain_path else null


## Paths of nodes whose name looks like the last part of `wanted_path` (same name in
## another place, different upper/lower case, or a name that contains it). Helps the AI
## fix a wrong path without listing the whole scene.
static func find_similar_node_paths(search_root: Node, wanted_path: String, maximum_count: int = 5) -> Array[String]:
	var wanted_name := wanted_path.get_file().to_lower()
	var similar_paths: Array[String] = []
	if wanted_name == "":
		return similar_paths
	var nodes_to_visit: Array[Node] = [search_root]
	while not nodes_to_visit.is_empty() and similar_paths.size() < maximum_count:
		var node: Node = nodes_to_visit.pop_front()
		var node_name := String(node.name).to_lower()
		var is_similar := node_name == wanted_name or node_name.contains(wanted_name) \
			or (node_name.length() >= MINIMUM_PARTIAL_NAME_LENGTH and wanted_name.contains(node_name))
		if node != search_root and is_similar:
			similar_paths.append("\"%s\"" % String(search_root.get_path_to(node)))
		nodes_to_visit.append_array(node.get_children())
	return similar_paths
