@tool
extends RefCounted
## What the AI is allowed to do in this editor, and what it has done.
##
## - Permission mode per connected AI, chosen in the Godot Wingman panel. Each AI app
##   (Claude Code, Codex...) remembers its last mode in this project; an app seen for
##   the first time gets the project's default mode. The MCP server has its own mode
##   (its --mode option); the stricter of the two applies, so neither side can loosen
##   the other.
## - In "confirm" mode the person can allow one tool for the rest of the session, for
##   that AI only.
## - Activity: every change the AI asks for and its result. Shown in the panel and
##   appended to .godot/godot_wingman/activity.log; nothing leaves the computer. The log keeps
##   only when, which AI, which tool and how it ended. What the AI sent (a script, a node
##   name) and what came back stay in the panel's memory and are never written to the log.
## - Checkpoints (checkpoint_store.gd): before each change the project's text files are
##   remembered, so the project can go back to how it was before any step. Like in a game,
##   there are also saved ones: made by the person or an AI with a name, or by themselves
##   every few minutes while something changes. They stay after the editor closes.
##
## - News for the AIs (notice_board.gd): undo, changes by hand, going back, messages.
##
## The MCP server calls authorize() before every tool that changes something, and
## finish() after it.

signal activity_changed
signal settings_changed
signal connections_changed
signal messages_changed
## An AI started or stopped listening to the panel's chat (wait_for_person_message).
signal listening_changed

const ConfirmationPrompt := preload("../ui/confirmation_prompt.gd")
const ChangeHistory := preload("change_history.gd")
const CheckpointStore := preload("checkpoint_store.gd")
const NoticeBoard := preload("notice_board.gd")
const EditorChangeWatcher := preload("editor_change_watcher.gd")
const OpenSceneSnapshots := preload("open_scene_snapshots.gd")
const ProjectPath := preload("../utils/project_path.gd")
const SceneDiff := preload("../utils/scene_diff.gd")
const TextDiff := preload("../utils/text_diff.gd")

## From the least to the most strict.
const MODES: Array[String] = ["full", "confirm", "read-only"]
const MODE_LABELS := {"full": "Full access", "confirm": "Ask first", "read-only": "Read-only"}
const MODE_TOOLTIP := "Full access: the AI changes the project freely.\nAsk first: Godot asks you before every change.\nRead-only: the AI can only look.\nIf the AI's own --mode setting is stricter, that one applies."
## The name the MCP connection of Wingman AI, the AI built into the panel, reports
## (WINGMAN_AI_APP_NAME in server/src/harness/opencode-conversation.ts). It has its own
## tab, so it is not one of the person's AI apps.
const WINGMAN_AI_APP := "wingman-ai"
## What an AI is doing, as get_ai_status() says it.
const AI_READY := "ready"
const AI_WORKING := "working"
const AI_NEEDS_YOU := "needs you"
const AI_LISTENING := "listening"
const MODE_DESCRIPTIONS_FOR_AI := {
	"full": "full access, you may change the project",
	"confirm": "the person approves each change you make",
	"read-only": "read-only, you may only look",
}
const DATA_DIRECTORY := "res://.godot/godot_wingman"
const SETTINGS_PATH := DATA_DIRECTORY + "/settings.cfg"
const ACTIVITY_LOG_PATH := DATA_DIRECTORY + "/activity.log"
## The chat, kept between editor sessions. Godot never exports the .godot folder's own
## files, so the chat does not end up in the game.
const CHAT_PATH := DATA_DIRECTORY + "/chat.json"
## Messages that no longer fit in chat.json (it keeps the newest MAXIMUM_MESSAGES) are
## appended here, one JSON object per line, and never deleted by the addon.
const CHAT_HISTORY_PATH := DATA_DIRECTORY + "/chat-history.jsonl"
const CHECKPOINT_DIRECTORY := "res://.wingman/checkpoints"
const HISTORY_DIRECTORY := "res://.wingman/changes"
## Where checkpoints were before 0.6.0.
const OLD_CHECKPOINT_DIRECTORY := DATA_DIRECTORY + "/checkpoints"
const AUTO_CHECKPOINT_SECONDS := 600.0
const AUTO_CHECKPOINT_NAME := "Auto save"
const AUTO_CHECKPOINT_MAKER := "Godot Wingman"
const RUN_CHECKPOINT_NAME := "Before playing"
## Files compared at most between two checkpoints.
const MAXIMUM_COMPARED_FILES := 50
## "made_by" of a checkpoint the person saved. Not "You": the AIs read the list too.
const PERSON_AS_MAKER := "The person"
const GO_BACK_TOOL := "go_back_to_checkpoint"
## These act on the running game or on nothing in the project, so a step with them has no
## changed files. (run_game adds the game bridge to project.godot, but only for a moment.)
const TOOLS_THAT_CHANGE_NO_FILES: Array[String] = [
	"launch_editor", "save_checkpoint", "run_game", "stop_game", "pause_game", "step_frames",
	"set_time_scale", "press_input", "input_sequence", "mouse_click", "mouse_drag", "type_text",
	"click_ui_element", "set_game_properties", "call_game_method", "execute_game_script",
]
## These only change the open scene and files named in their input. After any other tool the
## whole project is compared, which takes longer in a big one.
const TOOLS_THAT_NAME_THEIR_FILES: Array[String] = [
	"save_scene", "create_scene", "add_node", "delete_nodes", "duplicate_node", "move_node",
	"rename_node", "batch_edit", "set_properties", "reset_properties", "set_groups",
	"create_script", "edit_script", "attach_script", "write_file", "set_tiles", "paint_terrain",
	"set_layout_preset", "set_theme_overrides", "build_ui", "add_mesh", "look_at", "add_particles",
	"setup_camera", "disconnect_signal",
]
const MAXIMUM_ACTIVITY_ENTRIES := 300
const MAXIMUM_RESULT_LENGTH := 300
const MAXIMUM_MESSAGES := 200
## Message receiver for "every AI". NoticeBoard.PERSON (0) is the person at the editor.
const EVERYONE := -1
## Longest wait of wait_for_person_message.
const MAXIMUM_LISTEN_SECONDS := 600.0
## Connection ids restart at 1 in every editor session. AIs from earlier sessions get
## ids from here downwards in the saved chat, so their messages are not mixed up with
## a new connection that happens to get the same number.
const PAST_ID_BASE := -1000

const STATUS_WAITING := "waiting for approval"
const STATUS_RUNNING := "running"
const STATUS_DONE := "done"
const STATUS_FAILED := "failed"
const STATUS_DENIED := "denied"
const STATUS_BLOCKED := "blocked (read-only)"
## A tool call still "running" after this long has lost its MCP server.
const RUNNING_CALL_LIMIT_MILLISECONDS := 5 * 60 * 1000

