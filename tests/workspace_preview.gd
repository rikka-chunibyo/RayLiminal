extends SceneTree


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var app: Control = load("res://ui/main.tscn").instantiate()
	root.add_child(app)
	var starts_off: bool = app.workspace_preview == null
	var toggle: CheckButton
	for node in app.find_children("*", "CheckButton", true, false):
		if node.text == "Show preview":
			toggle = node
			break
	if toggle == null:
		quit(1)
		return
	toggle.button_pressed = true
	var preferences := ConfigFile.new()
	var saved: bool = preferences.load("user://display.cfg") == OK and preferences.get_value("interface", "preview", false) == true
	var viewer: TextureRect = app.workspace_preview
	var output: Window = app.displays.workspace_window()
	output.source = app.workspace.camera

	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	viewer._gui_input(press)
	var move := InputEventMouseMotion.new()
	move.button_mask = MOUSE_BUTTON_MASK_LEFT
	move.relative = Vector2(100, 20)
	viewer._gui_input(move)
	viewer._process(0.0)
	output._sync_camera()
	var mouse_panned: bool = not app.angles.is_zero_approx()
	var synced: bool = viewer.camera.global_basis.is_equal_approx(output.output_camera.global_basis)
	var separate_canvas: bool = viewer.view.find_world_2d() != app.scene.find_world_2d()

	app.driver_toggle.set_pressed_no_signal(true)
	var position: Vector2 = app.angles
	viewer._gui_input(move)
	var tracking_locked: bool = app.angles == position and not viewer.mouse_down
	app.driver_toggle.set_pressed_no_signal(false)

	var finger := InputEventScreenTouch.new()
	finger.index = 2
	finger.pressed = true
	viewer._gui_input(finger)
	var drag := InputEventScreenDrag.new()
	drag.index = finger.index
	drag.relative = Vector2(-45, 10)
	viewer._gui_input(drag)
	var touch_panned: bool = not app.angles.is_equal_approx(position)
	toggle.button_pressed = false
	var stopped: bool = not viewer.visible and not viewer.is_processing() and viewer.finger == -1
	var passed := starts_off and saved and mouse_panned and synced and separate_canvas and tracking_locked and touch_panned and stopped
	print("Preview opt-in, mouse and touch, shared pose, tracking lock and stopping: ", "passed" if passed else "failed")
	quit(0 if passed else 1)
