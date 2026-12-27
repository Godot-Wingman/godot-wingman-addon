@tool
extends EditorPlugin
## Entry point of the Godot Wingman addon.
##
## When the editor loads the plugin, it:
## 1. starts capturing the editor's output (Godot 4.5+),
## 2. starts a WebSocket server on 127.0.0.1 with a random secret token,
## 3. writes a registry file so the MCP server can find this editor,
## 4. adds the "Godot Wingman" panel (permission mode, activity list, going back).
## Everything is undone when the plugin is disabled or the editor closes.
##
## The addon only lives in the editor: nothing from it runs in exported games.

const RequestDispatcher := preload("bridge/request_dispatcher.gd")
const BridgeServer := preload("bridge/bridge_server.gd")
const EditorRegistryFile := preload("bridge/editor_registry_file.gd")
const EditorContext := preload("editor_context.gd")

## Every group of request handlers. A group is a script with `register_methods(dispatcher)`.
const HANDLER_GROUP_SCRIPTS: Array[Script] = [
	preload("handlers/core_handlers.gd"),
	preload("handlers/session_handlers.gd"),
	preload("handlers/scene_handlers.gd"),
	preload("handlers/inspector_handlers.gd"),
	preload("handlers/script_handlers.gd"),
	preload("handlers/project_handlers.gd"),
	preload("handlers/signal_handlers.gd"),
	preload("handlers/resource_handlers.gd"),
	preload("handlers/filesystem_handlers.gd"),
	preload("handlers/viewport_handlers.gd"),
	preload("handlers/play_handlers.gd"),
	preload("handlers/animation_handlers.gd"),
	preload("handlers/tilemap_handlers.gd"),
	preload("handlers/ui_handlers.gd"),
	preload("handlers/spatial_handlers.gd"),
	preload("handlers/shader_handlers.gd"),
	preload("handlers/audio_handlers.gd"),
	preload("handlers/export_handlers.gd"),
]

const GameDebuggerBridge := preload("bridge/game_debugger_bridge.gd")
const ExportFilter := preload("bridge/export_filter.gd")
const WingmanSession := preload("session/wingman_session.gd")
const OpenSceneSnapshots := preload("session/open_scene_snapshots.gd")
const WingmanDock := preload("ui/wingman_dock.gd")
const TelemetryConsent := preload("ui/telemetry_consent.gd")

## Version of the messages between the server and this addon, see BRIDGE_PROTOCOL_VERSION in
## server/src/product.ts (keep them equal). Changes only when messages stop being compatible.
const BRIDGE_PROTOCOL_VERSION := 1
## Optional features of this addon that a server may rely on.
const BRIDGE_CAPABILITIES: Array[String] = ["editor_tools", "chat_messages"]

const TOKEN_BYTE_COUNT := 24
## Created in the project's .godot folder once the panel has been brought to the front.
## Godot keeps the dock layout per project, so the tab is hidden again in every new project.
const PANEL_SHOWN_MARKER_PATH := "res://.godot/godot_wingman/panel_shown"
## For tests: seconds between automatic checkpoints.
const AUTO_CHECKPOINT_ENVIRONMENT_VARIABLE := "GODOT_WINGMAN_AUTO_CHECKPOINT_SECONDS"
## The project is busy: try the automatic checkpoint again after this long.
const AUTO_CHECKPOINT_RETRY_SECONDS := 30.0
## Name of the temporary autoload that runs inside the game (runtime/game_bridge.gd).
const GAME_BRIDGE_AUTOLOAD_NAME := "GodotWingmanGameBridge"

var _addon_directory: String
var _log_capture: Object
var _handler_groups: Array[RefCounted] = []
var _bridge_server: BridgeServer
var _registry_file: EditorRegistryFile
var _game_debugger_bridge: GameDebuggerBridge
var _export_filter: ExportFilter
var _session: WingmanSession
var _dock: WingmanDock


