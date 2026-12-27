@tool
extends RefCounted
## An error returned by a request handler.
##
## GDScript has no exceptions, so handlers return an instance of this class
## instead of a normal value when something goes wrong. The dispatcher turns it
## into an error response that the MCP server shows to the AI.

const OWN_FOLDER := "res://addons/godot_wingman/"

## Short machine-readable error name, for example "NODE_NOT_FOUND".
var code: String
## What went wrong, written for the AI that called the tool.
var message: String
## Optional advice on how to fix the call.
var hint: String
## Optional extra data, for example the list of compile errors.
var details: Variant
## Optional finer name for the usage counts, for example "wrong_value.Vector2". The AI does not see
## it. Only words of Godot and Godot Wingman, never a name from the project (docs/TELEMETRY.md).
var kind := ""


func _init(error_code: String, error_message: String, error_hint: String = "", error_details: Variant = null) -> void:
	code = error_code
	message = error_message
	hint = error_hint
	details = error_details


func with_kind(error_kind: String) -> RefCounted:
	kind = error_kind
	return self


## For a handler that ended without an answer, which is what a script error does. `log_entries`:
## what Godot logged meanwhile; the place in the addon that broke is read from it.
static func broke_down(method_name: String, log_entries: Array = []) -> RefCounted:
	var error := new(
		"HANDLER_FAILED",
		"'%s' broke down inside Godot, so it is unknown how far it got." % method_name,
		"Read get_logs with levels [\"script_error\", \"error\"] to see why, and check the values you passed."
	)
	for entry: Dictionary in log_entries:
		var file_path := String(entry.get("file", ""))
		if entry.get("level") == "script_error" and file_path.begins_with(OWN_FOLDER):
			error.kind = "%s.%d" % [file_path.trim_prefix(OWN_FOLDER), int(entry.get("line", 0))]
	return error


func to_dictionary() -> Dictionary:
	var result := {"code": code, "message": message}
	if hint != "":
		result["hint"] = hint
	if details != null:
		result["details"] = details
	if kind != "":
		result["kind"] = kind
	return result
