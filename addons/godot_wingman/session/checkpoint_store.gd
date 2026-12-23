@tool
extends RefCounted
## Remembers the project's text files at certain moments, so they can be put back. Four
## kinds of checkpoints share this store:
## - step: taken before each AI change. Gone when the editor closes.
## - auto: saved every few minutes while something changes. The newest ones are kept.
## - run: saved before the game starts. The newest ones are kept.
## - manual: saved by the person or an AI, with a name. Kept until somebody deletes it.
##
## It works like a very small git: every file content is stored once, known by its
## SHA-256 hash, and a checkpoint is a list of "file path -> hash". New contents go
## into one pack file per checkpoint, because writing thousands of small files takes
## many seconds on Windows. A file is only read again when its modification time
## changed, so taking a checkpoint stays fast.
##
## Scenes open in the editor count as they are there, also when they were not saved to
## disk (open_scene_snapshots.gd).
##
## Everything lives in one folder of the project: index.json (the saved
## checkpoints), and per editor session list_*.json (file path -> hash), pack_*.bin (the
## contents) and pack_*.json (where each content is in the pack). Not in .godot, because
## people delete that folder to repair a project.
##
## Only text files are covered (scripts, scenes, resources, settings, import options).
## Images, sounds and models are not copied.

## A saved checkpoint was added, renamed or deleted by this editor.
signal saved_changed

const OpenSceneSnapshots := preload("open_scene_snapshots.gd")

const KIND_STEP := "step"
const KIND_AUTO := "auto"
const KIND_RUN := "run"
const KIND_MANUAL := "manual"

const TRACKED_EXTENSIONS: Array[String] = [
	"gd", "cs", "tscn", "tres", "gdshader", "gdshaderinc", "godot", "cfg", "json",
	"import", "gdextension", "csv", "txt", "md",
]
const MAXIMUM_FILE_SIZE_BYTES := 2 * 1024 * 1024
const MAXIMUM_STEP_CHECKPOINTS := 100
const MAXIMUM_AUTO_CHECKPOINTS := 10
## Limited on its own: many short runs must not push out the ones saved every few minutes.
const MAXIMUM_RUN_CHECKPOINTS := 10
const MAXIMUM_NAME_LENGTH := 80
## How many changed files a saved checkpoint names.
const MAXIMUM_LISTED_FILES := 50
## The hash of a file that exists but was not copied (too big, or it could not be
## read). Going back leaves such a file alone.
const NOT_COPIED := ""
## Instead of the id of a new checkpoint.
const NOT_SAVED := -1
const NOT_NEEDED := 0
## Instead of the id of a checkpoint in list_differences(): the project as it is now.
const PROJECT_NOW := -2
## Instead of a hash: the step deleted the file.
const DELETED := "deleted"
## Files are read this many at a time, so their contents do not all sit in memory.
const READ_BATCH_SIZE := 256
## Folders that are never part of a checkpoint: Godot's cache, version control and the
## checkpoints themselves.
const SKIPPED_FOLDER_NAMES: Array[String] = [".godot", ".git", ".import", ".wingman"]
## A file changed less than this long before it was hashed is hashed again next time,
## because modification times only have a resolution of one second.
const RECENT_CHANGE_SECONDS := 2
const INDEX_FORMAT := 1
## Files of other editor sessions that no checkpoint uses are left behind by a crash, or
## belong to a second editor that has this project open. Only old ones are deleted.
const LEFTOVER_SECONDS := 24 * 60 * 60
## Steps get ids from here on, so they never meet the id of a saved checkpoint.
const FIRST_STEP_ID := 1_000_000_000

