extends Node
## Runs inside the game while it is started from the Godot editor, and lets the AI
## look at the game and play it.
##
## The editor adds this script as a temporary autoload right before the game starts
## and removes it when the game stops. It talks to the editor over Godot's own
## debugger connection (EngineDebugger), so it opens no network port. In a game that
## is not started from the editor (exported or run by hand) there is no debugger, and
## this node removes itself immediately.

const CAPTURE_NAME := "godot_wingman"
const WingmanError := preload("../utils/wingman_error.gd")
const NodeSearch := preload("../utils/node_search.gd")
const ValueCodec := preload("../utils/value_codec.gd")
const PropertyConversion := preload("../utils/property_conversion.gd")
const ImageEncoding := preload("../utils/image_encoding.gd")
const ScriptSource := preload("../utils/script_source.gd")
const InputSequencePlayer := preload("input_sequence_player.gd")

const DEFAULT_TREE_DEPTH := 6
const MAX_TREE_NODES := 600
const MAX_UI_ELEMENTS := 200
const MAX_CAPTURED_FRAMES := 12
## Shown by get_game_properties when no names are given, if the node has them.
const COMMON_PROPERTY_NAMES := ["position", "global_position", "rotation", "scale", "velocity", "visible", "text", "modulate", "current_animation"]

## Answers of these methods do not say which errors are new: pictures, and the log itself.
const METHODS_WITHOUT_ERRORS := ["screenshot", "capture_frames", "get_logs"]
const MAX_NEW_ERRORS := 5

var _log_capture: Object
## Errors from this log entry on were not told to the AI yet.
var _first_untold_log_id := 0
var _handlers_by_method: Dictionary = {}
var _input_player: InputSequencePlayer


func _ready() -> void:
	if not EngineDebugger.is_active():
		queue_free()
		return
	# Keep answering while the game is paused.
	process_mode = Node.PROCESS_MODE_ALWAYS
	_start_log_capture()
	if DisplayServer.get_name() == "headless":
		# Without a screen the window is 64 x 64, and clicks on the rest of the game are lost.
		get_tree().root.size = Vector2i(
			ProjectSettings.get_setting("display/window/size/viewport_width"),
			ProjectSettings.get_setting("display/window/size/viewport_height")
		)
	_input_player = InputSequencePlayer.new(get_tree(), self)
	_register_handlers()
	EngineDebugger.register_message_capture(CAPTURE_NAME, _on_debugger_message)
	EngineDebugger.send_message("%s:ready" % CAPTURE_NAME, [OS.get_process_id()])


func _exit_tree() -> void:
	if EngineDebugger.has_capture(CAPTURE_NAME):
		EngineDebugger.unregister_message_capture(CAPTURE_NAME)
	if _log_capture != null and OS.has_method("remove_logger"):
		OS.call("remove_logger", _log_capture)


func _start_log_capture() -> void:
	if not ClassDB.class_exists("Logger") or not OS.has_method("add_logger"):
		return
	# This script lives in addons/godot_wingman/runtime; the logger is in addons/godot_wingman/logging.
	var addon_directory: String = get_script().resource_path.get_base_dir().get_base_dir()
	_log_capture = load(addon_directory.path_join("logging/log_capture.gd")).new()
	OS.call("add_logger", _log_capture)


func _register_handlers() -> void:
	_handlers_by_method = {
		"get_state": _get_state,
		"get_tree": _get_game_tree,
		"get_properties": _get_properties,
		"set_properties": _set_properties,
		"call_method": _call_method,
		"execute_script": _execute_script,
		"screenshot": _screenshot,
		"capture_frames": _capture_frames,
		"list_ui_elements": _list_ui_elements,
		"play_input": _play_input,
		"stop_input": _stop_input,
		"click_ui_element": _click_ui_element,
		"wait_until": _wait_until,
		"wait": _wait,
		"set_paused": _set_paused,
		"step_frames": _step_frames,
		"set_time_scale": _set_time_scale,
		"get_logs": _get_logs,
		"get_performance": _get_performance,
	}


## Called by Godot for every debugger message starting with "godot_wingman:".
func _on_debugger_message(message: String, data: Array) -> bool:
	if message != "request" or data.size() < 3:
		return false
	_run_request(int(data[0]), String(data[1]), data[2] if data[2] is Dictionary else {})
	return true