func _enter_tree() -> void:
	_addon_directory = get_script().resource_path.get_base_dir()
	var addon_directory := _addon_directory
	_log_capture = _start_log_capture(addon_directory)
	# Left behind if the editor crashed while a game was running.
	_remove_game_bridge_autoload()

	_game_debugger_bridge = GameDebuggerBridge.new(get_tree())
	# The game reads its autoloads only when it starts, so the bridge entry can leave
	# project.godot as soon as the game is up. Otherwise an export made while the game
	# runs would list an autoload whose file the export filter leaves out.
	_game_debugger_bridge.game_ready.connect(_remove_game_bridge_autoload)
	_game_debugger_bridge.game_stopped.connect(_remove_game_bridge_autoload)
	add_debugger_plugin(_game_debugger_bridge)
	_export_filter = ExportFilter.new(addon_directory)
	add_export_plugin(_export_filter)
	# A command-line export (export_project) also loads editor plugins. It must not look
	# like a second editor to the MCP server, so only the export filter is needed then.
	if _is_command_line_export():
		return

	var context := EditorContext.new(self, _log_capture, _read_addon_version(addon_directory), addon_directory)
	context.game_bridge = _game_debugger_bridge
	_session = WingmanSession.new(get_tree(), addon_directory)
	context.session = _session
	_plan_auto_checkpoint(_get_auto_checkpoint_seconds())
	var dispatcher := RequestDispatcher.new()
	dispatcher.log_capture = _log_capture
	for handler_group_script in HANDLER_GROUP_SCRIPTS:
		var handler_group: RefCounted = handler_group_script.new(context)
		handler_group.register_methods(dispatcher)
		# A Callable does not keep its object alive, so we must hold the reference.
		_handler_groups.append(handler_group)

	var token := Crypto.new().generate_random_bytes(TOKEN_BYTE_COUNT).hex_encode()
	var editor_information := _collect_editor_information(context.addon_version)

	_bridge_server = BridgeServer.new(dispatcher, token, editor_information)
	if _bridge_server.start_listening() != OK:
		push_error("Godot Wingman could not start: this computer allows no local connections (127.0.0.1). A firewall or security program may block Godot. Allow it, then turn the plugin off and on in Project Settings > Plugins.")
		_bridge_server = null
		return
	add_child(_bridge_server)
	_bridge_server.client_count_changed.connect(_on_client_count_changed)
	_bridge_server.client_connected.connect(func(connection_id: int, ai_client: String) -> void:
		_session.add_connection(connection_id, _bridge_server.get_client_description(connection_id))
		_session.notices.add_connection(connection_id, _session.get_connection_name(connection_id, ai_client))
	)
	_bridge_server.client_disconnected.connect(func(connection_id: int) -> void:
		_session.notices.remove_connection(connection_id)
		_session.remove_connection(connection_id)
	)
	_bridge_server.take_notices = _session.take_notices
	scene_changed.connect(_on_scene_changed)
	scene_saved.connect(OpenSceneSnapshots.remember_file)
	OpenSceneSnapshots.remember_opened_files()
	if DisplayServer.get_name() != "headless":
		_dock = WingmanDock.new(_session, context.addon_version)
		# A tab next to the Inspector: the chat is tall and narrow, and the bottom panel is
		# shared with Output and Debugger.
		add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)
		# Asked once, a while after an AI first connects. "No" until the person says yes.
		if TelemetryConsent.is_question_needed():
			_bridge_server.client_connected.connect(func(_connection_id: int, _ai_client: String) -> void:
				_plan_telemetry_question(TelemetryConsent.get_delay_seconds()), CONNECT_ONE_SHOT)
		_show_panel_the_first_time.call_deferred()

	var registry_information := editor_information.duplicate()
	registry_information["port"] = _bridge_server.port
	registry_information["token"] = token
	_registry_file = EditorRegistryFile.new()
	var registry_error := _registry_file.write(registry_information)
	if registry_error != OK:
		push_error("Godot Wingman: could not write the registry file (%s)." % error_string(registry_error))

	print("Godot Wingman %s: ready for AI connections on port %d." % [context.addon_version, _bridge_server.port])


static func _get_auto_checkpoint_seconds() -> float:
	var override := OS.get_environment(AUTO_CHECKPOINT_ENVIRONMENT_VARIABLE)
	return override.to_float() if override.is_valid_float() else WingmanSession.AUTO_CHECKPOINT_SECONDS


## Saves a checkpoint every few minutes while something changes, like a game does.
func _plan_auto_checkpoint(delay_seconds: float) -> void:
	var timer := Timer.new()
	timer.one_shot = true
	timer.wait_time = maxf(delay_seconds, 0.1)
	add_child(timer)
	timer.timeout.connect(func() -> void:
		timer.queue_free()
		if _session.is_calm():
			_session.auto_save_checkpoint()
			_plan_auto_checkpoint(_get_auto_checkpoint_seconds())
		else:
			_plan_auto_checkpoint(minf(AUTO_CHECKPOINT_RETRY_SECONDS, delay_seconds)))
	timer.start()


func _plan_telemetry_question(delay_seconds: float) -> void:
	var timer := Timer.new()
	timer.one_shot = true
	timer.wait_time = maxf(delay_seconds, 0.1)
	add_child(timer)
	timer.timeout.connect(func() -> void:
		timer.queue_free()
		# Not on top of the running game or of an approval the AI waits for.
		if EditorInterface.is_playing_scene() or _session.open_approval_entry_id != -1:
			_plan_telemetry_question(30.0)
		else:
			TelemetryConsent.ask_if_needed())
	timer.start()


