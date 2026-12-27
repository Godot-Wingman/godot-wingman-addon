@tool
extends RefCounted
## Handlers of the "signals" toolset: listing, connecting and disconnecting signals, like
## the Node dock's Signals tab. Connections made here are saved with the scene.

const WingmanError := preload("../utils/wingman_error.gd")
const CoreHandlers := preload("core_handlers.gd")
const ScriptHandlers := preload("script_handlers.gd")
const ValueCodec := preload("../utils/value_codec.gd")

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("list_signals", _list_signals)
	dispatcher.register_method("connect_signal", _connect_signal)
	dispatcher.register_method("disconnect_signal", _disconnect_signal)


func _list_signals(params: Dictionary) -> Variant:
	var node: Variant = _context.find_node_in_edited_scene(String(params.get("node_path", ".")))
	if node is WingmanError:
		return node
	var only_connected := bool(params.get("only_connected", false))
	var signals := []
	for signal_information in node.get_signal_list():
		var connections := []
		for connection in node.get_signal_connection_list(signal_information["name"]):
			# Only connections saved with the scene; the editor makes its own internal ones too.
			if int(connection["flags"]) & CONNECT_PERSIST == 0:
				continue
			var callable: Callable = connection["callable"]
			var target := callable.get_object()
			connections.append("%s() on %s" % [callable.get_method(), _context.describe_node_path(target) if target is Node else str(target)])
		if only_connected and connections.is_empty():
			continue
		var entry := {"signal": CoreHandlers.describe_method(signal_information, false)}
		if not connections.is_empty():
			entry["connected_to"] = connections
		signals.append(entry)
	return {"node": _context.describe_node_path(node), "signals": signals}


## Connects a signal to a method. With create_method, a missing method is added to the
## target's GDScript, like the editor's "Connect" dialog does.
func _connect_signal(params: Dictionary) -> Variant:
	var source: Variant = _context.find_node_to_change(String(params.get("from_node", "")))
	if source is WingmanError:
		return source
	var target: Variant = _context.find_node_to_change(String(params.get("to_node", "")))
	if target is WingmanError:
		return target
	var signal_name := String(params.get("signal", ""))
	if not source.has_signal(signal_name):
		return WingmanError.new("SIGNAL_NOT_FOUND", "%s has no signal '%s'." % [source.get_class(), signal_name], "Use list_signals to see the available signals.")
	var method_name := String(params.get("method", "_on_%s_%s" % [_make_identifier(source.name), signal_name]))
	var binds: Array = ValueCodec.parse_plain_value(params["binds"]) if params.get("binds") is Array else []

	var created_method := false
	if not target.has_method(method_name):
		if not bool(params.get("create_method", true)):
			return WingmanError.new("METHOD_NOT_FOUND", "%s has no method '%s'." % [target.name, method_name], "Pass create_method: true to add it.")
		var creation_problem: Variant = await _add_method_to_script(target, method_name, _find_signal_arguments(source, signal_name), binds)
		if creation_problem is WingmanError:
			return creation_problem
		created_method = true

	var callable := Callable(target, method_name)
	if not binds.is_empty():
		callable = callable.bindv(binds)
	if source.is_connected(signal_name, callable):
		return WingmanError.new("ALREADY_CONNECTED", "%s.%s is already connected to %s()." % [source.name, signal_name, method_name])

	var connection_flags := CONNECT_PERSIST
	if bool(params.get("deferred", false)):
		connection_flags |= CONNECT_DEFERRED
	if bool(params.get("one_shot", false)):
		connection_flags |= CONNECT_ONE_SHOT

	var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
	undo_redo.create_action("Connect %s.%s" % [source.name, signal_name])
	undo_redo.add_do_method(source, "connect", signal_name, callable, connection_flags)
	undo_redo.add_undo_method(source, "disconnect", signal_name, callable)
	undo_redo.commit_action()
	return {
		"connected": "signal %s of %s -> %s() on %s" % [signal_name, _context.describe_node_path(source), method_name, _context.describe_node_path(target)],
		"method_created_in_script": created_method,
	}


func _disconnect_signal(params: Dictionary) -> Variant:
	var source: Variant = _context.find_node_to_change(String(params.get("from_node", "")))
	if source is WingmanError:
		return source
	var signal_name := String(params.get("signal", ""))
	var method_name := String(params.get("method", ""))
	var wanted_receiver_path := ""
	if params.has("to_node"):
		var wanted_receiver: Variant = _context.find_node_in_edited_scene(String(params["to_node"]))
		if wanted_receiver is WingmanError:
			return wanted_receiver
		wanted_receiver_path = _context.describe_node_path(wanted_receiver)
	var matching_connections: Array[Dictionary] = []
	var receiver_paths: Array[String] = []
	for connection in source.get_signal_connection_list(signal_name):
		var receiver: Object = connection["callable"].get_object()
		if connection["callable"].get_method() != method_name:
			continue
		var receiver_path: String = _context.describe_node_path(receiver) if receiver is Node else str(receiver)
		if params.has("to_node") and receiver_path != wanted_receiver_path:
			continue
		matching_connections.append(connection)
		receiver_paths.append(receiver_path)
	if matching_connections.size() > 1:
		return WingmanError.new("SEVERAL_CONNECTIONS", "%s.%s is connected to %s() on several nodes: %s." % [source.name, signal_name, method_name, ", ".join(receiver_paths)], "Pass to_node to say which one.")
	for connection in matching_connections:
		var callable: Callable = connection["callable"]
		if _is_connection_from_other_scene(source, signal_name, callable):
			return WingmanError.new("CONNECTION_FROM_OTHER_SCENE", "This connection belongs to the scene %s comes from. Removing it here would be lost when this scene is saved." % source.name, "Disconnect it in that scene; this changes every copy.")
		var undo_redo: EditorUndoRedoManager = _context.get_undo_redo()
		undo_redo.create_action("Disconnect %s.%s" % [source.name, signal_name])
		undo_redo.add_do_method(source, "disconnect", signal_name, callable)
		undo_redo.add_undo_method(source, "connect", signal_name, callable, int(connection["flags"]))
		undo_redo.commit_action()
		return {"disconnected": "%s.%s -> %s()" % [source.name, signal_name, method_name]}
	return WingmanError.new("NOT_CONNECTED", "%s.%s is not connected to a method named '%s'." % [source.name, signal_name, method_name])


