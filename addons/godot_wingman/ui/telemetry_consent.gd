@tool
extends ConfirmationDialog
## The one-time question "Help improve Godot Wingman?", and the helpers that read and write the answer.
##
## The answer lives in telemetry.json in the product folder, next to the files the MCP server
## reads (server/src/telemetry/telemetry.ts). The server sends anonymous usage counts only when
## the file says "enabled": true. Nothing is sent before the person has answered, and closing
## the window counts as "No".
## The reasons of errors came in 0.6.3 with their own field, "errorReasons": people who said yes
## before are asked once about those, and people who said no are left alone.
## What is and is not sent: docs/TELEMETRY.md.

const EditorRegistryFile := preload("../bridge/editor_registry_file.gd")

const FILE_NAME := "telemetry.json"
## The open question is in this group, so the plugin can close it when it is switched off.
const GROUP_NAME := "godot_wingman_telemetry_question"
const OPT_OUT_ENVIRONMENT_VARIABLES := ["GODOT_WINGMAN_NO_TELEMETRY", "DO_NOT_TRACK"]
## The question comes this long after an AI first connected, so the person has seen what
## Godot Wingman does before being asked about it.
const DEFAULT_DELAY_SECONDS := 600.0
## Tests shorten the wait with this.
const DELAY_ENVIRONMENT_VARIABLE := "GODOT_WINGMAN_TELEMETRY_DELAY_SECONDS"

const FIRST_QUESTION := "We would like to count how the MCP is used: the version, your operating system, the Godot version, which AI app connected, and which tools ran and how often. When a tool fails, also the kind of error, as a fixed code like TEXT_NOT_FOUND."
const ERROR_QUESTION := "You already share anonymous usage counts, thank you. They only say that something failed, not why, so we cannot fix it. May we also get the kind of error, as a fixed code like TEXT_NOT_FOUND?"
const NEVER_SENT := "Never the text of an error, your project, files, names, prompts or IP address."

enum Choice { NOT_ASKED, NO, YES }


static func get_file_path() -> String:
	return EditorRegistryFile.get_product_home_directory().path_join(FILE_NAME)


static func read_choice() -> Choice:
	var data := _read_file()
	if not data.has("enabled"):
		return Choice.NOT_ASKED
	return Choice.YES if data["enabled"] == true else Choice.NO


static func are_error_reasons_shared() -> bool:
	return read_choice() == Choice.YES and _read_file().get("errorReasons") == true


## Keeps the other fields of the file (the random id the server adds).
static func write_choice(enabled: bool, error_reasons: bool) -> Error:
	var data := _read_file()
	data["enabled"] = enabled
	data["errorReasons"] = enabled and error_reasons
	var directory_error := DirAccess.make_dir_recursive_absolute(get_file_path().get_base_dir())
	if directory_error != OK:
		return directory_error
	var file := FileAccess.open(get_file_path(), FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(data, "  "))
	file.close()
	return OK


## True when the person set an environment variable that switches telemetry off.
static func is_switched_off_by_environment() -> bool:
	for variable_name: String in OPT_OUT_ENVIRONMENT_VARIABLES:
		var value := OS.get_environment(variable_name)
		if value != "" and value != "0" and value.to_lower() != "false":
			return true
	return false


static func _read_file() -> Dictionary:
	if not FileAccess.file_exists(get_file_path()):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(get_file_path()))
	return parsed if parsed is Dictionary else {}


static func get_delay_seconds() -> float:
	var override := OS.get_environment(DELAY_ENVIRONMENT_VARIABLE)
	return override.to_float() if override.is_valid_float() else DEFAULT_DELAY_SECONDS


static func is_question_needed() -> bool:
	if is_switched_off_by_environment():
		return false
	return read_choice() == Choice.NOT_ASKED or _is_only_error_question()


## The person said yes when only counts were sent.
static func _is_only_error_question() -> bool:
	return read_choice() == Choice.YES and not _read_file().has("errorReasons")


## Shows the question when the person has not answered yet. Does nothing otherwise.
static func ask_if_needed() -> void:
	if not is_question_needed():
		return
	var dialog := new()
	dialog.add_to_group(GROUP_NAME)
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered()
	# The dialog focuses "Yes" by itself. The person may be typing right now, and Enter or
	# Space must not answer for them.
	dialog.get_ok_button().release_focus()


## Removes the question when the addon is switched off while it is open.
static func close_open_question(tree: SceneTree) -> void:
	for dialog: Node in tree.get_nodes_in_group(GROUP_NAME):
		dialog.queue_free()


func _init() -> void:
	var asks_only_about_errors := _is_only_error_question()
	title = "Also share why things fail?" if asks_only_about_errors else "Help improve Godot Wingman?"
	ok_button_text = "Yes, share"
	cancel_button_text = "No thanks"
	# It comes in the middle of work, so it must not block the editor.
	exclusive = false
	var editor_scale := EditorInterface.get_editor_scale()
	var message := Label.new()
	message.text = "%s\n\n%s\nYou can change this any time in the Settings menu (gear icon) of the Wingman tab, or with: godot-wingman telemetry off" % [
		ERROR_QUESTION if asks_only_about_errors else FIRST_QUESTION, NEVER_SENT,
	]
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.custom_minimum_size.x = 460 * editor_scale
	add_child(message)
	confirmed.connect(func() -> void: write_choice(true, true))
	# "No" to the second question keeps the first answer.
	canceled.connect(func() -> void: write_choice(asks_only_about_errors and read_choice() == Choice.YES, false))
	confirmed.connect(queue_free)
	canceled.connect(queue_free)
