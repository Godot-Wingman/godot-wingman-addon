@tool
extends Node
## Wingman AI, the AI built into the panel: starts the harness host of the installed Godot
## Wingman program, runs one conversation with OpenCode through it and keeps what was said.
##
## The panel shows it (ui/wingman_ai_view.gd); nothing here draws. The conversation is kept in
## the project's .godot folder, which is never exported; the person's own API key is kept in
## their user folder, never in the project.

## The whole conversation has to be drawn again.
signal reset
signal item_added(index: int)
## One item changed, for example more text of an answer arrived.
signal item_changed(index: int)
## Working, the first screen, the model list or the model changed.
signal state_changed

const HarnessClient := preload("../harness/harness_client.gd")
const AiAppsDialog := preload("../ui/ai_apps_dialog.gd")
const EditorRegistryFile := preload("../bridge/editor_registry_file.gd")
const WingmanSession := preload("wingman_session.gd")

const CONVERSATION_ID := "wingman-ai"
const DATA_PATH := "res://.godot/godot_wingman/wingman_ai.json"
## In the person's user folder, next to installation.json.
const KEY_FILE_NAME := "wingman_ai.cfg"
## The first program that has the harness-host command.
const MINIMUM_PROGRAM_VERSION := "0.5.0"
## DEFAULT_OPENCODE_MODEL in server/src/harness/opencode-conversation.ts.
const DEFAULT_MODEL := "opencode/deepseek-v4.1-flash-free"
const DEFAULT_MODEL_NAME := "DeepSeek V4.1 Flash (free)"
## The providers a person can bring a key for, and the variable OpenCode reads it from.
const KEY_PROVIDERS := [
	{"id": "openrouter", "name": "OpenRouter", "variable": "OPENROUTER_API_KEY"},
	{"id": "anthropic", "name": "Anthropic", "variable": "ANTHROPIC_API_KEY"},
	{"id": "openai", "name": "OpenAI", "variable": "OPENAI_API_KEY"},
	{"id": "google", "name": "Google", "variable": "GOOGLE_GENERATIVE_AI_API_KEY"},
]
const PROGRAM_MISSING := "missing"
const PROGRAM_TOO_OLD := "too old"
const MAXIMUM_ITEMS := 200
## OpenCode puts the name of the MCP server before the names of its tools.
const WINGMAN_TOOL_PREFIX := "godot_wingman_"

## Each {"type": "person" | "ai" | "tool" | "question" | "error", ...}, oldest first.
var items: Array[Dictionary] = []
## True from Send until the answer ended.
var is_working := false
## False until the person pressed Start on the first screen.
var is_started := false
var model := DEFAULT_MODEL
## {"id", "name", "providerName", "isFree"} each; empty until they were asked for.
var models: Array = []
var is_loading_models := false
## Whether OpenCode is on this computer: {} until the host said, then {"installed", "downloadBytes", ...}.
var engine: Dictionary = {}
var is_installing_engine := false
var downloaded_percent := 0
## Why the last download failed, or "".
var engine_problem := ""
## Why the model list could not be read, or "".
var models_problem := ""
## {"command": String, "arguments": PackedStringArray, "version": String} used instead of the
## installed program. For tests.
var program_override: Dictionary = {}

var _session: RefCounted
var _client: HarnessClient
var _has_conversation := false
var _open_code_session_id := ""
var _sent_mode := ""


func _init(session: RefCounted) -> void:
	_session = session
	_load()
	_session.settings_changed.connect(_send_mode_if_changed)


func _process(_delta: float) -> void:
	if _client != null:
		_client.poll()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		shut_down()


# --- The program ----------------------------------------------------------------------

## {"command", "arguments", "version"} of the installed program, or {} when there is none.
func get_program() -> Dictionary:
	if not program_override.is_empty():
		return program_override
	var installation := AiAppsDialog.read_installation()
	if installation.is_empty():
		return {}
	var arguments := PackedStringArray(installation.get("args", []))
	arguments.append("harness-host")
	return {"command": String(installation["command"]), "arguments": arguments, "version": String(installation.get("version", ""))}


## "", PROGRAM_MISSING or PROGRAM_TOO_OLD.
func get_program_problem() -> String:
	var program := get_program()
	if program.is_empty():
		return PROGRAM_MISSING
	var numbers := String(program.get("version", "")).split(".")
	var needed := MINIMUM_PROGRAM_VERSION.split(".")
	for index in needed.size():
		var number := int(numbers[index]) if index < numbers.size() else 0
		if number != int(needed[index]):
			return "" if number > int(needed[index]) else PROGRAM_TOO_OLD
	return ""


