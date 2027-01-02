extends SceneTree
## Folders of a crashed run go away at the next start, but nothing that may still be in use.

const DisplayPanels = preload("res://displays/display_panels.gd")
const GONE := 4194999  # Above the highest process number that Linux gives out.


func _initialize() -> void:
	var folder := ProjectSettings.globalize_path("user://leftovers-%d" % Time.get_ticks_usec())
	var outside := folder.path_join("outside")
	var old := ["linux-%d-123" % GONE, "linux-setup-%d" % GONE, "rayliminal-linux-%d-123" % GONE,
		"windows-%d-123" % GONE]
	var kept := ["linux-%d-123" % OS.get_process_id(), "linux-%d-456" % GONE, "windows-lease-%d-123" % GONE, "workspaces", "linux-notes", "outside"]
	for name: String in old + kept:
		DirAccess.make_dir_recursive_absolute(folder.path_join(name).path_join("panel-0"))
		for file in ["status.json", ".hidden", "panel-0/frame.rgba"]:
			FileAccess.open(folder.path_join(name).path_join(file), FileAccess.WRITE).store_string("x")
	DirAccess.open(folder).create_link(outside, folder.path_join(old[0]).path_join("link"))
	var aged := (old + kept).filter(func(name: String) -> bool: return name != "linux-%d-456" % GONE).map(
		func(name: String) -> String: return folder.path_join(name))
	OS.execute("touch", ["-d", "2 days ago"] + aged)
	DisplayPanels.clear_leftovers(folder)
	var left := Array(DirAccess.get_directories_at(folder))
	left.sort()
	kept.sort()
	var passed := left == kept and FileAccess.file_exists(outside.path_join("panel-0/frame.rgba"))
	DisplayPanels._remove_folder(folder)
	passed = passed and not DirAccess.dir_exists_absolute(folder)
	print("Leftover folders: ", "passed" if passed else "failed, left %s" % [left])
	quit(0 if passed else 1)