## Display names of known AI apps. The key is a part of the name the app's MCP client
## reports, in lower case; the first match wins.
const AI_APP_NAMES := [
	["wingman-ai", "Wingman AI"],
	["claude-code", "Claude Code"],
	["claude", "Claude Desktop"],
	["codex", "Codex"],
	["cursor", "Cursor"],
	["antigravity", "Antigravity"],
	["windsurf", "Windsurf"],
	["devin", "Devin"],
	["hermes", "Hermes Agent"],
	["opencode", "OpenCode"],
	["kimi", "Kimi Code"],
	["qwen", "Qwen Code"],
	["grok", "Grok Build"],
	["visual studio code", "VS Code"],
	["vscode", "VS Code"],
]

## Mode for AI apps that have none saved yet in this project.
var default_mode := "full"
## Connected AIs: connection id -> {"ai_client", "name", "mode", "server_mode",
## "server_version", "tools_allowed": {tool name: true}}. "name" is shown to the person.
var connections: Dictionary = {}
var checkpoints: CheckpointStore
## What the AIs changed, by date, also in earlier editor sessions.
var history: ChangeHistory
var notices := NoticeBoard.new()
## True while files are being put back, so the editor's reloads are not reported as
## the person's changes.
var is_going_back := false
## Entries, oldest first: {id, time, client, connection_id, tool, title, input, status,
## result, checkpoint_id, changed_files, started_milliseconds}. changed_files: the paths the
## step changed; get_step_changes() says how. went_back_time: when the person went back to
## before it.
var activity: Array[Dictionary] = []
## The chat: what the AIs and the person wrote to each other, and events (AIs
## connecting, leaving, renamed, their mode changed), oldest first:
## {id, time, unix_time, sender, from_id, receiver, to_id, text, attachments, is_event,
## about_id, read_by}. from_id and to_id are connection ids, NoticeBoard.PERSON for the person
## and EVERYONE for every AI. Events have from_id -1 and about_id the AI they concern.
## read_by: connection id -> clock time the AI got the message.
var messages: Array[Dictionary] = []
## Connection ids of the AIs waiting for the person's next chat message right now.
var listening: Dictionary = {}
var _next_message_id := 1
var _is_chat_save_planned := false

## AI app (ai_client) -> the mode last chosen for it, saved in the project.
var _saved_app_modes: Dictionary = {}
## AI app -> false when the person turned "Images" off for it (its model cannot see pictures).
var _saved_app_images: Dictionary = {}
var _next_activity_id := 1
## Activity id -> what get_step_changes() said. Comparing takes time, and the chat, the list
## and the history all ask.
var _step_changes: Dictionary = {}
## [entry, unix time] of ended steps that are not in the history yet.
var _ended_steps: Array = []
var _is_dialog_open := false
## The activity entry whose approval dialog is open now, or -1. Other waiting entries
## are in line behind it.
var open_approval_entry_id := -1
var _tree: SceneTree
var _change_watcher: EditorChangeWatcher


func _init(tree: SceneTree, addon_directory: String) -> void:
	_tree = tree
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DATA_DIRECTORY))
	_delete_old_checkpoints()
	checkpoints = CheckpointStore.new(CHECKPOINT_DIRECTORY, addon_directory)
	history = ChangeHistory.new(HISTORY_DIRECTORY)
	var settings := ConfigFile.new()
	if settings.load(SETTINGS_PATH) == OK:
		var saved_mode := String(settings.get_value("permissions", "mode", "full"))
		default_mode = saved_mode if MODES.has(saved_mode) else "full"
		var saved_app_modes: Variant = settings.get_value("permissions", "ai_modes", {})
		if saved_app_modes is Dictionary:
			for ai_client: String in saved_app_modes:
				if MODES.has(String(saved_app_modes[ai_client])):
					_saved_app_modes[ai_client] = String(saved_app_modes[ai_client])
		var saved_app_images: Variant = settings.get_value("permissions", "ai_images", {})
		if saved_app_images is Dictionary:
			for ai_client: String in saved_app_images:
				_saved_app_images[ai_client] = bool(saved_app_images[ai_client])
	_load_chat()
	_change_watcher = EditorChangeWatcher.new(self, notices)


func shut_down() -> void:
	_change_watcher.disconnect_from_editor()
	_write_history()
	checkpoints.close()


## The editor shows another scene: its undo history becomes the one to watch.
func on_scene_changed() -> void:
	_change_watcher.remember_current_state()


static func stricter_mode(first_mode: String, second_mode: String) -> String:
	return MODES[maxi(MODES.find(first_mode), MODES.find(second_mode))]


## The name people know an AI app by, from the name its MCP client reports.
static func get_app_display_name(ai_client: String) -> String:
	var lowered := ai_client.to_lower()
	for known_app: Array in AI_APP_NAMES:
		if lowered.contains(known_app[0]):
			return known_app[1]
	if ai_client.strip_edges().is_empty() or lowered == "unknown":
		return "AI"
	return ai_client


## An AI connected to the editor. `description` is what its MCP server said in its
## hello: {ai_client, server_version, permission_mode}.
func add_connection(connection_id: int, description: Dictionary) -> void:
	var ai_client := String(description.get("ai_client", "unknown"))
	var display_name := get_app_display_name(ai_client)
	var same_name_count := 0
	for connection: Dictionary in connections.values():
		if String(connection["name"]).begins_with(display_name):
			same_name_count += 1
	if same_name_count > 0:
		display_name = "%s %d" % [display_name, same_name_count + 1]
	var server_mode := String(description.get("permission_mode", "full"))
	_continue_past_conversation(display_name, connection_id)
	connections[connection_id] = {
		"ai_client": ai_client,
		"name": display_name,
		"mode": String(_saved_app_modes.get(ai_client, default_mode)),
		"send_images": bool(_saved_app_images.get(ai_client, true)),
		"server_mode": server_mode if MODES.has(server_mode) else "full",
		"server_version": String(description.get("server_version", "")),
		"tools_allowed": {},
		"connected_time": Time.get_time_string_from_system().left(5),
	}
	if ai_client != WINGMAN_AI_APP:
		_add_event(connection_id, "%s connected (%s)." % [display_name, MODE_LABELS[get_effective_mode(connection_id, server_mode)]])
	connections_changed.emit()