# --- What the person does -------------------------------------------------------------

## The first screen's button: downloads OpenCode first when it is not there.
func start() -> void:
	if engine.get("is_unreachable", false):
		engine = {}
		check_engine()
		return
	if engine.get("installed", true) == false:
		_install_engine()
		return
	is_started = true
	_save()
	state_changed.emit()


## Asks the host whether OpenCode is there; the answer arrives with state_changed.
func check_engine() -> void:
	if not engine.is_empty() or get_program_problem() != "" or not _ensure_host():
		return
	engine = {"is_asked": true}
	_client.request_engine()


func _install_engine() -> void:
	if is_installing_engine or not _ensure_host():
		return
	is_installing_engine = true
	downloaded_percent = 0
	engine_problem = ""
	_client.install_engine()
	state_changed.emit()


func _on_engine(reported: Dictionary) -> void:
	var was_installing := is_installing_engine
	is_installing_engine = false
	engine = reported
	engine_problem = String(reported.get("problem", ""))
	# The person pressed Start to get here.
	if was_installing and bool(reported.get("installed", false)):
		start()
	else:
		state_changed.emit()


func _on_engine_progress(received_bytes: int, total_bytes: int) -> void:
	downloaded_percent = int(100.0 * received_bytes / maxi(total_bytes, 1))
	state_changed.emit()


func send(text: String) -> void:
	if is_working:
		return
	_add_item({"type": "person", "text": text})
	_save()
	if not _ensure_conversation():
		_add_item({"type": "error", "text": "Wingman AI could not start the Godot Wingman program."})
		return
	_set_working(true)
	_client.send_message(CONVERSATION_ID, text)


func stop_answer() -> void:
	if _client != null and is_working:
		_client.abort_answer(CONVERSATION_ID)
		_end_turn()


## The answer to a question of OpenCode. With always, the same is not asked again.
func answer_question(index: int, allowed: bool, always: bool = false) -> void:
	var item: Dictionary = items[index]
	if item["type"] != "question" or item["answer"] != "" or _client == null:
		return
	_client.answer_permission(CONVERSATION_ID, item["request_id"], allowed, always)
	item["answer"] = "always" if allowed and always else ("yes" if allowed else "no")
	item_changed.emit(index)


func get_mode() -> String:
	return _session.get_app_mode(WingmanSession.WINGMAN_AI_APP)


## One mode for both: what OpenCode asks about and what the Godot tools may do.
func set_mode(mode: String) -> void:
	_session.set_app_mode(WingmanSession.WINGMAN_AI_APP, mode)
	_send_mode_if_changed()


func set_model(model_id: String) -> void:
	if model_id == model:
		return
	model = model_id
	# The model is chosen when a conversation starts: the next message starts it again and
	# continues the same OpenCode session.
	_stop_conversation()
	_save()
	state_changed.emit()


func get_model_name(model_id: String = model) -> String:
	for known: Dictionary in models:
		if known.get("id", "") == model_id:
			return String(known.get("name", model_id))
	return DEFAULT_MODEL_NAME if model_id == DEFAULT_MODEL else model_id.get_slice("/", model_id.get_slice_count("/") - 1)


## Asks for the models once; the answer arrives with state_changed.
func load_models() -> void:
	if is_loading_models or not models.is_empty() or get_program_problem() != "":
		return
	models_problem = ""
	if not _ensure_conversation():
		return
	is_loading_models = true
	_client.request_models(CONVERSATION_ID)
	state_changed.emit()


## Forgets what was said; the next message starts a new OpenCode session.
func new_chat() -> void:
	_stop_conversation()
	_open_code_session_id = ""
	items.clear()
	_save()
	reset.emit()


# --- The person's own key -------------------------------------------------------------

static func get_key_file_path() -> String:
	return EditorRegistryFile.get_product_home_directory().path_join(KEY_FILE_NAME)


## {"provider": id, "key": String}, empty strings when none is saved.
static func read_api_key() -> Dictionary:
	var file := ConfigFile.new()
	if file.load(get_key_file_path()) != OK:
		return {"provider": "", "key": ""}
	return {"provider": String(file.get_value("api_key", "provider", "")), "key": String(file.get_value("api_key", "key", ""))}


