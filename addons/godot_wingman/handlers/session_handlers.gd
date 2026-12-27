@tool
extends RefCounted
## Requests about permissions, the activity list, checkpoints and messages between AIs
## (session/wingman_session.gd).
##
## The MCP server calls authorize_tool_call before every tool that changes something
## and finish_tool_call after it. tell_other_ais uses post_message_to_other_ais,
## reply_to_person and wait_for_person_message are the AI's side of the panel's chat.
## save_checkpoint, list_checkpoints and go_back_to_checkpoint are tools of the same name.
## The other methods exist for tests and for the server's own use.

const WingmanError := preload("../utils/wingman_error.gd")
const WingmanSession := preload("../session/wingman_session.gd")

## How many changed files list_checkpoints names for each checkpoint.
const MAXIMUM_LISTED_FILES := 5
## So that the name fits in one line of the panel.
const LONGEST_CHECKPOINT_NAME := 80

var _context: RefCounted


func _init(context: RefCounted) -> void:
	_context = context


func register_methods(dispatcher: RefCounted) -> void:
	dispatcher.register_method("authorize_tool_call", _authorize_tool_call)
	dispatcher.register_method("finish_tool_call", _finish_tool_call)
	dispatcher.register_method("get_session_state", _get_session_state)
	dispatcher.register_method("set_editor_permission_mode", _set_editor_permission_mode)
	dispatcher.register_method("get_connection_settings", _get_connection_settings)
	dispatcher.register_method("set_editor_send_images", _set_editor_send_images)
	dispatcher.register_method("go_back_to_before_step", _go_back_to_before_step)
	dispatcher.register_method("get_step_changes", _get_step_changes)
	dispatcher.register_method("save_checkpoint", _save_checkpoint)
	dispatcher.register_method("auto_save_checkpoint", _auto_save_checkpoint)
	dispatcher.register_method("list_checkpoints", _list_checkpoints)
	dispatcher.register_method("go_back_to_checkpoint", _go_back_to_checkpoint)
	dispatcher.register_method("rename_checkpoint", _rename_checkpoint)
	dispatcher.register_method("delete_checkpoint", _delete_checkpoint)
	dispatcher.register_method("post_message_to_other_ais", _post_message_to_other_ais)
	dispatcher.register_method("rename_ai", _rename_ai)
	dispatcher.register_method("reply_to_person", _reply_to_person)
	dispatcher.register_method("wait_for_person_message", _wait_for_person_message)
	dispatcher.register_method("send_chat_message_as_person", _send_chat_message_as_person)


func _authorize_tool_call(params: Dictionary) -> Dictionary:
	return await _context.session.authorize(params)


func _finish_tool_call(params: Dictionary) -> Dictionary:
	_context.session.finish(int(params.get("activity_id", -1)), bool(params.get("succeeded", false)), String(params.get("result", "")))
	return {"recorded": true}


func _get_session_state(_params: Dictionary) -> Dictionary:
	return {
		"editor_mode": _context.session.default_mode,
		"connections": _describe_connections(),
		"activity": _context.session.activity,
		"messages": _context.session.messages,
	}


func _describe_connections() -> Array:
	var descriptions := []
	for connection_id: int in _context.session.connections:
		var connection: Dictionary = _context.session.connections[connection_id]
		descriptions.append({
			"connection_id": connection_id,
			"name": connection["name"],
			"ai_client": connection["ai_client"],
			"mode": connection["mode"],
			"server_mode": connection["server_mode"],
			"send_images": connection["send_images"],
			"tools_allowed_for_session": connection["tools_allowed"].keys(),
		})
	return descriptions


## Without connection_id the mode applies to every AI and becomes the default.
func _set_editor_permission_mode(params: Dictionary) -> Variant:
	var mode := String(params.get("mode", ""))
	if not WingmanSession.MODES.has(mode):
		return WingmanError.new("INVALID_MODE", "Unknown permission mode '%s'." % mode, "Use full, confirm or read-only.")
	if params.has("connection_id"):
		var connection_id := int(params["connection_id"])
		if not _context.session.connections.has(connection_id):
			return WingmanError.new("UNKNOWN_CONNECTION", "No AI with connection id %d is connected." % connection_id, "get_session_state lists the connected AIs.")
		_context.session.set_connection_mode(connection_id, mode)
	else:
		_context.session.set_mode_for_everyone(mode)
	return {"editor_mode": mode}


