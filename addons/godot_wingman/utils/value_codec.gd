@tool
extends RefCounted
## Converts Godot values to JSON-friendly values and back.
##
## Output rules (Godot -> JSON):
## - bool, int, float and String stay as they are.
## - Math types are written as Godot literals, for example "Vector2(10, 20)" or
##   "Color(1, 0, 0, 1)". The same text can be sent back to set a value.
## - Resources saved in a file become their path ("res://player.tres").
## - Nodes become {"node": "path/in/scene", "class": "Sprite2D"}.
##
## Input rules (JSON -> Godot) depend on the type of the property being set, so the
## AI can write values the natural way: [10, 20] or {"x": 10, "y": 20} or
## "Vector2(10, 20)" for a Vector2, "#ff8800" or "red" for a Color, "res://icon.svg"
## for a Texture, and so on.

const MAX_NESTING_DEPTH := 8
const MAX_COLLECTION_ITEMS := 500
const LARGEST_EXACT_WHOLE_NUMBER := 9007199254740992.0

## Godot literal constructors we accept in strings. Object() is deliberately missing:
## turning text into arbitrary objects could run code.
const LITERAL_CONSTRUCTOR_NAMES := [
	"Vector2", "Vector2i", "Vector3", "Vector3i", "Vector4", "Vector4i", "Rect2", "Rect2i",
	"Transform2D", "Transform3D", "Plane", "Quaternion", "AABB", "Basis", "Projection",
	"Color", "NodePath", "StringName", "PackedByteArray", "PackedInt32Array",
	"PackedInt64Array", "PackedFloat32Array", "PackedFloat64Array", "PackedStringArray",
	"PackedVector2Array", "PackedVector3Array", "PackedColorArray", "PackedVector4Array",
	"Array", "Dictionary",
]


const NodeSearch := preload("node_search.gd")

## Values the types have a name for, as in "Vector2.ZERO" or "Color.RED".
const NAMED_VALUES := {
	"Vector2.ZERO": Vector2.ZERO, "Vector2.ONE": Vector2.ONE, "Vector2.LEFT": Vector2.LEFT, "Vector2.RIGHT": Vector2.RIGHT,
	"Vector2.UP": Vector2.UP, "Vector2.DOWN": Vector2.DOWN, "Vector2i.ZERO": Vector2i.ZERO, "Vector2i.ONE": Vector2i.ONE,
	"Vector3.ZERO": Vector3.ZERO, "Vector3.ONE": Vector3.ONE, "Vector3.LEFT": Vector3.LEFT, "Vector3.RIGHT": Vector3.RIGHT,
	"Vector3.UP": Vector3.UP, "Vector3.DOWN": Vector3.DOWN, "Vector3.FORWARD": Vector3.FORWARD, "Vector3.BACK": Vector3.BACK,
	"Vector3i.ZERO": Vector3i.ZERO, "Vector3i.ONE": Vector3i.ONE, "Vector4.ZERO": Vector4.ZERO, "Vector4.ONE": Vector4.ONE,
	"Quaternion.IDENTITY": Quaternion.IDENTITY, "Basis.IDENTITY": Basis.IDENTITY,
	"Transform2D.IDENTITY": Transform2D.IDENTITY, "Transform3D.IDENTITY": Transform3D.IDENTITY,
}


