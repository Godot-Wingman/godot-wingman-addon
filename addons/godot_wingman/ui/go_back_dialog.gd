@tool
extends RefCounted
## What the panel asks the person before the project goes back to an earlier state, and says
## afterwards. Used by the change lines in the chats and by the Checkpoints tab.
##
## Not ConfirmationPrompt: that one is for questions of an AI, which the Allow button on the
## panel's card answers too.

const WingmanSession := preload("../session/wingman_session.gd")

const DIALOG_WIDTH := 520
const MAXIMUM_LISTED_FILES := 12


## Asks, then puts the project back as it was before a step. Returns whether it went back.
static func go_back_to_step(session: RefCounted, activity_id: int) -> bool:
	var entry: Dictionary = session.find_entry(activity_id)
	if entry.is_empty():
		return false
	var planned_changes: Dictionary = session.preview_going_back(activity_id)
	if not await _ask_about_files(session, "Put the project back to how it was before \"%s\" by %s?" % [entry["title"], entry["client"]], planned_changes):
		return false
	return _tell_outcome(await session.go_back_to_before(activity_id))


## Asks, then puts the project back as it was at a saved checkpoint. Returns whether it went back.
static func go_back_to_checkpoint(session: RefCounted, checkpoint_id: int) -> bool:
	var checkpoint: Dictionary = session.checkpoints.find_saved(checkpoint_id)
	if checkpoint.is_empty():
		return false
	var planned_changes: Dictionary = session.checkpoints.preview_restore(checkpoint_id)
	if not await _ask_about_files(session, "Put the project back to the checkpoint \"%s\" from %s?" % [checkpoint["name"], WingmanSession.format_time(checkpoint["unix_time"])], planned_changes):
		return false
	return _tell_outcome(await session.go_back_to_checkpoint(checkpoint_id))


static func ask(title: String, text: String, yes_text: String) -> bool:
	var dialog := ConfirmationDialog.new()
	dialog.title = title
	dialog.dialog_text = text
	dialog.dialog_autowrap = true
	dialog.ok_button_text = yes_text
	dialog.min_size = Vector2i(int(DIALOG_WIDTH * EditorInterface.get_editor_scale()), 0)
	var decision := {}
	dialog.confirmed.connect(func() -> void: decision["is_yes"] = true)
	dialog.canceled.connect(func() -> void: decision["is_yes"] = false)
	var base_control := EditorInterface.get_base_control()
	base_control.add_child(dialog)
	dialog.popup_centered()
	var tree := base_control.get_tree()
	while decision.is_empty() and is_instance_valid(dialog):
		await tree.process_frame
	if is_instance_valid(dialog):
		dialog.queue_free()
	return decision.get("is_yes", false)


static func show_message(text: String) -> void:
	var dialog := AcceptDialog.new()
	dialog.title = "Godot Wingman"
	dialog.dialog_text = text
	dialog.dialog_autowrap = true
	dialog.min_size = Vector2i(int(DIALOG_WIDTH * EditorInterface.get_editor_scale()), 0)
	dialog.confirmed.connect(dialog.queue_free)
	dialog.canceled.connect(dialog.queue_free)
	EditorInterface.get_base_control().add_child(dialog)
	dialog.popup_centered()


static func _ask_about_files(session: RefCounted, question: String, planned_changes: Dictionary) -> bool:
	if planned_changes.is_empty():
		show_message("The project cannot go back to this any more: its saved files are gone.")
		return false
	var changed_paths: Array = planned_changes["changed"]
	var removed_paths: Array = planned_changes["removed"]
	if changed_paths.is_empty() and removed_paths.is_empty():
		show_message("Nothing to change: the files are already as they were then.")
		return false
	var parts := PackedStringArray([question])
	if not changed_paths.is_empty():
		parts.append("Put back:\n%s" % _list_files(changed_paths))
	if not removed_paths.is_empty():
		parts.append("Deleted, because they were made later:\n%s" % _list_files(removed_paths))
	parts.append("How the project is now is saved as a checkpoint first, so you can come back to it. Images, sounds and models stay as they are.")
	parts.append_array(session.describe_what_checkpoints_miss())
	return await ask("Go back", "\n\n".join(parts), "Go back")


static func _list_files(file_paths: Array) -> String:
	var lines := PackedStringArray()
	for file_path: String in file_paths.slice(0, MAXIMUM_LISTED_FILES):
		lines.append("  %s" % file_path)
	if file_paths.size() > MAXIMUM_LISTED_FILES:
		lines.append("  and %d more" % (file_paths.size() - MAXIMUM_LISTED_FILES))
	return "\n".join(lines)


static func _tell_outcome(outcome: Dictionary) -> bool:
	if outcome.is_empty():
		show_message("The project cannot go back to this any more: its saved files are gone.")
		return false
	if int(outcome["saved_first"]) == WingmanSession.CheckpointStore.NOT_SAVED:
		show_message("Nothing was changed: the state now could not be saved first. Is the disk full?")
		return false
	if not Array(outcome["failed"]).is_empty():
		show_message("These files could not be put back:\n%s" % _list_files(outcome["failed"]))
	return true