## The MCP server asks this before it sends a picture, to see if the person turned pictures off.
func _get_connection_settings(params: Dictionary) -> Dictionary:
	var caller: Dictionary = params.get("_caller", {}) if params.get("_caller") is Dictionary else {}
	return {"send_images": _context.session.get_send_images(int(caller.get("connection_id", -1)))}


## The "Images" checkbox of the panel, as a request (used by the tests).
func _set_editor_send_images(params: Dictionary) -> Variant:
	var connection_id := int(params.get("connection_id", -1))
	if not _context.session.connections.has(connection_id):
		return WingmanError.new("UNKNOWN_CONNECTION", "No AI with connection id %d is connected." % connection_id, "get_session_state lists the connected AIs.")
	_context.session.set_connection_send_images(connection_id, bool(params.get("send_images", true)))
	return {"send_images": bool(params.get("send_images", true))}


## What the person does by clicking an AI's name in the panel.
func _rename_ai(params: Dictionary) -> Variant:
	var connection_id := int(params.get("connection_id", -1))
	var new_name := String(params.get("name", "")).strip_edges()
	if not _context.session.connections.has(connection_id) or new_name.is_empty():
		return WingmanError.new("INVALID_RENAME", "Give the connection_id of a connected AI and a name.", "get_session_state lists the connected AIs.")
	_context.session.rename_connection(connection_id, new_name)
	return {"name": _context.session.connections[connection_id]["name"]}


func _go_back_to_before_step(params: Dictionary) -> Variant:
	var outcome: Dictionary = await _context.session.go_back_to_before(int(params.get("activity_id", -1)))
	if outcome.is_empty():
		return WingmanError.new("NO_CHECKPOINT", "That step has no checkpoint.", "Only changes made in this editor session can be undone this way.")
	return _check_went_back(outcome)


## Nothing was changed when the state before could not be saved.
func _check_went_back(outcome: Dictionary) -> Variant:
	if int(outcome["saved_first"]) == WingmanSession.CheckpointStore.NOT_SAVED:
		return WingmanError.new("CHECKPOINT_NOT_SAVED", "The project was left as it is: the state now could not be saved as a checkpoint first.", "Check that the disk is not full and that the project folder can be written to.")
	return outcome


## What a step changed, for showing it: the lines of each file and the nodes of each scene.
func _get_step_changes(params: Dictionary) -> Variant:
	return {"files": _context.session.get_step_changes(int(params.get("activity_id", -1)))}


func _save_checkpoint(params: Dictionary) -> Variant:
	var checkpoint_name := String(params.get("name", "")).strip_edges()
	if checkpoint_name.is_empty():
		return WingmanError.new("EMPTY_NAME", "The checkpoint needs a name.", "Say what works now, for example \"Boss fight works\".")
	if checkpoint_name.length() > LONGEST_CHECKPOINT_NAME:
		checkpoint_name = checkpoint_name.left(LONGEST_CHECKPOINT_NAME - 1) + "…"
	var caller := _get_caller(params)
	var maker: String = _context.session.get_connection_name(int(caller.get("connection_id", -1)), String(caller.get("ai_client", "AI")))
	var checkpoint: Dictionary = _context.session.save_checkpoint(checkpoint_name, maker)
	if checkpoint.is_empty():
		return WingmanError.new("CHECKPOINT_NOT_SAVED", "The checkpoint could not be written.", "Check that the disk is not full and that the project folder can be written to.")
	var description := _describe_checkpoint(checkpoint)
	var missing: PackedStringArray = _context.session.describe_what_checkpoints_miss()
	if not missing.is_empty():
		description["notes"] = Array(missing)
	return description


## What the timer in plugin.gd does, for the tests.
func _auto_save_checkpoint(_params: Dictionary) -> Variant:
	return {"saved": _context.session.auto_save_checkpoint()}


func _list_checkpoints(_params: Dictionary) -> Variant:
	return {"checkpoints": _context.session.checkpoints.list_saved().map(_describe_checkpoint)}


