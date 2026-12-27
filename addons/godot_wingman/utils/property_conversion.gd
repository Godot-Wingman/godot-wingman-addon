@tool
extends RefCounted
## Finds properties of nodes and resources and converts JSON values for them. Also used in the
## running game, so nothing here may need the editor; see property_editing.gd for that part.

const ValueCodec := preload("value_codec.gd")

## Property lists also contain group and category headers; those are not properties.
const HEADER_USAGE_FLAGS := PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP
## What can stand after ":" for values that are not objects, as in "position:x".
const MEMBERS_OF_TYPE := {
	TYPE_VECTOR2: ["x", "y"], TYPE_VECTOR2I: ["x", "y"],
	TYPE_VECTOR3: ["x", "y", "z"], TYPE_VECTOR3I: ["x", "y", "z"],
	TYPE_VECTOR4: ["x", "y", "z", "w"], TYPE_VECTOR4I: ["x", "y", "z", "w"],
	TYPE_RECT2: ["position", "size", "end"], TYPE_RECT2I: ["position", "size", "end"],
	TYPE_AABB: ["position", "size", "end"], TYPE_PLANE: ["x", "y", "z", "d", "normal"],
	TYPE_QUATERNION: ["x", "y", "z", "w"], TYPE_BASIS: ["x", "y", "z"], TYPE_PROJECTION: ["x", "y", "z", "w"],
	TYPE_TRANSFORM2D: ["x", "y", "origin"], TYPE_TRANSFORM3D: ["basis", "origin"],
	TYPE_COLOR: ["r", "g", "b", "a", "h", "s", "v", "r8", "g8", "b8", "a8"],
}


## The property description from get_property_list(), or an empty Dictionary.
## For a path like "position:x" or "material:albedo_color" the first part is used.
static func find_property_information(object: Object, property_path: String) -> Dictionary:
	var base_property_name := property_path.get_slice(":", 0)
	for property in object.get_property_list():
		if property["name"] == base_property_name:
			return property
	return {}


## The same values with the names Godot uses: "position.x" and "shape/radius" become "position:x" and
## "shape:radius". Names that exist as they are stay ("theme_override_colors/font_color").
static func clean_property_names(object: Object, values: Dictionary) -> Dictionary:
	var cleaned_values := {}
	for given_name in values:
		var property_path := String(given_name)
		if not property_path.contains(":") and find_property_information(object, property_path).is_empty():
			var plain_path := property_path.replace(".", ":").replace("/", ":")
			if plain_path != property_path and not find_property_information(object, plain_path).is_empty():
				property_path = plain_path
		cleaned_values[property_path] = values[given_name]
	return cleaned_values


## Properties a person can see in the inspector.
static func list_inspector_properties(object: Object) -> Array[Dictionary]:
	var properties: Array[Dictionary] = []
	for property in object.get_property_list():
		var usage := int(property["usage"])
		if usage & HEADER_USAGE_FLAGS != 0 or usage & PROPERTY_USAGE_EDITOR == 0:
			continue
		properties.append(property)
	return properties


## Converts a JSON value into the type of the property. `values_set_before` are values of the same
## change, so {"shape": "CircleShape2D", "shape:radius": 24} works. Returns {"ok", "value"} or {"ok": false, "error"}.
static func convert_for_property(object: Object, property_path: String, input: Variant, scene_root: Node, values_set_before := {}) -> Dictionary:
	var conversion := _convert_for_property(object, property_path, input, scene_root, values_set_before)
	if not conversion["ok"] and not conversion.has("kind"):
		var property_information := find_property_information(object, property_path)
		conversion["kind"] = "wrong_value.%s" % type_string(ValueCodec.get_real_type(object, property_information)) if not property_information.is_empty() else "wrong_value"
	return conversion