func remove_connection(connection_id: int) -> void:
	var connection: Dictionary = connections.get(connection_id, {})
	if connection.is_empty():
		return
	connections.erase(connection_id)
	listening.erase(connection_id)
	if connection["ai_client"] != WINGMAN_AI_APP:
		_add_event(connection_id, "%s disconnected." % connection["name"])
	connections_changed.emit()


## The connections of the person's own AI apps, in the order they connected.
func get_app_connection_ids() -> Array:
	var connection_ids: Array = connections.keys().filter(func(connection_id: int) -> bool: return not is_wingman_ai(connection_id))
	connection_ids.sort()
	return connection_ids


func is_wingman_ai(connection_id: int) -> bool:
	return String(connections.get(connection_id, {}).get("ai_client", "")) == WINGMAN_AI_APP


## AI_NEEDS_YOU, AI_WORKING, AI_LISTENING or AI_READY, from the newest thing it did.
func get_ai_status(connection_id: int) -> String:
	if listening.has(connection_id):
		return AI_LISTENING
	for entry_index in range(activity.size() - 1, -1, -1):
		var entry := activity[entry_index]
		if int(entry["connection_id"]) != connection_id:
			continue
		if entry["status"] == STATUS_RUNNING:
			return AI_WORKING
		if entry["status"] == STATUS_WAITING:
			return AI_NEEDS_YOU
		break
	return AI_READY


## The name of the AI of a conversation, also when it has left.
func get_conversation_name(conversation_id: int) -> String:
	if connections.has(conversation_id):
		return String(connections[conversation_id]["name"])
	for message in messages:
		if int(message["from_id"]) == conversation_id:
			return String(message["sender"])
		if int(message["to_id"]) == conversation_id:
			return String(message["receiver"])
	return "AI"


## The name shown for a connection, or `fallback` when it is not connected.
func get_connection_name(connection_id: int, fallback: String) -> String:
	return String(connections.get(connection_id, {}).get("name", get_app_display_name(fallback)))


## The person names a connected AI in the panel, for example after the model it uses
## ("Astra"), so two sessions of the same app are easy to tell apart. The name lasts
## while the AI stays connected.
func rename_connection(connection_id: int, new_name: String) -> void:
	var connection: Dictionary = connections.get(connection_id, {})
	var cleaned_name := new_name.strip_edges().left(40)
	if connection.is_empty() or cleaned_name.is_empty() or cleaned_name == connection["name"]:
		return
	_add_event(connection_id, "You renamed %s to %s." % [connection["name"], cleaned_name])
	connection["name"] = cleaned_name
	# Earlier changes and messages of this AI show the new name too.
	for entry in activity:
		if int(entry["connection_id"]) == connection_id:
			entry["client"] = cleaned_name
	for message in messages:
		if int(message["from_id"]) == connection_id:
			message["sender"] = cleaned_name
		if int(message["to_id"]) == connection_id:
			message["receiver"] = cleaned_name
	notices.rename_connection(connection_id, cleaned_name)
	_plan_chat_save()
	connections_changed.emit()
	activity_changed.emit()
	messages_changed.emit()


## Changes what one connected AI may do. Its app keeps the mode in this project, and
## the AI is told with its next tool result.
func set_connection_mode(connection_id: int, mode: String) -> void:
	var connection: Dictionary = connections.get(connection_id, {})
	if connection.is_empty() or not MODES.has(mode) or connection["mode"] == mode:
		return
	connection["mode"] = mode
	connection["tools_allowed"] = {}
	_saved_app_modes[connection["ai_client"]] = mode
	_save_settings()
	var effective_mode := stricter_mode(connection["server_mode"], mode)
	_add_event(connection_id, "You set %s to %s." % [connection["name"], MODE_LABELS[effective_mode]])
	notices.tell_one(connection_id, NoticeBoard.KIND_PERMISSION_CHANGED, "The person changed what you may do in this editor: %s." % MODE_DESCRIPTIONS_FOR_AI[effective_mode])
	connections_changed.emit()


## Turns pictures (screenshots, pictures attached in the chat) on or off for one connected AI.
## Its app keeps the choice in this project, and the AI is told with its next tool result.
func set_connection_send_images(connection_id: int, send_images: bool) -> void:
	var connection: Dictionary = connections.get(connection_id, {})
	if connection.is_empty() or bool(connection["send_images"]) == send_images:
		return
	connection["send_images"] = send_images
	_saved_app_images[connection["ai_client"]] = send_images
	_save_settings()
	_add_event(connection_id, "You turned pictures %s for %s." % ["on" if send_images else "off", connection["name"]])
	notices.tell_one(connection_id, NoticeBoard.KIND_PERMISSION_CHANGED, "The person turned pictures %s for you. %s" % [
		"on" if send_images else "off",
		"You get screenshots again." if send_images else "Screenshots now come back as text; read the state with get_scene_tree and get_properties (get_game_tree while the game runs).",
	])
	connections_changed.emit()


## Whether pictures may be sent to a connection (true when it is not connected).
func get_send_images(connection_id: int) -> bool:
	return bool(connections.get(connection_id, {}).get("send_images", true))


## The mode an AI app has, or would start with, in this project.
func get_app_mode(ai_client: String) -> String:
	return String(_saved_app_modes.get(ai_client, default_mode))


## Sets the mode of an AI app, connected or not.
func set_app_mode(ai_client: String, mode: String) -> void:
	if not MODES.has(mode):
		return
	for connection_id: int in connections:
		if connections[connection_id]["ai_client"] == ai_client:
			set_connection_mode(connection_id, mode)
	_saved_app_modes[ai_client] = mode
	_save_settings()
	settings_changed.emit()


## The mode for AI apps that have none saved yet.
func set_default_mode(mode: String) -> void:
	if not MODES.has(mode) or mode == default_mode:
		return
	default_mode = mode
	_save_settings()
	settings_changed.emit()


## Sets the default and the mode of every connected AI (the bridge method
## set_editor_permission_mode, used by the tests).
func set_mode_for_everyone(mode: String) -> void:
	if not MODES.has(mode):
		return
	for connection_id: int in connections:
		set_connection_mode(connection_id, mode)
	_saved_app_modes.clear()
	set_default_mode(mode)
	_save_settings()


## The mode that applies to a connection: the stricter of the panel and its --mode.
func get_effective_mode(connection_id: int, server_mode: String) -> String:
	var connection: Dictionary = connections.get(connection_id, {})
	var panel_mode := String(connection.get("mode", default_mode))
	return stricter_mode(server_mode if MODES.has(server_mode) else "full", panel_mode)


func forget_session_approvals(connection_id: int) -> void:
	var connection: Dictionary = connections.get(connection_id, {})
	if not connection.is_empty():
		connection["tools_allowed"] = {}
		connections_changed.emit()


