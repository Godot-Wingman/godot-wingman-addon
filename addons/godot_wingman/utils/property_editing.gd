@tool
extends "property_conversion.gd"
## Reading and changing properties of nodes and resources, the way the inspector does.
##
## Shared by the inspector tools, add_node (initial properties) and batch edits.
## Every change goes through the editor's undo history.

## In this order, because setting an anchor can push the opposite one.
const LAYOUT_PROPERTIES := ["anchor_left", "anchor_top", "anchor_right", "anchor_bottom", "offset_left", "offset_top", "offset_right", "offset_bottom", "grow_horizontal", "grow_vertical"]
## What a container decides for the controls in it.
const PROPERTIES_SET_BY_CONTAINER := ["position", "size", "global_position", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom", "offset_left", "offset_top", "offset_right", "offset_bottom"]


## True for `anchors_preset` of a control. Setting it like other properties does nothing in many
## cases (Godot ignores it until the control uses anchors), so callers use add_anchors_preset().
static func is_anchors_preset(object: Object, property_path: String) -> bool:
	return object is Control and property_path == "anchors_preset"


## Does what "Anchors Preset" in the editor's toolbar does. `keeps_size`: the size was set too.
static func add_anchors_preset(undo_redo: EditorUndoRedoManager, control: Control, preset: int, keeps_size: bool) -> void:
	var resize_mode := Control.PRESET_MODE_KEEP_SIZE if keeps_size else Control.PRESET_MODE_MINSIZE
	undo_redo.add_do_method(control, "set_anchors_and_offsets_preset", preset, resize_mode)


## Sets several properties as one undoable action. Nothing changes if any value is invalid.
## `saves_file`: `object` is a resource file, which is written with every step, also by undo.
## Returns {"changed": {name: new value}}, sometimes with a "note", or {"errors": [...], "kinds": [...]}.
static func set_properties_with_undo(
	object: Object, new_values: Dictionary, undo_redo: EditorUndoRedoManager, scene_root: Node, action_name: String, saves_file := false
) -> Dictionary:
	new_values = clean_property_names(object, new_values)
	# "shape" before "shape:radius", in whatever order they were written.
	var whole_paths := new_values.keys().filter(func(path: Variant) -> bool: return not String(path).contains(":"))
	var sub_paths := new_values.keys().filter(func(path: Variant) -> bool: return String(path).contains(":"))
	var converted_values := {}
	var errors: Array[String] = []
	var kinds: Array[String] = []
	for property_path in whole_paths + sub_paths:
		var conversion := convert_for_property(object, String(property_path), new_values[property_path], scene_root, converted_values)
		if conversion["ok"]:
			converted_values[String(property_path)] = conversion["value"]
		else:
			errors.append(String(conversion["error"]))
			kinds.append(String(conversion.get("kind", "wrong_value")))
	if not errors.is_empty():
		return {"errors": errors, "kinds": kinds}

	undo_redo.create_action(action_name, UndoRedo.MERGE_DISABLE, object)
	# Undo runs in this order too: first what changed inside a value that is new itself, while it
	# is still there, then the values.
	for property_path: String in sub_paths:
		var new_holder: Variant = converted_values.get(property_path.get_slice(":", 0))
		if new_holder is Object:
			var path_in_holder := NodePath(property_path.substr(property_path.find(":") + 1))
			undo_redo.add_undo_method(object, "set_indexed", NodePath(property_path), new_holder.get_indexed(path_in_holder))
	for property_path: String in converted_values:
		if is_anchors_preset(object, property_path):
			continue
		undo_redo.add_do_method(object, "set_indexed", NodePath(property_path), converted_values[property_path])
		if not (property_path.contains(":") and converted_values.has(property_path.get_slice(":", 0))):
			undo_redo.add_undo_method(object, "set_indexed", NodePath(property_path), object.get_indexed(NodePath(property_path)))
	# After the other values: a text or a size decides where the middle is.
	if converted_values.has("anchors_preset") and object is Control:
		add_anchors_preset(undo_redo, object, int(converted_values["anchors_preset"]), converted_values.has("size"))
		for layout_property: String in LAYOUT_PROPERTIES:
			undo_redo.add_undo_property(object, layout_property, object.get(layout_property))
	if saves_file:
		undo_redo.add_do_method(ResourceSaver, "save", object)
		undo_redo.add_undo_method(ResourceSaver, "save", object)
	undo_redo.commit_action()

	var changed := {}
	for property_path in new_values:
		changed[String(property_path)] = ValueCodec.to_json_value(object.get_indexed(NodePath(String(property_path))), scene_root)
	var result := {"changed": changed}
	if object is Control and object.get_parent() is Container:
		var lost_properties := new_values.keys().filter(func(path: Variant) -> bool: return PROPERTIES_SET_BY_CONTAINER.has(String(path).get_slice(":", 0)))
		if not lost_properties.is_empty():
			result["note"] = "%s is inside a %s, which places it, so %s will not stay. Use custom_minimum_size and size_flags_horizontal / size_flags_vertical." % [object.name, object.get_parent().get_class(), ", ".join(lost_properties)]
	return result


## The default of a property, also for a path like "shape:radius" or "position:x".
static func get_default_for_path(object: Object, property_path: String) -> Variant:
	if not property_path.contains(":"):
		return get_default_value(object, property_path)
	var place := find_sub_property(object, property_path)
	if place.has("error"):
		return null
	if place["holder"] is Object:
		return get_default_value(place["holder"], place["name"])
	var default_of_whole: Variant = get_default_for_path(object, property_path.left(property_path.rfind(":")))
	return default_of_whole[place["name"]] if MEMBERS_OF_TYPE.get(typeof(default_of_whole), []).has(place["name"]) else null


## The value a property has when nobody changed it, or null when unknown.
static func get_default_value(object: Object, property_name: String) -> Variant:
	var script: Script = object.get_script()
	if script != null:
		for script_property in script.get_script_property_list():
			if script_property["name"] == property_name:
				return script.get_property_default_value(property_name)
	if _class_declares_property(object.get_class(), property_name):
		return ClassDB.class_get_property_default_value(object.get_class(), property_name)
	return null


static func is_default_value(object: Object, property_name: String, value: Variant) -> bool:
	var default_value: Variant = get_default_value(object, property_name)
	return typeof(default_value) == typeof(value) and default_value == value


## "Vector2", "Texture2D", "int (Idle, Walk, Run)"...
static func describe_type(property_information: Dictionary) -> String:
	var property_type := int(property_information.get("type", TYPE_NIL))
	var hint := int(property_information.get("hint", PROPERTY_HINT_NONE))
	var hint_string := String(property_information.get("hint_string", ""))
	if property_type == TYPE_OBJECT:
		if hint == PROPERTY_HINT_RESOURCE_TYPE and hint_string != "":
			return ValueCodec.shorten_class_list(hint_string)
		var object_class := String(property_information.get("class_name", ""))
		return object_class if object_class != "" else "Object"
	var type_name := "Variant" if property_type == TYPE_NIL else type_string(property_type)
	if hint == PROPERTY_HINT_ENUM and hint_string != "":
		return "%s (one of: %s)" % [type_name, hint_string]
	if hint == PROPERTY_HINT_FLAGS and hint_string != "":
		return "%s (flags: %s)" % [type_name, hint_string]
	if hint == PROPERTY_HINT_RANGE and hint_string != "" and not hint_string.contains("or_greater"):
		# Only real limits are useful; "-99999,99999,or_greater" just means "any number".
		return "%s (range %s to %s)" % [type_name, hint_string.get_slice(",", 0), hint_string.get_slice(",", 1)]
	return type_name


static func _class_declares_property(class_name_text: String, property_name: String) -> bool:
	for property in ClassDB.class_get_property_list(class_name_text):
		if property["name"] == property_name:
			return true
	return false