## Turns any Godot value into something JSON.stringify can write.
## `scene_root` (optional) makes node paths relative to the edited scene.
static func to_json_value(value: Variant, scene_root: Node = null, depth: int = 0) -> Variant:
	if depth > MAX_NESTING_DEPTH:
		return "<too deeply nested>"

	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return value
		TYPE_FLOAT:
			if is_nan(value) or is_inf(value):
				return var_to_str(value)
			return value
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return String(value)
		TYPE_OBJECT:
			return describe_object(value, scene_root)
		TYPE_DICTIONARY:
			var converted_dictionary := {}
			var item_count := 0
			for key in value:
				if item_count >= MAX_COLLECTION_ITEMS:
					converted_dictionary["<truncated>"] = "%d more entries" % (value.size() - item_count)
					break
				converted_dictionary[str(key)] = to_json_value(value[key], scene_root, depth + 1)
				item_count += 1
			return converted_dictionary
		TYPE_ARRAY:
			return _convert_array_items(value, scene_root, depth)
		TYPE_PACKED_BYTE_ARRAY:
			return "PackedByteArray(%d bytes)" % value.size()
		TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
			return _convert_array_items(Array(value), scene_root, depth)
		_:
			# Vectors, colors, transforms, packed vector arrays...
			return var_to_str(value)


static func _convert_array_items(items: Array, scene_root: Node, depth: int) -> Array:
	var converted_items := []
	for item_index in mini(items.size(), MAX_COLLECTION_ITEMS):
		converted_items.append(to_json_value(items[item_index], scene_root, depth + 1))
	if items.size() > MAX_COLLECTION_ITEMS:
		converted_items.append("<%d more items>" % (items.size() - MAX_COLLECTION_ITEMS))
	return converted_items


static func describe_object(object: Object, scene_root: Node = null) -> Variant:
	if object == null or not is_instance_valid(object):
		return null
	if object is Node:
		return {"node": describe_node_path(object, scene_root), "class": object.get_class()}
	if object is Resource:
		var resource_path: String = object.resource_path
		# Sub-resources have paths like "res://scene.tscn::Resource_abc12"; they are not files.
		if resource_path != "" and not resource_path.contains("::"):
			return resource_path
		var description := {"resource": object.get_class()}
		if resource_path != "":
			description["embedded_in"] = resource_path.get_slice("::", 0)
		if object.resource_name != "":
			description["name"] = object.resource_name
		return description
	return {"object": object.get_class(), "instance_id": object.get_instance_id()}


## Path of `node` relative to `scene_root` ("." for the root itself).
## Nodes outside the edited scene get their absolute tree path.
static func describe_node_path(node: Node, scene_root: Node) -> String:
	if scene_root != null and (node == scene_root or scene_root.is_ancestor_of(node)):
		return String(scene_root.get_path_to(node))
	return String(node.get_path())


## Converts `input` (parsed from JSON) into a value of `target_type` (a Variant.Type).
## Returns {"ok": true, "value": ...} or {"ok": false, "error": "..."}.
## `target_class` helps for objects: a Texture2D property gets a loaded texture.
static func from_json_value(input: Variant, target_type: int, target_class: String = "", scene_root: Node = null) -> Dictionary:
	if target_type == TYPE_NIL:
		return _success(_parse_untyped_value(input))

	if input is String and not target_type in [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH]:
		var meant_value: Variant = _read_loose_text(input, target_type)
		if meant_value != null:
			return _convert_variant(meant_value, target_type, target_class, scene_root) if typeof(meant_value) == target_type else from_json_value(meant_value, target_type, target_class, scene_root)

	if input is String and target_type != TYPE_STRING and _looks_like_godot_literal(input):
		var literal_value: Variant = str_to_var(input)
		if literal_value == null:
			return _failure("Could not parse the Godot literal '%s'." % input)
		return _convert_variant(literal_value, target_type, target_class, scene_root)

	match target_type:
		TYPE_BOOL:
			if input is bool:
				return _success(input)
			if input is String and input.to_lower() in ["true", "false"]:
				return _success(input.to_lower() == "true")
			if input is float or input is int:
				return _success(input != 0)
		TYPE_INT:
			if input is float or input is int:
				return _success(int(input))
			if input is String and input.is_valid_int():
				return _success(input.to_int())
			if input is String and input.is_valid_float() and input.to_float() == floorf(input.to_float()):
				return _success(int(input.to_float()))
		TYPE_FLOAT:
			if input is float or input is int:
				return _success(float(input))
			if input is String and input.is_valid_float():
				return _success(input.to_float())
		TYPE_STRING:
			return _success(input if input is String else str(input))
		TYPE_STRING_NAME:
			return _success(StringName(str(input)))
		TYPE_NODE_PATH:
			if input is Dictionary and input.has("node"):
				return _success(NodePath(str(input["node"])))
			return _success(NodePath(str(input)))
		TYPE_COLOR:
			return _parse_color(input)
		TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I:
			return _parse_vector(input, target_type)
		TYPE_RECT2, TYPE_RECT2I, TYPE_AABB:
			return _parse_rectangle(input, target_type)
		TYPE_OBJECT:
			return _parse_object(input, target_class, scene_root)
		TYPE_ARRAY:
			if input is Array:
				return _success(parse_plain_value(input))
		TYPE_DICTIONARY:
			if input is Dictionary:
				return _success(parse_plain_value(input))
		_:
			if input is Array and _is_packed_array_type(target_type):
				return _parse_packed_array(input, target_type)

	return _failure(
		"Expected a %s but got %s. Tip: any value can be written as a Godot literal string, for example \"Vector2(1, 2)\"."
		% [type_string(target_type), JSON.stringify(input)]
	)