## Checkpoints somebody is going back to: who (any key) -> checkpoint id. They are not
## deleted to make room for new ones.
var ids_in_use: Dictionary = {}
var _directory: String
var _addon_directory: String
## In the names of the files this editor session writes.
var _session_stamp: String
## File path -> {"modified": int, "hash": String, "hashed_at": int} from the last look.
var _known_files: Dictionary = {}
## Hash -> {"pack": String, "offset": int, "length": int}.
var _stored_contents: Dictionary = {}
var _are_saved_contents_loaded := false
var _loaded_packs: Dictionary = {}
## Checkpoint id -> {"id", "kind", "name", "made_by", "unix_time", "list", "packs",
## "changed_files", "changed_count"}. A step also has "after": what the files it changed
## were like when it ended (file path -> hash or DELETED).
var _checkpoints: Dictionary = {}
## False when index.json is there but cannot be read: then leftovers are not cleaned up.
var _is_index_readable := true
var _latest_list := ""
var _latest_file_hashes: Dictionary = {}
var _latest_packs := []
var _next_step_id := FIRST_STEP_ID
var _next_saved_id := 1
var _next_file_number := 1


func _init(directory: String, addon_directory: String) -> void:
	_directory = directory
	_addon_directory = addon_directory
	_session_stamp = "%d_%d" % [int(Time.get_unix_time_from_system() * 1000.0), OS.get_process_id()]
	_read_saved_checkpoints()
	_delete_unused_files()


## Deletes the steps of this session. The saved checkpoints stay.
func close() -> void:
	for checkpoint_id: int in _checkpoints.keys():
		if _checkpoints[checkpoint_id]["kind"] == KIND_STEP:
			_checkpoints.erase(checkpoint_id)
	_delete_unused_files()


## Records the current state before a step. Returns the checkpoint id, or -1 when it could
## not be written.
func take() -> int:
	return _add_checkpoint(KIND_STEP, "", "", _read_current_file_hashes())


## Saves a checkpoint that stays after a restart. Returns its id, or -1 when it could not
## be written.
func save(kind: String, checkpoint_name: String, made_by: String) -> int:
	return _add_checkpoint(kind, checkpoint_name, made_by, _read_current_file_hashes())


## Like save(), but returns NOT_NEEDED when nothing changed since the newest saved checkpoint.
func save_if_changed(kind: String, checkpoint_name: String, made_by: String) -> int:
	var file_hashes := _read_current_file_hashes()
	if _is_same_as_newest_saved(file_hashes):
		return NOT_NEEDED
	return _add_checkpoint(kind, checkpoint_name, made_by, file_hashes)


## Keeps the state of the step just taken as an auto checkpoint, without looking at the
## files again.
func keep_step(step_id: int, checkpoint_name: String, made_by: String) -> int:
	var file_hashes := _read_file_hashes(step_id)
	if file_hashes.is_empty():
		return NOT_SAVED
	if _is_same_as_newest_saved(file_hashes):
		return NOT_NEEDED
	return _add_checkpoint(KIND_AUTO, checkpoint_name, made_by, file_hashes)


func has_checkpoint(checkpoint_id: int) -> bool:
	return _checkpoints.has(checkpoint_id) and FileAccess.file_exists(_directory.path_join(_checkpoints[checkpoint_id]["list"]))


## The checkpoints that are not steps, newest first.
func list_saved() -> Array[Dictionary]:
	_read_saved_checkpoints()
	return _sort_saved()


func _sort_saved() -> Array[Dictionary]:
	var saved: Array[Dictionary] = []
	for checkpoint: Dictionary in _checkpoints.values():
		if checkpoint["kind"] != KIND_STEP:
			saved.append(checkpoint)
	saved.sort_custom(func(first: Dictionary, second: Dictionary) -> bool:
		return first["id"] > second["id"] if first["unix_time"] == second["unix_time"] else first["unix_time"] > second["unix_time"])
	return saved


## A saved checkpoint, or {} when there is none with this id.
func find_saved(checkpoint_id: int) -> Dictionary:
	_read_saved_checkpoints()
	var checkpoint: Dictionary = _checkpoints.get(checkpoint_id, {})
	return {} if checkpoint.is_empty() or checkpoint["kind"] == KIND_STEP else checkpoint


