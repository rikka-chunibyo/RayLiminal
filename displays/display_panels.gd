extends Node
## Shared texture upload and input coordinates for platform display adapters.

signal workspace_action(action: String, index: int)
signal look_requested(angle: Vector2)
signal open_app_requested(app: String, label: String)
signal output_started
signal native_screen_mode_changed(id: int, resolution: Vector2i, portrait: bool)

const CAPTURE_SIZES := [Vector2i(960, 540), Vector2i(1280, 720), Vector2i(1920, 1080), Vector2i(2560, 1440)]
const CAPTURE_RATES := [20, 30, 60, 120]
const DEFAULT_RATE := 60
const DEFAULT_SHORTCUTS := {"layout": KEY_F2, "recenter": KEY_F3, "maximize": KEY_F4, "open": KEY_F8}
const DESKTOP_WINDOW := "rayliminal:desktop-window"
const DESKTOP_MONITOR := "rayliminal:desktop-monitor"
const SCREEN := "rayliminal:screen"
const SETUP_WIDTH := 420
var capture_size := Vector2i(1920, 1080)
var capture_rate := DEFAULT_RATE
var screen_sizes: Dictionary[int, Vector2i] = {}
var vr_input := false
var output_preferences := ConfigFile.new()
var shortcuts: Dictionary = DEFAULT_SHORTCUTS.duplicate()

var workspace: Node3D
var panel_ids: Array[int] = []
var preview: SubViewport
var panel_index: Callable
var window_title: Callable
var change_screen_resolution: Callable
var apply_frame: Callable
var restore_panel: Callable
var captured: Dictionary[int, ImageTexture] = {}

var performance_enabled := false
var render_fps := -1
var screen_fps: Dictionary[int, int] = {}
var _screen_frame_counts: Dictionary[int, int] = {}
var _sample_start_ms := 0
var _draws_at_sample := 0


func set_performance_enabled(enabled: bool) -> void:
	performance_enabled = enabled
	render_fps = -1
	screen_fps.clear()
	_screen_frame_counts.clear()
	_sample_start_ms = Time.get_ticks_msec()
	_draws_at_sample = Engine.get_frames_drawn()


## Counts renderer frames and newly uploaded screen textures over the same elapsed interval.
func sample_performance() -> bool:
	if not performance_enabled:
		return false
	var now := Time.get_ticks_msec()
	var elapsed := now - _sample_start_ms
	if elapsed < 1000:
		return false
	var draws := Engine.get_frames_drawn()
	render_fps = roundi(1000.0 * (draws - _draws_at_sample) / elapsed)
	screen_fps.clear()
	for id in panel_ids:
		screen_fps[id] = roundi(1000.0 * _screen_frame_counts.get(id, 0) / elapsed)
	_screen_frame_counts.clear()
	_draws_at_sample = draws
	_sample_start_ms = now
	return true


func pipewire_fps(_id: int) -> int:
	return -1


func setup(view: SubViewport, selected: Callable, apply: Callable, restore: Callable) -> void:
	output_preferences.load("user://display.cfg")
	var saved_bindings := {}
	for action: String in shortcuts:
		var key: Variant = output_preferences.get_value("shortcuts", action, DEFAULT_SHORTCUTS[action])
		if key is int and key > 0 and key not in saved_bindings.values():
			saved_bindings[action] = key
	if saved_bindings.size() == shortcuts.size():
		shortcuts = saved_bindings
	preview = view
	panel_index = selected
	apply_frame = apply
	restore_panel = restore


static func saved_rate(preferences: ConfigFile) -> int:
	var fps: Variant = preferences.get_value("capture", "fps", 0)
	if fps in CAPTURE_RATES:
		return fps
	# Older versions wrote the picker position at every start, chosen or not. Position 1
	# was their 30 FPS default, so only the other two are known to be a choice.
	var position: Variant = preferences.get_value("capture", "rate", 1)
	return CAPTURE_RATES[position] if position is int and position in [0, 2] else DEFAULT_RATE


