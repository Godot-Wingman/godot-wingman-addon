extends RefCounted
## Base class of code sent with the execute_game_script tool. The code runs inside the
## running game as the body of `run()`, with these helpers:
##
##   tree        - the game's SceneTree
##   root        - the root Window (autoloads are its children, e.g. root.get_node("GameState"))
##   scene       - the current scene (tree.current_scene)
##   node(path)  - a node by path, relative to the current scene ("/root/..." for absolute)
##   output(x)   - adds a line to the result (print() works too)

const NodeSearch := preload("../utils/node_search.gd")

var tree: SceneTree
var root: Window
var scene: Node

var _output_lines: PackedStringArray = []


func output(value: Variant) -> void:
	_output_lines.append(str(value))


func node(node_path: String) -> Node:
	if node_path.begins_with("/"):
		return root.get_node_or_null(NodePath(node_path))
	if scene == null:
		return null
	if node_path == "" or node_path == ".":
		return scene
	return NodeSearch.find_node(scene, node_path)


## The names these have inside a node, because AIs write them without thinking.
func get_tree() -> SceneTree:
	return tree


func get_node(node_path: NodePath) -> Node:
	return node(String(node_path))


func get_node_or_null(node_path: NodePath) -> Node:
	return node(String(node_path))


func get_viewport() -> Viewport:
	return root


func get_nodes_in_group(group: StringName) -> Array[Node]:
	return tree.get_nodes_in_group(group)


func get_output_lines() -> PackedStringArray:
	return _output_lines