func rename_saved(checkpoint_id: int, new_name: String) -> bool:
	var checkpoint := find_saved(checkpoint_id)
	if checkpoint.is_empty():
		return false
	checkpoint["name"] = new_name.strip_edges().left(MAXIMUM_NAME_LENGTH)
	# A checkpoint worth a name is worth keeping.
	checkpoint["kind"] = KIND_MANUAL
	return _write_index()


func delete_saved(checkpoint_id: int) -> bool:
	if find_saved(checkpoint_id).is_empty():
		return false
	_checkpoints.erase(checkpoint_id)
	if not _write_index():
		return false
	_delete_unused_files()
	return true


## What restoring would change: {"changed": [...], "removed": [...]} (paths), or {} when the
## checkpoint cannot be read. Without its list nothing may be restored: every file would
## look like it was created afterwards.
func preview_restore(checkpoint_id: int) -> Dictionary:
	var saved_hashes := _read_file_hashes(checkpoint_id)
	return {} if saved_hashes.is_empty() else _compare(saved_hashes, _read_current_file_hashes())


## Puts every text file back as it was at the checkpoint: changed files get their old
## content, files created after it are deleted. Returns the same lists as
## preview_restore, plus "failed" for files that could not be written.
func restore(checkpoint_id: int) -> Dictionary:
	var saved_hashes := _read_file_hashes(checkpoint_id)
	var planned_changes := preview_restore(checkpoint_id)
	if planned_changes.is_empty():
		return {}
	var failed_paths: Array[String] = []
	for file_path: String in planned_changes["changed"]:
		if not _write_stored_content(String(saved_hashes[file_path]), file_path):
			failed_paths.append(file_path)
		_known_files.erase(file_path)
	for file_path: String in planned_changes["removed"]:
		if DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path)) != OK:
			failed_paths.append(file_path)
		_known_files.erase(file_path)
	planned_changes["failed"] = failed_paths
	return planned_changes


## Called when a step ended: remembers what the files it changed are like now, so that
## later changes are not mistaken for its own. Looks only at `candidate_paths`, or at the
## whole project when that is null. Returns the paths that changed.
func record_step_end(step_id: int, candidate_paths: Variant) -> Array[String]:
	var changed_paths: Array[String] = []
	var hashes_before := _read_file_hashes(step_id)
	if hashes_before.is_empty():
		return changed_paths
	var hashes_now := {}
	if candidate_paths == null:
		hashes_now = _read_current_file_hashes()
	else:
		var existing_paths: Array[String] = []
		for file_path: String in candidate_paths:
			if _is_tracked(file_path) and FileAccess.file_exists(file_path) and not existing_paths.has(file_path):
				existing_paths.append(file_path)
		hashes_now = _hash_files(existing_paths)

	var after := {}
	for file_path: String in hashes_now:
		if not hashes_before.has(file_path) or hashes_before[file_path] != hashes_now[file_path]:
			after[file_path] = hashes_now[file_path]
	for file_path: String in (hashes_before if candidate_paths == null else candidate_paths):
		if hashes_before.has(file_path) and not hashes_now.has(file_path):
			after[file_path] = DELETED
	if not after.is_empty():
		var step: Dictionary = _checkpoints[step_id]
		step["after"] = after
		step["packs"] = _merge_packs(step["packs"], _find_packs(after))
	changed_paths.assign(after.keys())
	changed_paths.sort()
	return changed_paths


## The files a step changed (see record_step_end): [{"path", "change": "added" | "changed" |
## "deleted", "before": String or null, "after": String or null, "is_too_big": bool}]. null means
## the file did not exist, or was not copied because it is too big (is_too_big).
func read_step_changes(step_id: int) -> Array[Dictionary]:
	var changes: Array[Dictionary] = []
	var hashes_before := _read_file_hashes(step_id)
	var after: Dictionary = _checkpoints.get(step_id, {}).get("after", {})
	for file_path: String in after:
		changes.append(_describe_difference(file_path, hashes_before.get(file_path, DELETED), after[file_path]))
	changes.sort_custom(func(first: Dictionary, second: Dictionary) -> bool: return first["path"] < second["path"])
	return changes