## The window gets the given ratio of width to height, or else that of the picture.
func upload_frame(index: int, pixels: PackedByteArray, size: Vector2i, ratio := 0.0, limit := Vector2i.ZERO) -> void:
	if index not in panel_ids or pixels.size() != size.x * size.y * 4:
		return
	var image := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBA8, pixels)
	if limit != Vector2i.ZERO:
		var scale := minf(1.0, sqrt(float(limit.x * limit.y) / (size.x * size.y)))
		if scale < 1.0:
			size = Vector2i(Vector2(size) * scale)
			image.resize(size.x, size.y, Image.INTERPOLATE_BILINEAR)
	if not captured.has(index) or captured[index].get_size() != Vector2(size):
		captured[index] = ImageTexture.create_from_image(image)
	else:
		captured[index].update(image)
	publish_capture(index, captured[index], ratio)


func publish_capture(index: int, texture: ImageTexture, ratio := 0.0) -> void:
	captured[index] = texture
	if performance_enabled:
		_screen_frame_counts[index] = _screen_frame_counts.get(index, 0) + 1
	apply_frame.call(index, texture, ratio)


func restore_texture(index: int) -> void:
	captured.erase(index)
	_screen_frame_counts.erase(index)
	screen_fps.erase(index)
	restore_panel.call(index)


func panel_pixel(hit: Vector3, size: Vector2i) -> Vector2i:
	return Vector2i(clampi(int(hit.x * size.x), 0, size.x - 1),
		clampi(int(hit.y * size.y), 0, size.y - 1))


func build_setup_dialog(content: Control) -> AcceptDialog:
	var dialog := AcceptDialog.new()
	dialog.title = tr("Setup")
	dialog.ok_button_text = tr("Done")
	dialog.initial_position = Window.WINDOW_INITIAL_POSITION_CENTER_MAIN_WINDOW_SCREEN
	content.custom_minimum_size.x = SETUP_WIDTH
	for label: Label in content.find_children("*", "Label", true, false):
		# A wrapping label without a width asks for one line per word, which makes the dialog very tall.
		label.custom_minimum_size.x = SETUP_WIDTH
	dialog.add_child(content)
	add_child(dialog)
	# A window grows with its contents but does not shrink by itself.
	content.minimum_size_changed.connect(dialog.reset_size, CONNECT_DEFERRED)
	return dialog


func add_button(parent: Control, label: String, callback: Callable, enabled: bool = true) -> Button:
	var button := Button.new()
	button.text = label
	button.disabled = not enabled
	button.pressed.connect(callback)
	parent.add_child(button)
	return button


func build_display_menu(menu: ColorRect, screens: ItemList, present: Callable, stop: Callable) -> VBoxContainer:
	var overlay := CanvasLayer.new()
	overlay.layer = 3
	add_child(overlay)
	overlay.add_child(menu)
	menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	menu.color = Color(0.02, 0.04, 0.08, 0.65)
	menu.hide()

	var scroll := ScrollContainer.new()
	menu.add_child(scroll)
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	var center := CenterContainer.new()
	center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	scroll.add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size.x = 480
	var style := StyleBoxFlat.new()
	style.bg_color = Color("#192332")
	style.set_corner_radius_all(12)
	for side in [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]:
		style.set_content_margin(side, 18)
	panel.add_theme_stylebox_override("panel", style)
	center.add_child(panel)

	var contents := VBoxContainer.new()
	contents.add_theme_constant_override("separation", 10)
	panel.add_child(contents)
	var title_row := HBoxContainer.new()
	contents.add_child(title_row)
	var title := Label.new()
	title.text = "Displays"
	title.add_theme_font_size_override("font_size", 22)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_row.add_child(title)
	add_button(title_row, "Done", menu.hide)

	contents.add_child(screens)
	screens.allow_reselect = true
	screens.item_activated.connect(func(_index: int) -> void: present.call())
	var output := HBoxContainer.new()
	contents.add_child(output)
	add_button(output, "Present 3D scene", present)
	add_button(output, "Stop output", stop)
	return contents


func open_menu() -> void:
	pass


func workspace_window() -> Window:
	return null


func send_gesture(_start: Vector3, _finish: Vector3, _duration: int) -> void:
	pass


func send_key(_event: InputEventKey, _from_output := false) -> bool:
	return false

func app_entries() -> Array:
	return []


func app_icon_png(_app: String) -> PackedByteArray:
	return PackedByteArray()


## Screens are empty at first. A desktop that can use them opens apps there with its own launcher.
func adds_screens() -> bool:
	return false


func open_label() -> String:
	return "Add screen" if adds_screens() else "Open app"


## On other desktops this launcher opens the apps on a screen.
func needs_launcher(_id: int) -> bool:
	return false


func can_open_on_screen(id: int) -> bool:
	return needs_launcher(id)