func _save_settings() -> void:
	var settings := ConfigFile.new()
	settings.load(SETTINGS_PATH)
	settings.set_value("permissions", "mode", default_mode)
	settings.set_value("permissions", "ai_modes", _saved_app_modes)
	settings.set_value("permissions", "ai_images", _saved_app_images)
	settings.save(SETTINGS_PATH)


## Decides whether a tool call may run, asking the person if needed, and takes a
## checkpoint first. Returns {"allowed": bool, "activity_id": int, "mode": String,
## "reason": String}, and "invalid_input": true when it was refused for what the AI sent.
func authorize(request: Dictionary) -> Dictionary:
	var tool_name := String(request.get("tool", ""))
	var caller: Dictionary = request.get("_caller", {}) if request.get("_caller") is Dictionary else {}
	var connection_id := int(caller.get("connection_id", -1))
	var effective_mode := get_effective_mode(connection_id, String(request.get("server_mode", "full")))
	var tool_input: Dictionary = request.get("input", {}) if request.get("input") is Dictionary else {}
	var entry := _add_entry(get_connection_name(connection_id, String(request.get("client", "AI"))), tool_name, String(request.get("title", tool_name)), tool_input)
	entry["connection_id"] = connection_id

	if effective_mode == "read-only":
		_update_entry(entry, STATUS_BLOCKED, "")
		return _refusal(entry, effective_mode, "The person set this AI to read-only in the Godot Wingman panel, so it may only look.")

	if tool_name == GO_BACK_TOOL:
		# Kept until the call ends: a new automatic one could push it out while the person reads.
		checkpoints.ids_in_use[entry["id"]] = int(tool_input.get("checkpoint_id", -1))
		tool_input = _describe_going_back(int(tool_input.get("checkpoint_id", -1)))
		if tool_input.is_empty():
			_update_entry(entry, STATUS_FAILED, "no such checkpoint")
			var refusal := _refusal(entry, effective_mode, "There is no checkpoint with this id. list_checkpoints shows the ones there are.")
			refusal["invalid_input"] = true
			return refusal

	var tools_allowed: Dictionary = connections.get(connection_id, {}).get("tools_allowed", {})
	# For an update of Godot Wingman itself: asked every time.
	var always_ask := bool(request.get("always_ask", false))
	if effective_mode == "confirm" and (always_ask or not tools_allowed.has(tool_name)):
		_update_entry(entry, STATUS_WAITING, "")
		var answer := await _ask_person(entry, tool_input, float(request.get("timeout_seconds", ConfirmationPrompt.DEFAULT_TIMEOUT_SECONDS)), not always_ask)
		if answer == ConfirmationPrompt.ANSWER_ALLOW_FOR_SESSION and not always_ask:
			tools_allowed[tool_name] = true
			connections_changed.emit()
		elif answer != ConfirmationPrompt.ANSWER_ALLOW and answer != ConfirmationPrompt.ANSWER_ALLOW_FOR_SESSION:
			var no_answer := answer == ConfirmationPrompt.ANSWER_NO_ANSWER
			_update_entry(entry, STATUS_DENIED, "no answer in time" if no_answer else "")
			return _refusal(entry, effective_mode, "Nobody answered the approval dialog in the Godot editor in time." if no_answer else "The person at the Godot editor denied this change.")

	while is_going_back:
		await _tree.process_frame
	entry["checkpoint_id"] = checkpoints.take()
	# Going back saves the state before by itself.
	if tool_name != GO_BACK_TOOL and _is_auto_checkpoint_due():
		checkpoints.keep_step(entry["checkpoint_id"], AUTO_CHECKPOINT_NAME, AUTO_CHECKPOINT_MAKER)
	entry["scene_path"] = _get_edited_scene_path()
	# Start from the current undo state, so this call's changes are known to be the AI's.
	_change_watcher.remember_current_state()
	entry["started_milliseconds"] = Time.get_ticks_msec()
	_update_entry(entry, STATUS_RUNNING, "")
	return {"allowed": true, "activity_id": entry["id"], "mode": effective_mode, "reason": ""}


## Records how a tool call ended.
func finish(activity_id: int, succeeded: bool, result_text: String) -> void:
	var entry := find_entry(activity_id)
	if entry.is_empty():
		return
	checkpoints.ids_in_use.erase(activity_id)
	var shortened_result := result_text.strip_edges().replace("\n", " ")
	if shortened_result.length() > MAXIMUM_RESULT_LENGTH:
		shortened_result = shortened_result.left(MAXIMUM_RESULT_LENGTH) + "..."
	if entry["status"] == STATUS_RUNNING and not TOOLS_THAT_CHANGE_NO_FILES.has(entry["tool"]):
		entry["changed_files"] = checkpoints.record_step_end(entry["checkpoint_id"], _get_files_to_compare(entry))
	_update_entry(entry, STATUS_DONE if succeeded else STATUS_FAILED, shortened_result)
	_append_to_log_file(entry)
	_plan_history(entry)


## The newest AI tool call that is still running, or {} when none is.
func get_running_ai_call() -> Dictionary:
	for entry_index in range(activity.size() - 1, -1, -1):
		var entry := activity[entry_index]
		if entry["status"] != STATUS_RUNNING:
			continue
		if Time.get_ticks_msec() - int(entry.get("started_milliseconds", 0)) < RUNNING_CALL_LIMIT_MILLISECONDS:
			return entry
	return {}


## A message from an AI to every other AI (tell_other_ais). Returns the names of the
## AIs that will get it.
func post_message(from_connection_id: int, from_name: String, text: String) -> PackedStringArray:
	var message := _add_message({"sender": from_name, "from_id": from_connection_id, "receiver": "everyone", "to_id": EVERYONE, "text": text})
	_append_to_log_file({"time": Time.get_datetime_string_from_system(false, true), "client": from_name, "tool": "tell_other_ais", "title": text, "status": "message"})
	return notices.post_message(from_connection_id, from_name, text, int(message["id"]))


## The person writes in the panel's chat, to one AI (its connection id) or to EVERYONE.
## `attachments`: [{kind: "file" | "folder" | "node" | "image", path, scene?}].
## Listening AIs get it right away, the others with their next tool result.
func send_from_person(to_id: int, text: String, attachments: Array = []) -> void:
	var receiver := "everyone" if to_id == EVERYONE else get_connection_name(to_id, "AI")
	var message := _add_message({"sender": "You", "from_id": NoticeBoard.PERSON, "receiver": receiver, "to_id": to_id, "text": text, "attachments": attachments})
	_append_to_log_file({"time": Time.get_datetime_string_from_system(false, true), "client": "person to %s" % receiver, "tool": "chat", "title": text, "status": "message"})
	if to_id == EVERYONE:
		notices.post_message(NoticeBoard.PERSON, "You", text, int(message["id"]), attachments)
	else:
		notices.send_from_person(to_id, text, int(message["id"]), attachments)


