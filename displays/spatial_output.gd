extends Window
## A native window with its own camera viewing the shared spatial world.

signal stopped
signal input_wanted

const HUD = preload("res://displays/glasses_controls.gd")
var controls := HUD.new()
var source: Camera3D
var output_camera := Camera3D.new()
# Keyboard and mouse are on the desktop. The view stays visible and only a click brings them back.
var is_input_away := false
# On Linux, Escape belongs to the app on the screen. On Plasma, KDE handles the shortcut instead.
var escape_closes := true
var shortcut_closes := false


func _ready() -> void:
	process_priority = 100
	add_child(output_camera)
	output_camera.make_current()
	controls.camera = output_camera
	controls.draw_cursor = false
	add_child(controls)
	focus_exited.connect(controls.cancel_drag)
	close_requested.connect(stop)
	window_input.connect(_handle_input)
	set_process(false)


func present(preview: Viewport, screen: int) -> void:
	source = preview.get_camera_3d()
	if source == null:
		return
	hide()
	world_3d = preview.find_world_3d()
	mode = Window.MODE_WINDOWED
	borderless = true
	initial_position = Window.WINDOW_INITIAL_POSITION_ABSOLUTE
	position = DisplayServer.screen_get_position(screen)
	size = DisplayServer.screen_get_size(screen)
	_sync_camera()
	show()
	# Position the native window before entering fullscreen on its monitor.
	current_screen = screen
	mode = Window.MODE_FULLSCREEN
	controls.reset_pointer.call_deferred()
	set_process(true)


func stop(forget := true) -> void:
	if forget:
		stopped.emit()
	controls.cancel_drag()
	hide()
	set_process(false)
	source = null
	world_3d = null


func _process(_delta: float) -> void:
	if not is_instance_valid(source):
		stop(false)
		return
	_sync_camera()


func _sync_camera() -> void:
	output_camera.global_transform = source.global_transform
	output_camera.keep_aspect = source.keep_aspect
	output_camera.cull_mask = source.cull_mask
	output_camera.set_perspective(source.fov, source.near, source.far)


## A dialog such as Workspaces is drawn inside this window, above the scene.
func has_dialog() -> bool:
	return get_children().any(func(child: Node) -> bool: return child is Window and child.visible)


## The same keys as CLOSE_KEY in kwin_workspace.py.
func _is_close_shortcut(event: InputEvent) -> bool:
	return (event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_X
		and event.meta_pressed and event.shift_pressed and not event.ctrl_pressed and not event.alt_pressed)


func _handle_input(event: InputEvent) -> void:
	if is_input_away:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			input_wanted.emit()
		return
	if shortcut_closes and _is_close_shortcut(event):
		set_input_as_handled()
		stop()
		return
	if has_dialog():
		# This window sees the dialog's input too. Nothing behind the dialog may react to it.
		controls.cancel_drag()
		return
	if controls.handle_event(event):
		set_input_as_handled()
	elif escape_closes and event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		stop()
