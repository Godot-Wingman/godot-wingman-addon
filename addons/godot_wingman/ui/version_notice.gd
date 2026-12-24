@tool
extends RefCounted
## What the panel says when its version and the Godot Wingman program's version differ.
##
## People get the two parts separately: the panel from the Asset Store, the program from the
## installer. Updating only one of them is normal, so the notice names the part that is behind.


## {"text", "is_program_old"}; the text is "" when nothing has to be done.
## `installed_version` is the program on this computer ("" when unknown), `running_versions`
## are the programs that AI apps have started and that are connected now.
static func describe(panel_version: String, installed_version: String, running_versions: PackedStringArray) -> Dictionary:
	var older_versions := PackedStringArray()
	var newer_versions := PackedStringArray()
	for version in running_versions:
		if version == "" or version == panel_version:
			continue
		var target := older_versions if is_older(version, panel_version) else newer_versions
		if not target.has(version):
			target.append(version)
	if installed_version != "" and is_older(installed_version, panel_version):
		return {
			"text": "This panel is version %s, but the Godot Wingman program on this computer is still %s. Update the program, then restart your AI app." % [panel_version, installed_version],
			"is_program_old": true,
		}
	var lines := PackedStringArray()
	if not older_versions.is_empty():
		lines.append("An AI app is still using the older Godot Wingman %s. Restart that app to use %s." % [", ".join(older_versions), panel_version])
	if not newer_versions.is_empty():
		lines.append("This panel is version %s, but your AI app uses the newer Godot Wingman %s. Ask your AI to \"update the Godot Wingman addon\": it also restarts Godot." % [panel_version, ", ".join(newer_versions)])
	return {"text": "\n".join(lines), "is_program_old": false}


## True when version `first` (like "0.4.6") is lower than `second`.
static func is_older(first: String, second: String) -> bool:
	var first_parts := first.split(".")
	var second_parts := second.split(".")
	for index in maxi(first_parts.size(), second_parts.size()):
		var first_number := int(first_parts[index]) if index < first_parts.size() else 0
		var second_number := int(second_parts[index]) if index < second_parts.size() else 0
		if first_number != second_number:
			return first_number < second_number
	return false