## Types Godot converts into each other without losing what was meant.
const CONVERTIBLE_TYPES := [
	[TYPE_BOOL, TYPE_INT, TYPE_FLOAT], [TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH],
	[TYPE_VECTOR2, TYPE_VECTOR2I], [TYPE_VECTOR3, TYPE_VECTOR3I], [TYPE_VECTOR4, TYPE_VECTOR4I],
	[TYPE_RECT2, TYPE_RECT2I], [TYPE_BASIS, TYPE_QUATERNION], [TYPE_TRANSFORM3D, TYPE_PROJECTION],
]


static func _convert_variant(value: Variant, target_type: int, target_class: String, scene_root: Node) -> Dictionary:
	if typeof(value) == target_type:
		return _success(value)
	if target_type == TYPE_OBJECT:
		return _parse_object(value, target_class, scene_root)
	# Godot turns a value it cannot convert, such as a Vector2 for a number, into 0 without a word.
	if not _is_same_family(typeof(value), target_type):
		return _failure("Expected a %s but got a %s." % [type_string(target_type), type_string(typeof(value))])
	return _success(type_convert(value, target_type))


static func _is_same_family(first_type: int, second_type: int) -> bool:
	for family: Array in CONVERTIBLE_TYPES:
		if family.has(first_type) and family.has(second_type):
			return true
	return _is_packed_array_type(first_type) and second_type == TYPE_ARRAY or first_type == TYPE_ARRAY and _is_packed_array_type(second_type)


static func _parse_untyped_value(input: Variant) -> Variant:
	if input is String and (input.begins_with("res://") or input.begins_with("uid://")) and ResourceLoader.exists(input):
		return load(input)
	return parse_plain_value(input)


## A value where nothing says what type it should be. JSON has only one kind of number, so 3
## arrives as 3.0; a person who writes 3 means the whole number. Paths stay text.
static func parse_plain_value(input: Variant) -> Variant:
	if input is String and _looks_like_godot_literal(input):
		var literal_value: Variant = str_to_var(input)
		return literal_value if literal_value != null else input
	if input is float and is_finite(input) and input == floorf(input) and absf(input) < LARGEST_EXACT_WHOLE_NUMBER:
		return int(input)
	if input is Array and not input.is_typed():
		return input.map(parse_plain_value)
	if input is Dictionary and not input.is_typed():
		var values := {}
		for key in input:
			values[key] = parse_plain_value(input[key])
		return values
	return input


