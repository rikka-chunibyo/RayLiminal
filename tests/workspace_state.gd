extends SceneTree

const Main = preload("res://ui/main.tscn")
const Workspace = preload("res://spatial/spatial_workspace.gd")

var path := "user://workspace-state-%d.cfg" % Time.get_ticks_usec()


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var saved := ConfigFile.new()
	saved.set_value("workspace", "panel_count", 3)
	saved.set_value("workspace", "layout_slots", [2, 0, 4])
	for index in 3:
		saved.set_value("panels", str(index), PackedFloat32Array(Workspace.DEFAULT_LAYOUT))
		saved.set_value("sources", str(index), {"type": "app", "app": "app-%d" % index, "label": "App"})
	# Older versions could also show images. Such a window is left out, even if the file exists.
	saved.set_value("sources", "1", {"type": "image", "path": "res://assets/rayliminal.png", "label": "Gone"})
	saved.save(path)
	var main := Main.instantiate()
	main.settings_path = path
	root.add_child(main)
	await process_frame

	var kept: bool = main.workspace.layout_slots == [2, 4]

	main._toggle_zoom(0)
	var hidden: bool = not main.workspace.panels[1].visible
	main._workspace_action("select", 1)
	var shown: bool = main.workspace.panels[1].visible and main.selected == 1

	main.restoring_id = main.panel_ids[0]
	main._delete_panel(0)
	var continues: bool = main.restoring_id == -1

	var toolbar := preload("res://displays/glasses_controls.gd").new()
	toolbar.adapter = main.displays
	toolbar.camera = main.workspace.camera
	root.add_child(toolbar)
	await process_frame
	await process_frame
	var draws := [0]
	toolbar.draw.connect(func() -> void: draws[0] += 1)
	await process_frame
	var idle: bool = draws[0] == 0
	main.workspace.set_head_pose(Quaternion(Vector3.UP, 0.1))
	await process_frame
	await process_frame
	var follows: bool = draws[0] > 0

	# A damaged workspace file must not close the screens that are open.
	var profile := path + ".profile"
	main._write_layout(profile)
	var written := not FileAccess.file_exists(profile + ".tmp")
	FileAccess.open(path, FileAccess.WRITE).store_string("[workspace\npanel_count=")
	var before: Array = main.panel_ids.duplicate()
	var refused: bool = (not main._open_profile(path) and not main._open_profile(path + ".gone")
		and not before.is_empty() and main.panel_ids == before)
	main._add_panel({"type": "app", "app": "extra", "label": "App"})
	var opened: bool = (main._open_profile(profile) and main.panel_ids.size() == before.size()
		and main.restore_ids == main.panel_ids and main.workspace.layout_slots == [4])
	DirAccess.remove_absolute(ProjectSettings.globalize_path(profile))
	main.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	var paused := ConfigFile.new()
	var saved_early: bool = main.save_timer.is_stopped() and paused.load(path) == OK

	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var passed := kept and hidden and shown and continues and idle and follows and written and refused and opened and saved_early
	print("Saved positions, maximized windows and title bars: ", "passed" if passed else [kept, hidden, shown, continues, idle, follows, written, refused, opened, saved_early])
	quit(0 if passed else 1)
