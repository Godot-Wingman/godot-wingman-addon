@tool
extends RefCounted
## Compares two versions of a scene file (.tscn) by its nodes, because the text itself
## says little to a person: which nodes were added, removed or changed, and how.

const MAXIMUM_VALUE_LENGTH := 80


## [{"change": "added" | "changed" | "removed", "path": String, "type": String,
## "properties": Array[String]}]. The root's path is ".". Resources stored in the scene and
## signal connections are listed the same way, with the type "resource" or "signal". A new
## order of nodes is a change of their parent.
static func compare(before: Variant, after: Variant) -> Array[Dictionary]:
	var old_parts := _read_parts(before)
	var new_parts := _read_parts(after)
	var changes: Array[Dictionary] = []
	for part_key: String in new_parts:
		var new_part: Dictionary = new_parts[part_key]
		if not old_parts.has(part_key):
			changes.append(_make_change("added", new_part, _describe_values(new_part["values"])))
			continue
		var property_changes := _compare_values(old_parts[part_key]["values"], new_part["values"])
		if old_parts[part_key]["type"] != new_part["type"]:
			property_changes.push_front("type: %s -> %s" % [old_parts[part_key]["type"], new_part["type"]])
		if new_part.has("children"):
			property_changes.append_array(_compare_order(old_parts[part_key]["children"], new_part["children"]))
		if not property_changes.is_empty():
			changes.append(_make_change("changed", new_part, property_changes))
	for part_key: String in old_parts:
		if not new_parts.has(part_key):
			changes.append(_make_change("removed", old_parts[part_key], []))
	return changes


static func _make_change(change: String, part: Dictionary, properties: Array) -> Dictionary:
	return {"change": change, "path": part["path"], "type": part["type"], "properties": properties}


static func _describe_values(values: Dictionary) -> Array:
	return values.keys().map(func(property_name: String) -> String: return "%s: %s" % [property_name, _shorten(values[property_name])])


static func _compare_values(old_values: Dictionary, new_values: Dictionary) -> Array:
	var changes := []
	for property_name: String in new_values:
		if not old_values.has(property_name):
			changes.append("%s: %s" % [property_name, _shorten(new_values[property_name])])
		elif old_values[property_name] != new_values[property_name]:
			changes.append("%s: %s -> %s" % [property_name, _shorten(old_values[property_name]), _shorten(new_values[property_name])])
	for property_name: String in old_values:
		if not new_values.has(property_name):
			changes.append("%s: %s -> default" % [property_name, _shorten(old_values[property_name])])
	return changes


## Only children that are in both versions count: adding one does not change the order.
static func _compare_order(old_children: Array, new_children: Array) -> Array:
	var old_order := old_children.filter(func(child_name: String) -> bool: return new_children.has(child_name))
	var new_order := new_children.filter(func(child_name: String) -> bool: return old_children.has(child_name))
	if old_order == new_order:
		return []
	return ["order of the children: %s -> %s" % [_shorten(", ".join(old_order)), _shorten(", ".join(new_order))]]


static func _shorten(value: String) -> String:
	var one_line := value.replace("\n", " ")
	return one_line if one_line.length() <= MAXIMUM_VALUE_LENGTH else one_line.left(MAXIMUM_VALUE_LENGTH) + "..."


## Part key -> {"path", "type", "values": property name -> value as text}. Nodes also have
## "children": the names of their children, in order.
static func _read_parts(scene_text: Variant) -> Dictionary:
	var parts := {}
	if not scene_text is String:
		return parts
	var property_line := RegEx.create_from_string("^([\\w/:.\\- ]+) = (.*)$")
	var external_reference := RegEx.create_from_string("ExtResource\\(\"([^\"]+)\"\\)")
	var external_paths := {}
	var values := {}
	var property_name := ""
	var is_text_open := false
	for line: String in String(scene_text).replace("\r\n", "\n").split("\n"):
		if is_text_open:
			# A text over more lines, for example a script stored in the scene.
			values[property_name] += "\n" + line
			is_text_open = not _has_open_text(line)
			continue
		var header := _read_header(line)
		if not header.is_empty():
			property_name = ""
			values = {}
			match header["tag"]:
				"ext_resource":
					external_paths[header.get("id", "")] = header.get("path", "")
				"node":
					var path := _get_node_path(header)
					var type := String(header.get("type", ""))
					if type == "":
						# An instance of another scene, or a changed node inside one.
						var instance := external_reference.search(line)
						type = String(external_paths.get(instance.get_string(1), "")).get_file() if instance != null else ""
					var groups := RegEx.create_from_string(" groups=(\\[.*?\\])").search(line)
					if groups != null:
						values["groups"] = groups.get_string(1)
					parts["node " + path] = {"path": path, "type": type, "values": values, "children": []}
					var parent_key := "node " + String(header.get("parent", ""))
					if parts.has(parent_key):
						parts[parent_key]["children"].append(String(header.get("name", "")))
				"sub_resource":
					parts["resource " + String(header.get("id", ""))] = {"path": header.get("type", ""), "type": "resource", "values": values}
				"connection":
					var description := "%s.%s -> %s.%s" % [header.get("from", ""), header.get("signal", ""), header.get("to", ""), header.get("method", "")]
					parts["signal " + description] = {"path": description, "type": "signal", "values": values}
			continue
		var property := property_line.search(line)
		if property != null:
			property_name = property.get_string(1)
			var value := property.get_string(2)
			for reference in external_reference.search_all(value):
				value = value.replace(reference.get_string(), "\"%s\"" % external_paths.get(reference.get_string(1), ""))
			values[property_name] = value
			is_text_open = _has_open_text(value)
		elif property_name != "" and line != "":
			values[property_name] += "\n" + line
	return parts


## Whether a value stops in the middle of a text that goes on in the next line.
static func _has_open_text(value: String) -> bool:
	return value.replace("\\\\", "").replace("\\\"", "").count("\"") % 2 == 1


## `[node name="Coin" type="Sprite2D" parent="."]` -> {"tag": "node", "name": "Coin", ...}, or {}.
static func _read_header(line: String) -> Dictionary:
	if not line.begins_with("["):
		return {}
	var header_match := RegEx.create_from_string("^\\[(gd_scene|ext_resource|sub_resource|node|connection|editable)\\b(.*)\\]$").search(line)
	if header_match == null:
		return {}
	var header := {"tag": header_match.get_string(1)}
	for attribute in RegEx.create_from_string(" (\\w+)=\"([^\"]*)\"").search_all(header_match.get_string(2)):
		header[attribute.get_string(1)] = attribute.get_string(2)
	return header


static func _get_node_path(header: Dictionary) -> String:
	if not header.has("parent"):
		return "."
	var parent := String(header["parent"])
	return String(header.get("name", "")) if parent == "." else parent.path_join(String(header.get("name", "")))