## What is different in the newer one of two checkpoints (or PROJECT_NOW), as
## read_step_changes() says it, for the first `maximum_count` files.
## Returns {"total": int, "changes": [...]}, or {} when one of them cannot be read.
func list_differences(older_id: int, newer_id: int, maximum_count: int) -> Dictionary:
	var older_hashes := _read_file_hashes(older_id)
	var newer_hashes := _read_current_file_hashes() if newer_id == PROJECT_NOW else _read_file_hashes(newer_id)
	if older_hashes.is_empty() or newer_hashes.is_empty():
		return {}
	var different_paths := []
	for file_path: String in older_hashes.merged(newer_hashes):
		if older_hashes.get(file_path, DELETED) != newer_hashes.get(file_path, DELETED):
			different_paths.append(file_path)
	different_paths.sort()
	return {
		"total": different_paths.size(),
		"changes": different_paths.slice(0, maximum_count).map(func(file_path: String) -> Dictionary:
			return _describe_difference(file_path, older_hashes.get(file_path, DELETED), newer_hashes.get(file_path, DELETED))),
	}


## The hashes may be DELETED: the file is not there.
func _describe_difference(file_path: String, hash_before: String, hash_after: String) -> Dictionary:
	return {
		"path": file_path,
		"change": "added" if hash_before == DELETED else "deleted" if hash_after == DELETED else "changed",
		"before": _read_stored_text(hash_before),
		"after": _read_stored_text(hash_after),
		"is_too_big": hash_before == NOT_COPIED or hash_after == NOT_COPIED,
	}


# --- Checkpoints ----------------------------------------------------------------------

func _add_checkpoint(kind: String, checkpoint_name: String, made_by: String, file_hashes: Dictionary) -> int:
	if not _make_directory():
		return NOT_SAVED
	if _latest_list == "" or file_hashes != _latest_file_hashes:
		var list_name := "list_%s_%d.json" % [_session_stamp, _take_file_number()]
		if not _write_text(list_name, JSON.stringify(file_hashes)):
			return NOT_SAVED
		_latest_list = list_name
		_latest_file_hashes = file_hashes
		_latest_packs = _find_packs(file_hashes)
	_read_saved_checkpoints()
	var checkpoint := {
		"id": 0,
		"kind": kind,
		"name": checkpoint_name.strip_edges().left(MAXIMUM_NAME_LENGTH),
		"made_by": made_by,
		"unix_time": Time.get_unix_time_from_system(),
		"list": _latest_list,
		"packs": _latest_packs,
		"changed_files": [],
		"changed_count": 0,
	}
	if kind != KIND_STEP:
		var previous_saved := _sort_saved()
		if not previous_saved.is_empty():
			var difference := _compare(_read_file_hashes(previous_saved[0]["id"]), file_hashes)
			var changed_files: Array = difference["changed"] + difference["removed"]
			checkpoint["changed_files"] = changed_files.slice(0, MAXIMUM_LISTED_FILES)
			checkpoint["changed_count"] = changed_files.size()
	var checkpoint_id := _next_step_id if kind == KIND_STEP else _next_saved_id
	if kind == KIND_STEP:
		_next_step_id += 1
	else:
		_next_saved_id += 1
	checkpoint["id"] = checkpoint_id
	_checkpoints[checkpoint_id] = checkpoint
	var is_any_forgotten := _forget_old_checkpoints()
	# The index first: it must never name a checkpoint whose files are gone.
	if kind != KIND_STEP and not _write_index():
		_checkpoints.erase(checkpoint_id)
		return NOT_SAVED
	if is_any_forgotten:
		_delete_unused_files()
	return checkpoint_id


## Files that are different: "changed" has another content in (or is missing from)
## `hashes_now`, "removed" is only in there.
static func _compare(saved_hashes: Dictionary, hashes_now: Dictionary) -> Dictionary:
	var changed_paths: Array[String] = []
	var removed_paths: Array[String] = []
	for file_path: String in saved_hashes:
		if saved_hashes[file_path] != NOT_COPIED and hashes_now.get(file_path, NOT_COPIED) != saved_hashes[file_path]:
			changed_paths.append(file_path)
	for file_path: String in hashes_now:
		# A new file that could not be copied stays: there would be no way to get it back.
		if not saved_hashes.has(file_path) and hashes_now[file_path] != NOT_COPIED:
			removed_paths.append(file_path)
	return {"changed": changed_paths, "removed": removed_paths}