static func _convert_for_property(object: Object, property_path: String, input: Variant, scene_root: Node, values_set_before: Dictionary) -> Dictionary:
	if input == null and property_path.begins_with("theme_override_"):
		return {"ok": true, "value": null}  # Godot's way to remove an override.
	if property_path.contains(":"):
		var place := find_sub_property(object, property_path, values_set_before)
		if place.has("error"):
			return {"ok": false, "kind": "no_such_property", "error": place["error"]}
		if place["holder"] is Object:
			return convert_for_property(place["holder"], place["name"], input, scene_root)
		return ValueCodec.from_json_value(input, typeof(place["value"]), "", scene_root)

	var property_information := find_property_information(object, property_path)
	if property_information.is_empty():
		if property_path.begins_with("metadata/"):
			return ValueCodec.from_json_value(input, TYPE_NIL, "", scene_root)
		return {"ok": false, "kind": _name_missing_property_kind(object, property_path), "error": _describe_missing_property(object, property_path)}

	var property_type := ValueCodec.get_real_type(object, property_information)
	var property_class := String(property_information.get("class_name", ""))
	if property_type == TYPE_OBJECT and int(property_information.get("hint", 0)) in [PROPERTY_HINT_RESOURCE_TYPE, PROPERTY_HINT_NODE_TYPE]:
		# The accepted classes are in the hint, for example "Texture2D" or "Label".
		property_class = String(property_information.get("hint_string", ""))
	if property_type in [TYPE_ARRAY, TYPE_DICTIONARY] and input is String:
		# JSON as text goes the same way as real JSON.
		var parser := JSON.new()
		if parser.parse(input) == OK and typeof(parser.data) == property_type:
			input = parser.data
	if property_type == TYPE_ARRAY and input is Array:
		return _convert_typed_array(property_information, input, object.get(property_path), scene_root)
	if property_type == TYPE_OBJECT and object is Node and input is String and (input.begins_with("../") or input.begins_with("./")):
		# As get_node() in a script of this node would read it.
		var relative_node: Node = object.get_node_or_null(NodePath(input)) if object.is_inside_tree() else null
		if relative_node != null:
			return _name_property(ValueCodec.from_json_value(relative_node, property_type, property_class, scene_root), property_path)
	if property_type == TYPE_INT and int(property_information.get("hint", 0)) in [PROPERTY_HINT_ENUM, PROPERTY_HINT_FLAGS]:
		var choice := _read_choice(object, property_information, input)
		if not choice.is_empty():
			return _name_property(choice, property_path)
	return _name_property(ValueCodec.from_json_value(input, property_type, property_class, scene_root), property_path)


## An error that says which property it is about: several are often set at once.
static func _name_property(conversion: Dictionary, property_path: String) -> Dictionary:
	if not conversion["ok"]:
		conversion["error"] = "%s: %s" % [property_path, conversion["error"]]
	return conversion


## For the usage counts: only classes of Godot itself are named, not those of a project or an extension.
static func _name_missing_property_kind(object: Object, property_path: String) -> String:
	if property_path == "groups" and object is Node:
		return "use_set_groups"
	if property_path in object:
		return "not_exported"
	var is_godot_class := ClassDB.class_exists(object.get_class()) and ClassDB.class_get_api_type(object.get_class()) in [ClassDB.API_CORE, ClassDB.API_EDITOR]
	return "no_such_property.%s" % object.get_class() if is_godot_class else "no_such_property"


static func _describe_missing_property(object: Object, property_path: String) -> String:
	var message := "%s has no property '%s'." % [object.get_class(), property_path]
	if property_path == "groups" and object is Node:
		return message + " Use set_groups."
	return message + suggest_property_names(object, property_path)