## An empty key removes the saved one.
func save_api_key(provider_id: String, key: String) -> Error:
	DirAccess.make_dir_recursive_absolute(EditorRegistryFile.get_product_home_directory())
	var error := OK
	if key.strip_edges().is_empty():
		DirAccess.remove_absolute(get_key_file_path())
	else:
		var file := ConfigFile.new()
		file.set_value("api_key", "provider", provider_id)
		file.set_value("api_key", "key", key.strip_edges())
		error = file.save(get_key_file_path())
	# A running AI has the old key; the model list changes with the key too.
	_stop_conversation()
	models.clear()
	state_changed.emit()
	return error


# --- The conversation -----------------------------------------------------------------

## Starts the harness host when it is not running.
func _ensure_host() -> bool:
	if _client == null:
		_client = HarnessClient.new()
		_client.event_received.connect(_on_event)
		_client.models_received.connect(_on_models)
		_client.problem_reported.connect(_on_problem)
		_client.host_ended.connect(_on_host_ended)
		_client.engine_reported.connect(_on_engine)
		_client.engine_progressed.connect(_on_engine_progress)
	if not _client.is_running():
		var program := get_program()
		if program.is_empty() or _client.start(program["command"], program["arguments"]) != OK:
			return false
		_has_conversation = false
	return true


func _ensure_conversation() -> bool:
	if not _ensure_host():
		return false
	if not _has_conversation:
		_sent_mode = get_mode()
		var settings := {"model": model, "sessionId": _open_code_session_id, "mode": _sent_mode}
		var api_key := read_api_key()
		for provider: Dictionary in KEY_PROVIDERS:
			if provider["id"] == api_key["provider"] and api_key["key"] != "":
				settings["environment"] = {provider["variable"]: api_key["key"]}
		_client.start_conversation(CONVERSATION_ID, "opencode", ProjectSettings.globalize_path("res://"), settings)
		_has_conversation = true
	return true


func _stop_conversation() -> void:
	if _client != null and _has_conversation:
		_client.stop_conversation(CONVERSATION_ID)
	_has_conversation = false
	is_loading_models = false
	if is_working:
		_end_turn()


## Ends the host program and every AI program it started.
func shut_down() -> void:
	if _client != null:
		_client.shut_down()
		_client = null
	_has_conversation = false
	is_working = false


func _send_mode_if_changed() -> void:
	if _client != null and _has_conversation and get_mode() != _sent_mode:
		_sent_mode = get_mode()
		_client.set_mode(CONVERSATION_ID, _sent_mode)
	state_changed.emit()


func _on_event(_conversation_id: String, event: Dictionary) -> void:
	match String(event.get("kind", "")):
		"session_started":
			_open_code_session_id = String(event.get("sessionId", ""))
			_save()
		"text":
			_add_text(String(event.get("partId", "")), String(event.get("text", "")))
		"tool_call":
			_add_tool_call(event)
		"permission_request":
			var tool_input: Variant = event.get("toolInput", {})
			_add_item({"type": "question", "request_id": String(event.get("requestId", "")), "tool": String(event.get("toolName", "")),
				"input": tool_input if tool_input is Dictionary else {}, "answer": ""})
		"turn_finished":
			_end_turn()
		"error":
			_add_item({"type": "error", "text": String(event.get("message", ""))})
			_end_turn()


func _add_text(part_id: String, text: String) -> void:
	for index in range(items.size() - 1, -1, -1):
		var item: Dictionary = items[index]
		if item["type"] == "person":
			break
		if item["type"] == "ai" and item["part_id"] == part_id:
			item["text"] += text
			item_changed.emit(index)
			return
	_add_item({"type": "ai", "part_id": part_id, "text": text})


func _add_tool_call(event: Dictionary) -> void:
	var call_id := String(event.get("callId", ""))
	var status := String(event.get("status", ""))
	var tool_input: Variant = event.get("input", {})
	var detail := _describe_input(tool_input if tool_input is Dictionary else {})
	for index in range(items.size() - 1, -1, -1):
		var item: Dictionary = items[index]
		if item["type"] == "tool" and item["call_id"] == call_id:
			var item_before := item.duplicate()
			item["status"] = status
			if detail != "":
				item["detail"] = detail
			# OpenCode may report the end of a call more than once.
			if status != "started" and tool_input is Dictionary and int(item.get("activity_id", -1)) == -1:
				item["activity_id"] = _find_activity_id(item["tool"], tool_input)
			if item != item_before:
				item_changed.emit(index)
			return
	_add_item({"type": "tool", "call_id": call_id, "tool": String(event.get("toolName", "")), "status": status, "detail": detail})