func _is_same_as_newest_saved(file_hashes: Dictionary) -> bool:
	var saved := list_saved()
	return not saved.is_empty() and _read_file_hashes(saved[0]["id"]) == file_hashes


## Returns whether any was forgotten.
func _forget_old_checkpoints() -> bool:
	var is_any_forgotten := false
	for limited: Array in [[KIND_STEP, MAXIMUM_STEP_CHECKPOINTS], [KIND_AUTO, MAXIMUM_AUTO_CHECKPOINTS], [KIND_RUN, MAXIMUM_RUN_CHECKPOINTS]]:
		var checkpoint_ids := _checkpoints.keys().filter(func(checkpoint_id: int) -> bool:
			return _checkpoints[checkpoint_id]["kind"] == limited[0])
		checkpoint_ids.sort()
		var surplus: int = checkpoint_ids.size() - int(limited[1])
		for checkpoint_id: int in checkpoint_ids:
			if surplus <= 0:
				break
			if not ids_in_use.values().has(checkpoint_id):
				_checkpoints.erase(checkpoint_id)
				surplus -= 1
				is_any_forgotten = true
	return is_any_forgotten


# --- Files on disk --------------------------------------------------------------------

func _make_directory() -> bool:
	var absolute_path := ProjectSettings.globalize_path(_directory)
	if DirAccess.dir_exists_absolute(absolute_path):
		return true
	if DirAccess.make_dir_recursive_absolute(absolute_path) != OK:
		return false
	# Somebody deleted the folder: what was stored in it has to be stored again.
	_known_files.clear()
	_stored_contents.clear()
	_latest_list = ""
	# Keeps the checkpoints out of version control and out of Godot's file list.
	var parent_directory := _directory.get_base_dir()
	for hint: Array in [[".gitignore", "# Checkpoints of Godot Wingman, only for this computer.\n*\n"], [".gdignore", ""]]:
		var hint_file := FileAccess.open(parent_directory.path_join(hint[0]), FileAccess.WRITE)
		if hint_file != null:
			hint_file.store_string(hint[1])
	return true


func _take_file_number() -> int:
	_next_file_number += 1
	return _next_file_number - 1


func _write_text(file_name: String, text: String) -> bool:
	var file := FileAccess.open(_directory.path_join(file_name), FileAccess.WRITE)
	return file != null and file.store_string(text)


## The saved checkpoints in index.json.
func _read_index() -> Array[Dictionary]:
	var saved: Array[Dictionary] = []
	var index_path := _directory.path_join("index.json")
	if not FileAccess.file_exists(index_path):
		# Stopped between the two steps of _write_index().
		index_path = _directory.path_join("index.new.json")
	if not FileAccess.file_exists(index_path):
		return saved
	var index: Variant = JSON.parse_string(FileAccess.get_file_as_string(index_path))
	_is_index_readable = index is Dictionary and int(index.get("format", 0)) == INDEX_FORMAT and index.get("checkpoints") is Array
	if not _is_index_readable:
		return saved
	for checkpoint: Variant in index["checkpoints"]:
		if checkpoint is Dictionary and checkpoint.has_all(["id", "kind", "name", "made_by", "unix_time", "list", "packs"]):
			for number_key: String in ["id", "changed_count"]:
				checkpoint[number_key] = int(checkpoint.get(number_key, 0))
			checkpoint["changed_files"] = checkpoint.get("changed_files", [])
			saved.append(checkpoint)
	return saved