## The number of a choice given by its name: "Center", "center", "HORIZONTAL_ALIGNMENT_CENTER",
## "Control.SIZE_EXPAND_FILL". Several names, in a list or as "Fill, Expand" or "SIZE_FILL | SIZE_EXPAND",
## for flags. Empty when `input` is no name.
static func _read_choice(object: Object, property_information: Dictionary, input: Variant) -> Dictionary:
	var is_flags := int(property_information["hint"]) == PROPERTY_HINT_FLAGS
	if is_flags and input is String and not input.replace("|", ",").split(",", false).is_empty() and (input.contains("|") or input.contains(",")):
		input = Array(input.replace("|", ",").split(",", false))
	if is_flags and input is Array:
		var flags := 0
		for flag_name: Variant in input:
			if not (flag_name is String or flag_name is int or flag_name is float):
				return {"ok": false, "error": "%s is not one of the choices." % JSON.stringify(flag_name)}
			var is_name: bool = flag_name is String and not flag_name.strip_edges().is_valid_float()
			var flag := _read_choice(object, property_information, flag_name) if is_name else {"ok": true, "value": int(flag_name)}
			if not flag["ok"]:
				return flag
			flags |= int(flag["value"])
		return {"ok": true, "value": flags}
	if not input is String or input.is_valid_float():
		return {}

	var enum_name := _find_enum_of_property(object, String(property_information["name"]))
	var values_by_name := {}
	var next_value := 1 if is_flags else 0
	for option in String(property_information.get("hint_string", "")).split(",", false):
		if option.contains(":"):
			next_value = option.get_slice(":", 1).to_int()
		values_by_name[option.get_slice(":", 0)] = next_value
		next_value = next_value * 2 if is_flags else next_value + 1
	var option_names := ", ".join(PackedStringArray(values_by_name.keys()))
	if enum_name != "":
		for constant_name in ClassDB.class_get_enum_constants(object.get_class(), enum_name):
			values_by_name[constant_name] = ClassDB.class_get_integer_constant(object.get_class(), constant_name)

	var given_name: String = input.get_slice(".", input.get_slice_count(".") - 1).strip_edges()
	for name: String in values_by_name:
		if "".join(_split_words(name)) == "".join(_split_words(given_name)):
			return {"ok": true, "value": values_by_name[name]}
	# Without the words that only say which choice it is: "HORIZONTAL_ALIGNMENT_CENTER" is "Center",
	# and "bottom_center" is "PresetCenterBottom". Every other word has to be there.
	var known_words := _split_words(String(property_information["name"])) + _split_words(enum_name)
	var wanted_words := _keep_telling_words(given_name, known_words)
	var fitting_values := {}
	var values_by_word := {}
	for name: String in values_by_name:
		var words := _keep_telling_words(name, known_words)
		if not wanted_words.is_empty() and (words == wanted_words or "".join(words) == "".join(wanted_words)):
			fitting_values[values_by_name[name]] = true
		if words.size() == 1:
			values_by_word[words[0]] = values_by_name[name]
	if fitting_values.size() == 1:
		return {"ok": true, "value": fitting_values.keys()[0]}
	if is_flags and not wanted_words.is_empty() and Array(wanted_words).all(func(word: String) -> bool: return values_by_word.has(word)):
		var flags := 0
		for word in wanted_words:
			flags |= int(values_by_word[word])  # "expand_fill"
		return {"ok": true, "value": flags}
	return {"ok": false, "error": "'%s' is not one of the choices: %s." % [input, option_names]}


## The words of a name in alphabetical order, without those in `known_words`.
static func _keep_telling_words(name: String, known_words: PackedStringArray) -> PackedStringArray:
	var telling_words := PackedStringArray()
	for word in _split_words(name):
		if not known_words.has(word):
			telling_words.append(word)
	telling_words.sort()
	return telling_words


## "PresetCenterTop", "Center Top" and "CENTER_TOP" as words in small letters.
static func _split_words(name: String) -> PackedStringArray:
	var separated_name := RegEx.create_from_string("([a-z0-9])([A-Z])").sub(name, "$1 $2", true)
	return RegEx.create_from_string("[^a-z0-9]+").sub(separated_name.to_lower(), " ", true).split(" ", false)


## The enum a property of Godot takes ("MouseFilter"), which only its getter tells. "" when unknown.
static func _find_enum_of_property(object: Object, property_name: String) -> String:
	var getter_name := ClassDB.class_get_property_getter(object.get_class(), property_name)
	for method in ClassDB.class_get_method_list(object.get_class()):
		if method["name"] == getter_name:
			return String(method["return"]["class_name"]).get_slice(".", 1)
	return ""


