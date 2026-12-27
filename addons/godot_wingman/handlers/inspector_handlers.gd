@tool
extends RefCounted
## Handlers of the "inspector" toolset: reading and changing node properties and groups,
## like a person does in the Inspector dock.

const WingmanError := preload("../utils/wingman_error.gd")
const ValueCodec := preload("../utils/value_codec.gd")
const PropertyEditing := preload("../utils/property_editing.gd")
const OutsideChanges := preload("../utils/outside_changes.gd")
const ScriptHandlers := preload("script_handlers.gd")

## Limits for describing a resource inside the list of its node's properties.
const MAX_RESOURCE_SETTINGS := 12
const MAX_SETTING_LENGTH := 200

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("get_properties", _get_properties)
	dispatcher.register_method("set_properties", _set_properties)
	dispatcher.register_method("reset_properties", _reset_properties)
	dispatcher.register_method("set_groups", _set_groups)


## Lists inspector properties as "name: Type = value" lines.
## Without include_defaults only changed properties are listed, which is usually what
## matters and saves a lot of space.
func _get_properties(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_in_edited_scene(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	OutsideChanges.refresh_scripts_of(node)
	var scene_root: Node = _context.get_edited_scene_root()
	var include_defaults := bool(params.get("include_defaults", false))
	var name_filter := String(params.get("filter", "")).to_lower()
	var requested_names: Array = params.get("names", []) if params.get("names") is Array else []

	var property_lines: Array[String] = []
	var hidden_default_count := 0
	for property in PropertyEditing.list_inspector_properties(node):
		var property_name := String(property["name"])
		if not requested_names.is_empty() and not requested_names.has(property_name):
			continue
		if name_filter != "" and not property_name.to_lower().contains(name_filter):
			continue
		var value: Variant = node.get(property_name)
		var is_requested_explicitly := requested_names.has(property_name)
		if not include_defaults and not is_requested_explicitly and PropertyEditing.is_default_value(node, property_name, value):
			hidden_default_count += 1
			continue
		property_lines.append("%s: %s = %s" % [property_name, PropertyEditing.describe_type(property), _format_value(value, scene_root)])

	var result := {
		"node": _context.describe_node_path(node),
		"class": node.get_class(),
		"properties": property_lines,
	}
	if node.get_script() != null:
		result["script"] = node.get_script().resource_path
	if hidden_default_count > 0:
		result["note"] = "%d properties with default values not shown (include_defaults: true shows them)." % hidden_default_count
	return result


func _format_value(value: Variant, scene_root: Node) -> String:
	var json_value: Variant = ValueCodec.to_json_value(value, scene_root)
	if value is Resource and json_value is Dictionary:
		json_value["settings"] = _describe_settings(value, scene_root)
	return json_value if json_value is String and not value is String else JSON.stringify(json_value)


## The changed settings of a resource that is not a file of its own, such as the size of a shape.
func _describe_settings(resource: Resource, scene_root: Node) -> Dictionary:
	var settings := {}
	for property in PropertyEditing.list_inspector_properties(resource):
		var property_name := String(property["name"])
		var value: Variant = resource.get(property_name)
		if PropertyEditing.is_default_value(resource, property_name, value) or value == null:
			continue
		if settings.size() >= MAX_RESOURCE_SETTINGS:
			settings["..."] = "more settings: get_resource_properties shows them"
			break
		var json_value: Variant = ValueCodec.to_json_value(value, scene_root)
		var text: String = json_value if json_value is String else JSON.stringify(json_value)
		settings[property_name] = json_value if text.length() <= MAX_SETTING_LENGTH else text.left(MAX_SETTING_LENGTH) + "..."
	return settings


func _set_properties(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var new_values: Variant = params.get("properties", {})
	if not new_values is Dictionary or new_values.is_empty():
		return WingmanError.new("NO_PROPERTIES", "properties must be an object like {\"position\": [100, 50]}.")
	OutsideChanges.refresh_scripts_of(node)
	var outcome := PropertyEditing.set_properties_with_undo(
		node, new_values, _context.get_undo_redo(), _context.get_edited_scene_root(), "Set properties of %s" % node.name
	)
	if outcome.has("errors"):
		var script_problem: Variant = await _find_script_problem(node, outcome["errors"])
		return script_problem if script_problem != null else WingmanError.new("INVALID_PROPERTY", "Nothing was changed. " + " ".join(outcome["errors"])).with_kind(outcome["kinds"][0])
	outcome["node"] = _context.describe_node_path(node)
	return outcome


## A script that does not parse has no variables, so "no such property" would hide the real reason.
func _find_script_problem(node: Node, errors: Array) -> WingmanError:
	var script: Script = node.get_script()
	if script == null or script.resource_path.contains("::") or not errors.any(func(error: String) -> bool: return error.contains("has no property")):
		return null
	var check: Dictionary = await ScriptHandlers.new(_context).check_script(script.resource_path)
	if check.get("valid", true):
		return null
	return WingmanError.new("SCRIPT_HAS_ERRORS", "Nothing was changed. Godot cannot parse '%s', the script of %s, so it does not know its variables." % [script.resource_path, node.name], "Fix the script with edit_script first.", check["problems"])


func _reset_properties(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var default_values := {}
	for property_name in params.get("names", []):
		var place := PropertyEditing.find_sub_property(node, String(property_name))
		if place.has("error"):
			return WingmanError.new("INVALID_PROPERTY", String(place["error"])).with_kind("no_such_property")
		# An instance goes back to what its own scene says, like the arrow in the Inspector does.
		var scene_value: Array = _context.find_value_from_other_scene(node, String(property_name).get_slice(":", 0))
		if not scene_value.is_empty() and not String(property_name).contains(":"):
			default_values[String(property_name)] = scene_value[0]
		elif not scene_value.is_empty() and not place["holder"] is Object and String(property_name).count(":") == 1:
			default_values[String(property_name)] = scene_value[0][place["name"]]
		else:
			default_values[String(property_name)] = PropertyEditing.get_default_for_path(node, String(property_name))

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Reset properties of %s" % node.name)
	for property_name in default_values:
		undo_redo.add_do_method(node, "set_indexed", NodePath(property_name), default_values[property_name])
		undo_redo.add_undo_method(node, "set_indexed", NodePath(property_name), node.get_indexed(NodePath(property_name)))
	undo_redo.commit_action()
	return {"node": _context.describe_node_path(node), "reset": default_values.keys()}


## Groups let scripts find nodes ("enemies", "coins"). Persistent groups are saved with the scene.
func _set_groups(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_to_change(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var fixed_groups: PackedStringArray = _context.get_groups_from_other_scene(node)
	for group_name in params.get("remove", []):
		if fixed_groups.has(String(group_name)):
			return WingmanError.new("GROUP_FROM_OTHER_SCENE", "%s has the group '%s' from the scene it comes from. Removing it here would be lost when this scene is saved." % [node.name, group_name], "Remove it in that scene; this changes every copy.")
	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Change groups of %s" % node.name)
	for group_name in params.get("add", []):
		if not node.is_in_group(StringName(group_name)):
			undo_redo.add_do_method(node, "add_to_group", StringName(group_name), true)
			undo_redo.add_undo_method(node, "remove_from_group", StringName(group_name))
	for group_name in params.get("remove", []):
		if node.is_in_group(StringName(group_name)):
			undo_redo.add_do_method(node, "remove_from_group", StringName(group_name))
			undo_redo.add_undo_method(node, "add_to_group", StringName(group_name), true)
	undo_redo.commit_action()
	# Names with "_" are mostly Godot's own, except the ones that were just asked for.
	var added_groups: Array = params.get("add", [])
	var groups: Array = node.get_groups().filter(func(group_name: StringName) -> bool: return not String(group_name).begins_with("_") or added_groups.has(String(group_name)))
	return {"node": _context.describe_node_path(node), "groups": groups.map(func(group_name: StringName) -> String: return String(group_name))}
