extends "res://displays/display_panels.gd"

const HUD = preload("res://displays/glasses_controls.gd")
const Trackpad = preload("res://displays/phone_trackpad.gd")

const STANDARD_LAYOUT := 0
const RESIZABLE_LAYOUT := 1
const COMPACT_LAYOUT := 2

# KeyEvent codes shared by the phone controls and Android's external display window.
const ANDROID_KEYS := {KEY_ESCAPE: 111, KEY_BACKSPACE: 67, KEY_TAB: 61, KEY_ENTER: 66,
	KEY_KP_ENTER: 160, KEY_DELETE: 112, KEY_INSERT: 124, KEY_LEFT: 21, KEY_RIGHT: 22, KEY_UP: 19,
	KEY_DOWN: 20, KEY_PAGEUP: 92, KEY_PAGEDOWN: 93, KEY_HOME: 122, KEY_END: 123, KEY_SPACE: 62,
	KEY_COMMA: 55, KEY_PERIOD: 56, KEY_MINUS: 69, KEY_EQUAL: 70, KEY_BRACKETLEFT: 71,
	KEY_BRACKETRIGHT: 72, KEY_BACKSLASH: 73, KEY_SEMICOLON: 74, KEY_APOSTROPHE: 75,
	KEY_SLASH: 76, KEY_QUOTELEFT: 68}

var output_controls := HUD.new()
var trackpad_button := Button.new()
var close_window_button: Button
var trackpad_page := PanelContainer.new()
var trackpad_landscape := false
var previous_orientation := DisplayServer.SCREEN_SENSOR
var previous_window_mode := Window.MODE_WINDOWED
var previous_back_behavior := true
var pad := Trackpad.new()
var output_was_active := false
var next_output_poll := 0
var favorites: Array = []

var java: Variant
var menu := AcceptDialog.new()
var displays := OptionButton.new()
var status := Label.new()
var typing: LineEdit
var native_key := 0


func setup(view: SubViewport, selected: Callable, apply: Callable, restore: Callable) -> void:
	super.setup(view, selected, apply, restore)
	var preferences := ConfigFile.new()
	if preferences.load("user://android-favorites.cfg") != OK:
		# Migrate favorites saved by the earlier Android launcher build.
		preferences.load("user://launcher.cfg")
	var saved: Variant = preferences.get_value("start", "favorites", PackedStringArray())
	if saved is PackedStringArray:
		favorites.assign(saved)
	if Engine.has_singleton("AndroidRuntime"):
		var runtime: Variant = Engine.get_singleton("AndroidRuntime")
		var bridge_class := JavaClassWrapper.wrap("io.github.rikkachunibyo.rayliminal.DisplayBridge")
		if bridge_class:
			java = bridge_class.DisplayBridge(runtime.getActivity())
	menu.title = "Android displays"
	menu.ok_button_text = "Done"
	menu.exclusive = true
	add_child(menu)
	var contents := VBoxContainer.new()
	contents.custom_minimum_size.x = 440
	contents.add_theme_constant_override("separation", 10)
	menu.add_child(contents)
	var external := HBoxContainer.new()
	contents.add_child(external)
	displays.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	external.add_child(displays)
	_button(external, "Refresh", _refresh)
	_button(contents, "Present on selected display", _present)
	_button(contents, "Stop external output", _stop_output)
	_button(contents, "Connect Shizuku", func() -> void: java.connectShizuku())
	add_button(contents, "Inspect app frame", _inspect_app_frame, java != null)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	contents.add_child(status)
	if java == null:
		displays.add_item("Native Android bridge unavailable", -1)
		status.text = "This build does not include the Android display bridge."
	output_controls.adapter = self
	output_controls.camera = preview.get_camera_3d()
	preview.add_child(output_controls)
	output_controls.hide()
	_setup_trackpad()
	set_process(java != null)


func _inspect_app_frame() -> void:
	if java != null:
		java.inspectPanelFrame(panel_index.call(), tr("App frame at 1:1"))