## Takes the saved checkpoints over from index.json. Read again every time, because a second
## editor with this project open saves and deletes checkpoints too.
func _read_saved_checkpoints() -> void:
	for checkpoint_id: int in _checkpoints.keys():
		if checkpoint_id < FIRST_STEP_ID:
			_checkpoints.erase(checkpoint_id)
	for saved in _read_index():
		_checkpoints[saved["id"]] = saved
		_next_saved_id = maxi(_next_saved_id, int(saved["id"]) + 1)
		for pack_name: String in saved["packs"]:
			if not _loaded_packs.has(pack_name):
				_are_saved_contents_loaded = false


## Written next to the old index first, so a crash never leaves half an index. Tells the
## panel, in saved_changed.
func _write_index() -> bool:
	if not _is_index_readable:
		var index_path := ProjectSettings.globalize_path(_directory.path_join("index.json"))
		DirAccess.rename_absolute(index_path, index_path + ".unreadable")
		_is_index_readable = true
	if not _write_text("index.new.json", JSON.stringify({"format": INDEX_FORMAT, "checkpoints": _sort_saved()}, "\t")):
		return false
	var error := DirAccess.rename_absolute(
		ProjectSettings.globalize_path(_directory.path_join("index.new.json")),
		ProjectSettings.globalize_path(_directory.path_join("index.json")))
	if error == OK:
		saved_changed.emit()
	return error == OK


## Deletes lists and packs no checkpoint uses: this session's, and old leftovers.
func _delete_unused_files() -> void:
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(_directory)):
		return
	# An index nobody can read may still name files that somebody wants to rescue.
	var may_delete_leftovers := _is_index_readable and not FileAccess.file_exists(_directory.path_join("index.json.unreadable"))
	var used_names := {}
	for checkpoint: Dictionary in _checkpoints.values():
		used_names[checkpoint["list"]] = true
		for pack_name: String in checkpoint["packs"]:
			used_names[pack_name] = true
	if not used_names.has(_latest_list):
		_latest_list = ""
	var deleted_packs := {}
	var now := Time.get_unix_time_from_system()
	for file_name in DirAccess.get_files_at(_directory):
		if not (file_name.begins_with("list_") or file_name.begins_with("pack_")):
			continue
		var used_name := file_name if file_name.begins_with("list_") else file_name.get_basename()
		if used_names.has(used_name):
			continue
		var is_own := file_name.contains(_session_stamp)
		var file_path := _directory.path_join(file_name)
		if is_own or (may_delete_leftovers and now - FileAccess.get_modified_time(file_path) > LEFTOVER_SECONDS):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(file_path))
			deleted_packs[used_name] = true
			_loaded_packs.erase(used_name)
	if deleted_packs.is_empty():
		return
	for content_hash: String in _stored_contents.keys():
		if deleted_packs.has(_stored_contents[content_hash]["pack"]):
			_stored_contents.erase(content_hash)


# --- Reading the project --------------------------------------------------------------

func _read_current_file_hashes() -> Dictionary:
	return _hash_files(_list_tracked_files("res://"))


## File path -> hash of its content now. New contents are stored.
func _hash_files(file_paths: Array[String]) -> Dictionary:
	_make_directory()
	_load_saved_contents()
	var modified_times := []
	modified_times.resize(file_paths.size())
	_run_in_parallel(file_paths.size(), func(index: int) -> void:
		modified_times[index] = int(FileAccess.get_modified_time(file_paths[index])))

	var file_hashes := {}
	var changed_indices: Array[int] = []
	for index in file_paths.size():
		var known: Dictionary = _known_files.get(file_paths[index], {})
		if (not known.is_empty() and known["modified"] == modified_times[index]
				and int(known["hashed_at"]) - int(known["modified"]) > RECENT_CHANGE_SECONDS
				and (known["hash"] == NOT_COPIED or _stored_contents.has(known["hash"]))):
			file_hashes[file_paths[index]] = known["hash"]
		else:
			changed_indices.append(index)
	var open_scenes := OpenSceneSnapshots.read_unsaved_scenes(file_paths)
	if not changed_indices.is_empty() or not open_scenes.is_empty():
		_hash_and_store(file_paths, modified_times, changed_indices, open_scenes, file_hashes)
	return file_hashes