func _run_request(request_id: int, method_name: String, params: Dictionary) -> void:
	var result: Variant
	if _handlers_by_method.has(method_name):
		result = await _handlers_by_method[method_name].call(params)
	else:
		result = WingmanError.new("UNKNOWN_METHOD", "The game bridge does not know '%s'." % method_name)
	# A script error gives null, like in the editor (bridge/request_dispatcher.gd).
	if result == null:
		result = WingmanError.broke_down(method_name)
	if result is WingmanError:
		EngineDebugger.send_message("%s:response" % CAPTURE_NAME, [request_id, false, result.to_dictionary()])
	else:
		if result is Dictionary and not METHODS_WITHOUT_ERRORS.has(method_name):
			var new_errors := _take_new_errors()
			if not new_errors.is_empty() and not result.has("errors_and_warnings"):
				result["new_errors"] = new_errors
		EngineDebugger.send_message("%s:response" % CAPTURE_NAME, [request_id, true, result])


## The errors since the last answer, one line per place in the code. An error in _process
## comes back every frame.
func _take_new_errors() -> Array[String]:
	var count_by_text := {}
	if _log_capture != null:
		for entry in _log_capture.get_entries(_first_untold_log_id, ["error", "script_error", "shader_error"], "", 0):
			var text := String(entry["message"])
			if String(entry.get("file", "")) != "":
				text += " (%s:%d)" % [entry["file"], entry.get("line", 0)]
			count_by_text[text] = int(count_by_text.get(text, 0)) + 1
	_first_untold_log_id = _next_log_id()
	var lines: Array[String] = []
	for text: String in count_by_text:
		if lines.size() == MAX_NEW_ERRORS:
			lines.append("%d more, see get_game_logs" % (count_by_text.size() - MAX_NEW_ERRORS))
			break
		lines.append(text if count_by_text[text] == 1 else "%s, %d times" % [text, count_by_text[text]])
	return lines


#region Finding nodes

## "." or "" = current scene, "Player/Sprite2D" = relative to it, "/root/GameState" = absolute.
func _find_node(node_path: String) -> Variant:
	var current_scene := get_tree().current_scene
	var found_node: Node = null
	if node_path.begins_with("/"):
		found_node = get_tree().root.get_node_or_null(NodePath(node_path))
	elif current_scene != null:
		found_node = NodeSearch.find_node(current_scene, node_path)
	if found_node == null:
		var hint := "Use get_game_tree to see the live nodes. Paths are relative to the current scene; use /root/Name for autoloads."
		var similar_paths: Array[String] = []
		if current_scene != null:
			similar_paths = NodeSearch.find_similar_node_paths(current_scene, node_path)
		if not similar_paths.is_empty():
			hint = "Did you mean: %s? " % ", ".join(similar_paths) + hint
		return WingmanError.new("NODE_NOT_FOUND", "No node at '%s' in the running game." % node_path, hint)
	return found_node


func _describe_path(node: Node) -> String:
	var current_scene := get_tree().current_scene
	if current_scene != null and (node == current_scene or current_scene.is_ancestor_of(node)):
		return String(current_scene.get_path_to(node))
	return String(node.get_path())

#endregion


#region Looking at the game

func _get_state(_params: Dictionary) -> Variant:
	var current_scene := get_tree().current_scene
	return {
		"current_scene": current_scene.scene_file_path if current_scene != null else null,
		"paused": get_tree().paused,
		"time_scale": Engine.time_scale,
		"fps": Engine.get_frames_per_second(),
		"frames_drawn": Engine.get_frames_drawn(),
		"seconds_running": Time.get_ticks_msec() / 1000.0,
		"viewport_size": var_to_str(get_viewport().get_visible_rect().size),
		"headless": DisplayServer.get_name() == "headless",
	}


func _get_game_tree(params: Dictionary) -> Variant:
	var start_node: Variant = _find_node(String(params.get("node_path", ".")))
	if start_node is WingmanError:
		return start_node
	var tree_lines: Array[String] = []
	var node_counts := {"shown": 0, "total": 0}
	_append_tree_lines(start_node, 0, int(params.get("max_depth", DEFAULT_TREE_DEPTH)), tree_lines, node_counts)
	var autoload_names: Array[String] = []
	for root_child in get_tree().root.get_children():
		if root_child != get_tree().current_scene and root_child != self:
			autoload_names.append(String(root_child.name))
	var result := {
		"tree": "\n".join(tree_lines),
		"total_nodes": node_counts["total"],
		"shown_nodes": node_counts["shown"],
		"truncated": node_counts["shown"] < node_counts["total"],
		"autoloads": autoload_names,
	}
	if result["truncated"]:
		result["note"] = "Not every node is listed. Pass node_path to see one branch, or raise max_depth."
	return result