func _setup_trackpad() -> void:
	trackpad_button.text = "Trackpad"
	trackpad_button.hide()
	trackpad_button.pressed.connect(_open_trackpad)
	get_window().go_back_requested.connect(_close_trackpad, CONNECT_DEFERRED)
	var root := preview.get_parent() as Control
	root.add_child(trackpad_page)
	trackpad_page.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	trackpad_page.z_index = 10
	trackpad_page.hide()
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	trackpad_page.add_child(margin)
	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", 8)
	margin.add_child(stack)
	var header := HBoxContainer.new()
	stack.add_child(header)
	var heading := Label.new()
	heading.text = "Trackpad"
	heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(heading)
	_button(header, "Rotate", _rotate_trackpad)
	_button(header, "Done", _close_trackpad)
	pad.controls = output_controls
	pad.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stack.add_child(pad)
	var caption := Label.new()
	caption.text = "Swipe to move · Tap to click · Hold to drag"
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	pad.add_child(caption)
	var tools := HFlowContainer.new()
	stack.add_child(tools)
	_button(tools, "App", func() -> void: output_controls.fire_action(0))
	_button(tools, "Layout", func() -> void: output_controls.fire_action(1))
	_button(tools, "Open app", func() -> void: output_controls.fire_action(2))
	close_window_button = add_button(tools, "Close window", _close_trackpad_window, false)
	_button(tools, "Recenter", func() -> void: output_controls.fire_action(4))
	_button(tools, "Window tools", func() -> void: output_controls.fire_action(5))
	_button(tools, "App Back", func() -> void:
		if output_controls._show_again():
			return
		if output_controls.show_apps:
			output_controls.close_menu()
		else:
			java.panelKey(panel_index.call(), 4, 0)
	)
	if java != null and java.supportsPhonePanelControl():
		_button(tools, "Phone screen off", func() -> void: java.setPhonePanelBlanked(true))
		_button(tools, "Phone screen on", func() -> void: java.setPhonePanelBlanked(false))
	var keyboard := HBoxContainer.new()
	stack.add_child(keyboard)
	typing = LineEdit.new()
	typing.placeholder_text = "Type into selected app"
	typing.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	typing.max_length = 160
	keyboard.add_child(typing)
	typing.text_changed.connect(func(text: String) -> void:
		if output_controls.is_launching():
			output_controls.set_search(text)
	)
	output_controls.menu_closed.connect(typing.clear)
	typing.text_submitted.connect(func(_text: String) -> void: _send_trackpad_text(true))
	_button(keyboard, "Send text", func() -> void: _send_trackpad_text(false))
	_button(keyboard, "Enter", func() -> void: _send_trackpad_text(true))


func _close_trackpad_window() -> void:
	pad.clear()
	output_controls.fire_action(3)


func _send_trackpad_text(enter: bool) -> void:
	if output_controls._show_again():
		return
	if output_controls.is_launching():
		output_controls.activate()
		return
	var id: int = panel_index.call()
	if output_controls.show_apps or java == null or not java.isAppPanel(id):
		return
	if java.panelText(id, typing.text, enter):
		typing.clear()
	else:
		output_controls.show_notice(output_status())


func _open_trackpad() -> void:
	if trackpad_page.visible:
		return
	previous_orientation = DisplayServer.screen_get_orientation()
	previous_window_mode = get_window().mode
	previous_back_behavior = get_tree().quit_on_go_back
	get_tree().quit_on_go_back = false
	trackpad_landscape = false
	DisplayServer.screen_set_orientation(DisplayServer.SCREEN_PORTRAIT)
	get_window().mode = Window.MODE_FULLSCREEN
	trackpad_page.move_to_front()
	trackpad_page.show()


func _rotate_trackpad() -> void:
	pad.clear()
	trackpad_landscape = not trackpad_landscape
	DisplayServer.screen_set_orientation(
		DisplayServer.SCREEN_LANDSCAPE if trackpad_landscape else DisplayServer.SCREEN_PORTRAIT)


func _close_trackpad() -> void:
	if not trackpad_page.visible:
		return
	pad.clear()
	trackpad_page.hide()
	DisplayServer.virtual_keyboard_hide()
	DisplayServer.screen_set_orientation(previous_orientation)
	get_window().mode = previous_window_mode
	get_tree().quit_on_go_back = previous_back_behavior


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and is_instance_valid(pad) and pad.is_node_ready():
		pad.clear()
	elif what == NOTIFICATION_APPLICATION_RESUMED and java != null:
		# The glasses window collected input during the pause. Its clicks would hit whatever is there now.
		java.pollOutputInput()
		pad.clear()


