extends SceneTree

const Main = preload("res://ui/main.tscn")
const Toolbar = preload("res://displays/glasses_controls.gd")


class Displays extends "res://displays/display_panels.gd":
	var changed: Array = []

	func can_resize_window(id: int) -> bool:
		return id in panel_ids

	func resize_window(id: int, size: Vector2i) -> bool:
		changed.append([id, size])
		return true


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var main := Main.instantiate()
	main.settings_path = "user://screen-resolution-test-%d.cfg" % Time.get_ticks_usec()
	root.add_child(main)
	main.set_process(false)
	var original: Node = main.displays
	var displays := Displays.new()
	displays.panel_ids = main.panel_ids
	displays.panel_index = func() -> int: return main._panel_id(main.selected)
	displays.window_title = main._window_title
	displays.workspace = main.workspace
	displays.change_screen_resolution = main._set_screen_resolution
	main.displays = displays

	main._launch_window("first", "First")
	displays.capture_size = Vector2i(1280, 720)
	main._launch_window("second", "Second")
	var first: int = main.panel_ids[0]
	var second: int = main.panel_ids[1]
	var defaults := displays.screen_size(first) == Vector2i(1920, 1080) and displays.screen_size(second) == Vector2i(1280, 720)
	main.selected = 0
	var toolbar := Toolbar.new()
	toolbar.adapter = displays
	toolbar.fire_action(5)
	var menu := toolbar.entries.find({"id": "resolution", "label": "Screen resolution"})
	var offered := menu >= 0
	if offered:
		toolbar.activate(menu)
		main.selected = 1
		toolbar.activate(0)
	var targeted := displays.changed == [[first, Vector2i(960, 540)]]
	var independent := displays.screen_size(second) == Vector2i(1280, 720)
	var rejects_invalid: bool = not main._set_screen_resolution(second, Vector2i(17, 19))

	main._save_layout()
	var saved := ConfigFile.new()
	saved.load(main.settings_path)
	var saved_sizes: bool = saved.get_value("sources", "0", {}).get("resolution") == Vector2i(960, 540) \
		and saved.get_value("sources", "1", {}).get("resolution") == Vector2i(1280, 720)
	main._delete_panel(1)
	main._delete_panel(0)
	var cleared := displays.screen_sizes.is_empty()
	main._load_layout()
	var restored := displays.screen_size(main.panel_ids[0]) == Vector2i(960, 540) \
		and displays.screen_size(main.panel_ids[1]) == Vector2i(1280, 720)

	toolbar.free()
	main.displays = original
	displays.free()
	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(main.settings_path))
	main.queue_free()
	await process_frame
	var ok: bool = defaults and offered and targeted and independent and rejects_invalid and saved_sizes and cleared and restored
	print("Screen resolution defaults, menu target and workspace persistence: ",
		"passed" if ok else [defaults, offered, targeted, independent, rejects_invalid, saved_sizes, cleared, restored])
	quit(0 if ok else 1)