## Text that means a value but is not how Godot writes it: "100, 50", "(100, 50)", "[100, 50]",
## '{"x": 1, "y": 2}', "Vector2.ZERO", "Color.RED", 'Color("#ff0000")'. Null when it is none of these.
static func _read_loose_text(text: String, target_type: int) -> Variant:
	text = text.strip_edges()
	if text.begins_with("[") or text.begins_with("{"):
		var parser := JSON.new()
		return parser.data if parser.parse(text) == OK else null
	if NAMED_VALUES.has(text):
		return NAMED_VALUES[text]
	if text.begins_with("Color."):
		return _parse_color(text.trim_prefix("Color.")).get("value")
	var color_text := RegEx.create_from_string("^Color\\(\\s*[\"']([^\"']+)[\"']\\s*(?:,\\s*([0-9.]+)\\s*)?\\)$").search(text)
	if color_text != null:
		var color: Variant = _parse_color(color_text.get_string(1)).get("value")
		if color != null and color_text.get_string(2) != "":
			color.a = color_text.get_string(2).to_float()
		return color
	var is_made_of_numbers := target_type in [
		TYPE_VECTOR2, TYPE_VECTOR2I, TYPE_VECTOR3, TYPE_VECTOR3I, TYPE_VECTOR4, TYPE_VECTOR4I, TYPE_RECT2, TYPE_RECT2I, TYPE_AABB, TYPE_COLOR,
	]
	if is_made_of_numbers and text.contains(","):
		var numbers := text.trim_prefix("(").trim_suffix(")").split(",")
		if Array(numbers).all(func(number: String) -> bool: return number.strip_edges().is_valid_float()):
			return Array(numbers).map(func(number: String) -> float: return number.strip_edges().to_float())
	return null


static func _looks_like_godot_literal(text: String) -> bool:
	var opening_parenthesis_index := text.find("(")
	if opening_parenthesis_index <= 0 or not text.strip_edges().ends_with(")"):
		return false
	return LITERAL_CONSTRUCTOR_NAMES.has(text.substr(0, opening_parenthesis_index).strip_edges())


static func _parse_color(input: Variant) -> Dictionary:
	if input is Color:
		return _success(input)
	if input is String:
		var invalid_marker := Color(-1, -1, -1, -1)
		var parsed_color := Color.from_string(input, invalid_marker)
		if parsed_color != invalid_marker:
			return _success(parsed_color)
		return _failure("'%s' is not a color. Use \"#rrggbb\", \"#rrggbbaa\", a name like \"red\", or [r, g, b, a] with values from 0 to 1." % input)
	if input is Array and input.size() >= 3:
		var alpha: float = float(input[3]) if input.size() >= 4 else 1.0
		return _success(Color(float(input[0]), float(input[1]), float(input[2]), alpha))
	if input is Dictionary and input.has("r") and input.has("g") and input.has("b"):
		return _success(Color(float(input["r"]), float(input["g"]), float(input["b"]), float(input.get("a", 1.0))))
	return _failure("Could not read %s as a color." % JSON.stringify(input))


static func _parse_vector(input: Variant, target_type: int) -> Dictionary:
	var component_names: Array[String] = ["x", "y"]
	if target_type in [TYPE_VECTOR3, TYPE_VECTOR3I]:
		component_names = ["x", "y", "z"]
	elif target_type in [TYPE_VECTOR4, TYPE_VECTOR4I]:
		component_names = ["x", "y", "z", "w"]

	var components: Array[float] = []
	if input is Array and input.size() == component_names.size():
		for component in input:
			if not _is_number(component):
				return _failure("%s is not a number in %s." % [JSON.stringify(component), JSON.stringify(input)])
			components.append(float(component))
	elif input is Dictionary:
		for component_name in component_names:
			if not input.has(component_name):
				return _failure("Missing '%s' in %s." % [component_name, JSON.stringify(input)])
			if not _is_number(input[component_name]):
				return _failure("'%s' is not a number in %s." % [component_name, JSON.stringify(input)])
			components.append(float(input[component_name]))
	elif input is float or input is int:
		for component_name in component_names:
			components.append(float(input))
	else:
		return _failure("Expected %d numbers for a %s, for example [1, 2]." % [component_names.size(), type_string(target_type)])

	match target_type:
		TYPE_VECTOR2:
			return _success(Vector2(components[0], components[1]))
		TYPE_VECTOR2I:
			return _success(Vector2i(int(components[0]), int(components[1])))
		TYPE_VECTOR3:
			return _success(Vector3(components[0], components[1], components[2]))
		TYPE_VECTOR3I:
			return _success(Vector3i(int(components[0]), int(components[1]), int(components[2])))
		TYPE_VECTOR4:
			return _success(Vector4(components[0], components[1], components[2], components[3]))
		_:
			return _success(Vector4i(int(components[0]), int(components[1]), int(components[2]), int(components[3])))