func can_pin_apps() -> bool:
	return true


func pinned_apps() -> Array:
	return favorites


func toggle_pinned_app(app: String) -> void:
	if app in favorites:
		favorites.erase(app)
	else:
		favorites.append(app)
	var preferences := ConfigFile.new()
	preferences.set_value("start", "favorites", PackedStringArray(favorites))
	preferences.save("user://android-favorites.cfg")


func app_entries() -> Array:
	var entries: Array = []
	if java != null:
		if not java.isShizukuConnected():
			java.connectShizuku()
		for entry: String in java.installedApps():
			var parts := entry.split(":", true, 1)
			if parts.size() == 2:
				entries.append({"id": parts[0], "label": parts[1]})
	return entries


func app_icon_png(app: String) -> PackedByteArray:
	return java.appIcon(app) if java != null else PackedByteArray()


func app_layout_choices() -> PackedStringArray:
	return [tr("Standard"), tr("Resizable window"), tr("Compact phone layout")]


func app_layout(app: String) -> int:
	var mode: Variant = output_preferences.get_value("android_app_layouts", app, STANDARD_LAYOUT)
	return mode if mode is int and mode in [STANDARD_LAYOUT, RESIZABLE_LAYOUT, COMPACT_LAYOUT] else STANDARD_LAYOUT


func set_app_layout(app: String, mode: int) -> void:
	if app.is_empty() or mode not in [STANDARD_LAYOUT, RESIZABLE_LAYOUT, COMPACT_LAYOUT]:
		return
	output_preferences.set_value("android_app_layouts", app, mode)
	output_preferences.save("user://display.cfg")


func can_open_on_screen(id: int) -> bool:
	return java != null and java.canOpenAppOnPanel(id)


func open_on_screen(id: int, app: String) -> void:
	if can_open_on_screen(id):
		java.openAppOnPanel(id, app)
		remember_app(app)


## Android ends all apps here when Shizuku stops. Their windows stay, and can then open them again.
func can_reopen_app(id: int) -> bool:
	return java != null and id >= 0 and not java.isAppPanel(id)


func launch_app_panel(id: int, app: String) -> void:
	restore_app_panel(id, app, false)


func restore_app_panel(id: int, app: String, portrait: bool) -> void:
	if java != null and id >= 0:
		var size := screen_size(id)
		var launch_layout := app_layout(app)
		if portrait or launch_layout == COMPACT_LAYOUT:
			size = Vector2i(size.y, size.x)
		java.launchApp(id, app, size.x, size.y, capture_rate, launch_layout)


func can_resize_window(id: int) -> bool:
	return java != null and java.canResizePanel(id)


func can_turn_window(id: int) -> bool:
	return can_resize_window(id)


func resize_window(id: int, size: Vector2i) -> bool:
	var dimensions := _panel_size(id)
	if dimensions.y > dimensions.x:
		size = Vector2i(size.y, size.x)
	return java.resizePanel(id, size.x, size.y)


func turn_window(id: int, portrait: bool) -> void:
	if java == null:
		return
	var size := screen_size(id)
	if portrait:
		size = Vector2i(size.y, size.x)
	java.resizePanel(id, size.x, size.y)


func stop_app_panel(id: int) -> void:
	if java != null and id >= 0:
		java.stopPanel(id)
		restore_texture(id)


func is_live_panel(id: int) -> bool:
	return java != null and java.isAppPanel(id)


func high_rate_note() -> String:
	return "120 FPS needs Android 14 or newer and a phone screen running at 120 Hz."


func has_launch_failed(id: int) -> bool:
	return java != null and java.hasLaunchFailed(id)


func finish_output_gesture(start: Vector3, finish: Vector3, button: int, duration: int) -> void:
	if button == MOUSE_BUTTON_LEFT:
		send_gesture(start, finish, duration)
	elif button == MOUSE_BUTTON_RIGHT:
		send_gesture(start, start, 500)


func wheel_output(hit: Vector3, steps: int) -> void:
	var id := int(hit.z)
	var pixel := panel_pixel(hit, _panel_size(id))
	java.panelScroll(id, pixel.x, pixel.y, clampi(steps, -32, 32))


