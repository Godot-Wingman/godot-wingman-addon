@tool
extends RefCounted
## Routes each incoming request to the handler function registered for its method name.
##
## Handlers are plain functions that receive the request parameters as a Dictionary
## and return either a JSON-friendly value or a WingmanError. Handlers may use `await`.

const WingmanError := preload("../utils/wingman_error.gd")
const ProjectPath := preload("../utils/project_path.gd")

## Parameters that name a file or folder of the project, by method. They are cleaned here,
## before the handler runs, so no handler can be pointed outside the project. A new method
## that takes a path belongs in this list. (An export's export_path may point outside.)
const PROJECT_PATH_PARAMETERS := {
	"list_files": ["path"],
	"read_file": ["path"],
	"write_file": ["path"],
	"move_file": ["from", "to"],
	"delete_file": ["path"],
	"create_folder": ["path"],
	"get_dependencies": ["path"],
	"reimport_files": ["paths"],
	"open_scene": ["path"],
	"save_scene": ["path"],
	"create_scene": ["path"],
	"create_script": ["path"],
	"read_script": ["path"],
	"edit_script": ["path"],
	"validate_script": ["path"],
	"attach_script": ["script_path"],
	"create_resource": ["path"],
	"get_resource_properties": ["path"],
	"set_resource_properties": ["path"],
	"write_shader": ["path"],
	"get_shader_info": ["path"],
	"set_shader_parameters": ["path"],
	"get_tilemap_info": ["tileset_path"],
	"create_tileset": ["path", "texture"],
	"get_audio_file_info": ["path"],
	"get_import_options": ["path"],
	"set_import_options": ["path"],
	"add_autoload": ["path"],
}

## Method name -> Callable that handles it.
var _handlers_by_method: Dictionary = {}
## Godot's log (logging/log_capture.gd), to say where a handler broke down. Null in old versions.
var log_capture: Variant = null


func register_method(method_name: String, handler: Callable) -> void:
	_handlers_by_method[method_name] = handler


func get_method_names() -> PackedStringArray:
	var method_names := PackedStringArray(_handlers_by_method.keys())
	method_names.sort()
	return method_names


## Runs the handler for `method_name` and wraps its outcome in a response Dictionary:
## {"ok": true, "result": ...} or {"ok": false, "error": {...}}.
func dispatch(method_name: String, params: Variant) -> Dictionary:
	if not _handlers_by_method.has(method_name):
		var unknown_method_error := WingmanError.new(
			"UNKNOWN_METHOD",
			"The Godot addon does not know the method '%s'." % method_name,
			"The MCP server and the addon may be different versions. Reinstall the addon with the install_addon tool."
		)
		return {"ok": false, "error": unknown_method_error.to_dictionary()}

	var request_params: Dictionary = params.duplicate() if params is Dictionary else {}
	var path_error := _clean_project_paths(method_name, request_params)
	if path_error != null:
		return {"ok": false, "error": path_error.to_dictionary()}
	var handler: Callable = _handlers_by_method[method_name]
	var first_log_id: int = log_capture.get_next_entry_id() if log_capture != null else 0
	var result: Variant = await handler.call(request_params)

	# A script error inside a handler raises nothing: the call just ends and gives null.
	# No handler answers null on purpose, so null is never a success.
	if result == null:
		result = WingmanError.broke_down(method_name, log_capture.get_entries(first_log_id, ["script_error"], "", 0) if log_capture != null else [])

	if result is WingmanError:
		return {"ok": false, "error": result.to_dictionary()}
	return {"ok": true, "result": result}


## Rewrites the path parameters as clean res:// paths. Returns a WingmanError for a path
## that leaves the project, otherwise null.
func _clean_project_paths(method_name: String, params: Dictionary) -> RefCounted:
	for key in PROJECT_PATH_PARAMETERS.get(method_name, []):
		var value: Variant = params.get(key)
		var given_paths: Array = value if value is Array else [value]
		var cleaned_paths: Array = []
		for given_path in given_paths:
			if not given_path is String or given_path == "":
				cleaned_paths.append(given_path)
				continue
			var cleaned_path := ProjectPath.resolve(given_path)
			if cleaned_path == "":
				return WingmanError.new(
					"OUTSIDE_PROJECT",
					"'%s' is not a path inside the project." % given_path,
					"Use a res:// path without \"..\"; only files of this project can be reached."
				)
			cleaned_paths.append(cleaned_path)
		if params.has(key):
			params[key] = cleaned_paths if value is Array else cleaned_paths[0]
	return null
