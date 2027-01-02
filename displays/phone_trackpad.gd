extends PanelContainer

var controls: Control
var fingers: Dictionary = {}
var two_fingers := false
var travel := 0.0
var scroll_amount := 0.0
var gesture_button := 0
var held := false
var hold := Timer.new()


func _ready() -> void:
	hold.one_shot = true
	hold.wait_time = 0.45
	hold.timeout.connect(func() -> void:
		if fingers.size() == 1 and travel < 13 and gesture_button == 0:
			held = true
			_toggle_drag(MOUSE_BUTTON_LEFT)
	)
	add_child(hold)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouse and event.device != InputEvent.DEVICE_ID_EMULATION:
		controls.set_cursor(event.position / size.max(Vector2.ONE) * controls.size)
		if event is InputEventMouseButton:
			if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
				if event.pressed:
					controls.scroll(1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1, false, true)
			else:
				controls.click(event.button_index, event.pressed)
		accept_event()
	elif event is InputEventScreenTouch:
		if event.canceled:
			clear()
			accept_event()
			return
		if event.pressed:
			if fingers.is_empty():
				two_fingers = false
				travel = 0.0
				scroll_amount = 0.0
				held = false
				hold.start()
			fingers[event.index] = event.position
			two_fingers = two_fingers or fingers.size() > 1
			if two_fingers:
				hold.stop()
		elif fingers.has(event.index):
			fingers.erase(event.index)
			if fingers.is_empty():
				hold.stop()
				if gesture_button == MOUSE_BUTTON_LEFT:
					_toggle_drag(MOUSE_BUTTON_LEFT)
				elif held:
					# The hold already pressed something that cannot be dragged, such as a button or empty space.
					controls.click(MOUSE_BUTTON_LEFT, false)
				elif travel < 13:
					if two_fingers and controls.arranging and not controls.show_apps:
						_toggle_drag(MOUSE_BUTTON_RIGHT)
					elif not two_fingers:
						if gesture_button != 0:
							_toggle_drag(gesture_button)
						else:
							controls.click(MOUSE_BUTTON_LEFT, true)
							controls.click(MOUSE_BUTTON_LEFT, false)
		accept_event()
	elif event is InputEventScreenDrag and fingers.has(event.index):
		travel += event.relative.length()
		if fingers.size() == 1 and not two_fingers:
			controls.move_cursor(event.relative * (controls.size.x / maxf(size.x, 1.0)) * 0.85)
		elif fingers.size() == 2:
			if controls.arranging and not controls.show_apps:
				var other: Vector2 = fingers[fingers.keys()[1] if fingers.keys()[0] == event.index else fingers.keys()[0]]
				scroll_amount += event.position.distance_to(other) - (fingers[event.index] as Vector2).distance_to(other)
			else:
				scroll_amount -= event.relative.y * 0.5
			if absf(scroll_amount) >= 22:
				controls.scroll(1 if scroll_amount > 0 else -1)
				scroll_amount = 0.0
		fingers[event.index] = event.position
		accept_event()


func _toggle_drag(button: int) -> void:
	if gesture_button != 0:
		var old := gesture_button
		gesture_button = 0
		controls.click(old, false)
		if old == button:
			return
	controls.click(button, true)
	gesture_button = button if controls.dragging != 0 else 0


func clear() -> void:
	hold.stop()
	fingers.clear()
	held = false
	gesture_button = 0
	controls.cancel_drag()