## Godot calls this right before the game starts (Play button or run_game). The game
## bridge is added as an autoload only for this start; it is removed again as soon as
## the game is running (or stops).
func _build() -> bool:
	if not ProjectSettings.has_setting("autoload/" + GAME_BRIDGE_AUTOLOAD_NAME):
		# Before the bridge is in project.godot: the checkpoint must not have it.
		if _session != null:
			_session.save_checkpoint_before_run()
		add_autoload_singleton(GAME_BRIDGE_AUTOLOAD_NAME, _addon_directory.path_join("runtime/game_bridge.gd"))
		# The game reads project.godot from disk when it starts, so it must be saved now.
		ProjectSettings.save()
	return true


## The right dock already holds Inspector, Signals and Groups, so a new tab is hidden behind
## the arrows of its tab bar. The first time the addon runs in a project, bring the panel to
## the front so people find it. After that the editor remembers what they chose.
func _show_panel_the_first_time() -> void:
	if _dock == null or not is_instance_valid(_dock):
		return
	var marker_path := ProjectSettings.globalize_path(PANEL_SHOWN_MARKER_PATH)
	if FileAccess.file_exists(marker_path):
		return
	var tab_page: Node = _dock
	while tab_page != null and not (tab_page.get_parent() is TabContainer):
		tab_page = tab_page.get_parent()
	if tab_page == null:
		return
	var tab_container: TabContainer = tab_page.get_parent()
	var tab_index := tab_container.get_tab_idx_from_control(tab_page as Control)
	if tab_index < 0:
		return
	tab_container.current_tab = tab_index
	DirAccess.make_dir_recursive_absolute(marker_path.get_base_dir())
	var marker_file := FileAccess.open(marker_path, FileAccess.WRITE)
	if marker_file != null:
		marker_file.store_string("The Godot Wingman panel was brought to the front once.")
		marker_file.close()


func _remove_game_bridge_autoload() -> void:
	if ProjectSettings.has_setting("autoload/" + GAME_BRIDGE_AUTOLOAD_NAME):
		remove_autoload_singleton(GAME_BRIDGE_AUTOLOAD_NAME)
		ProjectSettings.save()


func _exit_tree() -> void:
	_remove_game_bridge_autoload()
	TelemetryConsent.close_open_question(get_tree())
	if _dock != null:
		_dock.shut_down()
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null
	if _session != null:
		_session.shut_down()
	_session = null
	if _game_debugger_bridge != null:
		remove_debugger_plugin(_game_debugger_bridge)
		_game_debugger_bridge = null
	if _export_filter != null:
		remove_export_plugin(_export_filter)
		_export_filter = null
	if _registry_file != null:
		_registry_file.remove()
		_registry_file = null
	if _bridge_server != null:
		_bridge_server.queue_free()
		_bridge_server = null
	_handler_groups.clear()
	if _log_capture != null and OS.has_method("remove_logger"):
		OS.call("remove_logger", _log_capture)
	_log_capture = null


## The Logger class only exists since Godot 4.5. The capture script extends it, so we
## load that script only when the class exists; older versions simply have no logs.
func _start_log_capture(addon_directory: String) -> Object:
	if not ClassDB.class_exists("Logger") or not OS.has_method("add_logger"):
		return null
	var log_capture_script: Script = load(addon_directory.path_join("logging/log_capture.gd"))
	var log_capture: Object = log_capture_script.new()
	OS.call("add_logger", log_capture)
	return log_capture


func _is_command_line_export() -> bool:
	for argument in OS.get_cmdline_args():
		if argument in ["--export-release", "--export-debug", "--export-pack", "--export-patch"]:
			return true
	return false


func _read_addon_version(addon_directory: String) -> String:
	var plugin_config := ConfigFile.new()
	if plugin_config.load(addon_directory.path_join("plugin.cfg")) != OK:
		return "unknown"
	return String(plugin_config.get_value("plugin", "version", "unknown"))


func _collect_editor_information(addon_version: String) -> Dictionary:
	return {
		"process_id": OS.get_process_id(),
		"project_path": ProjectSettings.globalize_path("res://"),
		"project_name": String(ProjectSettings.get_setting("application/config/name", "")),
		"godot_version": Engine.get_version_info().string,
		"godot_executable": OS.get_executable_path(),
		"addon_version": addon_version,
		"bridge_protocol": BRIDGE_PROTOCOL_VERSION,
		"capabilities": BRIDGE_CAPABILITIES,
		"headless": DisplayServer.get_name() == "headless",
		"started_at_unix": int(Time.get_unix_time_from_system()),
	}


func _on_scene_changed(_scene_root: Node) -> void:
	OpenSceneSnapshots.remember_opened_files()
	if _session != null:
		_session.on_scene_changed()


func _on_client_count_changed(authenticated_client_count: int) -> void:
	if authenticated_client_count > 0:
		print("Godot Wingman: %d AI connection(s) active." % authenticated_client_count)
	else:
		print("Godot Wingman: no AI connected.")