## An AI answers the person in the chat (reply_to_person). `files` are project paths
## the person can open from the message.
func post_reply(from_connection_id: int, from_name: String, text: String, files: Array = []) -> void:
	var attachments := []
	for file_path: String in files:
		attachments.append({"kind": "folder" if file_path.ends_with("/") else "file", "path": file_path})
	_add_message({"sender": from_name, "from_id": from_connection_id, "receiver": "You", "to_id": NoticeBoard.PERSON, "text": text, "attachments": attachments})
	_append_to_log_file({"time": Time.get_datetime_string_from_system(false, true), "client": from_name, "tool": "reply_to_person", "title": text, "status": "message"})


## The news for one AI, attached to its next answer by the bridge. Chat messages in it
## count as read by that AI from now on.
func take_notices(connection_id: int) -> Array:
	var pending: Array = notices.take_pending(connection_id)
	var read_ids := {}
	for notice: Dictionary in pending:
		if notice.has("message_id"):
			read_ids[int(notice["message_id"])] = true
	if not read_ids.is_empty():
		var read_time := Time.get_time_string_from_system().left(5)
		for message in messages:
			if read_ids.has(int(message["id"])):
				message["read_by"][connection_id] = read_time
		_plan_chat_save()
		messages_changed.emit()
	return pending


## Waits until the person writes to this AI (or to every AI) in the chat, at most
## `timeout_seconds`. The message itself reaches the AI as news with the answer.
func wait_for_person_message(connection_id: int, timeout_seconds: float) -> bool:
	if notices.has_message_from_person(connection_id):
		return true
	listening[connection_id] = true
	listening_changed.emit()
	var deadline_milliseconds := Time.get_ticks_msec() + int(clampf(timeout_seconds, 1.0, MAXIMUM_LISTEN_SECONDS) * 1000.0)
	var has_message := false
	while connections.has(connection_id) and Time.get_ticks_msec() < deadline_milliseconds:
		if notices.has_message_from_person(connection_id):
			has_message = true
			break
		await _tree.process_frame
	if listening.erase(connection_id):
		listening_changed.emit()
	return has_message


## The messages of one conversation in the chat: with one AI (its connection id), or
## EVERYONE for messages to every AI and events.
func get_conversation(conversation_id: int) -> Array[Dictionary]:
	var conversation: Array[Dictionary] = []
	for message in messages:
		var from_id := int(message["from_id"])
		var to_id := int(message["to_id"])
		var belongs := false
		if message["is_event"]:
			belongs = conversation_id == EVERYONE or int(message["about_id"]) == conversation_id
		elif conversation_id == EVERYONE:
			belongs = to_id == EVERYONE
		else:
			belongs = (from_id == conversation_id and to_id == NoticeBoard.PERSON) or (from_id == NoticeBoard.PERSON and to_id == conversation_id)
		if belongs:
			conversation.append(message)
	return conversation


func _add_event(about_id: int, text: String) -> void:
	_add_message({"from_id": -1, "to_id": EVERYONE, "text": text, "is_event": true, "about_id": about_id})


func _add_message(fields: Dictionary) -> Dictionary:
	var message := {
		"id": _next_message_id,
		"time": Time.get_time_string_from_system().left(5),
		"unix_time": Time.get_unix_time_from_system(),
		"sender": "",
		"from_id": -1,
		"receiver": "",
		"to_id": EVERYONE,
		"text": "",
		"attachments": [],
		"is_event": false,
		"about_id": -1,
		"read_by": {},
	}
	message.merge(fields, true)
	_next_message_id += 1
	messages.append(message)
	while messages.size() > MAXIMUM_MESSAGES:
		_archive_message(messages.pop_front())
	_plan_chat_save()
	messages_changed.emit()
	return message


## Saves the chat once at the end of the frame, however many messages changed in it.
func _plan_chat_save() -> void:
	if not _is_chat_save_planned:
		_is_chat_save_planned = true
		_save_chat.call_deferred()


## Keeps a message that left the visible chat. Chats are only ever deleted by the person.
func _archive_message(message: Dictionary) -> void:
	var history_file := FileAccess.open(CHAT_HISTORY_PATH, FileAccess.READ_WRITE)
	if history_file == null:
		history_file = FileAccess.open(CHAT_HISTORY_PATH, FileAccess.WRITE)
	if history_file == null:
		return
	history_file.seek_end()
	history_file.store_line(JSON.stringify(message))
	history_file.close()


func _save_chat() -> void:
	_is_chat_save_planned = false
	var file := FileAccess.open(CHAT_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify({"next_message_id": _next_message_id, "messages": messages}, "\t"))


## Reads the chat of earlier editor sessions. Every AI in it gets a past id (see
## PAST_ID_BASE) until an AI with the same name connects again.
func _load_chat() -> void:
	if not FileAccess.file_exists(CHAT_PATH):
		return
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(CHAT_PATH))
	if not saved is Dictionary or not saved.get("messages") is Array:
		return
	var past_ids := {}
	var to_past_id := func(saved_id: int) -> int:
		if saved_id <= 0 and saved_id > PAST_ID_BASE:
			return saved_id
		if not past_ids.has(saved_id):
			past_ids[saved_id] = PAST_ID_BASE - past_ids.size()
		return past_ids[saved_id]
	for saved_message: Variant in saved["messages"]:
		if not saved_message is Dictionary:
			continue
		var message: Dictionary = saved_message
		for id_key: String in ["id", "from_id", "to_id", "about_id"]:
			message[id_key] = int(message.get(id_key, -1))
		for id_key: String in ["from_id", "to_id", "about_id"]:
			message[id_key] = to_past_id.call(message[id_key])
		var read_by := {}
		var saved_read_by: Variant = message.get("read_by", {})
		if saved_read_by is Dictionary:
			for reader_id: Variant in saved_read_by:
				read_by[to_past_id.call(int(reader_id))] = String(saved_read_by[reader_id])
		message["read_by"] = read_by
		if not message.get("attachments") is Array:
			message["attachments"] = []
		message["is_event"] = bool(message.get("is_event", false))
		message["unix_time"] = float(message.get("unix_time", 0.0))
		messages.append(message)
	while messages.size() > MAXIMUM_MESSAGES:
		_archive_message(messages.pop_front())
	_next_message_id = maxi(int(saved.get("next_message_id", 1)), 1)
	for message in messages:
		_next_message_id = maxi(_next_message_id, int(message["id"]) + 1)


