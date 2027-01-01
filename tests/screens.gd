extends SceneTree

const Main = preload("res://ui/main.tscn")
const Workspace = preload("res://spatial/spatial_workspace.gd")


class Displays extends "res://displays/linux_displays.gd":
	var launched: Array = []
	var stopped: Array = []
	var failed: Array = []
	var output_active := false

	func launch_app_panel(id: int, app: String) -> void:
		launched.append([id, app])

	func is_output_active() -> bool:
		return output_active

	func has_launch_failed(id: int) -> bool:
		return id in failed

	func stop_app_panel(id: int) -> void:
		stopped.append(id)

	func remember_app(_app: String) -> void:
		launched.append("remembered")


var path := "user://screens-%d.cfg" % Time.get_ticks_usec()
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func run() -> void:
	var main := Main.instantiate()
	main.settings_path = path
	root.add_child(main)
	main.set_process(false)
	var original: Node = main.displays
	var displays := Displays.new()
	displays.managed_desktop = true
	displays.spatial_output.hide()
	displays.panel_ids = main.panel_ids
	displays.allow_tracking = Button.new()
	displays.add_child(displays.allow_tracking)
	main.displays = displays

	# Two quick clicks. The second screen waits until the first one shows a picture.
	main._launch_window(displays.SCREEN, "")
	main._launch_window(displays.SCREEN, "")
	main._restore_next_app()
	main._restore_next_app()
	var ids: Array[int] = main.panel_ids.duplicate()
	check("an explicit screen opens while the output is hidden, one at a time", displays.launched == [[ids[0], displays.SCREEN]])
	displays.captured[ids[0]] = null
	main._restore_next_app()
	check("then the next", displays.launched.size() == 2 and displays.launched[1] == [ids[1], displays.SCREEN])
	check("numbered", main._window_title(ids[0]) == "Screen 1" and main._window_title(ids[1]) == "Screen 2")
	main._delete_panel(0)
	main._launch_window(displays.SCREEN, "")
	check("a free number is used again", main._window_title(main.panel_ids[1]) == "Screen 1")
	main._launch_window(displays.DESKTOP_WINDOW, "Share desktop window")
	check("shares stay", main._window_title(main.panel_ids[2]) == "Share desktop window")

	# The system dialog is still open. Another request must not add a second window.
	main._launch_window(displays.DESKTOP_MONITOR, "Share entire monitor")
	check("one share at a time", main.panel_ids.size() == 3)
	var waiting: int = main.panel_ids[2]
	main._delete_panel(2)
	check("closing ends the waiting share", displays.stopped.back() == waiting)
	main._launch_window(displays.DESKTOP_MONITOR, "Share entire monitor")
	check("a new share after that", main.panel_ids.size() == 3 and main.panel_ids[2] != waiting)
	displays.failed.append(main.panel_ids[2])
	main._check_pending_share()
	check("a cancelled share leaves no window", main.panel_ids.size() == 2)
	main._launch_window(displays.DESKTOP_WINDOW, "Share desktop window")
	displays.captured[main.panel_ids[2]] = null
	main._launch_window(displays.DESKTOP_WINDOW, "Share desktop window")
	check("two shares with a picture", main.panel_ids.size() == 4)
	while not main.panel_ids.is_empty():
		main._delete_panel(0)

	var saved := ConfigFile.new()
	saved.set_value("workspace", "panel_count", 3)
	saved.set_value("workspace", "shapes", PackedFloat32Array([16.0 / 9.0, 9.0 / 16.0, 16.0 / 9.0]))
	for index in 3:
		saved.set_value("panels", str(index), PackedFloat32Array(Workspace.DEFAULT_LAYOUT))
	saved.set_value("sources", "0", {"type": "app", "app": "firefox.desktop", "label": "Firefox"})
	saved.set_value("sources", "1", {"type": "app", "app": "kate.desktop", "label": "Kate", "portrait": true})
	saved.set_value("sources", "2", {"type": "app", "app": displays.DESKTOP_MONITOR, "label": "Share entire monitor"})
	saved.save(path)
	main._load_layout()
	check("old workspaces load as screens", main.window_sources == [
		{"type": "app", "app": displays.SCREEN, "label": "Screen 1"},
		{"type": "app", "app": displays.SCREEN, "label": "Screen 2", "portrait": true},
		{"type": "app", "app": displays.DESKTOP_MONITOR, "label": "Share entire monitor"},
	] and main.workspace.is_portrait(1))

	displays.launched.clear()
	main._restore_next_app()
	check("saved screens wait for the output", displays.launched.is_empty())
	main._launch_window(displays.SCREEN, "")
	var requested: int = main.panel_ids[-1]
	main._restore_next_app()
	check("an explicit screen can start before saved screens", displays.launched == [[requested, displays.SCREEN]])
	displays.captured[requested] = null
	displays.output_active = true
	main._restore_next_app()
	check("saved screens start after the output returns", displays.launched.size() == 2
		and displays.launched[1] == [main.panel_ids[0], displays.SCREEN])

	main.displays = original
	displays.free()
	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	main.queue_free()
	await process_frame
	print("Screens instead of app windows: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)