## [x, y, width, height], [[x, y], [width, height]], {"position", "size"} or {"x", "y", "width", "height"};
## for an AABB the same with three numbers each.
static func _parse_rectangle(input: Variant, target_type: int) -> Dictionary:
	var is_box := target_type == TYPE_AABB
	var numbers_per_part := 3 if is_box else 2
	var position: Variant = null
	var size: Variant = null
	if input is Array and input.size() == numbers_per_part * 2:
		position = input.slice(0, numbers_per_part)
		size = input.slice(numbers_per_part)
	elif input is Array and input.size() == 2 and not input.any(func(part: Variant) -> bool: return part is int or part is float):
		position = input[0]
		size = input[1]
	elif input is Dictionary and input.has("size"):
		position = input.get("position", 0)
		size = input["size"]
	elif input is Dictionary and not is_box and input.has("x") and input.has("y"):
		position = [input["x"], input["y"]]
		size = [input.get("width", input.get("w")), input.get("height", input.get("h"))]
	var part_type := TYPE_VECTOR3 if is_box else TYPE_VECTOR2 if target_type == TYPE_RECT2 else TYPE_VECTOR2I
	var position_conversion := from_json_value(position, part_type)
	var size_conversion := from_json_value(size, part_type)
	if not position_conversion["ok"] or not size_conversion["ok"]:
		return _failure("Expected a %s, for example %s, but got %s." % [
			type_string(target_type),
			'{"position": [0, 0, 0], "size": [1, 1, 1]}' if is_box else '{"position": [0, 0], "size": [16, 16]}',
			JSON.stringify(input),
		])
	match target_type:
		TYPE_RECT2:
			return _success(Rect2(position_conversion["value"], size_conversion["value"]))
		TYPE_RECT2I:
			return _success(Rect2i(position_conversion["value"], size_conversion["value"]))
		_:
			return _success(AABB(position_conversion["value"], size_conversion["value"]))


## The type a property really takes. A few classes announce a plain Array but hold a packed one
## (ConvexPolygonShape3D.points), and would turn a plain list into zeros.
static func get_real_type(object: Object, property_information: Dictionary) -> int:
	var announced_type := int(property_information["type"])
	if announced_type == TYPE_ARRAY:
		var current_type := typeof(object.get(property_information["name"]))
		if _is_packed_array_type(current_type):
			return current_type
	return announced_type


static func _is_number(input: Variant) -> bool:
	return input is float or input is int or (input is String and input.is_valid_float())