## Reads and hashes the files (in parallel) and stores the contents not stored yet. The
## scenes that are open and unsaved replace what is on disk.
func _hash_and_store(file_paths: Array[String], modified_times: Array, indices: Array[int], open_scenes: Dictionary, file_hashes: Dictionary) -> void:
	var hashed_at := int(Time.get_unix_time_from_system())
	var pack := NewPack.new(self)
	for batch_start in range(0, indices.size(), READ_BATCH_SIZE):
		var batch := indices.slice(batch_start, batch_start + READ_BATCH_SIZE)
		var read_files := []
		read_files.resize(batch.size())
		_run_in_parallel(batch.size(), func(position: int) -> void:
			read_files[position] = _read_and_hash(file_paths[batch[position]]))
		for position in batch.size():
			var file_path := file_paths[batch[position]]
			var content_hash := pack.add(read_files[position]["hash"], read_files[position]["content"])
			file_hashes[file_path] = content_hash
			_known_files[file_path] = {
				"modified": modified_times[batch[position]],
				"hash": content_hash,
				# A file that could not be read is tried again next time.
				"hashed_at": hashed_at if read_files[position]["readable"] else 0,
			}
	for scene_path: String in open_scenes:
		var content: PackedByteArray = open_scenes[scene_path]
		file_hashes[scene_path] = pack.add(_hash_content(content), content) if content.size() <= MAXIMUM_FILE_SIZE_BYTES else NOT_COPIED
	pack.close()


## A pack that is only created when there is a new content to store.
class NewPack:
	var _store: RefCounted
	var _name := ""
	var _file: FileAccess
	var _positions := {}

	func _init(store: RefCounted) -> void:
		_store = store

	## Returns the hash, or NOT_COPIED when the content could not be stored.
	func add(content_hash: String, content: PackedByteArray) -> String:
		if content_hash == NOT_COPIED or _store._stored_contents.has(content_hash):
			return content_hash
		if _file == null:
			if not _store._make_directory():
				return NOT_COPIED
			_name = "pack_%s_%d" % [_store._session_stamp, _store._take_file_number()]
			_file = FileAccess.open(_store._directory.path_join(_name + ".bin"), FileAccess.WRITE)
			if _file == null:
				return NOT_COPIED
		var offset := _file.get_position()
		if not content.is_empty() and not _file.store_buffer(content):
			return NOT_COPIED
		_store._stored_contents[content_hash] = {"pack": _name, "offset": offset, "length": content.size()}
		_positions[content_hash] = [offset, content.size()]
		return content_hash

	func close() -> void:
		if _file != null:
			_file.close()
			_store._write_text(_name + ".json", JSON.stringify(_positions))


## Runs on a worker thread: {"hash": String, "content": PackedByteArray, "readable": bool}.
static func _read_and_hash(file_path: String) -> Dictionary:
	var file := FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		return {"hash": NOT_COPIED, "content": PackedByteArray(), "readable": false}
	if file.get_length() > MAXIMUM_FILE_SIZE_BYTES:
		return {"hash": NOT_COPIED, "content": PackedByteArray(), "readable": true}
	var content := file.get_buffer(file.get_length())
	return {"hash": _hash_content(content), "content": content, "readable": true}


static func _hash_content(content: PackedByteArray) -> String:
	var hashing_context := HashingContext.new()
	hashing_context.start(HashingContext.HASH_SHA256)
	if not content.is_empty():
		hashing_context.update(content)
	return hashing_context.finish().hex_encode()


static func _run_in_parallel(element_count: int, task: Callable) -> void:
	if element_count == 0:
		return
	var group_id := WorkerThreadPool.add_group_task(task, element_count, -1, true, "Godot Wingman checkpoint")
	WorkerThreadPool.wait_for_group_task_completion(group_id)