## An AI connects under the name of an AI from an earlier session ("Claude Code"): its
## conversation goes on where that one left off.
func _continue_past_conversation(display_name: String, connection_id: int) -> void:
	var past_id := 0
	for index in range(messages.size() - 1, -1, -1):
		var message: Dictionary = messages[index]
		if int(message["from_id"]) <= PAST_ID_BASE and message["sender"] == display_name:
			past_id = int(message["from_id"])
		elif int(message["to_id"]) <= PAST_ID_BASE and message["receiver"] == display_name:
			past_id = int(message["to_id"])
		if past_id != 0:
			break
	if past_id == 0:
		return
	for message in messages:
		for id_key: String in ["from_id", "to_id", "about_id"]:
			if int(message[id_key]) == past_id:
				message[id_key] = connection_id
		if message["read_by"].has(past_id):
			message["read_by"][connection_id] = message["read_by"][past_id]
			message["read_by"].erase(past_id)


func find_entry(activity_id: int) -> Dictionary:
	for entry in activity:
		if int(entry["id"]) == activity_id:
			return entry
	return {}


## The steps of one AI that changed files, oldest first.
func get_steps_with_changes(connection_id: int) -> Array:
	return activity.filter(func(entry: Dictionary) -> bool:
		return int(entry["connection_id"]) == connection_id and not Array(entry["changed_files"]).is_empty())


## What going back to before a step would change: {"changed": [...], "removed": [...]}.
func preview_going_back(activity_id: int) -> Dictionary:
	var entry := find_entry(activity_id)
	var checkpoint_id := int(entry.get("checkpoint_id", -1))
	return checkpoints.preview_restore(checkpoint_id)


## Puts the project back as it was before the step (see _go_back). Returns {} when the step
## has no checkpoint.
func go_back_to_before(activity_id: int) -> Dictionary:
	var entry := find_entry(activity_id)
	var checkpoint_id := int(entry.get("checkpoint_id", -1))
	if not checkpoints.has_checkpoint(checkpoint_id):
		return {}
	var outcome := await _go_back(checkpoint_id, NoticeBoard.PERSON, "The person", "before step %d (\"%s\" by %s)" % [activity_id, entry["title"], entry["client"]])
	if not outcome.is_empty() and int(outcome["saved_first"]) != CheckpointStore.NOT_SAVED:
		entry["went_back_time"] = Time.get_time_string_from_system().left(5)
	_add_went_back_entry("Went back to before step %d" % activity_id, outcome)
	return outcome


## Puts the project back as it was at a saved checkpoint (see _go_back). `from_connection` is
## the AI that asked for it, or NoticeBoard.PERSON. Returns {} when there is no such checkpoint.
func go_back_to_checkpoint(checkpoint_id: int, from_connection: int = NoticeBoard.PERSON) -> Dictionary:
	var checkpoint := checkpoints.find_saved(checkpoint_id)
	if checkpoint.is_empty() or not checkpoints.has_checkpoint(checkpoint_id):
		return {}
	var is_person := from_connection == NoticeBoard.PERSON
	var who := "The person" if is_person else get_connection_name(from_connection, "AI")
	var outcome := await _go_back(checkpoint_id, from_connection, who, "the checkpoint \"%s\"" % checkpoint["name"])
	# What an AI does is in the list already, as its tool call.
	if is_person:
		_add_went_back_entry("Went back to the checkpoint \"%s\"" % checkpoint["name"], outcome)
	return outcome


## Saves a checkpoint with a name. Returns it, or {} when it could not be written.
func save_checkpoint(checkpoint_name: String, made_by: String) -> Dictionary:
	return checkpoints.find_saved(checkpoints.save(CheckpointStore.KIND_MANUAL, checkpoint_name, made_by))


## Saves a checkpoint by itself, when something changed since the last one.
func auto_save_checkpoint() -> bool:
	return checkpoints.save_if_changed(CheckpointStore.KIND_AUTO, AUTO_CHECKPOINT_NAME, AUTO_CHECKPOINT_MAKER) > CheckpointStore.NOT_NEEDED


## The game is about to start, by the person or by an AI. When a run shows that something broke,
## this is the way back.
func save_checkpoint_before_run() -> void:
	if not is_going_back:
		checkpoints.save_if_changed(CheckpointStore.KIND_RUN, RUN_CHECKPOINT_NAME, AUTO_CHECKPOINT_MAKER)


## False while the project is changing or a game starts (project.godot then has the game
## bridge in it), so an automatic checkpoint would be half of something.
func is_calm() -> bool:
	return (not is_going_back and get_running_ai_call().is_empty() and not EditorInterface.is_playing_scene()
		and not EditorInterface.get_resource_filesystem().is_scanning())


## Open work that no checkpoint has, as sentences.
func describe_what_checkpoints_miss() -> PackedStringArray:
	var sentences := PackedStringArray()
	var never_saved_scenes := OpenSceneSnapshots.get_never_saved_scenes()
	if not never_saved_scenes.is_empty():
		sentences.append("Not included, because these scenes were never saved to a file: %s." % ", ".join(never_saved_scenes))
	var unsaved_scripts := OpenSceneSnapshots.get_unsaved_scripts()
	if not unsaved_scripts.is_empty():
		sentences.append("Included as they are on disk, because the Script editor has unsaved text: %s." % ", ".join(unsaved_scripts))
	return sentences


## What a step changed: [{"path", "change": "added" | "changed" | "deleted", "added_lines",
## "removed_lines", "is_cut", "lines", "nodes", "is_too_big"}]. See describe_file_change().
func get_step_changes(activity_id: int) -> Array[Dictionary]:
	if _step_changes.has(activity_id):
		return _step_changes[activity_id]
	var entry := find_entry(activity_id)
	var files: Array[Dictionary] = []
	for change in checkpoints.read_step_changes(int(entry.get("checkpoint_id", -1))):
		files.append(describe_file_change(change))
	# A step that still runs has no changes yet.
	if entry.get("status", "") in [STATUS_DONE, STATUS_FAILED]:
		_step_changes[activity_id] = files
	return files


## The different lines (text_diff.gd) and, for scenes, nodes (scene_diff.gd) of a file, from
## its text before and after.
static func describe_file_change(change: Dictionary) -> Dictionary:
	var file := {"path": change["path"], "change": change["change"], "is_too_big": change["is_too_big"], "nodes": []}
	if change["is_too_big"]:
		file.merge(TextDiff.compare(null, null))
		return file
	file.merge(TextDiff.compare(change["before"], change["after"]))
	if String(change["path"]).get_extension() == "tscn":
		file["nodes"] = SceneDiff.compare(change["before"], change["after"])
	return file


