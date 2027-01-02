extends SceneTree

const DisplayPanels = preload("res://displays/display_panels.gd")
const Toolbar = preload("res://displays/glasses_controls.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")
const Main = preload("res://ui/main.tscn")


class FakeDisplays extends DisplayPanels:
	static var readings := 0
	var received: Array = []

	func is_live_panel(_id: int) -> bool:
		return true

	func send_key(event: InputEventKey, _from_output := false) -> bool:
		received.append(event.keycode)
		return true

	func output_pointer(hit: Vector3, button: int, pressed: bool) -> void:
		if button != 0 and hit.z >= 0:
			received.append([button, pressed])

	func scroll_output(_hit: Vector3, steps: int) -> void:
		received.append(steps)

	static func battery_percent(_folder := "") -> int:
		readings += 1
		return 80


var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func press(toolbar: Toolbar, key: Key, echo := false) -> bool:
	var event := InputEventKey.new()
	event.keycode = key
	event.pressed = true
	event.echo = echo
	return toolbar.handle_event(event)


func click(toolbar: Toolbar, button := MOUSE_BUTTON_LEFT) -> void:
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = button
		event.pressed = pressed
		event.position = toolbar.size * Vector2(0.5, 0.4)
		toolbar.handle_event(event)


func frames() -> void:
	await process_frame
	await process_frame


