extends SceneTree
## Holding a finger on the phone trackpad, text and keys for an Android app, and input left over from a pause.

const Android = preload("res://displays/android_displays.gd")
const Trackpad = preload("res://displays/phone_trackpad.gd")


class Controls extends Control:
	var clicks: Array = []
	var dragging := 0
	var arranging := false
	var show_apps := false
	var draggable := false

	func click(button: int, pressed: bool) -> void:
		clicks.append([button, pressed])
		dragging = button if pressed and draggable else 0

	func move_cursor(_delta: Vector2) -> void:
		pass

	func cancel_drag() -> void:
		dragging = 0


class Bridge:
	var accepts := true
	var texts: Array = []
	var keys: Array = []
	var events := PackedInt32Array()

	func panelText(id: int, text: String, enter: bool) -> bool:
		texts.append([id, text, enter])
		return accepts

	func panelKey(id: int, code: int, modifiers: int) -> void:
		keys.append([id, code, modifiers])

	func pollOutputInput() -> PackedInt32Array:
		var drained := events
		events = PackedInt32Array()
		return drained

	func isAppPanel(_id: int) -> bool:
		return true

	func supportsPhonePanelControl() -> bool:
		return false

	func status() -> PackedStringArray:
		return ["App input failed: %s", "no such key"]

	func close() -> void:
		pass


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var results := {}
	await _test_holding(results)
	await _test_app_input(results)
	var ok := not false in results.values()
	print("Phone trackpad and Android input: ", "passed" if ok else str(results))
	quit(0 if ok else 1)


func _touch(pad: Control, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.pressed = pressed
	event.position = Vector2(100, 100)
	pad._gui_input(event)


func _drag(pad: Control) -> void:
	var event := InputEventScreenDrag.new()
	event.position = Vector2(160, 100)
	event.relative = Vector2(60, 0)
	pad._gui_input(event)


func _test_holding(results: Dictionary) -> void:
	var controls := Controls.new()
	controls.size = Vector2(1280, 720)
	root.add_child(controls)
	var pad := Trackpad.new()
	pad.controls = controls
	root.add_child(pad)
	pad.size = Vector2(1000, 600)
	pad.hold.wait_time = 0.05
	var once := [[MOUSE_BUTTON_LEFT, true], [MOUSE_BUTTON_LEFT, false]]
	for draggable: bool in [false, true]:
		for moved: bool in [false, true]:
			controls.draggable = draggable
			controls.clicks.clear()
			_touch(pad, true)
			await create_timer(0.15).timeout
			if moved:
				_drag(pad)
			_touch(pad, false)
			results["hold, draggable %s, moved %s" % [draggable, moved]] = controls.clicks == once
	controls.clicks.clear()
	_touch(pad, true)
	_touch(pad, false)
	results["tap after a hold"] = controls.clicks == once
	controls.clicks.clear()
	_touch(pad, true)
	_drag(pad)
	_touch(pad, false)
	results["swipe after a hold"] = controls.clicks.is_empty()
	pad.free()
	controls.free()


func _test_app_input(results: Dictionary) -> void:
	var page := Control.new()
	root.add_child(page)
	var view := SubViewport.new()
	page.add_child(view)
	var displays := Android.new()
	root.add_child(displays)
	displays.setup(view, func() -> int: return 7, Callable(), Callable())
	displays.set_process(false)
	var bridge := Bridge.new()
	displays.java = bridge
	displays.output_controls.show()
	displays.output_controls.adapter = displays
	displays.output_controls.set_process(false)

	displays.typing.text = "你好"
	bridge.accepts = false
	displays._send_trackpad_text(false)
	results["refused text stays"] = displays.typing.text == "你好" and displays.output_controls.notice == "App input failed: no such key"
	bridge.accepts = true
	displays._send_trackpad_text(true)
	results["sent text goes"] = displays.typing.text.is_empty() and bridge.texts[-1] == [7, "你好", true]

	# What the bridge sends for AltGr+Q on a German keyboard, then for Alt+Q.
	bridge.events = PackedInt32Array([3, 45, 64, 0, 0, 3, 45, 0, 18, 0])
	displays._handle_external_input()
	results["AltGr character"] = bridge.texts[-1] == [7, "@", false] and bridge.keys == [[7, 45, 2]]

	bridge.events = PackedInt32Array([3, 45, 113, 0, 0, 4, 0, 0, 0, 0])
	root.propagate_notification(NOTIFICATION_APPLICATION_RESUMED)
	displays._handle_external_input()
	results["input from a pause"] = bridge.events.is_empty() and bridge.texts.size() == 3 and bridge.keys.size() == 1
	displays.trackpad_button.free()
	displays.free()
	page.free()
	await process_frame