## What is different between two saved checkpoints, or between one and the project now
## (CheckpointStore.PROJECT_NOW). Always from the older to the newer one. Returns {"older",
## "newer": the checkpoints, {} for the project now; "total": how many files; "changes": the
## first ones, for describe_file_change()}, or {} when one of them cannot be read.
func compare_checkpoints(first_id: int, second_id: int) -> Dictionary:
	var ids := [first_id, second_id]
	var get_age_order := func(checkpoint_id: int) -> float:
		return INF if checkpoint_id == CheckpointStore.PROJECT_NOW else float(checkpoints.find_saved(checkpoint_id).get("unix_time", 0.0))
	ids.sort_custom(func(first: int, second: int) -> bool: return get_age_order.call(first) < get_age_order.call(second))
	var differences := checkpoints.list_differences(ids[0], ids[1], MAXIMUM_COMPARED_FILES)
	if not differences.is_empty():
		differences["older"] = checkpoints.find_saved(ids[0])
		differences["newer"] = checkpoints.find_saved(ids[1])
	return differences


## The history gets a step after the AI has its answer: comparing files takes time.
func _plan_history(entry: Dictionary) -> void:
	var is_done: bool = entry["status"] == STATUS_DONE
	var has_changes := not Array(entry["changed_files"]).is_empty()
	if TOOLS_THAT_CHANGE_NO_FILES.has(entry["tool"]):
		return
	# A scene that was saved again is not a change. In a binary scene nobody can tell.
	if is_done and not has_changes and TOOLS_THAT_NAME_THEIR_FILES.has(entry["tool"]) and not _is_binary_scene_edit(entry):
		return
	if _ended_steps.is_empty():
		_write_history.call_deferred()
	_ended_steps.append([entry, Time.get_unix_time_from_system()])


## True when the step worked in a binary scene (.scn), which checkpoints cannot read.
static func _is_binary_scene_edit(entry: Dictionary) -> bool:
	return entry["tool"] != "save_scene" and String(entry.get("scene_path", "")).get_extension().to_lower() == "scn"


func _write_history() -> void:
	var ended_steps := _ended_steps
	_ended_steps = []
	for ended_step: Array in ended_steps:
		var entry: Dictionary = ended_step[0]
		history.add(format_time(ended_step[1]).get_slice(" ", 0), {
			"unix_time": ended_step[1],
			"client": entry["client"],
			"tool": entry["tool"],
			"title": entry["title"],
			"status": entry["status"],
			"result": entry["result"],
			"file_count": Array(entry["changed_files"]).size(),
			"files": get_step_changes(entry["id"]),
			"is_binary_scene": Array(entry["changed_files"]).is_empty() and _is_binary_scene_edit(entry),
		}, entry["id"])


func _is_auto_checkpoint_due() -> bool:
	var saved := checkpoints.list_saved()
	return saved.is_empty() or Time.get_unix_time_from_system() - float(saved[0]["unix_time"]) > AUTO_CHECKPOINT_SECONDS


## What the approval dialog shows instead of only an id, or {} when there is no such checkpoint.
func _describe_going_back(checkpoint_id: int) -> Dictionary:
	var checkpoint := checkpoints.find_saved(checkpoint_id)
	var planned_changes := checkpoints.preview_restore(checkpoint_id) if not checkpoint.is_empty() else {}
	if planned_changes.is_empty():
		return {}
	return {
		"checkpoint": checkpoint["name"],
		"saved": format_time(checkpoint["unix_time"]),
		"files put back": planned_changes["changed"],
		"files deleted, because they were made later": planned_changes["removed"],
		"note": "How the project is now is saved as a checkpoint first.",
	}


static func format_time(unix_time: float) -> String:
	var minutes_from_utc := int(Time.get_time_zone_from_system()["bias"])
	return Time.get_datetime_string_from_unix_time(int(unix_time) + minutes_from_utc * 60, true)


static func _get_edited_scene_path() -> String:
	var scene_root := EditorInterface.get_edited_scene_root()
	return scene_root.scene_file_path if is_instance_valid(scene_root) else ""


## The files a step may have changed, or null for "any file".
func _get_files_to_compare(entry: Dictionary) -> Variant:
	if not TOOLS_THAT_NAME_THEIR_FILES.has(entry["tool"]):
		return null
	var file_paths := [entry.get("scene_path", ""), _get_edited_scene_path()]
	_collect_named_files(JSON.parse_string(entry["input"]), file_paths)
	return file_paths.filter(func(file_path: String) -> bool: return file_path != "")


static func _collect_named_files(value: Variant, file_paths: Array) -> void:
	if value is String:
		if not value.contains("\n") and value.get_extension() != "":
			file_paths.append(ProjectPath.resolve(value).get_slice("::", 0))
	elif value is Array:
		for element: Variant in value:
			_collect_named_files(element, file_paths)
	elif value is Dictionary:
		for element: Variant in value.values():
			_collect_named_files(element, file_paths)


## Puts every text file back as it was at a checkpoint, then updates the editor: open
## scenes are reloaded, project settings and import options applied. The state before is
## saved as a checkpoint first, so this can be undone; when that fails nothing is changed.
## Returns {"changed", "removed", "failed", "saved_first": id of that checkpoint}.
func _go_back(checkpoint_id: int, from_connection: int, who: String, target: String) -> Dictionary:
	while is_going_back:
		await _tree.process_frame
	is_going_back = true
	checkpoints.ids_in_use["going back"] = checkpoint_id
	var saved_first := checkpoints.save_if_changed(CheckpointStore.KIND_AUTO, "Before going back to %s" % target, AUTO_CHECKPOINT_MAKER)
	checkpoints.ids_in_use.erase("going back")
	if saved_first == CheckpointStore.NOT_SAVED:
		is_going_back = false
		return {"changed": [], "removed": [], "failed": [], "saved_first": saved_first}
	if saved_first == CheckpointStore.NOT_NEEDED:
		saved_first = checkpoints.list_saved()[0]["id"]
	var project_file_before := FileAccess.get_file_as_string("res://project.godot")
	var outcome := checkpoints.restore(checkpoint_id)
	if outcome.is_empty():
		is_going_back = false
		return {}
	outcome["saved_first"] = saved_first
	var changed_paths: Array = outcome["changed"]
	if changed_paths.has("res://project.godot"):
		apply_changed_project_settings(project_file_before, FileAccess.get_file_as_string("res://project.godot"))
	await refresh_editor_after_file_changes(changed_paths)
	_change_watcher.remember_current_state()
	is_going_back = false
	notices.report_went_back(from_connection, who, target, outcome)
	return outcome