## Points and colors as [[x, y], ...], [{"x": 1, "y": 2}, ...] or one flat list of numbers. Godot's
## own conversion turns everything it cannot read into zeros, so every item is converted here.
static func _parse_packed_array(input: Array, target_type: int) -> Dictionary:
	var item_type := TYPE_NIL
	var numbers_per_item := 1
	match target_type:
		TYPE_PACKED_VECTOR2_ARRAY:
			item_type = TYPE_VECTOR2
			numbers_per_item = 2
		TYPE_PACKED_VECTOR3_ARRAY:
			item_type = TYPE_VECTOR3
			numbers_per_item = 3
		TYPE_PACKED_VECTOR4_ARRAY:
			item_type = TYPE_VECTOR4
			numbers_per_item = 4
		TYPE_PACKED_COLOR_ARRAY:
			item_type = TYPE_COLOR
		TYPE_PACKED_STRING_ARRAY:
			item_type = TYPE_STRING
		TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY:
			item_type = TYPE_FLOAT
		_:
			item_type = TYPE_INT
	var items := input
	if numbers_per_item > 1 and not input.is_empty() and input.all(_is_number):
		if input.size() % numbers_per_item != 0:
			return _failure("A list of %s needs %d numbers for each point, but this one has %d numbers." % [type_string(item_type), numbers_per_item, input.size()])
		items = []
		for first_index in range(0, input.size(), numbers_per_item):
			items.append(input.slice(first_index, first_index + numbers_per_item))
	var conversion := parse_items(items, item_type, "", null)
	if not conversion["ok"]:
		return conversion
	return _success(type_convert(conversion["value"], target_type))


## Converts every item of a list. Returns {"ok", "value": Array}, or the first error with its position.
static func parse_items(items: Array, item_type: int, item_class: String, scene_root: Node) -> Dictionary:
	var converted_items := []
	for item_index in items.size():
		var conversion := from_json_value(items[item_index], item_type, item_class, scene_root)
		if not conversion["ok"]:
			return _failure("Item %d: %s" % [item_index, conversion["error"]])
		converted_items.append(conversion["value"])
	return _success(converted_items)


static func _parse_object(input: Variant, target_class: String, scene_root: Node) -> Dictionary:
	if input == null:
		return _success(null)
	if input is Object:
		return _check_object_class(input, target_class, "A %s" % input.get_class())
	if input is Dictionary and input.has("class") and not input.has("type") and not input.has("node"):
		input = input.duplicate()
		input["type"] = input["class"]
		input.erase("class")
	if input is Dictionary and input.has("type"):
		return build_resource(input, target_class, scene_root)
	if input is Dictionary and input.has("node"):
		input = String(input["node"])
	if not input is String:
		return _failure("Expected a resource path (\"res://...\"), a node path or null, got %s." % JSON.stringify(input))

	var text: String = input.trim_suffix(".new()")
	if text.begins_with("res://") or text.begins_with("uid://") or text.begins_with("user://"):
		if not ResourceLoader.exists(text):
			return _failure("No resource exists at '%s'." % text)
		var resource := load(text)
		if resource == null:
			return _failure("'%s' could not be loaded." % text)
		return _check_object_class(resource, target_class, "'%s' is a %s and" % [text, resource.get_class()])

	var accepted_classes := _checkable_classes(target_class)
	if Array(accepted_classes).any(func(accepted: String) -> bool: return ClassDB.is_parent_class(accepted, "Resource")):
		if ClassDB.class_exists(text) and ClassDB.can_instantiate(text) and _is_one_of(text, accepted_classes):
			# A class name creates a new, empty resource of that class, like "New ..." in the inspector.
			return _success(ClassDB.instantiate(text))
		return _failure("'%s' is not a resource path or a %s class name." % [text, " or ".join(accepted_classes)])

	if scene_root != null:
		var node := NodeSearch.find_node(scene_root, text)
		if node != null:
			return _check_object_class(node, target_class, "%s is a %s and" % [text, node.get_class()])
	return _failure("Could not find a node or resource named '%s'." % text)


## Godot drops an object of the wrong class without a word.
static func _check_object_class(object: Object, target_class: String, description: String) -> Dictionary:
	var needed_classes := _checkable_classes(target_class)
	if not needed_classes.is_empty():
		if _is_one_of(object.get_class(), needed_classes):
			return _success(object)
		return _failure("%s does not fit: this property needs a %s." % [description, " or ".join(needed_classes)])
	var is_script_class := ProjectSettings.get_global_class_list().any(func(global_class: Dictionary) -> bool: return String(global_class["class"]) == target_class)
	if not is_script_class:
		return _success(object)
	var script: Script = object.get_script()
	while script != null:
		if String(script.get_global_name()) == target_class:
			return _success(object)
		script = script.get_base_script()
	return _failure("%s does not fit: this property needs a %s." % [description, target_class])