## True when an instanced or inherited scene made this connection, not the open scene.
func _is_connection_from_other_scene(source: Node, signal_name: String, callable: Callable) -> bool:
	var receiver := callable.get_object() as Node
	if receiver == null:
		return false
	var scene_root: Node = _context.get_edited_scene_root()
	var states := {}
	if _context.get_origin_state(scene_root) != null:
		states[scene_root] = _context.get_origin_state(scene_root)
	var ancestor: Node = source
	while ancestor != null and ancestor != scene_root:
		if _context.get_origin_state(ancestor) != null:
			states[ancestor] = _context.get_origin_state(ancestor)
		ancestor = ancestor.get_parent()
	for origin: Node in states:
		if origin != receiver and not origin.is_ancestor_of(receiver):
			continue
		var state: SceneState = states[origin]
		for index in state.get_connection_count():
			if (
				state.get_connection_signal(index) == signal_name
				and state.get_connection_method(index) == callable.get_method()
				and origin.get_node_or_null(state.get_connection_source(index)) == source
				and origin.get_node_or_null(state.get_connection_target(index)) == receiver
			):
				return true
	return false


func _find_signal_arguments(source: Node, signal_name: String) -> Array:
	for signal_information in source.get_signal_list():
		if signal_information["name"] == signal_name:
			return signal_information["args"]
	return []


## A node name such as "Door (1)" as part of a method name: "door_1".
func _make_identifier(node_name: String) -> String:
	var words := RegEx.create_from_string("[^\\p{L}\\p{N}_]+").sub(node_name, " ", true).strip_edges()
	return words.to_snake_case().replace(" ", "_")


## Appends `func method_name(arguments) -> void: pass` to the target's GDScript.
func _add_method_to_script(target: Node, method_name: String, signal_arguments: Array, binds: Array) -> Variant:
	if RegEx.create_from_string("^[\\p{L}_][\\p{L}\\p{N}_]*$").search(method_name) == null:
		return WingmanError.new("INVALID_METHOD_NAME", "'%s' cannot be the name of a method." % method_name, "Use letters, numbers and _, for example \"_on_door_opened\".")
	var script: Script = target.get_script()
	if script == null or not script is GDScript or script.resource_path == "" or script.resource_path.contains("::"):
		return WingmanError.new("NO_SCRIPT", "%s has no GDScript file to add '%s' to." % [target.name, method_name], "Attach a script first (create_script with attach_to), or connect to an existing method.")
	var argument_declarations: Array[String] = []
	for argument in signal_arguments:
		argument_declarations.append("%s: %s" % [argument["name"], CoreHandlers.describe_property_type(argument)])
	for bind_index in binds.size():
		var bound_value: Variant = binds[bind_index]
		var type_text := ": %s" % type_string(typeof(bound_value)) if bound_value != null else ""
		argument_declarations.append("bound_value_%d%s" % [bind_index + 1, type_text])
	var script_path := script.resource_path
	var original_source_code := FileAccess.get_file_as_string(script_path)
	var source_code := original_source_code.replace("\r\n", "\n").rstrip("\n")
	source_code += "\n\n\nfunc %s(%s) -> void:\n%spass # Replace with function body.\n" % [method_name, ", ".join(argument_declarations), _find_indentation(source_code)]
	if original_source_code.contains("\r\n"):
		source_code = source_code.replace("\n", "\r\n")

	# Through the script tools, so a script that is open in the Script editor shows it too.
	var script_handlers := ScriptHandlers.new(_context)
	var write_problem: Variant = script_handlers.write_script_source(script_path, source_code)
	if write_problem is WingmanError:
		return write_problem
	var check: Dictionary = await script_handlers.check_script(script_path)
	if not check["valid"]:
		# Not when another edit was written meanwhile: it would be lost.
		if FileAccess.get_file_as_string(script_path) == source_code:
			script_handlers.write_script_source(script_path, original_source_code)
			await script_handlers.check_script(script_path)
		return WingmanError.new("SCRIPT_HAS_ERRORS", "'%s' has errors, so '%s' was not added to it: %s" % [script_path, method_name, JSON.stringify(check["problems"])], "Fix the script with edit_script first.")
	return null


## Tabs, or as many spaces as the script itself uses: Godot does not accept both in one file.
func _find_indentation(source_code: String) -> String:
	var first_indented_line := RegEx.create_from_string("(?m)^([ \\t]+)[^\\s#]").search(source_code)
	return first_indented_line.get_string(1) if first_indented_line != null else "\t"
