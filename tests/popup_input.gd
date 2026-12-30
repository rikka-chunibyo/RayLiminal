extends SceneTree

const LinuxDisplays = preload("res://displays/linux_displays.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")


class Displays extends LinuxDisplays:
	var sent: Array = []

	func output_status() -> String:
		return "App ready."

	func is_live_panel(_id: int) -> bool:
		return true

	func can_turn_window(_id: int) -> bool:
		return true

	func _command(action: String, index: int, _values: Dictionary = {}) -> bool:
		sent.append([action, index])
		return true


var failures: Array[String] = []
var displays := Displays.new()
var runtime := ProjectSettings.globalize_path("user://popup-input-%d" % Time.get_ticks_usec())


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func targets() -> Array:
	displays.spatial_input_tick = -1000
	displays._update_spatial_pointer()
	return JSON.parse_string(FileAccess.get_file_as_string(runtime.path_join("rayliminal-spatial-layout.json")))["panels"]


func click(at: Vector2) -> void:
	for down in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.pressed = down
		event.position = at
		displays.spatial_output._handle_input(event)


func put(name: String, text := "") -> void:
	var file := FileAccess.open(runtime.path_join(name), FileAccess.WRITE)
	file.store_string(text)
	file.close()


func side() -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string(runtime.path_join("input-side.json")))


func check_switch(middle: Vector2) -> void:
	var output := displays.spatial_output
	var controls := output.controls
	var layout := runtime.path_join("rayliminal-spatial-layout.json")
	put("switch-key.json", '"Meta+F9"')
	displays._poll_switch()
	await process_frame
	check("names the shortcut", controls.message.begins_with("Meta+F9 switches"))
	targets()
	put("switch-request", '"desktop"')
	displays._poll_switch()
	displays.spatial_input_tick = -1000
	displays._update_spatial_pointer()
	check("desktop has the input", output.is_input_away and side()["side"] == "desktop" and "Meta+F9" in controls.away)
	check("the pointer is released", not FileAccess.file_exists(layout) and output.visible)
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	output._handle_input(escape)
	check("the view stays open", output.visible)
	var serial: int = side()["serial"]
	click(middle)
	check("a click returns", not output.is_input_away and side()["side"] == "glasses" and side()["serial"] == serial + 1 and controls.away.is_empty())
	check("targets are back", not targets().is_empty())
	put("switch-request", '"desktop"')
	displays._poll_switch()
	put("switch-request", '"desktop"')
	displays._poll_switch()
	check("the shortcut returns too", not output.is_input_away and not FileAccess.file_exists(runtime.path_join("switch-request")))
	put("switch-request", '"desktop"')
	displays._poll_switch()
	displays._switch_input(false)
	put("switch-request", '"glasses"')
	displays._poll_switch()
	check("the first press can enter the glasses", not output.is_input_away and side()["side"] == "glasses")
	output._handle_input(escape)
	check("Escape does not close the view", output.visible)
	var close := InputEventKey.new()
	close.keycode = KEY_X
	close.meta_pressed = true
	close.shift_pressed = true
	close.pressed = true
	for own_shortcut in [false, true]:
		output.shortcut_closes = own_shortcut
		output._handle_input(close)
		check("the keys close the view only without KDE's shortcut", output.visible != own_shortcut)
	output.show()
	put("close-request")
	displays._poll_switch()
	check("KDE's shortcut closes the view", not output.visible and not FileAccess.file_exists(runtime.path_join("close-request")))
	output.show()
	displays._switch_input(true)
	output.hide()
	displays._update_spatial_pointer()
	check("closing the view ends it", not output.is_input_away and controls.away.is_empty())
	output.show()
	controls.notice_until = 0


