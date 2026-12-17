@tool
extends RefCounted
## Talks to the harness host program (godot-wingman harness-host), which runs the AI
## backends (OpenCode, Claude Code, Codex) for the person who types in the Godot Wingman panel.
##
## The host is started once, with pipes for input and output, and talks in lines of JSON
## (protocol version 1, described in server/src/harness/harness-host.ts). Godot reads a pipe
## with a blocking call, so a thread reads the lines and poll() hands them over on the main
## thread, where they become signals. Call poll() every frame (or every few frames).
##
## Closing the host's input stops every AI process it started, so shut_down() (and the editor
## closing) never leaves AI programs running.

signal host_ready(protocol: int)
## An event of one conversation, for example {"kind": "text", "text": "..."}.
signal event_received(conversation_id: String, event: Dictionary)
## The models a conversation can use: {"id", "name", "providerName", "isFree"} each.
signal models_received(conversation_id: String, models: Array)
## Whether OpenCode is on this computer: {"installed", "version", "downloadBytes", "problem"?}.
signal engine_reported(engine: Dictionary)
signal engine_progressed(received_bytes: int, total_bytes: int)
## The host did not understand a command.
signal problem_reported(conversation_id: String, message: String)
signal host_ended

const PROTOCOL_VERSION := 1
## How long shut_down() waits for the host to end by itself.
const SHUTDOWN_WAIT_MILLISECONDS := 3000

var _pipe: FileAccess
var _error_pipe: FileAccess
var _process_id := -1
var _reader_thread: Thread
var _error_reader_thread: Thread
var _mutex := Mutex.new()
## Lines the reader thread has read and poll() has not handed over yet.
var _pending_lines: PackedStringArray = []
var _has_host_ended := false
var _is_shutting_down := false
var _last_error_output := ""


func is_running() -> bool:
	return _process_id != -1 and not _has_host_ended


## The text the host printed on its error output last, for explaining why it stopped.
func get_last_error_output() -> String:
	_mutex.lock()
	var error_output := _last_error_output
	_mutex.unlock()
	return error_output


## Starts the host. executable_path is the godot-wingman program (a name on the PATH is fine).
func start(executable_path: String, arguments: PackedStringArray = ["harness-host"]) -> Error:
	if is_running():
		return OK
	var started := OS.execute_with_pipe(executable_path, arguments, false)
	if started.is_empty():
		return ERR_CANT_CREATE
	_pipe = started["stdio"]
	_error_pipe = started["stderr"]
	_process_id = int(started["pid"])
	_has_host_ended = false
	_is_shutting_down = false
	_reader_thread = Thread.new()
	_reader_thread.start(_read_lines.bind(_pipe, false))
	_error_reader_thread = Thread.new()
	_error_reader_thread.start(_read_lines.bind(_error_pipe, true))
	_send({"type": "hello"})
	return OK


## Optional settings: "model", "sessionId", "mode" ("full", "confirm" or "read-only") and
## "environment" (extra variables for the backend, for example an API key).
func start_conversation(conversation_id: String, backend: String, project_path: String, settings: Dictionary = {}) -> void:
	var command := {"type": "start", "conversationId": conversation_id, "backend": backend, "projectPath": project_path}
	for key: String in ["model", "sessionId", "mode", "environment"]:
		if settings.get(key) not in [null, "", {}]:
			command[key] = settings[key]
	_send(command)


func send_message(conversation_id: String, text: String) -> void:
	_send({"type": "send", "conversationId": conversation_id, "text": text})


## With always = true, the same thing is not asked again in this conversation.
func answer_permission(conversation_id: String, request_id: String, allowed: bool, always: bool = false) -> void:
	_send({"type": "permission", "conversationId": conversation_id, "requestId": request_id, "allowed": allowed, "always": always})


func set_mode(conversation_id: String, mode: String) -> void:
	_send({"type": "mode", "conversationId": conversation_id, "mode": mode})


## Stops the answer that is being written; the conversation stays.
func abort_answer(conversation_id: String) -> void:
	_send({"type": "abort", "conversationId": conversation_id})


## The answer arrives as models_received.
func request_models(conversation_id: String) -> void:
	_send({"type": "models", "conversationId": conversation_id})


## The answer arrives as engine_reported.
func request_engine() -> void:
	_send({"type": "engine"})


## Downloads OpenCode: engine_progressed while it runs, engine_reported at the end.
func install_engine() -> void:
	_send({"type": "install_engine"})


## Stops the AI of one conversation and forgets it.
func stop_conversation(conversation_id: String) -> void:
	_send({"type": "stop", "conversationId": conversation_id})


## Hands over what arrived since the last call. Call it every frame from the main thread.
func poll() -> void:
	_mutex.lock()
	var lines := _pending_lines.duplicate()
	_pending_lines.clear()
	var has_ended := _has_host_ended
	_mutex.unlock()
	for line in lines:
		_handle_line(line)
	if has_ended and _process_id != -1 and not _is_shutting_down:
		_process_id = -1
		host_ended.emit()


## Asks the host to stop every AI process and end, waits a moment for it, and ends it by force
## when it does not. Then the reader threads finish and the pipes close.
func shut_down() -> void:
	if _process_id == -1:
		return
	_is_shutting_down = true
	_send({"type": "shutdown"})
	var waited_milliseconds := 0
	while OS.is_process_running(_process_id) and waited_milliseconds < SHUTDOWN_WAIT_MILLISECONDS:
		OS.delay_msec(20)
		waited_milliseconds += 20
	if OS.is_process_running(_process_id):
		OS.kill(_process_id)
	_finish_threads()
	_pipe = null
	_error_pipe = null
	_process_id = -1


func _send(command: Dictionary) -> void:
	if _process_id == -1 or _pipe == null or (_has_host_ended and not _is_shutting_down):
		return
	_pipe.store_string(JSON.stringify(command) + "\n")
	_pipe.flush()


## Runs in a thread: reads lines until the host program has ended and everything it wrote is read.
## A pipe returns an empty line when nothing arrived yet, so the program itself tells when to stop.
func _read_lines(pipe: FileAccess, is_error_output: bool) -> void:
	while true:
		var line := pipe.get_line()
		if line != "":
			_mutex.lock()
			if is_error_output:
				_last_error_output = (_last_error_output + line + "\n").right(2000)
			else:
				_pending_lines.append(line)
			_mutex.unlock()
			continue
		if not OS.is_process_running(_process_id):
			break
		OS.delay_msec(10)
	if not is_error_output:
		_mutex.lock()
		_has_host_ended = true
		_mutex.unlock()


func _finish_threads() -> void:
	for thread in [_reader_thread, _error_reader_thread]:
		if thread != null and thread.is_started():
			thread.wait_to_finish()
	_reader_thread = null
	_error_reader_thread = null


func _handle_line(line: String) -> void:
	var message: Variant = JSON.parse_string(line)
	if not message is Dictionary:
		return
	match String(message.get("type", "")):
		"ready":
			host_ready.emit(int(message.get("protocol", 0)))
		"event":
			var event: Variant = message.get("event", {})
			if event is Dictionary:
				event_received.emit(String(message.get("conversationId", "")), event)
		"models":
			models_received.emit(String(message.get("conversationId", "")), Array(message.get("models", [])))
		"engine":
			engine_reported.emit(message)
		"engine_progress":
			engine_progressed.emit(int(message.get("receivedBytes", 0)), int(message.get("totalBytes", 0)))
		"problem":
			problem_reported.emit(String(message.get("conversationId", "")), String(message.get("message", "")))
