extends SceneTree

const DisplayPanels = preload("res://displays/display_panels.gd")
const Toolbar = preload("res://displays/glasses_controls.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")


class FakeDisplays extends DisplayPanels:
	var question := {}
	var answers: Array = []
	var news := ""
	var screens := false
	var launcher := false
	var on_screen: Array = []

	func pending_window_choice() -> Dictionary:
		return question

	func choose_app_window(id: int, token: String, window: String) -> void:
		answers.append([id, token, window])
		question = {}

	func output_status() -> String:
		return news

	func adds_screens() -> bool:
		return screens

	func needs_launcher(_id: int) -> bool:
		return launcher

	func open_on_screen(id: int, app: String) -> void:
		on_screen.append([id, app])

	func switch_app(id: int) -> void:
		on_screen.append(id)


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var displays := FakeDisplays.new()
	displays.workspace = Workspace.new()
	displays.panel_index = func() -> int: return -1
	displays.window_title = func(_id: int) -> String: return ""
	root.add_child(displays)
	root.add_child(displays.workspace)
	var toolbar := Toolbar.new()
	toolbar.adapter = displays
	root.add_child(toolbar)
	toolbar.set_deferred("size", Vector2(1920, 1080))

	displays.question = {"panel": 3, "token": "t", "heading": "Notice",
		"entries": [{"id": "continue", "label": "Continue", "translate": true}]}
	await process_frame
	await process_frame
	var asked: bool = toolbar.show_apps and toolbar.entries.size() == 2 and toolbar.app_rows.size() == 2
	toolbar.set_cursor(toolbar.app_rows[0].get_center())
	toolbar.click(MOUSE_BUTTON_LEFT, true)
	var answered := displays.answers == [[3, "t", "continue"]] and not toolbar.show_apps

	displays.news = "The app closed."
	await process_frame
	var readable := toolbar.message == "The app closed."

	var opened: Array = []
	displays.open_app_requested.connect(func(id: String, _label: String) -> void: opened.append(id))
	toolbar.fire_action(2)
	var launcher: bool = toolbar.show_apps and opened.is_empty()
	displays.screens = true
	toolbar.fire_action(2)
	toolbar.fire_action(2)
	var added := not toolbar.show_apps and opened == [displays.SCREEN, displays.SCREEN]

	# Without a usable launcher on the desktop, ours opens the apps on the screen.
	displays.launcher = true
	displays.panel_index = func() -> int: return 4
	toolbar.fire_action(2)
	var chooses := toolbar.show_apps and opened.size() == 3
	toolbar._open_app({"id": "kate.desktop", "label": "Kate"})
	toolbar.fire_action(5)
	var offered := toolbar.entries.slice(0, 2).map(func(entry: Dictionary) -> String: return entry["id"]) == ["open_app", "switch_app"]
	toolbar.activate(1)
	var on_screen := opened.size() == 3 and displays.on_screen == [[4, "kate.desktop"], 4]

	toolbar._open_workspace_tools(4)
	toolbar.activate(toolbar.entries.find_custom(func(entry: Dictionary) -> bool: return entry.id == "performance"))
	var toggled: bool = displays.performance_enabled and not toolbar.show_apps
	displays.panel_ids.assign([4, 9, 11])
	displays.apply_frame = func(_id: int, _texture: Texture2D, _ratio: float) -> void: pass
	var pixels := PackedByteArray([255, 255, 255, 255])
	var pixel_size := Vector2i.ONE
	displays.upload_frame(4, pixels, pixel_size)
	displays.upload_frame(4, pixels, pixel_size)
	displays.upload_frame(9, pixels, pixel_size)
	displays.upload_frame(9, PackedByteArray(), pixel_size)
	displays._sample_start_ms -= 1000
	var measured: bool = displays.sample_performance() and displays.screen_fps == {4: 2, 9: 1, 11: 0}
	displays._sample_start_ms -= 1000
	var idle: bool = displays.sample_performance() and displays.screen_fps == {4: 0, 9: 0, 11: 0}
	await process_frame
	await process_frame
	toolbar._open_workspace_tools(4)
	toolbar.activate(toolbar.entries.find_custom(func(entry: Dictionary) -> bool: return entry.id == "performance"))
	var hidden: bool = not displays.performance_enabled and displays.screen_fps.is_empty()

	toolbar._open_workspace_tools(4)
	toolbar.entries.append({"id": "capture_existing", "label": "Capture existing display"})
	toolbar.activate(toolbar.entries.size() - 1)
	var existing := toolbar.is_launching() and toolbar.launch_target == -1

	var passed := asked and answered and readable and launcher and added and chooses and offered and on_screen and toggled and measured and idle and hidden and existing
	print("Glasses toolbar questions and messages: ", "passed" if passed else [asked, answered, readable, launcher, added, chooses, offered, on_screen, toggled, measured, idle, hidden, existing])
	quit(0 if passed else 1)