func _list_tracked_files(folder_path: String) -> Array[String]:
	var file_paths: Array[String] = []
	var folder := DirAccess.open(folder_path)
	if folder == null:
		return file_paths
	folder.include_hidden = false
	for file_name in folder.get_files():
		if TRACKED_EXTENSIONS.has(file_name.get_extension().to_lower()):
			file_paths.append(folder_path.path_join(file_name))
	for subfolder_name in folder.get_directories():
		var subfolder_path := folder_path.path_join(subfolder_name)
		if SKIPPED_FOLDER_NAMES.has(subfolder_name) or subfolder_path == _addon_directory:
			continue
		file_paths.append_array(_list_tracked_files(subfolder_path))
	return file_paths


## Whether _list_tracked_files would list this file.
func _is_tracked(file_path: String) -> bool:
	if not TRACKED_EXTENSIONS.has(file_path.get_extension().to_lower()) or file_path.begins_with(_addon_directory + "/"):
		return false
	for folder_name in file_path.trim_prefix("res://").get_base_dir().split("/", false):
		if SKIPPED_FOLDER_NAMES.has(folder_name):
			return false
	return true


# --- Stored contents ------------------------------------------------------------------

## File path -> hash at a checkpoint.
func _read_file_hashes(checkpoint_id: int) -> Dictionary:
	var list_name := String(_checkpoints.get(checkpoint_id, {}).get("list", ""))
	if list_name == "":
		return {}
	if list_name == _latest_list:
		return _latest_file_hashes
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(_directory.path_join(list_name)))
	return parsed if parsed is Dictionary else {}


## The names of the packs with these contents.
func _find_packs(file_hashes: Dictionary) -> Array:
	var pack_names := {}
	for content_hash: String in file_hashes.values():
		if _stored_contents.has(content_hash):
			pack_names[_stored_contents[content_hash]["pack"]] = true
	return pack_names.keys()


static func _merge_packs(first: Array, second: Array) -> Array:
	var merged := first.duplicate()
	for pack_name: String in second:
		if not merged.has(pack_name):
			merged.append(pack_name)
	return merged


## Where the contents of the checkpoints from earlier sessions are.
func _load_saved_contents() -> void:
	if _are_saved_contents_loaded:
		return
	_are_saved_contents_loaded = true
	var pack_names := []
	for checkpoint in _sort_saved():
		pack_names = _merge_packs(pack_names, checkpoint["packs"])
	for pack_name: String in pack_names:
		if _loaded_packs.has(pack_name) or pack_name.contains(_session_stamp):
			_loaded_packs[pack_name] = true
			continue
		_loaded_packs[pack_name] = true
		var positions: Variant = JSON.parse_string(FileAccess.get_file_as_string(_directory.path_join(pack_name + ".json")))
		if not positions is Dictionary or not FileAccess.file_exists(_directory.path_join(pack_name + ".bin")):
			continue
		for content_hash: String in positions:
			if not _stored_contents.has(content_hash):
				_stored_contents[content_hash] = {"pack": pack_name, "offset": int(positions[content_hash][0]), "length": int(positions[content_hash][1])}


## The stored content with this hash, or null when it cannot be read back.
func _read_stored_content(content_hash: String) -> Variant:
	_load_saved_contents()
	if not _stored_contents.has(content_hash):
		return null
	var stored: Dictionary = _stored_contents[content_hash]
	var pack := FileAccess.open(_directory.path_join(stored["pack"] + ".bin"), FileAccess.READ)
	if pack == null:
		return null
	pack.seek(stored["offset"])
	var content := pack.get_buffer(stored["length"])
	return content if content.size() == int(stored["length"]) else null


func _read_stored_text(content_hash: String) -> Variant:
	var content: Variant = _read_stored_content(content_hash)
	return (content as PackedByteArray).get_string_from_utf8() if content is PackedByteArray else null


func _write_stored_content(content_hash: String, file_path: String) -> bool:
	var content: Variant = _read_stored_content(content_hash)
	if not content is PackedByteArray:
		return false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(file_path.get_base_dir()))
	var target_file := FileAccess.open(file_path, FileAccess.WRITE)
	if target_file == null:
		return false
	var bytes: PackedByteArray = content
	var is_written := bytes.is_empty() or target_file.store_buffer(bytes)
	target_file.close()
	return is_written
