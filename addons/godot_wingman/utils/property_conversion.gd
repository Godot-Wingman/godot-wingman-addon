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
	if input == null and property_path.begins_with("theme_override_"):
		return {"ok": true, "value": null}  # Godot's way to remove an override.
	if property_path.contains(":"):
		var place := find_sub_property(object, property_path, values_set_before)
		if place.has("error"):
			return {"ok": false, "error": place["error"]}
		if place["holder"] is Object:
			return convert_for_property(place["holder"], place["name"], input, scene_root)
		return ValueCodec.from_json_value(input, typeof(place["value"]), "", scene_root)

	var property_information := find_property_information(object, property_path)
	if property_information.is_empty():
		if property_path.begins_with("metadata/"):
			return ValueCodec.from_json_value(input, TYPE_NIL, "", scene_root)
		return {"ok": false, "error": "%s has no property '%s'.%s" % [object.get_class(), property_path, suggest_property_names(object, property_path)]}

	var property_type := ValueCodec.get_real_type(object, property_information)
	var property_class := String(property_information.get("class_name", ""))
	if property_type == TYPE_OBJECT and int(property_information.get("hint", 0)) in [PROPERTY_HINT_RESOURCE_TYPE, PROPERTY_HINT_NODE_TYPE]:
		# The accepted classes are in the hint, for example "Texture2D" or "Label".
		property_class = String(property_information.get("hint_string", ""))
	if property_type == TYPE_ARRAY and input is Array:
		return _convert_typed_array(property_information, input, object.get(property_path), scene_root)
	return ValueCodec.from_json_value(input, property_type, property_class, scene_root)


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
		return {"ok": true, "value": input}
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
	if scored_candidates.is_empty():
		return " Use get_properties to see all properties."
	scored_candidates.sort_custom(func(first: Array, second: Array) -> bool: return first[0] > second[0])
	var suggestions: Array[String] = []
	for scored_candidate in scored_candidates.slice(0, 6):
		suggestions.append(scored_candidate[1])
	return " Did you mean: %s?" % ", ".join(suggestions)