func app_layout_choices() -> PackedStringArray:
	return []


func app_layout(_app: String) -> int:
	return 0


func set_app_layout(_app: String, _mode: int) -> void:
	pass


func open_on_screen(_id: int, _app: String) -> void:
	pass


func switch_app(_id: int) -> void:
	pass


## Entries for Window tools that open something, with the same keys as app entries.
func share_entries() -> Array:
	return []


## What to open for a window of a saved workspace.
func saved_app(app: String) -> String:
	return app


## The apps opened last, newest first.
func recent_apps() -> Array:
	var history := ConfigFile.new()
	history.load("user://recent-apps.cfg")
	var recent: Variant = history.get_value("apps", "recent", [])
	return recent if recent is Array else []


func remember_app(app: String) -> void:
	var recent := recent_apps()
	recent.erase(app)
	recent.push_front(app)
	var history := ConfigFile.new()
	history.set_value("apps", "recent", recent.slice(0, 8))
	history.save("user://recent-apps.cfg")


func can_pin_apps() -> bool:
	return false


func pinned_apps() -> Array:
	return []


func toggle_pinned_app(_app: String) -> void:
	pass


func bind_shortcut(action: String, key: int) -> bool:
	if not shortcuts.has(action) or key <= 0:
		return false
	for other: String in shortcuts:
		if other != action and shortcuts[other] == key:
			return false
	shortcuts[action] = key
	output_preferences.set_value("shortcuts", action, key)
	output_preferences.save("user://display.cfg")
	return true


func reset_shortcuts() -> void:
	shortcuts = DEFAULT_SHORTCUTS.duplicate()
	if output_preferences.has_section("shortcuts"):
		output_preferences.erase_section("shortcuts")
	output_preferences.save("user://display.cfg")


## What the toolbar button for closing this window really does.
func close_label(_id: int) -> String:
	return "Close window"


func screen_size(id: int) -> Vector2i:
	return screen_sizes.get(id, capture_size)


func screen_resolution_choices(_id: int, _portrait: bool) -> Array[Vector2i]:
	var choices: Array[Vector2i] = []
	choices.assign(CAPTURE_SIZES)
	return choices


func current_screen_resolution(id: int) -> Vector2i:
	return screen_size(id)


func owns_screen_mode(_id: int) -> bool:
	return false


func can_resize_window(_id: int) -> bool:
	return false


func resize_window(_id: int, _size: Vector2i) -> bool:
	return false


func launch_app_panel(_id: int, _app: String) -> void:
	pass


func restore_app_panel(id: int, app: String, portrait: bool) -> void:
	launch_app_panel(id, app)
	if portrait:
		turn_window(id, true)


func stop_app_panel(_id: int) -> void:
	pass


func is_live_panel(id: int) -> bool:
	return captured.has(id)


## Say what limits capture above 60 FPS on this platform.
func high_rate_note() -> String:
	return ""


func has_launch_failed(_id: int) -> bool:
	return false


func output_pointer(_hit: Vector3, _button: int, _pressed: bool) -> void:
	pass

func finish_output_gesture(_start: Vector3, finish: Vector3, button: int, _duration: int) -> void:
	output_pointer(finish, button, false)


func wheel_output(hit: Vector3, steps: int) -> void:
	scroll_output(hit, steps)


func scroll_output(hit: Vector3, steps: int) -> void:
	for i in range(absi(steps)):
		output_pointer(hit, MOUSE_BUTTON_WHEEL_UP if steps > 0 else MOUSE_BUTTON_WHEEL_DOWN, true)


func output_status() -> String:
	return ""


func pending_window_choice() -> Dictionary:
	return {}


## Turning a window changes the size of its display, so the app lays itself out again.
func can_restart_capture(_id: int) -> bool:
	return false


func restart_capture(_id: int) -> bool:
	return false


func can_turn_window(_id: int) -> bool:
	return false


func turn_window(_id: int, _portrait: bool) -> void:
	pass


func choose_app_window(_id: int, _token: String, _window: String) -> void:
	pass


func is_output_active() -> bool:
	return false


func remember_output(platform: String, target: Variant) -> void:
	output_preferences.set_value(platform, "target", target)
	output_preferences.save("user://display.cfg")


func preferred_output(platform: String) -> Variant:
	# Reading a missing key without a default logs an error each time.
	return output_preferences.get_value(platform, "target") if output_preferences.has_section_key(platform, "target") else null