func _add_went_back_entry(title: String, outcome: Dictionary) -> void:
	if outcome.is_empty():
		return
	var entry := _add_entry("You", "go_back", title, {})
	var is_complete := Array(outcome["failed"]).is_empty() and int(outcome["saved_first"]) != CheckpointStore.NOT_SAVED
	_update_entry(entry, STATUS_DONE if is_complete else STATUS_FAILED,
		"%d files restored, %d removed, %d failed" % [Array(outcome["changed"]).size(), Array(outcome["removed"]).size(), Array(outcome["failed"]).size()])
	_append_to_log_file(entry)
	_plan_history(entry)


static func _delete_old_checkpoints() -> void:
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(OLD_CHECKPOINT_DIRECTORY)):
		return
	for file_name in DirAccess.get_files_at(OLD_CHECKPOINT_DIRECTORY):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(OLD_CHECKPOINT_DIRECTORY.path_join(file_name)))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(OLD_CHECKPOINT_DIRECTORY))


## Only one approval dialog at a time: two AIs (or parallel calls) wait in line.
func _ask_person(entry: Dictionary, tool_input: Dictionary, timeout_seconds: float, can_allow_for_session: bool) -> String:
	var deadline_milliseconds := Time.get_ticks_msec() + int(timeout_seconds * 1000.0)
	while _is_dialog_open:
		if Time.get_ticks_msec() > deadline_milliseconds:
			return ConfirmationPrompt.ANSWER_NO_ANSWER
		await _tree.process_frame
	# Another dialog may have allowed this tool for the session while we waited.
	var tools_allowed: Dictionary = connections.get(int(entry["connection_id"]), {}).get("tools_allowed", {})
	if can_allow_for_session and tools_allowed.has(entry["tool"]):
		return ConfirmationPrompt.ANSWER_ALLOW
	_is_dialog_open = true
	open_approval_entry_id = int(entry["id"])
	activity_changed.emit()
	var remaining_seconds := maxf(1.0, (deadline_milliseconds - Time.get_ticks_msec()) / 1000.0)
	var answer: String = await ConfirmationPrompt.ask_about_tool(entry["client"], entry["tool"], entry["title"], tool_input, remaining_seconds, can_allow_for_session)
	_is_dialog_open = false
	open_approval_entry_id = -1
	return answer


func _add_entry(client_name: String, tool_name: String, title: String, tool_input: Dictionary) -> Dictionary:
	var entry := {
		"id": _next_activity_id,
		"time": Time.get_datetime_string_from_system(false, true),
		"unix_time": Time.get_unix_time_from_system(),
		"client": client_name,
		"connection_id": -1,
		"tool": tool_name,
		"title": title,
		"input": JSON.stringify(tool_input),
		"status": STATUS_RUNNING,
		"result": "",
		"checkpoint_id": -1,
		"changed_files": [],
	}
	_next_activity_id += 1
	activity.append(entry)
	while activity.size() > MAXIMUM_ACTIVITY_ENTRIES:
		_step_changes.erase(activity.pop_front()["id"])
	activity_changed.emit()
	return entry


func _update_entry(entry: Dictionary, status: String, result_text: String) -> void:
	entry["status"] = status
	entry["result"] = result_text
	activity_changed.emit()


func _refusal(entry: Dictionary, effective_mode: String, reason: String) -> Dictionary:
	checkpoints.ids_in_use.erase(entry["id"])
	_append_to_log_file(entry)
	_plan_history(entry)
	return {"allowed": false, "activity_id": entry["id"], "mode": effective_mode, "reason": reason}


func _append_to_log_file(entry: Dictionary) -> void:
	var log_file := FileAccess.open(ACTIVITY_LOG_PATH, FileAccess.READ_WRITE)
	if log_file == null:
		log_file = FileAccess.open(ACTIVITY_LOG_PATH, FileAccess.WRITE)
	if log_file == null:
		return
	log_file.seek_end()
	var logged_entry := entry.duplicate()
	for private_key: String in ["input", "result", "checkpoint_id", "connection_id", "started_milliseconds", "changed_files", "scene_path"]:
		logged_entry.erase(private_key)
	log_file.store_line(JSON.stringify(logged_entry))
	log_file.close()


## The editor keeps project settings in memory and writes them back on save, so a
## restored project.godot alone would be overwritten. Apply the restored values to the
## in-memory settings instead, and remove settings the new text does not have.
func apply_changed_project_settings(text_before: String, restored_text: String) -> void:
	var settings_before := _read_settings(text_before)
	var restored_settings := _read_settings(restored_text)
	for setting_name: String in restored_settings:
		ProjectSettings.set_setting(setting_name, restored_settings[setting_name])
	for setting_name: String in settings_before:
		if restored_settings.has(setting_name):
			continue
		# Built-in settings go back to their default; settings the project added are removed.
		if ProjectSettings.property_can_revert(setting_name):
			ProjectSettings.set_setting(setting_name, ProjectSettings.property_get_revert(setting_name))
		else:
			ProjectSettings.set_setting(setting_name, null)
	ProjectSettings.save()


static func _read_settings(project_file_text: String) -> Dictionary:
	var project_file := ConfigFile.new()
	var settings := {}
	if project_file.parse(project_file_text) != OK:
		return settings
	for section_name in project_file.get_sections():
		if section_name == "":
			continue
		for key in project_file.get_section_keys(section_name):
			settings["%s/%s" % [section_name, key]] = project_file.get_value(section_name, key)
	return settings


## Shows files that changed on disk in the editor too: open scenes are loaded again.
func refresh_editor_after_file_changes(changed_paths: Array) -> void:
	var file_system := EditorInterface.get_resource_filesystem()
	file_system.scan()
	while file_system.is_scanning():
		await _tree.process_frame

	var open_scene_paths := EditorInterface.get_open_scenes()
	var sources_to_reimport := PackedStringArray()
	for changed_path: String in changed_paths:
		if changed_path.get_extension() == "import":
			var source_path := changed_path.trim_suffix(".import")
			if FileAccess.file_exists(source_path):
				sources_to_reimport.append(source_path)
		elif open_scene_paths.has(changed_path):
			EditorInterface.reload_scene_from_path(changed_path)
		elif ResourceLoader.has_cached(changed_path):
			ResourceLoader.load(changed_path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if not sources_to_reimport.is_empty():
		file_system.reimport_files(sources_to_reimport)