## The step in the session's activity list that belongs to a tool call of OpenCode, so the
## panel can show what it changed. OpenCode's own tools have none (-1). The MCP server may
## have added default values, so only the values OpenCode sent have to be the same.
func _find_activity_id(tool_name: String, tool_input: Dictionary) -> int:
	var short_name := tool_name.trim_prefix(WINGMAN_TOOL_PREFIX)
	var sent_input: Dictionary = JSON.parse_string(JSON.stringify(tool_input))
	for entry_index in range(_session.activity.size() - 1, -1, -1):
		var entry: Dictionary = _session.activity[entry_index]
		if entry["tool"] != short_name or not _session.is_wingman_ai(int(entry["connection_id"])):
			continue
		if items.any(func(item: Dictionary) -> bool: return item.get("activity_id", -1) == entry["id"]):
			continue
		var entry_input: Variant = JSON.parse_string(entry["input"])
		if entry_input is Dictionary and sent_input.keys().all(func(key: String) -> bool: return entry_input.get(key) == sent_input[key]):
			return entry["id"]
	return -1


## The one value of a tool's input that says what it was about.
static func _describe_input(tool_input: Dictionary) -> String:
	for key: String in ["name", "path", "filePath", "node_path", "command", "query", "pattern", "url"]:
		var value: Variant = tool_input.get(key)
		if value is String and value != "":
			return value.get_slice("\n", 0).left(120)
	return ""


func _on_models(_conversation_id: String, received: Array) -> void:
	models = received
	is_loading_models = false
	state_changed.emit()


func _on_problem(_conversation_id: String, message: String) -> void:
	if is_loading_models:
		is_loading_models = false
		models_problem = message
		state_changed.emit()
		return
	_add_item({"type": "error", "text": message})
	_end_turn()


func _on_host_ended() -> void:
	_has_conversation = false
	is_loading_models = false
	if is_installing_engine:
		is_installing_engine = false
		engine_problem = "The Godot Wingman program stopped during the download."
	# Not {}: the panel would ask again at once, and a program that keeps ending would be
	# started over and over. "Try again" asks again.
	engine = {"is_unreachable": true}
	if is_working:
		var error_output := _client.get_last_error_output().strip_edges()
		_add_item({"type": "error", "text": "The Godot Wingman program stopped." if error_output == "" else "The Godot Wingman program stopped:\n%s" % error_output})
		_end_turn()
	state_changed.emit()


func _set_working(working: bool) -> void:
	is_working = working
	state_changed.emit()


func _end_turn() -> void:
	# Questions and steps that were still open cannot be answered or finished any more.
	for index in items.size():
		var item: Dictionary = items[index]
		if item["type"] == "question" and item["answer"] == "":
			item["answer"] = "closed"
			item_changed.emit(index)
		elif item["type"] == "tool" and item["status"] == "started":
			item["status"] = "failed"
			item_changed.emit(index)
	_set_working(false)
	_save()


func _add_item(item: Dictionary) -> void:
	items.append(item)
	if items.size() > MAXIMUM_ITEMS:
		items.pop_front()
		reset.emit()
		return
	item_added.emit(items.size() - 1)


# --- Keeping it -----------------------------------------------------------------------

func _save() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DATA_PATH.get_base_dir()))
	var file := FileAccess.open(DATA_PATH, FileAccess.WRITE)
	if file != null:
		# Steps are numbered from 1 in every editor session: a kept number would be another step.
		var kept_items := items.map(func(item: Dictionary) -> Dictionary:
			var kept_item := item.duplicate()
			kept_item.erase("activity_id")
			return kept_item)
		file.store_string(JSON.stringify({"is_started": is_started, "model": model, "session_id": _open_code_session_id, "items": kept_items}, "\t"))


func _load() -> void:
	if not FileAccess.file_exists(DATA_PATH):
		return
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(DATA_PATH))
	if not saved is Dictionary:
		return
	is_started = bool(saved.get("is_started", false))
	model = String(saved.get("model", DEFAULT_MODEL))
	_open_code_session_id = String(saved.get("session_id", ""))
	var saved_items: Variant = saved.get("items", [])
	if saved_items is Array:
		for item: Variant in saved_items:
			if item is Dictionary and item.has("type"):
				# Nothing from an earlier editor session is still waiting or running.
				if item["type"] == "question" and String(item.get("answer", "")) == "":
					item["answer"] = "closed"
				elif item["type"] == "tool" and String(item.get("status", "")) == "started":
					item["status"] = "failed"
				items.append(item)