func run() -> void:
	var previous := OS.get_environment("XDG_RUNTIME_DIR")
	DirAccess.make_dir_recursive_absolute(runtime.path_join("panel-7"))
	OS.set_environment("XDG_RUNTIME_DIR", runtime)
	var view := SubViewport.new()
	root.add_child(view)
	var workspace := Workspace.new()
	view.add_child(workspace)
	workspace.add_panel()
	root.add_child(displays)
	displays.setup(view, func() -> int: return 7, func(_id: int, _texture: Texture2D) -> void: pass, func(_id: int) -> void: pass)
	displays.workspace = workspace
	displays.panel_ids = [7]
	displays.window_title = func(_id: int) -> String: return "App"
	displays.managed_desktop = true
	displays.instance_dir = runtime
	displays.active = [7]
	displays.desktop_monitors = [7]
	var file := FileAccess.open(runtime.path_join("panel-7/monitor-name"), FileAccess.WRITE)
	file.store_string("Virtual-1")
	file.close()
	var output := displays.spatial_output
	output.source = workspace.camera
	output.size = Vector2i(1280, 720)
	output._sync_camera()
	output.show()
	var controls := output.controls
	for frame in 3:
		await process_frame
	var middle := controls.size / 2.0

	var selections: Array[int] = []
	displays.workspace_action.connect(func(action: String, index: int) -> void:
		if action == "select":
			selections.append(index)
	)
	displays._select_interacted_output({"routed": true})
	check("hover does not select a screen", selections.is_empty())
	var press := {"interacted_output": "Virtual-1", "interaction_stamp": 1}
	displays._select_interacted_output(press)
	displays._select_interacted_output(press)
	check("KWin interaction selects its screen once", selections == [0])

	check("app is a target", targets().any(func(panel: Dictionary) -> bool: return panel["output"] == "Virtual-1"))
	click(middle)
	await process_frame
	check("missing effect is explained", controls.message == LinuxDisplays.POINTER_ENABLE)
	controls.notice_until = 0
	displays.install_pointer.show()
	click(middle)
	await process_frame
	check("explained again, with the installer", controls.message == LinuxDisplays.POINTER_INSTALL)
	controls.notice_until = 0
	displays.native_pointer_active = true
	click(middle)
	await process_frame
	check("nothing to explain with the effect", controls.message != LinuxDisplays.POINTER_INSTALL)

	for close: String in ["cancel", "confirm", "hide", "free"]:
		var dialog := ConfirmationDialog.new()
		output.add_child(dialog)
		dialog.popup_centered()
		check("dialog has the pointer", targets().is_empty())
		controls.cursor = Vector2.ONE
		click(controls.buttons[1].get_center())
		check("nothing behind the dialog reacts", not controls.arranging and controls.cursor == Vector2.ONE)
		match close:
			"cancel": dialog.get_cancel_button().pressed.emit()
			"confirm": dialog.get_ok_button().pressed.emit()
			"hide": dialog.hide()
			"free": dialog.free()
		await process_frame
		check("input returns after " + close, not targets().is_empty())
		if is_instance_valid(dialog):
			dialog.free()

	await check_switch(middle)
	click(controls.buttons[1].get_center())
	check("layout mode", controls.arranging)
	click(middle)
	await process_frame
	check("layout mode is explained", controls.message.begins_with("Layout mode is on"))
	click(controls.buttons[1].get_center())

	await process_frame
	var bar: Dictionary = controls.title_bars[0]
	var names := {"close": "Remove screen", "maximize": "Maximize or restore", "follow": "Follow my head",
		"turn": "Turn to portrait", "resize": "Drag to resize"}
	for part: String in names:
		controls.set_cursor(bar["frame"] * (bar[part] as Rect2).get_center())
		check("name of " + part, controls.hint() == names[part])
	controls.set_cursor(bar["frame"] * ((bar["title"] as Rect2).position + Vector2(9, 9)))
	check("no name on the title", controls.hint().is_empty())

	displays.output_preferences.clear()
	check("no remembered display", displays.preferred_output("linux") == null)
	displays.output_preferences.set_value("linux", "target", {"index": 1})
	check("remembered display", displays.preferred_output("linux") == {"index": 1})

	OS.set_environment("XDG_RUNTIME_DIR", previous)
	for name: String in ["panel-7/monitor-name", "panel-7", "rayliminal-spatial-layout.json", "input-side.json", ""]:
		DirAccess.remove_absolute(runtime.path_join(name))
	displays.queue_free()
	view.queue_free()
	await process_frame
	print("Dialogs, notices and button names in the glasses: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)
