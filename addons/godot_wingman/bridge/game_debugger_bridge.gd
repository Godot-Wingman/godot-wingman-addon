@tool
extends EditorDebuggerPlugin
## The editor's end of the connection to the running game.
##
## When a game is started from the editor, Godot connects it to the editor's debugger.
## The game bridge (runtime/game_bridge.gd) uses that connection to receive requests
## and send answers, with messages named "godot_wingman:...". This class sends the
## requests and waits for the matching answers.

signal game_stopped
## The game bridge inside the game answered: the game is running and reachable.
signal game_ready

const CAPTURE_NAME := "godot_wingman"

## The running game was started by an AI (run_game), not by the person.
var is_started_by_ai := false

var _scene_tree: SceneTree
var _active_session_id := -1
var _is_game_ready := false
var _next_request_id := 1
## Request id -> [succeeded: bool, payload], or null while the answer is awaited.
var _answers_by_request_id: Dictionary = {}


func _init(scene_tree: SceneTree) -> void:
	_scene_tree = scene_tree


func is_game_ready() -> bool:
	return _is_game_ready


func _has_capture(capture: String) -> bool:
	return capture == CAPTURE_NAME


func _capture(message: String, data: Array, session_id: int) -> bool:
	match message:
		"%s:ready" % CAPTURE_NAME:
			_active_session_id = session_id
			_is_game_ready = true
			if is_started_by_ai:
				_keep_running_after_errors(session_id)
			game_ready.emit()
			return true
		"%s:response" % CAPTURE_NAME:
			# An answer that comes after its request gave up is not wanted anymore.
			if _answers_by_request_id.has(int(data[0])):
				_answers_by_request_id[int(data[0])] = [bool(data[1]), data[2]]
			return true
	return false


func _setup_session(session_id: int) -> void:
	var session := get_session(session_id)
	session.stopped.connect(_on_session_stopped.bind(session_id))
	session.breaked.connect(_on_session_breaked.bind(session_id))


## Godot freezes a game at every script error until somebody presses Continue. In a game an
## AI plays nobody does, and every tool would wait in vain. The errors are in the game's log
## and are added to the answers (runtime/game_bridge.gd).
func _keep_running_after_errors(session_id: int) -> void:
	get_session(session_id).send_message("set_ignore_error_breaks", [true])


func _on_session_breaked(can_debug: bool, session_id: int) -> void:
	# An error cannot be debugged further. A breakpoint can: the person set it on purpose.
	if is_started_by_ai and not can_debug:
		_keep_running_after_errors(session_id)
		get_session(session_id).send_message("continue", [])


func _is_waiting_in_debugger() -> bool:
	var session := get_session(_active_session_id)
	return session != null and session.is_breaked() and (session.is_debuggable() or not is_started_by_ai)


func _on_session_stopped(session_id: int) -> void:
	if session_id != _active_session_id:
		return
	_is_game_ready = false
	_active_session_id = -1
	is_started_by_ai = false
	_answers_by_request_id.clear()
	game_stopped.emit()


## Waits until the game bridge said it is ready, or the time is up.
func wait_until_ready(timeout_seconds: float) -> bool:
	var deadline_milliseconds := Time.get_ticks_msec() + int(timeout_seconds * 1000.0)
	while not _is_game_ready and Time.get_ticks_msec() < deadline_milliseconds:
		await _scene_tree.process_frame
	return _is_game_ready


## Sends a request to the game and waits for the answer.
## Returns {"ok": true, "result": ...} or {"ok": false, "error": {...}}.
func request(method_name: String, params: Dictionary, timeout_seconds: float) -> Dictionary:
	if not _is_game_ready:
		return _failure("GAME_NOT_RUNNING", "The game is not running (or was not started from this editor).", "Start it with run_game.")
	var request_id := _next_request_id
	_next_request_id += 1
	_answers_by_request_id[request_id] = null
	get_session(_active_session_id).send_message("%s:request" % CAPTURE_NAME, [request_id, method_name, params])

	var deadline_milliseconds := Time.get_ticks_msec() + int(timeout_seconds * 1000.0)
	while _answers_by_request_id.get(request_id) == null:
		if not _is_game_ready:
			return _failure("GAME_STOPPED", "The game stopped before answering.", "It may have crashed or quit: read the game logs, or run it again.")
		if _is_waiting_in_debugger():
			_answers_by_request_id.erase(request_id)
			return _failure(
				"GAME_PAUSED_BY_DEBUGGER",
				"Godot's debugger holds the game at a script error or a breakpoint, so it cannot answer.",
				"Ask the person to look at the Debugger panel and press Continue, or start the game again with run_game (restart: true): then it goes on after script errors."
			)
		if Time.get_ticks_msec() > deadline_milliseconds:
			_answers_by_request_id.erase(request_id)
			if method_name == "play_input":
				# Nobody waits for the rest: without this the game would go on being played.
				get_session(_active_session_id).send_message("%s:request" % CAPTURE_NAME, [_next_request_id, "stop_input", {}])
				_next_request_id += 1
			return _failure("GAME_TIMEOUT", "The game did not answer '%s' within %d seconds." % [method_name, int(timeout_seconds)], "The game may be frozen in a loop, or a breakpoint stopped it.")
		await _scene_tree.process_frame

	var answer: Array = _answers_by_request_id[request_id]
	_answers_by_request_id.erase(request_id)
	if answer[0]:
		return {"ok": true, "result": answer[1]}
	return {"ok": false, "error": answer[1]}


func _failure(code: String, message: String, hint: String) -> Dictionary:
	return {"ok": false, "error": {"code": code, "message": message, "hint": hint}}
