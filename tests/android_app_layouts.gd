extends SceneTree

const Android = preload("res://displays/android_displays.gd")
const Toolbar = preload("res://displays/glasses_controls.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")


class Bridge:
	var launched: Array = []
	var appended: Array = []
	var icon_requests: Array[String] = []

	func appIcon(app: String) -> PackedByteArray:
		icon_requests.append(app)
		if app != "test.discord":
			return PackedByteArray()
		var image := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
		image.fill(Color.MEDIUM_PURPLE)
		return image.save_png_to_buffer()

	func launchApp(id: int, app: String, width: int, height: int, _fps: int, mode: int) -> void:
		launched.append([id, app, width, height, mode])

	func isAppPanel(id: int) -> bool:
		return id == 20

	func canOpenAppOnPanel(id: int) -> bool:
		return id == 20

	func openAppOnPanel(id: int, app: String) -> void:
		appended.append([id, app])

	func canResizePanel(_id: int) -> bool:
		return false

	func status() -> PackedStringArray:
		return PackedStringArray()

	func close() -> void:
		pass


class Adapter extends Android:
	func app_entries() -> Array:
		return [{"id": "test.discord", "label": "Discord"}, {"id": "test.notes", "label": "Notes"}]

	func recent_apps() -> Array:
		return []

	func set_app_layout(app: String, mode: int) -> void:
		output_preferences.set_value("android_app_layouts", app, mode)

	func remember_app(_app: String) -> void:
		pass


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var displays := Adapter.new()
	var bridge := Bridge.new()
	displays.java = bridge
	displays.workspace = Workspace.new()
	root.add_child(displays.workspace)
	displays.panel_ids.assign([20, 21])
	displays.workspace.add_panel()
	displays.workspace.add_panel()
	var focus := [20]
	displays.panel_index = func() -> int: return focus[0]
	displays.window_title = func(_id: int) -> String: return ""
	root.add_child(displays)
	displays.set_process(false)
	var toolbar := Toolbar.new()
	toolbar.adapter = displays
	root.add_child(toolbar)
	toolbar.set_deferred("size", Vector2(1200, 700))
	toolbar.fire_action(2)
	await process_frame
	await process_frame

	var icon: Texture2D = toolbar._app_icon({"id": "test.discord"})
	var fallback: Texture2D = toolbar._app_icon({"id": "test.notes"})
	var icons_work := icon != null and icon.get_size() == Vector2(64, 64) and fallback == null \
		and bridge.icon_requests == ["test.discord", "test.notes"]
	var found := toolbar.app_option_buttons.size() == 2
	if found:
		toolbar.set_cursor(toolbar.app_option_buttons[0].get_center())
		toolbar.click(MOUSE_BUTTON_LEFT, true)
		toolbar.activate(2)
	displays.launch_app_panel(1, "test.discord")
	displays.launch_app_panel(2, "test.notes")
	var per_app := bridge.launched == [[1, "test.discord", 1080, 1920, 2], [2, "test.notes", 1920, 1080, 0]]

	toolbar.close_menu()
	toolbar.fire_action(5)
	var entry := toolbar.entries.find({"id": "open_app", "label": "Open app on this screen"})
	if entry >= 0:
		toolbar.activate(entry)
		focus[0] = 21
		toolbar.set_search("Notes")
		toolbar.activate()
	# An app that Shizuku took along can be opened again in its window. Window 20 still has its app.
	var reopens := []
	for id: int in [20, 21]:
		focus[0] = id
		toolbar.close_menu()
		toolbar.fire_action(5)
		reopens.append(toolbar.entries.any(func(tool: Dictionary) -> bool: return tool["id"] == "reopen"))
	var attached := bridge.appended == [[20, "test.notes"]]
	var ok := found and per_app and attached and icons_work and reopens == [false, true]
	print("Per-app layouts, icons, and an existing screen’s launcher: ",
		"passed" if ok else [found, per_app, attached, icons_work, reopens])
	toolbar.free()
	displays.workspace.free()
	displays.pad.hold.free()
	for part: Node in [displays.output_controls, displays.trackpad_button, displays.trackpad_page,
			displays.pad, displays.menu, displays.displays, displays.status]:
		part.free()
	displays.free()
	quit(0 if ok else 1)