func scroll_output(hit: Vector3, steps: int) -> void:
	var start := Vector3(hit.x, 0.5, hit.z)
	var finish := Vector3(hit.x, clampf(0.5 + steps * 0.12, 0.1, 0.9), hit.z)
	send_gesture(start, finish, 180)


func _button(parent: Control, label: String, callback: Callable) -> void:
	add_button(parent, label, callback, java != null)

func open_menu() -> void:
	if java != null:
		_refresh()
	menu.popup_centered()


func _refresh() -> void:
	displays.clear()
	var available: Variant = java.externalDisplays()
	for item: String in available:
		var parts := item.split(":", true, 1)
		if parts.size() == 2:
			displays.add_item(parts[1], int(parts[0]))
	if displays.item_count == 0:
		displays.add_item("No separate display exposed by Android", -1)


func _present() -> void:
	var id := displays.get_selected_id()
	if id >= 0:
		remember_output("android", displays.get_item_text(displays.selected))
		next_output_poll = Time.get_ticks_msec() + 1500
		java.startOutput(id)
	else:
		_refresh()


func is_output_active() -> bool:
	return java != null and java.isPresenting()


func _stop_output() -> void:
	remember_output("android", null)
	java.stopOutput()


func _restore_output() -> void:
	var preferred: Variant = preferred_output("android")
	var now := Time.get_ticks_msec()
	if not preferred is String or menu.visible or java.isPresenting() or now < next_output_poll:
		return
	next_output_poll = now + 1500
	var candidates: Array[int] = []
	for entry: String in java.externalDisplays():
		var pair := entry.split(":", true, 1)
		if pair.size() == 2 and pair[1] == preferred:
			candidates.append(int(pair[0]))
	if candidates.size() == 1:
		java.startOutput(candidates[0])


func send_gesture(start: Vector3, finish: Vector3, duration: int) -> void:
	if java == null or not java.isAppPanel(int(start.z)):
		return
	var resolution := _panel_size(int(start.z))
	var from := panel_pixel(start, resolution)
	var to := panel_pixel(finish, resolution)
	java.panelTouch(int(start.z), from.x, from.y, to.x, to.y, duration)


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.pressed or not output_was_active:
		return
	if not trackpad_page.visible or menu.visible or typing.has_focus():
		return
	if output_controls.handle_event(event):
		get_viewport().set_input_as_handled()


static func _android_keycode(code: int) -> int:
	if code >= KEY_A and code <= KEY_Z:
		return 29 + code - KEY_A
	if code >= KEY_0 and code <= KEY_9:
		return 7 + code - KEY_0
	if code >= KEY_F1 and code <= KEY_F12:
		return 131 + code - KEY_F1
	return ANDROID_KEYS.get(code, 0)


func send_key(event: InputEventKey, _from_output := false) -> bool:
	var index: int = panel_index.call()
	if menu.visible or java == null or not java.isAppPanel(index):
		return false
	var modifiers := (1 if event.shift_pressed else 0) | (2 if event.alt_pressed else 0) \
		| (4096 if event.ctrl_pressed else 0) | (65536 if event.meta_pressed else 0)
	if event.unicode >= 32 and (modifiers & (2 | 4096 | 65536)) == 0:
		java.panelText(index, String.chr(event.unicode), false)
	else:
		var code := native_key if native_key > 0 else _android_keycode(event.keycode)
		if code == 0:
			return false
		java.panelKey(index, code, modifiers)
	return true


