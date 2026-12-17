@tool
extends RefCounted
## Writes a small JSON file that tells the MCP server this editor is running.
##
## The file contains the port and the secret token of the bridge, so only programs
## run by the same operating-system user can find and connect to this editor.
## On Linux and macOS the folder and the file are made readable by the owner only (the
## default permissions would let other users of the computer read the token). On Windows
## the folder under the user's own data folder is already private to the user.
## The file is deleted when the editor closes. Files left behind by a crashed editor
## are cleaned up by the MCP server, which checks whether the process still exists.

const PRODUCT_FOLDER_NAME := "godot-wingman"
## Lets tests and advanced users move the folder somewhere else.
const HOME_OVERRIDE_ENVIRONMENT_VARIABLE := "GODOT_WINGMAN_HOME"

## Unix permission bits for the owner only: 384 is octal 0600 (read, write), 448 is 0700 (also enter a folder).
const OWNER_ONLY_FILE_PERMISSIONS := 384
const OWNER_ONLY_FOLDER_PERMISSIONS := 448

var _registry_file_path: String = ""


static func get_product_home_directory() -> String:
	var override_directory := OS.get_environment(HOME_OVERRIDE_ENVIRONMENT_VARIABLE)
	if override_directory != "":
		return override_directory
	return OS.get_data_dir().path_join(PRODUCT_FOLDER_NAME)


static func get_registry_directory() -> String:
	return get_product_home_directory().path_join("editors")


func write(editor_information: Dictionary) -> Error:
	var registry_directory := get_registry_directory()
	var directory_error := DirAccess.make_dir_recursive_absolute(registry_directory)
	if directory_error != OK:
		return directory_error
	_make_private(get_product_home_directory(), OWNER_ONLY_FOLDER_PERMISSIONS)
	_make_private(registry_directory, OWNER_ONLY_FOLDER_PERMISSIONS)

	# The secret is written to a temporary file that only the owner can read, then moved to
	# its final name, so no program ever sees a half-written or world-readable registry file.
	var final_file_path := registry_directory.path_join("%d.json" % OS.get_process_id())
	var temporary_file_path := final_file_path + ".tmp"
	var registry_file := FileAccess.open(temporary_file_path, FileAccess.WRITE)
	if registry_file == null:
		return FileAccess.get_open_error()
	_make_private(temporary_file_path, OWNER_ONLY_FILE_PERMISSIONS)
	registry_file.store_string(JSON.stringify(editor_information, "  "))
	registry_file.close()
	var rename_error := DirAccess.rename_absolute(temporary_file_path, final_file_path)
	if rename_error != OK:
		DirAccess.remove_absolute(temporary_file_path)
		return rename_error
	_registry_file_path = final_file_path
	return OK


func remove() -> void:
	if _registry_file_path != "" and FileAccess.file_exists(_registry_file_path):
		DirAccess.remove_absolute(_registry_file_path)
	_registry_file_path = ""

## Limits a file or folder to its owner on Linux and macOS. Windows has no Unix permissions.
static func _make_private(path: String, permissions: int) -> void:
	if OS.get_name() == "Windows":
		return
	FileAccess.set_unix_permissions(path, permissions)
