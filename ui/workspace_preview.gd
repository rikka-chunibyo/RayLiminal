extends TextureRect
## A viewer of the shared 3D world with a separate canvas from the glasses toolbar.

signal panned(degrees: Vector2)

const Workspace = preload("res://spatial/spatial_workspace.gd")
const PAN_SCALE := 0.22

var can_pan: Callable
var source: Camera3D
var view := SubViewport.new()
var camera := Camera3D.new()
var mouse_down := false
var finger := -1


func setup(workspace_view: SubViewport) -> void:
	source = workspace_view.get_camera_3d()
	view.size = workspace_view.size
	view.world_3d = workspace_view.find_world_3d()
	view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(view)
	view.add_child(camera)
	camera.make_current()
	texture = view.get_texture()
	expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	mouse_filter = Control.MOUSE_FILTER_STOP
	process_priority = 100


func set_enabled(enabled: bool) -> void:
	cancel_pan()
	visible = enabled
	if enabled:
		Workspace.copy_view(source, camera)
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS if enabled else SubViewport.UPDATE_DISABLED
	set_process(enabled)


func _process(_delta: float) -> void:
	Workspace.copy_view(source, camera)
	if not can_pan.call():
		cancel_pan()


func cancel_pan() -> void:
	mouse_down = false
	finger = -1


func _gui_input(event: InputEvent) -> void:
	if not can_pan.call():
		cancel_pan()
		return
	if event is InputEventMouse and event.device == InputEvent.DEVICE_ID_EMULATION:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		mouse_down = event.pressed
		accept_event()
	elif event is InputEventMouseMotion:
		if mouse_down and event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			panned.emit(event.relative * PAN_SCALE)
			accept_event()
		else:
			mouse_down = false
	elif event is InputEventScreenTouch:
		if event.pressed and not event.canceled and finger == -1:
			finger = event.index
		elif finger == event.index:
			finger = -1
		accept_event()
	elif event is InputEventScreenDrag and event.index == finger:
		panned.emit(event.relative * PAN_SCALE)
		accept_event()