## Follows a path like "shape:radius" or "position:x" to its last part. Returns {"holder", "name"},
## with the "value" when the holder is not an object, or {"error"}: Godot itself ignores a wrong
## path without a word.
static func find_sub_property(object: Object, property_path: String, values_set_before := {}) -> Dictionary:
	var names := property_path.split(":", false)
	var holder: Variant = object
	for name_index in names.size():
		var name := names[name_index]
		var is_last := name_index == names.size() - 1
		var value: Variant = null
		if holder is Object:
			if find_property_information(holder, name).is_empty() and not name.begins_with("metadata/"):
				return {"error": "%s has no property '%s'.%s" % [holder.get_class(), name, suggest_property_names(holder, name)]}
			if is_last:
				return {"holder": holder, "name": name}
			value = values_set_before[name] if name_index == 0 and values_set_before.has(name) else holder.get(name)
		elif holder is Dictionary:
			value = holder.get(name)
		elif MEMBERS_OF_TYPE.get(typeof(holder), []).has(name):
			value = holder[name]
		else:
			var members: Array = MEMBERS_OF_TYPE.get(typeof(holder), [])
			return {"error": "'%s': a %s has no '%s'.%s" % [property_path, type_string(typeof(holder)), name, "" if members.is_empty() else " It has: %s." % ", ".join(members)]}
		if is_last:
			return {"holder": holder, "name": name, "value": value}
		if value == null:
			var filled_path := ":".join(names.slice(0, name_index + 1))
			return {"error": "%s.%s is empty, so '%s' cannot be set. Set %s first, for example to the class name of a new resource." % [object.get_class(), filled_path, property_path, filled_path]}
		holder = value
	return {"error": "'%s' is not a property path." % property_path}


## For `@export var spots: Array[Vector2]`. Godot ignores a list with items of another type without
## a word, so they are converted one by one. The hint is "Vector2" or "24/17:PackedScene" (type/hint:class).
static func _convert_typed_array(property_information: Dictionary, input: Array, current_value: Variant, scene_root: Node) -> Dictionary:
	var hint_string := String(property_information.get("hint_string", ""))
	var item_type := TYPE_NIL
	var item_class := ""
	match int(property_information.get("hint", PROPERTY_HINT_NONE)):
		PROPERTY_HINT_TYPE_STRING:
			item_type = int(hint_string.get_slice(":", 0).get_slice("/", 0)) as Variant.Type
			item_class = hint_string.get_slice(":", 1) if hint_string.contains(":") else ""
		PROPERTY_HINT_ARRAY_TYPE:
			item_class = hint_string
			item_type = TYPE_OBJECT if hint_string != "" else TYPE_NIL
			for candidate_type in range(TYPE_BOOL, TYPE_MAX):
				if type_string(candidate_type) == hint_string:
					item_type = candidate_type as Variant.Type
	if item_type == TYPE_NIL or item_type == TYPE_ARRAY:
		return {"ok": true, "value": ValueCodec.parse_plain_value(input)}
	var conversion := ValueCodec.parse_items(input, item_type, item_class if item_type == TYPE_OBJECT else "", scene_root)
	if not conversion["ok"]:
		return conversion
	if current_value is Array and current_value.is_typed():
		# Also right for classes that are scripts, which the hint only names.
		conversion["value"] = Array(conversion["value"], current_value.get_typed_builtin(), current_value.get_typed_class_name(), current_value.get_typed_script())
	elif item_type != TYPE_OBJECT:
		conversion["value"] = Array(conversion["value"], item_type, "", null)
	elif ClassDB.class_exists(item_class):
		conversion["value"] = Array(conversion["value"], TYPE_OBJECT, item_class, null)
	return conversion


static func suggest_property_names(object: Object, wrong_name: String) -> String:
	var search_word := wrong_name.get_slice(":", 0).to_lower()
	# Score every property name by how similar it is (catches typos like "postion")
	# and whether one name contains the other (catches "color" -> "modulate_color").
	var scored_candidates: Array = []
	for property in list_inspector_properties(object):
		var candidate := String(property["name"])
		var similarity := candidate.to_lower().similarity(search_word)
		if candidate.to_lower().contains(search_word) or search_word.contains(candidate.to_lower()):
			similarity += 0.5
		if similarity >= 0.5:
			scored_candidates.append([similarity, candidate])
	var script: Script = object.get_script()
	if script != null and search_word in script.get_script_property_list().map(func(property: Dictionary) -> String: return String(property["name"]).to_lower()):
		return " It is a variable of %s without @export, so a scene cannot keep a value for it. Write @export in front of it, or set it in the script." % script.resource_path
	if scored_candidates.is_empty():
		return " Use get_properties to see all properties."
	scored_candidates.sort_custom(func(first: Array, second: Array) -> bool: return first[0] > second[0])
	var suggestions: Array[String] = []
	for scored_candidate in scored_candidates.slice(0, 6):
		suggestions.append(scored_candidate[1])
	return " Did you mean: %s?" % ", ".join(suggestions)