## "Mesh" for a list like "QuadMesh,BoxMesh,Mesh" (Godot 4.8 names every class a property takes):
## when one entry covers all others, it says enough. Other lists are returned as they are.
static func shorten_class_list(class_list: String) -> String:
	var classes := class_list.split(",", false)
	for candidate in classes:
		var covers_all := Array(classes).all(
			func(other: String) -> bool: return ClassDB.class_exists(other) and ClassDB.is_parent_class(other, candidate)
		)
		if covers_all:
			return candidate
	return class_list


## The classes a value can be checked against. Godot names them as "Texture2D" or as a list like
## "CanvasItemMaterial,ShaderMaterial". Empty when there is nothing to check: no class, or a script class.
static func _checkable_classes(class_list: String) -> PackedStringArray:
	var classes := PackedStringArray()
	for entry in class_list.split(",", false):
		if entry.begins_with("-"):
			continue  # Godot's way of leaving one class out of the list.
		if not ClassDB.class_exists(entry):
			return PackedStringArray()
		classes.append(entry)
	return classes


static func _is_one_of(object_class: String, classes: PackedStringArray) -> bool:
	return Array(classes).any(
		func(accepted: String) -> bool: return ClassDB.is_parent_class(object_class, accepted)
	)


static func _is_packed_array_type(variant_type: int) -> bool:
	return variant_type >= TYPE_PACKED_BYTE_ARRAY and variant_type <= TYPE_PACKED_VECTOR4_ARRAY


static func _success(value: Variant) -> Dictionary:
	return {"ok": true, "value": value}


static func _failure(error_message: String) -> Dictionary:
	return {"ok": false, "error": error_message}


## Creates a new resource from {"type": "StyleBoxFlat", "properties": {"bg_color": "#222"}}.
## Property values are converted like any other value, so resources can be nested.
## The settings may also stand next to "type": {"type": "RectangleShape2D", "size": [32, 48]}.
static func build_resource(description: Dictionary, target_class: String = "", scene_root: Node = null) -> Dictionary:
	var resource_type := String(description.get("type", ""))
	if not ClassDB.class_exists(resource_type) or not ClassDB.is_parent_class(resource_type, "Resource"):
		return _failure("'%s' is not a resource class." % resource_type)
	if not ClassDB.can_instantiate(resource_type):
		return _failure("%s is a base class and cannot be created directly." % resource_type)
	var accepted_classes := _checkable_classes(target_class)
	if not accepted_classes.is_empty() and not _is_one_of(resource_type, accepted_classes):
		return _failure("This property needs a %s, but %s is not one." % [" or ".join(accepted_classes), resource_type])
	var resource: Resource = ClassDB.instantiate(resource_type)
	var properties: Variant = description.get("properties", {})
	if not properties is Dictionary:
		return _failure("\"properties\" of a %s must be an object." % resource_type)
	properties = properties.duplicate()
	for field_name in description:
		if not field_name in ["type", "properties"]:
			properties[field_name] = description[field_name]
	for property_name in properties:
		var property_information := {}
		for property in resource.get_property_list():
			if property["name"] == property_name:
				property_information = property
				break
		if property_information.is_empty():
			return _failure("%s has no property '%s'." % [resource_type, property_name])
		var property_class := String(property_information.get("class_name", ""))
		if int(property_information["type"]) == TYPE_OBJECT and int(property_information.get("hint", 0)) == PROPERTY_HINT_RESOURCE_TYPE:
			property_class = String(property_information.get("hint_string", ""))
		var conversion := from_json_value(properties[property_name], get_real_type(resource, property_information), property_class, scene_root)
		if not conversion["ok"]:
			return _failure("%s.%s: %s" % [resource_type, property_name, conversion["error"]])
		resource.set(property_name, conversion["value"])
	return _success(resource)