func _handle_external_input() -> void:
	var events: PackedInt32Array = java.pollOutputInput()
	for offset in range(0, events.size(), 5):
		var kind := events[offset]
		var first := events[offset + 1]
		var second := events[offset + 2]
		var third := events[offset + 3]
		var fourth := events[offset + 4]
		if kind == 3:
			var event := InputEventKey.new()
			var mapped: Variant = ANDROID_KEYS.find_key(first)
			if first >= 131 and first <= 142:
				mapped = KEY_F1 + first - 131
			elif first >= 29 and first <= 54:
				mapped = KEY_A + first - 29
			elif first >= 7 and first <= 16:
				mapped = KEY_0 + first - 7
			event.keycode = int(mapped) if mapped != null else 0
			event.unicode = second if second > 0 else 0
			event.shift_pressed = (third & 1) != 0
			event.alt_pressed = (third & 2) != 0
			event.ctrl_pressed = (third & 4096) != 0
			event.meta_pressed = (third & 65536) != 0
			event.pressed = true
			event.echo = fourth > 0
			native_key = first
			output_controls.handle_event(event)
			native_key = 0
		elif kind == 4:
			output_controls.cancel_drag()
		else:
			var position := Vector2(first, second) / 10000.0
			var release := kind == 1 and fourth == 0
			if not Rect2(0, 0, 1, 1).has_point(position) and output_controls.dragging == 0:
				if release:
					output_controls.click(third, false)
				continue
			output_controls.set_cursor(position * output_controls.size)
			if kind == 1:
				output_controls.click(third, fourth == 1)
			elif kind == 2:
				output_controls.scroll(fourth, false, true)


func _panel_size(id: int) -> Vector2i:
	var dimensions: PackedInt32Array = java.panelSize(id)
	return Vector2i(dimensions[0], dimensions[1]) if dimensions.size() == 2 else screen_size(id)


func _process(_delta: float) -> void:
	_restore_output()
	if menu.visible:
		status.text = output_status()
	var presenting: bool = java.isPresenting()
	if presenting != output_was_active:
		output_was_active = presenting
		trackpad_button.visible = presenting
		output_controls.visible = presenting
		if presenting:
			output_started.emit()
			output_controls.reset_pointer.call_deferred()
		else:
			output_controls.cancel_drag()
			output_controls.close_menu()
			_close_trackpad()
	if presenting:
		_handle_external_input()
	for index: int in captured.keys():
		if not java.isPanelActive(index):
			restore_texture(index)
	for index in java.activePanels():
		if not java.isPanelActive(index):
			continue
		var pixels: Variant = java.pollPanelFrame(index)
		if pixels != null:
			upload_frame(index, pixels, _panel_size(index))
	if presenting:
		close_window_button.disabled = panel_index.call() not in panel_ids
		typing.placeholder_text = "Search apps" if output_controls.is_launching() else "Type into selected app"
		var image := preview.get_texture().get_image()
		if image == null or image.is_empty():
			return
		var reduction := minf(1.0, 1920.0 / maxf(image.get_width(), image.get_height()))
		var size := Vector2i(Vector2(image.get_size()) * reduction)
		if size != image.get_size():
			image.resize(maxi(1, size.x), maxi(1, size.y), Image.INTERPOLATE_BILINEAR)
		image.convert(Image.FORMAT_RGBA8)
		var projection := _output_projection()
		java.presentFrame(image.get_data(), image.get_width(), image.get_height(), projection.ids, projection.corners)


func _output_projection() -> Dictionary:
	var camera := preview.get_camera_3d()
	var ordered: Array[Dictionary] = []
	for index in panel_ids.size():
		var id := panel_ids[index]
		var panel: Node3D = workspace.panels[index]
		if not captured.has(id) or not panel.visible:
			continue
		# Omit the back of a screen and planes intersecting the camera.
		var toward_camera := camera.global_position - panel.global_position
		if panel.global_basis.z.dot(toward_camera) <= 0.0:
			continue
		var corners: PackedVector2Array = workspace.project_panel(index, camera, Vector2(preview.size))
		if corners.size() == 4:
			ordered.append({"id": id, "corners": corners, "depth": -camera.to_local(panel.global_position).z})
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.depth > b.depth)
	var ids := PackedInt32Array()
	var coordinates := PackedFloat32Array()
	for entry in ordered:
		ids.append(entry.id)
		for corner: Vector2 in entry.corners:
			coordinates.append(corner.x)
			coordinates.append(corner.y)
	return {"ids": ids, "corners": coordinates}


func _exit_tree() -> void:
	if java != null:
		java.close()



func output_status() -> String:
	if java == null:
		return ""
	var parts: PackedStringArray = java.status()
	if parts.is_empty():
		return ""
	var message := tr(parts[0])
	if parts.size() > 1:
		message = message % Array(parts.slice(1)).map(func(value: String) -> String: return tr(value))
	return message