## `changed_files` has the first few files that are different from the checkpoint before it.
static func _describe_checkpoint(checkpoint: Dictionary) -> Dictionary:
	return {
		"id": checkpoint["id"],
		"kind": checkpoint["kind"],
		"name": checkpoint["name"],
		"made_by": checkpoint["made_by"],
		"time": WingmanSession.format_time(checkpoint["unix_time"]),
		"changed_files": Array(checkpoint["changed_files"]).slice(0, MAXIMUM_LISTED_FILES),
		"changed_count": checkpoint["changed_count"],
	}


func _go_back_to_checkpoint(params: Dictionary) -> Variant:
	var connection_id := int(_get_caller(params).get("connection_id", -1))
	var outcome: Dictionary = await _context.session.go_back_to_checkpoint(int(params.get("checkpoint_id", -1)), connection_id)
	return _make_unknown_checkpoint_error() if outcome.is_empty() else _check_went_back(outcome)


func _rename_checkpoint(params: Dictionary) -> Variant:
	var new_name := String(params.get("name", "")).strip_edges()
	if new_name.is_empty() or not _context.session.checkpoints.rename_saved(int(params.get("checkpoint_id", -1)), new_name):
		return _make_unknown_checkpoint_error()
	return {"name": new_name}


func _delete_checkpoint(params: Dictionary) -> Variant:
	if not _context.session.checkpoints.delete_saved(int(params.get("checkpoint_id", -1))):
		return _make_unknown_checkpoint_error()
	return {"deleted": true}


static func _make_unknown_checkpoint_error() -> WingmanError:
	return WingmanError.new("UNKNOWN_CHECKPOINT", "There is no checkpoint with this id, or its files are gone.", "list_checkpoints shows the ones there are.")


func _post_message_to_other_ais(params: Dictionary) -> Variant:
	var message := String(params.get("message", "")).strip_edges()
	if message.is_empty():
		return WingmanError.new("EMPTY_MESSAGE", "The message is empty.", "Write what you are about to change, for example: \"I am rewriting res://player.gd\".")
	var caller: Dictionary = params.get("_caller", {}) if params.get("_caller") is Dictionary else {}
	var connection_id := int(caller.get("connection_id", -1))
	var sender: String = _context.session.get_connection_name(connection_id, String(caller.get("ai_client", "AI")))
	var receivers: PackedStringArray = _context.session.post_message(connection_id, sender, message)
	return {"delivered_to": Array(receivers)}


func _reply_to_person(params: Dictionary) -> Variant:
	var message := String(params.get("message", "")).strip_edges()
	if message.is_empty():
		return WingmanError.new("EMPTY_MESSAGE", "The message is empty.", "Write your answer to the person.")
	var caller := _get_caller(params)
	var connection_id := int(caller.get("connection_id", -1))
	var sender: String = _context.session.get_connection_name(connection_id, String(caller.get("ai_client", "AI")))
	var files: Array = params.get("files", []) if params.get("files") is Array else []
	_context.session.post_reply(connection_id, sender, message, files)
	return {"shown": true}


## Waits until the person writes to the calling AI in the chat. The message comes back
## as news ("notices") with this answer.
func _wait_for_person_message(params: Dictionary) -> Variant:
	var connection_id := int(_get_caller(params).get("connection_id", -1))
	var timeout_seconds := float(params.get("timeout_seconds", 240.0))
	var has_message: bool = await _context.session.wait_for_person_message(connection_id, timeout_seconds)
	return {"message_arrived": has_message}


## What the person does in the chat, for tests: to = a connection id, or -1 for every AI.
func _send_chat_message_as_person(params: Dictionary) -> Variant:
	var text := String(params.get("text", "")).strip_edges()
	if text.is_empty():
		return WingmanError.new("EMPTY_MESSAGE", "The message is empty.", "Give a text.")
	var attachments: Array = params.get("attachments", []) if params.get("attachments") is Array else []
	_context.session.send_from_person(int(params.get("to", WingmanSession.EVERYONE)), text, attachments)
	return {"sent": true}


func _get_caller(params: Dictionary) -> Dictionary:
	return params.get("_caller", {}) if params.get("_caller") is Dictionary else {}