## Lists nodes up to the depth and size limits, and counts every node, listed or not.
func _append_tree_lines(node: Node, depth: int, max_depth: int, tree_lines: Array[String], node_counts: Dictionary) -> void:
	node_counts["total"] += 1
	var is_listed: bool = depth <= max_depth and node_counts["shown"] < MAX_TREE_NODES
	if is_listed:
		node_counts["shown"] += 1
		var line := "%s (%s)" % [node.name, node.get_class()]
		if node is Node2D or node is Node3D:
			line += " at %s" % var_to_str(node.global_position)
		if "visible" in node and node.get("visible") == false:
			line += " hidden"
		tree_lines.append("  ".repeat(depth) + line)
		if depth == max_depth and node.get_child_count() > 0:
			tree_lines.append("  ".repeat(depth + 1) + "... %d children" % node.get_child_count())
	for child in node.get_children():
		_append_tree_lines(child, depth + 1, max_depth, tree_lines, node_counts)


func _get_properties(params: Dictionary) -> Variant:
	var node: Variant = _find_node(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var requested_names: Array = params.get("names", []) if params.get("names") is Array else []
	var name_filter := String(params.get("filter", "")).to_lower()
	var values := {}
	for property in node.get_property_list():
		var property_name := String(property["name"])
		var is_script_variable := int(property["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE != 0
		var is_wanted := false
		if not requested_names.is_empty():
			is_wanted = requested_names.has(property_name)
		elif name_filter != "":
			is_wanted = property_name.to_lower().contains(name_filter) and int(property["usage"]) & PROPERTY_USAGE_EDITOR != 0
		else:
			is_wanted = is_script_variable or COMMON_PROPERTY_NAMES.has(property_name)
		if is_wanted:
			values[property_name] = ValueCodec.to_json_value(node.get(property_name), get_tree().current_scene)
	return {"node": _describe_path(node), "class": node.get_class(), "values": values}


func _screenshot(params: Dictionary) -> Variant:
	if DisplayServer.get_name() == "headless":
		return WingmanError.new("NO_DISPLAY", "The game runs headless, so there is no picture.", "Run the game with a window.")
	await RenderingServer.frame_post_draw
	var encoded := ImageEncoding.encode_bytes(get_viewport().get_texture().get_image(), params)
	encoded["viewport_size"] = var_to_str(get_viewport().get_visible_rect().size)
	return encoded


## Several screenshots over time, to see movement and animation.
func _capture_frames(params: Dictionary) -> Variant:
	if DisplayServer.get_name() == "headless":
		return WingmanError.new("NO_DISPLAY", "The game runs headless, so there is no picture.")
	var frame_count := clampi(int(params.get("count", 4)), 2, MAX_CAPTURED_FRAMES)
	var interval_seconds := maxf(float(params.get("interval_seconds", 0.25)), 0.0)
	var frames: Array = []
	var start_milliseconds := 0
	for frame_index in frame_count:
		if frame_index > 0:
			await get_tree().create_timer(interval_seconds, true, false, true).timeout
		await RenderingServer.frame_post_draw
		if frame_index == 0:
			start_milliseconds = Time.get_ticks_msec()
		var seconds := snappedf((Time.get_ticks_msec() - start_milliseconds) / 1000.0, 0.01)
		var encoded := ImageEncoding.encode_bytes(get_viewport().get_texture().get_image(), params)
		encoded["seconds"] = seconds
		frames.append(encoded)
	return {"frames": frames, "viewport_size": var_to_str(get_viewport().get_visible_rect().size)}


## Visible buttons, labels and other controls with their text and screen rectangle, so
## the AI can find what to click without guessing coordinates.
func _list_ui_elements(params: Dictionary) -> Variant:
	var include_hidden := bool(params.get("include_hidden", false))
	var elements: Array = []
	for control in get_tree().root.find_children("*", "Control", true, false):
		if elements.size() >= MAX_UI_ELEMENTS:
			break
		if not include_hidden and not control.is_visible_in_tree():
			continue
		var element := {"path": _describe_path(control), "class": control.get_class(), "rect": var_to_str(_rectangle_on_screen(control))}
		if "text" in control and String(control.get("text")) != "":
			element["text"] = _shown_text(control)
		if control is BaseButton:
			element["disabled"] = control.disabled
		elements.append(element)
	return {"elements": elements}

#endregion


#region Changing the game

func _set_properties(params: Dictionary) -> Variant:
	var node: Variant = _find_node(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var changed := {}
	var given_values: Dictionary = params.get("properties", {}) if params.get("properties") is Dictionary else {}
	var new_values := PropertyConversion.clean_property_names(node, given_values)
	for property_path in new_values:
		var conversion := PropertyConversion.convert_for_property(node, String(property_path), new_values[property_path], get_tree().current_scene)
		if not conversion["ok"]:
			return WingmanError.new("INVALID_VALUE", "%s: %s" % [property_path, conversion["error"]], "Changed before this one: %s." % (", ".join(changed.keys()) if not changed.is_empty() else "nothing"))
		node.set_indexed(NodePath(String(property_path)), conversion["value"])
		changed[property_path] = ValueCodec.to_json_value(node.get_indexed(NodePath(String(property_path))))
	return {"node": _describe_path(node), "changed": changed}


func _call_method(params: Dictionary) -> Variant:
	var node: Variant = _find_node(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var method_name := String(params.get("method", ""))
	if not node.has_method(method_name):
		return WingmanError.new("METHOD_NOT_FOUND", "%s has no method '%s'." % [node.name, method_name])
	var conversion := _convert_arguments(node, method_name, params.get("arguments", []))
	if not conversion["ok"]:
		return WingmanError.new("INVALID_ARGUMENTS", conversion["error"])
	var first_log_id := _next_log_id()
	var returned_value: Variant = await node.callv(method_name, conversion["value"])
	var result := {"result": ValueCodec.to_json_value(returned_value, get_tree().current_scene)}
	var problems: Array = ScriptSource.split_printed_and_problems(_logs_since(first_log_id))["problems"]
	if not problems.is_empty():
		result["errors_and_warnings"] = problems
	return result


## Converts the arguments to the types the method declares. A call with wrong arguments
## would do nothing and answer null, which looks like it worked.
func _convert_arguments(node: Node, method_name: String, given_arguments: Array) -> Dictionary:
	var method: Dictionary = {}
	for candidate in node.get_method_list():
		if candidate["name"] == method_name:
			method = candidate
			break
	var parameters: Array = method.get("args", [])
	var required_count: int = parameters.size() - method.get("default_args", []).size()
	var takes_any_number: bool = method.is_empty() or int(method.get("flags", 0)) & METHOD_FLAG_VARARG != 0
	var is_count_wrong := given_arguments.size() < required_count or given_arguments.size() > parameters.size()
	if is_count_wrong and not takes_any_number:
		var descriptions := parameters.map(func(parameter: Dictionary) -> String:
			return "%s: %s" % [parameter["name"], "any" if parameter["type"] == TYPE_NIL else type_string(parameter["type"])])
		return {"ok": false, "error": "%s(%s) got %d argument(s); it needs %s." % [
			method_name, ", ".join(descriptions), given_arguments.size(),
			str(required_count) if required_count == parameters.size() else "%d to %d" % [required_count, parameters.size()],
		]}
	var arguments: Array = []
	for argument_index in given_arguments.size():
		var parameter: Dictionary = parameters[argument_index] if argument_index < parameters.size() else {}
		var conversion := ValueCodec.from_json_value(
			given_arguments[argument_index], int(parameter.get("type", TYPE_NIL)), String(parameter.get("class_name", "")), get_tree().current_scene
		)
		if not conversion["ok"]:
			return {"ok": false, "error": "%s: %s" % [parameter["name"], conversion["error"]]}
		arguments.append(conversion["value"])
	return {"ok": true, "value": arguments}


func _execute_script(params: Dictionary) -> Variant:
	var code := String(params.get("code", ""))
	var base_script_path: String = get_script().resource_path.get_base_dir().path_join("game_script_context.gd")
	var prepared_source := ScriptSource.prepare(code, base_script_path, false)
	var first_log_id := _next_log_id()

	var script := GDScript.new()
	script.source_code = prepared_source["source"]
	var compile_result := script.reload()
	if compile_result != OK:
		return WingmanError.new(
			"SCRIPT_COMPILE_ERROR",
			"The code did not compile (%s)." % error_string(compile_result),
			"Line numbers refer to your code. Use tabs for indentation.",
			ScriptSource.clean_log_entries(_logs_since(first_log_id), prepared_source["line_offset"])
		)

	var script_instance: Object = script.new()
	if "tree" in script_instance:
		script_instance.tree = get_tree()
		script_instance.root = get_tree().root
		script_instance.scene = get_tree().current_scene
	var returned_value: Variant = await script_instance.run()

	var log_summary := ScriptSource.split_printed_and_problems(ScriptSource.clean_log_entries(_logs_since(first_log_id), prepared_source["line_offset"]))
	var result := {"result": ValueCodec.to_json_value(returned_value, get_tree().current_scene)}
	if script_instance.has_method("get_output_lines") and not script_instance.get_output_lines().is_empty():
		result["output"] = Array(script_instance.get_output_lines())
	if script_instance is Node and not script_instance.is_inside_tree():
		script_instance.free()
	if not log_summary["printed"].is_empty():
		result["printed"] = log_summary["printed"]
	if not log_summary["problems"].is_empty():
		result["errors_and_warnings"] = log_summary["problems"]
	return result

#endregion


#region Playing

func _play_input(params: Dictionary) -> Variant:
	var outcome: Dictionary = await _input_player.play(params.get("steps", []))
	if outcome.has("error"):
		return WingmanError.new(String(outcome.get("code", "INVALID_INPUT_STEP")), String(outcome["error"]), "", outcome.get("performed"))
	return outcome


func _stop_input(_params: Dictionary) -> Variant:
	_input_player.stop()
	return {}


func _click_ui_element(params: Dictionary) -> Variant:
	var target: Control = null
	if params.has("node_path"):
		var found: Variant = _find_node(String(params["node_path"]))
		if found is WingmanError:
			return found
		target = found as Control
	elif params.has("text"):
		var wanted_text := String(params["text"]).to_lower()
		for control in get_tree().root.find_children("*", "Control", true, false):
			if control.is_visible_in_tree() and "text" in control and wanted_text in [_shown_text(control).to_lower(), String(control.get("text")).to_lower()]:
				# A title can have the same text as the button below it: the button is meant.
				if target == null or control is BaseButton:
					target = control
				if target is BaseButton:
					break
	if target == null:
		return WingmanError.new("UI_ELEMENT_NOT_FOUND", "No visible control matches.", "Use list_ui_elements to see the controls and their text.")
	if not target.is_visible_in_tree():
		return WingmanError.new("UI_ELEMENT_HIDDEN", "%s is hidden, so nobody can click it." % _describe_path(target), "Open the menu or page it is on first.")
	if target is BaseButton and target.disabled:
		return WingmanError.new("UI_ELEMENT_DISABLED", "%s is disabled, so a click does nothing." % _describe_path(target))
	var center := _rectangle_on_screen(target).get_center()
	if not get_tree().root.get_visible_rect().has_point(center):
		return WingmanError.new("UI_ELEMENT_OFF_SCREEN", "The middle of %s is outside the screen, at (%d, %d)." % [_describe_path(target), center.x, center.y], "Scroll to it or move the view first.")
	var covering_control := await _find_control_in_front(target, center)
	if covering_control != null:
		return WingmanError.new("UI_ELEMENT_COVERED", "%s is behind %s, which would get the click." % [_describe_path(target), _describe_path(covering_control)], "Close what is in front of it first.")
	return await _input_player.play([{"mouse_click": [center.x, center.y]}])


## What a person reads on a control: its text in the game's language.
func _shown_text(control: Control) -> String:
	return control.atr(String(control.get("text"))) if control is Button or control is Label else String(control.get("text"))


## The control that would get a click at `center` instead of `target`, or null.
func _find_control_in_front(target: Control, center: Vector2) -> Control:
	var hovered: Control = null
	# More than once, because the person's own mouse can move in between.
	for attempt in 3:
		await _input_player.play([{"mouse_move": [center.x, center.y]}, {"wait_frames": 1}])
		if not is_instance_valid(target):
			return null
		hovered = target.get_viewport().gui_get_hovered_control()
		if hovered == null or hovered == target or hovered.is_ancestor_of(target) or target.is_ancestor_of(hovered):
			return null
	return hovered


## Where a control is in the picture of the game: get_global_rect() leaves out the camera,
## moved or scaled CanvasLayers and the place of a SubViewport.
func _rectangle_on_screen(control: Control) -> Rect2:
	var to_window := control.get_viewport().get_screen_transform() * control.get_global_transform_with_canvas()
	return get_tree().root.get_screen_transform().affine_inverse() * to_window * Rect2(Vector2.ZERO, control.size)


## Waits until a GDScript expression is true, checking every frame. The expression can
## use `scene`, `tree` and node("path"), for example: node("Player").is_on_floor()
func _wait_until(params: Dictionary) -> Variant:
	var condition := String(params.get("condition", ""))
	var expression := Expression.new()
	if expression.parse(condition, ["scene", "tree"]) != OK:
		return WingmanError.new("INVALID_EXPRESSION", "Could not parse '%s': %s" % [condition, expression.get_error_text()])
	var timeout_seconds := float(params.get("timeout_seconds", 10.0))
	var start_milliseconds := Time.get_ticks_msec()
	var last_value: Variant = null
	while (Time.get_ticks_msec() - start_milliseconds) / 1000.0 < timeout_seconds:
		last_value = expression.execute([get_tree().current_scene, get_tree()], self, false)
		if expression.has_execute_failed():
			return WingmanError.new("EXPRESSION_FAILED", "'%s' failed: %s" % [condition, expression.get_error_text()])
		if last_value:
			return {"met": true, "after_seconds": snappedf((Time.get_ticks_msec() - start_milliseconds) / 1000.0, 0.01)}
		await get_tree().process_frame
	return {"met": false, "timeout_seconds": timeout_seconds, "last_value": ValueCodec.to_json_value(last_value)}


## Used inside wait_until expressions: node("Player") finds a node of the current scene.
func node(node_path: String) -> Node:
	var found: Variant = _find_node(node_path)
	return found if found is Node else null


func _wait(params: Dictionary) -> Variant:
	if params.has("frames"):
		for frame_index in int(params["frames"]):
			await get_tree().process_frame
		return {"waited_frames": int(params["frames"])}
	var seconds := float(params.get("seconds", 1.0))
	await get_tree().create_timer(seconds, true, false, true).timeout
	return {"waited_seconds": seconds}


func _set_paused(params: Dictionary) -> Variant:
	get_tree().paused = bool(params.get("paused", true))
	return {"paused": get_tree().paused}


## Runs the paused game for exactly `count` physics frames, then pauses it again.
## physics_frame is emitted just before the nodes' physics processing, so the game is paused
## again at the start of the frame after the last one: that last frame is fully processed.
func _step_frames(params: Dictionary) -> Variant:
	var frame_count := maxi(int(params.get("count", 1)), 1)
	get_tree().paused = false
	for frame_index in frame_count + 1:
		await get_tree().physics_frame
	get_tree().paused = true
	return {"stepped_frames": frame_count, "paused": true}


func _set_time_scale(params: Dictionary) -> Variant:
	Engine.time_scale = clampf(float(params.get("time_scale", 1.0)), 0.0, 100.0)
	return {"time_scale": Engine.time_scale}

#endregion


#region Diagnostics

func _get_logs(params: Dictionary) -> Variant:
	if _log_capture == null:
		return {"captured": false, "entries": [], "note": "Log capture needs Godot 4.5 or newer."}
	var levels: Array = params.get("levels", []) if params.get("levels") is Array else []
	return {
		"captured": true,
		"entries": _log_capture.get_entries(int(params.get("from_id", 0)), levels, String(params.get("search", "")), int(params.get("limit", 100))),
		"next_id": _next_log_id(),
	}


func _get_performance(_params: Dictionary) -> Variant:
	return {
		"fps": Performance.get_monitor(Performance.TIME_FPS),
		"frame_time_ms": snappedf(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, 0.01),
		"physics_time_ms": snappedf(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0, 0.01),
		"nodes": Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		"orphan_nodes": Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
		"objects": Performance.get_monitor(Performance.OBJECT_COUNT),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"memory_static_mb": snappedf(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, 0.1),
		"video_memory_mb": snappedf(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0, 0.1),
		"physics_2d_active_objects": Performance.get_monitor(Performance.PHYSICS_2D_ACTIVE_OBJECTS),
		"physics_3d_active_objects": Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS),
	}


func _next_log_id() -> int:
	return _log_capture.get_next_entry_id() if _log_capture != null else 0


func _logs_since(from_id: int) -> Array:
	return _log_capture.get_entries(from_id, [], "", 0) if _log_capture != null else []

#endregion
