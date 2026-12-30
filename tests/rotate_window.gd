extends SceneTree

const Main = preload("res://ui/main.tscn")
const Workspace = preload("res://spatial/spatial_workspace.gd")
const Toolbar = preload("res://displays/glasses_controls.gd")


class Displays extends "res://displays/linux_displays.gd":
	var turned: Array = []
	var turn_ready := false

	func turn_window(id: int, portrait: bool) -> void:
		turned.append([id, portrait])

	func launch_app_panel(_id: int, _app: String) -> void:
		pass

	func is_output_active() -> bool:
		return true

	func can_turn_window(id: int) -> bool:
		return turn_ready and id == panel_ids[0]


var path := "user://rotate-window-%d.cfg" % Time.get_ticks_usec()
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func run() -> void:
	await check_app()
	print("Turned windows: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)


func check_app() -> void:
	var saved := ConfigFile.new()
	saved.set_value("workspace", "panel_count", 2)
	for index in 2:
		saved.set_value("panels", str(index), PackedFloat32Array(Workspace.DEFAULT_LAYOUT))
		saved.set_value("sources", str(index), {"type": "app", "app": "app-%d" % index, "label": "App", "portrait": index == 1})
	saved.set_value("workspace", "shapes", PackedFloat32Array([16.0 / 9.0, 9.0 / 16.0]))
	saved.save(path)
	var main := Main.instantiate()
	main.settings_path = path
	root.add_child(main)
	main.set_process(false)
	var space: Workspace = main.workspace
	check("restored", not space.is_portrait(0) and space.is_portrait(1))
	var displays := Displays.new()
	displays.workspace = space
	displays.panel_ids = main.panel_ids
	displays.panel_index = func() -> int: return main.panel_ids[0]
	displays.window_title = func(_id: int) -> String: return "App"
	displays.workspace_action.connect(main._workspace_action)
	var original: Node = main.displays
	main.displays = displays
	var toolbar := Toolbar.new()
	toolbar.adapter = displays
	toolbar.camera = space.camera
	main.scene.add_child(toolbar)
	await process_frame
	await process_frame
	check("hidden until display is ready", toolbar.title_bars.all(func(entry: Dictionary) -> bool:
		return not entry["turn"].has_area()))
	displays.turn_ready = true
	await process_frame
	await process_frame
	var bar: Dictionary = toolbar.title_bars.filter(func(entry: Dictionary) -> bool: return entry["index"] == 0)[0]
	check("only where it works", bar["turn"].has_area() and toolbar.title_bars.all(func(entry: Dictionary) -> bool:
		return entry["index"] == 0 or not entry["turn"].has_area()))
	toolbar.set_cursor(bar["frame"] * (bar["turn"] as Rect2).get_center())
	toolbar.click(MOUSE_BUTTON_LEFT, true)
	check("asks for portrait", displays.turned == [[main.panel_ids[0], true]] and not space.is_portrait(0))
	main._toggle_zoom(0)
	main.source_names[0] = "Live display"
	main._show_platform_frame(main.panel_ids[0], ImageTexture.create_from_image(Image.create_empty(9, 16, false, Image.FORMAT_RGBA8)))
	main._restore_zoom()
	check("turns with its picture", space.is_portrait(0))
	toolbar.fire_action(5)
	check("offered in window tools", {"id": "turn", "label": "Turn to landscape"} in toolbar.entries)
	main._save_layout()
	saved.load(path)
	check("saved", saved.get_value("sources", "0")["portrait"] == true)
	main._workspace_action("turn", 0)
	check("asks for landscape", displays.turned[-1] == [main.panel_ids[0], false])
	displays.turned.clear()
	main.restore_ids.assign(main.panel_ids)
	main._restore_next_app()
	main.restoring_id = -1
	main._restore_next_app()
	check("turned again after a restart", displays.turned == [[main.panel_ids[1], true]])
	toolbar.free()
	main.displays = original
	displays.free()
	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	main.queue_free()
	await process_frame