func run() -> void:
	check_shortcuts()
	check_battery()
	await check_input()
	await check_app()
	print("Hidden view, its shortcut, and the clock: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)


func check_shortcuts() -> void:
	var saved := ConfigFile.new()
	check("default key", DisplayPanels.saved_shortcuts(saved) == DisplayPanels.DEFAULT_SHORTCUTS)
	# Saved before there was a key for hiding.
	saved.set_value("shortcuts", "maximize", KEY_F9)
	saved.set_value("shortcuts", "layout", KEY_F10)
	var loaded := DisplayPanels.saved_shortcuts(saved)
	check("older keys stay", loaded["maximize"] == KEY_F9 and loaded["layout"] == KEY_F10 and loaded["recenter"] == KEY_F3)
	check("the new action gets a free key", loaded["hide"] == KEY_F11)
	saved.set_value("shortcuts", "hide", KEY_F7)
	saved.set_value("shortcuts", "open", "damaged")
	loaded = DisplayPanels.saved_shortcuts(saved)
	check("chosen and damaged keys", loaded["hide"] == KEY_F7 and loaded["open"] == KEY_F8 and loaded["maximize"] == KEY_F9)


func check_battery() -> void:
	var folder := ProjectSettings.globalize_path("user://supplies-%d" % Time.get_ticks_usec())
	check("no folder", DisplayPanels.battery_percent(folder) == -1)
	var supplies := {"AC": {"type": "Mains"}, "BAT1": {"type": "Battery", "capacity": "64"},
		"A-mouse": {"type": "Battery", "scope": "Device", "capacity": "5"}}
	for name: String in supplies:
		DirAccess.make_dir_recursive_absolute(folder.path_join(name))
		for field: String in supplies[name]:
			FileAccess.open(folder.path_join(name).path_join(field), FileAccess.WRITE).store_string(supplies[name][field] + "\n")
	check("the battery of the computer", DisplayPanels.battery_percent(folder) == 64)
	DisplayPanels._remove_folder(folder)


func check_input() -> void:
	var displays := FakeDisplays.new()
	var space := Workspace.new()
	displays.workspace = space
	displays.panel_ids.assign([7])
	displays.panel_index = func() -> int: return 7
	displays.window_title = func(_id: int) -> String: return "App"
	var actions: Array = []
	displays.workspace_action.connect(func(action: String, _index: int) -> void:
		actions.append(action)
		if action == "hide":
			displays.set_view_hidden(not displays.view_hidden)
			space.panels[0].visible = not displays.view_hidden
	)
	root.add_child(displays)
	root.add_child(space)
	space.add_panel()
	var toolbar := Toolbar.new()
	toolbar.adapter = displays
	toolbar.camera = space.camera
	root.add_child(toolbar)
	toolbar.set_deferred("size", root.get_visible_rect().size)
	await frames()
	click(toolbar)
	press(toolbar, KEY_A)
	check("the app gets input at first", displays.received == [[1, true], [1, false], KEY_A] and not toolbar.buttons.is_empty())

	displays.received.clear()
	actions.clear()
	# The key can arrive while a button is down in an app.
	toolbar.click(MOUSE_BUTTON_LEFT, true)
	press(toolbar, KEY_F9)
	await frames()
	check("a button that was down is released", displays.view_hidden and displays.received == [[1, true], [1, false]])
	check("nothing is drawn", toolbar.buttons.is_empty() and toolbar.title_bars.is_empty())
	displays.received.clear()
	actions.clear()
	for key: Key in [KEY_A, KEY_ENTER, KEY_F2, KEY_F4, KEY_F8]:
		check("keys end here", press(toolbar, key))
	press(toolbar, KEY_F9, true)
	click(toolbar, MOUSE_BUTTON_WHEEL_DOWN)
	check("keys and the wheel do nothing", displays.view_hidden and displays.received.is_empty() and actions.is_empty() and not toolbar.show_apps and not toolbar.arranging)
	click(toolbar)
	check("a click only brings it back", not displays.view_hidden and displays.received.is_empty() and actions == ["hide"])
	await frames()
	check("drawn again", not toolbar.buttons.is_empty() and not toolbar.title_bars.is_empty())
	click(toolbar)
	check("the next click works", displays.received.size() == 2)

	var returns := {
		"the key": press.bind(toolbar, KEY_F9), "escape": press.bind(toolbar, KEY_ESCAPE),
		"a right click": click.bind(toolbar, MOUSE_BUTTON_RIGHT),
		"a button on the phone": toolbar.fire_action.bind(Toolbar.Action.TOOLS),
		"keyboard and mouse coming back": toolbar.set_away.bind(""),
	}
	for name: String in returns:
		displays.received.clear()
		press(toolbar, KEY_F9)
		check("hidden before " + name, displays.view_hidden)
		returns[name].call()
		check("back with " + name, not displays.view_hidden and displays.received.is_empty() and not toolbar.show_apps)
	press(toolbar, KEY_F9)
	toolbar.set_away("Keyboard and mouse are on the desktop.")
	check("leaving for the desktop keeps it hidden", displays.view_hidden)
	press(toolbar, KEY_F9)

	toolbar._open_window_tools(7)
	var offered: int = toolbar.entries.find_custom(func(entry: Dictionary) -> bool: return entry.id == "hide")
	check("the menu names the key", offered >= 0 and toolbar.entries[offered]["label"].ends_with("(F9)"))
	toolbar.activate(offered)
	check("the menu hides", displays.view_hidden and not toolbar.show_apps)
	press(toolbar, KEY_F9)
	toolbar._open_window_tools(7)
	press(toolbar, KEY_F9)
	press(toolbar, KEY_F9)
	check("an open menu comes back", toolbar.show_apps and toolbar.showing_tools)
	toolbar.close_menu()
	toolbar.arranging = true
	var layout := space.layouts[0].duplicate()
	press(toolbar, KEY_F9)
	click(toolbar, MOUSE_BUTTON_WHEEL_DOWN)
	press(toolbar, KEY_F9)
	check("the wheel does not resize what is hidden", toolbar.arranging and space.layouts[0] == layout)
	toolbar.arranging = false
	toolbar.vr_controls = true
	toolbar._open_window_tools(7)
	check("not offered in VR", toolbar.entries.all(func(entry: Dictionary) -> bool: return entry.id != "hide"))
	toolbar.close_menu()
	toolbar.vr_controls = false

	check("no clock at first", FakeDisplays.readings == 0)
	toolbar._open_workspace_tools(7)
	toolbar.activate(toolbar.entries.find_custom(func(entry: Dictionary) -> bool: return entry.id == "clock"))
	await frames()
	await frames()
	check("the battery is asked once a minute", displays.clock_enabled and FakeDisplays.readings == 1 and toolbar.battery == 80)
	toolbar.clock_minute -= 1
	await frames()
	check("and again in the next one", FakeDisplays.readings == 2)
	var later := DisplayPanels.new()
	later.setup(null, Callable(), Callable(), Callable())
	check("the clock is remembered", later.clock_enabled)
	later.free()


func check_app() -> void:
	var path := "user://workspace-hidden-%d.cfg" % Time.get_ticks_usec()
	var main: Control = Main.instantiate()
	main.settings_path = path
	root.add_child(main)
	main.set_process(false)
	var space: Workspace = main.workspace
	var output: Window = main.displays.workspace_window()
	var visible := func() -> Array: return space.panels.map(func(panel: Node3D) -> bool: return panel.visible)
	for index in 3:
		main._add_panel({"type": "app", "app": "app-%d" % index, "label": "App"})
	main.restore_ids.clear()

	var background: Environment = space.camera.environment
	check("black background", background.background_mode == Environment.BG_COLOR and background.background_color == Color.BLACK)
	Workspace.copy_view(space.camera, output.output_camera)
	check("black in the glasses too", output.output_camera.environment == background)

	main._workspace_action("hide", -1)
	check("only while the view is open", not main.displays.view_hidden and visible.call() == [true, true, true])
	output.show()
	main.selected = 1
	main._workspace_action("follow", 2)
	main._workspace_action("maximize", 1)
	main._workspace_action("hide", -1)
	check("all windows are gone", main.displays.view_hidden and visible.call() == [false, false, false])
	# Plasma reports the active screen, and global shortcuts still arrive.
	for action: String in ["select", "maximize", "follow"]:
		main._workspace_action(action, 0)
	main._save_layout()
	var saved := ConfigFile.new()
	saved.load(path)
	check("the layout is saved as usual", saved.get_value("panels", "1") == PackedFloat32Array(Workspace.DEFAULT_LAYOUT))
	main._process(0.0)
	main._workspace_action("hide", -1)
	check("everything is as before", visible.call() == [false, true, false] and main.selected == 1
		and main.zoomed_id == main.panel_ids[1] and space.followed() == 2)

	main._workspace_action("hide", -1)
	main._delete_panel(0)
	check("a window that ends does not bring it back", main.displays.view_hidden and visible.call() == [false, false])
	main._add_panel({"type": "app", "app": "new", "label": "App"})
	check("a new window does", not main.displays.view_hidden and visible.call() == [true, true, true])
	main._workspace_action("hide", -1)
	output.hide()
	main._process(0.0)
	check("closing the view ends it", not main.displays.view_hidden and visible.call() == [true, true, true])
	output.show()
	main._workspace_action("hide", -1)
	main._vr_changed(true, "")
	check("VR ends it", not main.displays.view_hidden)
	main.vr.active = true
	main._workspace_action("hide", -1)
	check("VR has nothing to hide", not main.displays.view_hidden)
	main.vr.active = false
	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
