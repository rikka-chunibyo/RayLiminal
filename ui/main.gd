extends Control

const AndroidDisplays = preload("res://displays/android_displays.gd")
const LinuxDisplays = preload("res://displays/linux_displays.gd")
const WindowsDisplays = preload("res://displays/windows_displays.gd")
const DisplayPanels = preload("res://displays/display_panels.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")
const VrSession = preload("res://xr/vr_session.gd")
const WorkspaceTheme = preload("res://ui/workspace_theme.gd")
const WorkspacePreview = preload("res://ui/workspace_preview.gd")
const APP_ICON = preload("res://assets/rayliminal.png")
const DemoPanel = preload("res://spatial/demo_panel.gd")
const RayNeoUsbPose = preload("res://tracking/rayneo_usb_pose.gd")
const SpatialOutput = preload("res://displays/spatial_output.gd")
const GlassesControls = preload("res://displays/glasses_controls.gd")
const Shell = preload("res://ui/shell.gd")
const Icons = preload("res://ui/icons.gd")
const SingleInstance = preload("res://ui/single_instance.gd")
const UpdateCheck = preload("res://ui/update_check.gd")
const WINDOW_SIZE := Vector2i(940, 720)
const MIN_WINDOW_SIZE := Vector2i(620, 420)
const MAXIMIZED_SIZE := 1.11
const VR_HINT := "Use your workspace in an OpenXR headset."
const LOGIN_LIMITS := {
	"drag": "KDE is still running the old RayLiminal pointer. Until you log out, you cannot drag windows or files from one screen to another in the glasses. Everything else works.",
	"mouse": "KDE was updated but is still running the old version. Until you log out, the mouse cannot reach your screens in the glasses.",
}
const LOCALES := ["", "en", "zh_CN"]
var settings_path := "user://layout.cfg"
var workspace_preview: WorkspacePreview
var language_path := "user://language.cfg"

var workspace := Workspace.new()
var scene := SubViewport.new()
var panel_ids: Array[int] = []
var demo_surfaces: Array[SubViewport] = []
var next_id := 0
var demo_textures: Array[ViewportTexture] = []
var selected := -1
var test_mode := false
var window_sources: Array[Dictionary] = []
var restore_ids: Array[int] = []
var requested_screen_ids: Array[int] = []
var restoring_id := -1
# A share that waits for an answer in the system dialog.
var pending_share := -1
var selected_before_share := -1
var restore_deadline := 0
var profile_dialog: ConfirmationDialog
var recording_shortcut := false
var zoomed_id := -1
var zoomed_layout := PackedFloat32Array()
# Where the user looked when they maximized it.
var zoomed_view := Vector2.ZERO
var checklist: VBoxContainer
var shown_checks: Array[Array] = []
var language := OptionButton.new()
var status := Label.new()
var source_names: Array[String] = []
var desktop_output: SpatialOutput
var desktop_screens: ItemList
var windows_single_window: CheckButton
var windows_output_key := ""
var windows_topology: Array[Rect2i] = []
var windows_output_area := Rect2i()
var next_windows_poll := 0
var shell := Shell.new()
var instance: SingleInstance
var updates := UpdateCheck.new()
var windows_view: TextureRect
var windows_manager_screen := -1
var windows_controls: GlassesControls
var windows_position: Vector2i
var windows_size: Vector2i
var windows_mode: Window.Mode
var vr: VrSession
var vr_button := Button.new()
var vr_status := Label.new()
var angles := Vector2.ZERO
var displays: DisplayPanels
var spacing := 47.0
var save_timer := Timer.new()
var driver_toggle: CheckButton
var driver_pose: RayNeoUsbPose
var driver_message := ""
var driver_live := false
var driver_error := ""


func _ready() -> void:
	test_mode = "--smoke-test" in OS.get_cmdline_user_args()
	var testing := test_mode
	if testing:
		settings_path = "user://smoke-layout-%d.cfg" % Time.get_ticks_usec()
	var language_index := _load_language()
	if OS.get_name() in ["Linux", "Windows"] and not testing and DisplayServer.get_name() != "headless":
		instance = SingleInstance.new(OS.get_environment("XDG_RUNTIME_DIR") if OS.get_name() == "Linux" else OS.get_user_data_dir())
		if not instance.claim():
			_refuse_second_instance()
			return
	if OS.get_name() in ["Linux", "Windows"]:
		# The desktop manager is a responsive layout, with no 1000 × 620 design canvas.
		var window := get_window()
		window.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
		if DisplayServer.get_name() != "headless" and window.mode == Window.MODE_WINDOWED:
			var available := DisplayServer.screen_get_usable_rect(window.current_screen).size
			window.min_size = MIN_WINDOW_SIZE
			window.size = WINDOW_SIZE.min(available) if available.x > 0 and available.y > 0 else WINDOW_SIZE
	# Dialogs are separate windows and do not inherit the theme of this control.
	theme = WorkspaceTheme.make()
	ThemeDB.get_default_theme().merge_with(theme)
	add_child(shell)
	shell.add_brand(APP_ICON)

	scene.size = Vector2i(1280, 720)
	# Only Android shows this image. Elsewhere the output window has its own camera.
	scene.render_target_update_mode = (SubViewport.UPDATE_ALWAYS if test_mode or OS.get_name() == "Android"
		else SubViewport.UPDATE_DISABLED)
	add_child(scene)
	scene.add_child(workspace)
	match OS.get_name():
		"Android": displays = AndroidDisplays.new()
		"Linux": displays = LinuxDisplays.new()
		"Windows": displays = WindowsDisplays.new()
		_: displays = DisplayPanels.new()
	add_child(displays)
	displays.setup(scene, func() -> int: return _panel_id(selected), _show_platform_frame, _restore_platform_panel)
	displays.workspace = workspace
	displays.panel_ids = panel_ids
	displays.workspace_action.connect(_workspace_action)
	displays.change_screen_resolution = _set_screen_resolution
	displays.look_requested.connect(_rotate)
	displays.open_app_requested.connect(_launch_window)
	displays.output_started.connect(_recenter)
	displays.native_screen_mode_changed.connect(_save_native_screen_mode)
	displays.window_title = _window_title
	displays.setup_requested.connect(shell.open_page.bind("setup"))

	_build_workspace_page(shell.add_page("workspace", "Workspace", "layers"))
	_build_settings_page(shell.add_page("settings", "Settings", "tools"), language_index)
	if displays.setup_controls != null:
		shell.add_page("setup", "Setup", "wrench").add_child(displays.setup_controls)
		shell.page_opened.connect(func(id: String) -> void:
			if id == "setup":
				displays.refresh_setup()
		)
	if displays is LinuxDisplays:
		displays.login_needed_changed.connect(_update_login_notice)
		displays.screens_removed.connect(func() -> void:
			# Nor open the saved ones that are still waiting.
			restore_ids.clear()
			requested_screen_ids.clear()
		)
		shell.notice_action.pressed.connect(displays.log_out)
	shell.open_page("settings" if updates.result.visible else "workspace")

	save_timer.one_shot = true
	save_timer.wait_time = 0.3
	save_timer.timeout.connect(_save_layout)
	add_child(save_timer)
	_load_layout()
	status.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	_update_status()
	if testing:
		_smoke_test.call_deferred()


func _refuse_second_instance() -> void:
	set_process(false)
	set_process_input(false)
	theme = WorkspaceTheme.make()
	ThemeDB.get_default_theme().merge_with(theme)
	var window := get_window()
	window.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	window.size = Vector2i(460, 190)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var body := VBoxContainer.new()
	body.custom_minimum_size.x = 400
	body.add_theme_constant_override("separation", 12)
	center.add_child(body)
	body.add_child(Shell.label("RayLiminal is already open", &"CardTitle"))
	body.add_child(Shell.paragraph("Use the window that is open, or close it first."))
	var close := _button(Shell.button_row(body), "Close", get_tree().quit)
	close.theme_type_variation = &"PrimaryButton"
	close.grab_focus()


func _build_workspace_page(page: VBoxContainer) -> void:
	checklist = Shell.card(page, "Before you put the glasses on", "glasses")
	checklist.add_theme_constant_override("separation", 6)
	checklist.get_parent().hide()
	var check_timer := Timer.new()
	check_timer.wait_time = 0.5
	check_timer.autostart = true
	check_timer.timeout.connect(_update_checklist)
	add_child(check_timer)
	var display := Shell.card(page, "Display", "monitor")
	if displays is AndroidDisplays:
		display.add_child(Shell.paragraph("Show your workspace on the glasses or another external display."))
		var row := Shell.button_row(display)
		var choose := _button(row, "Choose display", displays.open_menu)
		choose.theme_type_variation = &"PrimaryButton"
		choose.icon = Icons.get_icon("monitor")
		displays.trackpad_button.icon = Icons.get_icon("trackpad")
		row.add_child(displays.trackpad_button)
	else:
		display.add_child(Shell.paragraph("Choose the glasses or another display to show your workspace on."))
		if not displays is LinuxDisplays:
			_build_desktop_output()
		display.add_child(displays.display_controls)

	var columns := GridContainer.new()
	columns.add_theme_constant_override("h_separation", 14)
	columns.add_theme_constant_override("v_separation", 14)
	columns.resized.connect(func() -> void: columns.columns = mini(2, columns.get_child_count()) if columns.size.x >= 560 else 1)
	page.add_child(columns)
	status.theme_type_variation = &"QuietLabel"
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.x = 160
	if OS.get_name() in ["Linux", "Android", "Windows"]:
		var tracking := Shell.card(columns, "Glasses tracking", "glasses")
		driver_pose = RayNeoUsbPose.new()
		driver_toggle = CheckButton.new()
		driver_toggle.tooltip_text = "Glasses tracking"
		driver_toggle.toggled.connect(_set_driver_tracking)
		Shell.row_of(tracking).add_child(driver_toggle)
		tracking.add_child(status)
		if displays is LinuxDisplays:
			displays.allow_tracking.theme_type_variation = &"PrimaryButton"
			displays.allow_tracking.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
			tracking.add_child(displays.allow_tracking)
			displays.tracking_setup_changed.connect(_update_status)
	else:
		page.add_child(status)
	if OS.get_name() in ["Linux", "Windows"]:
		vr = VrSession.new()
		vr.adapter = displays
		add_child(vr)
		vr.changed.connect(_vr_changed)
		vr.recentered.connect(func() -> void:
			workspace.keep_view = true
			_center_zoomed()
		)
		var headset := Shell.card(columns, "VR headset", "headset")
		vr_status.theme_type_variation = &"QuietLabel"
		vr_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		vr_status.custom_minimum_size.x = 160
		vr_status.text = VR_HINT
		headset.add_child(vr_status)
		vr_button.text = "Enter VR"
		vr_button.pressed.connect(_toggle_vr)
		Shell.button_row(headset).add_child(vr_button)
		if "--vr" in OS.get_cmdline_user_args() or "--vr" in OS.get_cmdline_args():
			_start_vr_from_cli.call_deferred()
	else:
		vr_status.free()
		vr_button.free()
	if displays is LinuxDisplays or displays is AndroidDisplays or displays is WindowsDisplays:
		_setup_preview(page)


func _has_glasses_display() -> bool:
	if displays is AndroidDisplays:
		return displays.java != null and not displays.java.externalDisplays().is_empty()
	var list: ItemList = desktop_screens if desktop_screens != null else displays.screens
	return list.item_count > 1


## Saved screens count too. They open together with the view.
func _has_usable_panel() -> bool:
	return panel_ids.any(func(id: int) -> bool:
		return id in restore_ids or id in requested_screen_ids or not displays.has_launch_failed(id))


## What the user needs before the glasses are of use, as the arguments of Shell.check.
func _checks() -> Array[Array]:
	var android := displays is AndroidDisplays
	var presenting := _is_output_visible()
	var connected := presenting or _has_glasses_display()
	var checks: Array[Array] = []
	if connected:
		checks.append([true, "Glasses or another display connected"])
	else:
		checks.append([false, "Connect the glasses", "Plug them in over USB-C." if android
			else "Plug them in over USB-C and extend the desktop to them. A mirrored picture does not work."])

	if driver_toggle != null:
		if driver_live:
			checks.append([true, "Tracking is live"])
		elif not _driver_tracking_enabled() and driver_error.is_empty():
			checks.append([true, "Tracking is off, so the view stays still", "", "Turn on", driver_toggle.set_pressed.bind(true)])
		elif displays is LinuxDisplays and displays.allow_tracking.visible:
			checks.append([false, "Tracking is not live yet", status.text, "Allow glasses tracking",
				displays._run_setup.bind(LinuxDisplays.TRACKING_SETUP)])
		elif not _driver_tracking_enabled():
			checks.append([false, "Tracking is not live yet", status.text, "Turn on", driver_toggle.set_pressed.bind(true)])
		else:
			checks.append([false, "Tracking is not live yet", status.text])

	if displays.view_hidden:
		checks.append([false, "Everything in the glasses is hidden", "", "Show again", _set_view_hidden.bind(false)])
	elif presenting:
		checks.append([true, "The workspace is on the display"])
	elif android:
		checks.append([false, "Show the workspace", "", "Choose display", displays.open_menu])
	else:
		checks.append([false, "Show the workspace", "", "Present 3D scene",
			Callable() if not connected else displays._present if displays is LinuxDisplays else _present_desktop])

	if _has_usable_panel():
		checks.append([true, "App ready" if android else "Screen ready"])
	elif android:
		checks.append([false, "Open an app", "Choose Open app in the toolbar in the glasses."])
	elif displays is WindowsDisplays and not displays.driver_ready:
		checks.append([false, "Add a screen", "The virtual display driver is required to add screens.", "Open Setup", shell.open_page.bind("setup")])
	elif displays is LinuxDisplays and not (displays.missing_dependencies.is_empty() and displays.dependency_problem.is_empty()):
		checks.append([false, "Add a screen", "Open Setup and install the required components first.", "Open Setup", shell.open_page.bind("setup")])
	else:
		checks.append([false, "Add a screen", "", displays.open_label(), _launch_window.bind(displays.SCREEN, "")])
	return checks


func _update_checklist() -> void:
	var checks := _checks()
	if checks == shown_checks:
		# Only now, so that the list does not flash up while a remembered view starts. A headset needs none of it.
		checklist.get_parent().visible = not checks.all(func(line: Array) -> bool: return line[0]) and (vr == null or not vr.active)
		return
	shown_checks = checks
	for line in checklist.get_children().slice(1):
		line.free()
	for line in checks:
		Shell.check.callv([checklist] + line)


func _build_desktop_output() -> void:
	desktop_output = SpatialOutput.new()
	desktop_output.title = "RayLiminal Spatial Output"
	desktop_output.visible = false
	desktop_output.force_native = true
	desktop_output.controls.adapter = displays
	add_child(desktop_output)
	desktop_screens = ItemList.new()
	var contents := displays.build_display_controls(desktop_screens, _present_desktop, _stop_desktop_output)
	if displays is WindowsDisplays:
		desktop_output.always_on_top = true
		desktop_output.shortcut_closes = true
		displays.output = desktop_output
		desktop_output.stopped.connect(func() -> void: windows_output_key = "")
		windows_single_window = CheckButton.new()
		windows_single_window.text = "Single-window output"
		windows_single_window.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		windows_single_window.button_pressed = displays.output_preferences.get_value("windows", "single_window", false)
		contents.add_child(windows_single_window)
		windows_single_window.toggled.connect(func(enabled: bool) -> void:
			displays.output_preferences.set_value("windows", "single_window", enabled)
			displays.output_preferences.save("user://display.cfg")
		)
		displays.prepare_setup()
	_refresh_desktop_screens()


func _build_settings_page(page: VBoxContainer, language_index: int) -> void:
	if displays is LinuxDisplays or displays is AndroidDisplays or displays is WindowsDisplays:
		_setup_capture(Shell.card(page, "New screens", "screen_add"))
	_setup_shortcuts(Shell.card(page, "Workspace shortcuts", "keyboard"))
	language.add_item("System language")
	language.add_item("English")
	language.add_item("简体中文")
	language.select(language_index)
	language.item_selected.connect(_change_language)
	Shell.setting(Shell.card(page, "Interface", "globe"), "Language", "", language)
	if displays is LinuxDisplays and displays.managed_desktop:
		updates.restart_note = "RayLiminal will restart and its screens will close. Your apps stay open."
	updates.installer.ready_to_restart.connect(_close_for_update)
	add_child(updates)
	updates.build(Shell.card(page, "Updates", "download"))


func _close_for_update() -> void:
	if not save_timer.is_stopped():
		_save_layout()
	get_tree().quit()


## Setup replaced the pointer, but KWin keeps running the old one until the next login.
func _update_login_notice() -> void:
	if displays.login_needed.is_empty():
		shell.hide_notice()
		return
	shell.show_notice("Log out and back in to finish setup", LOGIN_LIMITS[displays.login_needed], "Log out…", "logout")


func _setup_preview(page: VBoxContainer) -> void:
	var body := Shell.card(page, "Preview", "eye")
	var toggle := CheckButton.new()
	toggle.text = "Show preview"
	toggle.button_pressed = displays.output_preferences.get_value("interface", "preview", false) == true
	Shell.row_of(body).add_child(toggle)
	_set_preview(body, toggle.button_pressed)
	toggle.toggled.connect(func(enabled: bool) -> void:
		displays.output_preferences.set_value("interface", "preview", enabled)
		displays.output_preferences.save("user://display.cfg")
		_set_preview(body, enabled)
		if enabled:
			# The picture gets its place in the next layout pass.
			await get_tree().process_frame
			shell.pages["workspace"].ensure_control_visible(workspace_preview)
	)


func _set_preview(body: VBoxContainer, enabled: bool) -> void:
	if enabled and workspace_preview == null:
		workspace_preview = WorkspacePreview.new()
		workspace_preview.can_pan = _preview_can_pan
		workspace_preview.panned.connect(_rotate)
		workspace_preview.custom_minimum_size.y = 220
		body.add_child(workspace_preview)
		workspace_preview.setup(scene)
	if workspace_preview != null:
		workspace_preview.set_enabled(enabled)
	# The picture uses whatever height the page has left.
	body.get_parent().size_flags_vertical = Control.SIZE_EXPAND_FILL if enabled else Control.SIZE_FILL


func _preview_can_pan() -> bool:
	return not _driver_tracking_enabled() and (vr == null or not vr.active)


func _load_language() -> int:
	var config := ConfigFile.new()
	config.load(language_path)
	var code := str(config.get_value("interface", "language", ""))
	var index := maxi(LOCALES.find(code), 0)
	# The option items are added in _ready; initialize the locale before creating controls.
	_apply_language(index)
	return index


func _change_language(index: int) -> void:
	var config := ConfigFile.new()
	config.set_value("interface", "language", LOCALES[index])
	var saved := config.save(language_path) == OK
	_apply_language(index)
	if not saved:
		status.text = tr("Language preference could not be saved.")


func _apply_language(index: int) -> void:
	var code: String = LOCALES[index]
	if code.is_empty():
		code = "zh_CN" if OS.get_locale_language() == "zh" else "en"
	TranslationServer.set_locale(code)


func _setup_shortcuts(body: VBoxContainer) -> void:
	var labels := {"layout": "Toggle layout mode", "recenter": "Recenter",
		"maximize": "Maximize or restore", "open": displays.open_label(), "hide": "Hide everything"}
	var bindings := {}
	var hint := Shell.paragraph("Click a key to change it.")
	body.add_child(hint)
	if displays is WindowsDisplays:
		body.add_child(Shell.paragraph("While the workspace is on the glasses, these also work in other apps: Ctrl+Alt+Shift+R recenters, M maximizes, F follows your head, and H hides everything."))
	elif displays is LinuxDisplays and displays.managed_desktop:
		body.add_child(Shell.paragraph("While the workspace is on the glasses, these also work in other apps: Meta+Shift+C recenters, M maximizes, F follows your head, and H hides everything. You can change them in the KDE System Settings."))
	var stop_recording := func(button: Button, message: String) -> void:
		recording_shortcut = false
		button.set_meta("recording", false)
		hint.text = message
	for action: String in labels:
		var button := Button.new()
		button.text = OS.get_keycode_string(displays.shortcuts[action])
		Shell.setting(body, labels[action], "", button)
		bindings[action] = button
		button.pressed.connect(func() -> void:
			hint.text = "Press a shortcut"
			recording_shortcut = true
			button.set_meta("recording", true)
		)
		button.focus_exited.connect(func() -> void:
			if button.get_meta("recording", false):
				stop_recording.call(button, "Click a key to change it.")
		)
		button.gui_input.connect(func(event: InputEvent) -> void:
			if not button.get_meta("recording", false) or not event is InputEventKey or not event.pressed or event.echo:
				return
			button.accept_event()
			if event.keycode in [KEY_SHIFT, KEY_CTRL, KEY_ALT, KEY_META, KEY_NONE]:
				return
			if event.keycode == KEY_ESCAPE:
				stop_recording.call(button, "Click a key to change it.")
			elif displays.bind_shortcut(action, event.get_keycode_with_modifiers()):
				stop_recording.call(button, "Click a key to change it.")
				button.text = OS.get_keycode_string(displays.shortcuts[action])
			else:
				hint.text = "That shortcut is already in use."
		)
	_button(Shell.button_row(body), "Reset shortcuts", func() -> void:
		displays.reset_shortcuts()
		for action: String in bindings:
			bindings[action].text = OS.get_keycode_string(displays.shortcuts[action])
	).icon = Icons.get_icon("reset")


func _setup_capture(body: VBoxContainer) -> void:
	var preferences := ConfigFile.new()
	preferences.load("user://capture.cfg")
	var resolution := OptionButton.new()
	for size: Vector2i in DisplayPanels.CAPTURE_SIZES:
		resolution.add_item("%d × %d" % [size.x, size.y])
	resolution.select(clampi(int(preferences.get_value("capture", "size", 2)), 0, resolution.item_count - 1))
	var rate := OptionButton.new()
	for fps: int in DisplayPanels.CAPTURE_RATES:
		rate.add_item("%d FPS" % fps)
	rate.select(DisplayPanels.CAPTURE_RATES.find(DisplayPanels.saved_rate(preferences)))
	Shell.setting(body, "Resolution", "Default resolution for new screens", resolution)
	Shell.setting(body, "Frame rate", "Capture frame rate for new windows", rate)
	var note := Shell.paragraph(displays.high_rate_note())
	note.visible = displays.capture_rate > 60 and not note.text.is_empty()
	body.add_child(note)
	displays.capture_size = DisplayPanels.CAPTURE_SIZES[resolution.selected]
	displays.capture_rate = DisplayPanels.CAPTURE_RATES[rate.selected]
	resolution.item_selected.connect(func(index: int) -> void:
		displays.capture_size = DisplayPanels.CAPTURE_SIZES[index]
		preferences.set_value("capture", "size", index)
		preferences.save("user://capture.cfg")
	)
	rate.item_selected.connect(func(index: int) -> void:
		displays.capture_rate = DisplayPanels.CAPTURE_RATES[index]
		note.visible = displays.capture_rate > 60 and not note.text.is_empty()
		preferences.set_value("capture", "fps", displays.capture_rate)
		preferences.save("user://capture.cfg")
	)


func _window_title(id: int) -> String:
	var index := panel_ids.find(id)
	return str(window_sources[index].get("label", "")) if index >= 0 else ""


func _launch_window(app: String, label: String) -> void:
	var share: bool = app in [displays.DESKTOP_WINDOW, displays.DESKTOP_MONITOR]
	_check_pending_share()
	if share and pending_share >= 0:
		# The dialog is on the desktop, where it is easy to miss. Another one would add a second window.
		return
	_restore_zoom()
	var previous := _panel_id(selected)
	_add_panel({"type": "app", "app": app, "label": label if app != displays.SCREEN else _screen_label()})
	selected = panel_ids.size() - 1
	if app == displays.SCREEN:
		# Screens open one after the other.
		requested_screen_ids.append(panel_ids[selected])
	else:
		displays.launch_app_panel(panel_ids[selected], app)
		if share:
			pending_share = panel_ids[selected]
			selected_before_share = previous
	if not app.begins_with("rayliminal:"):
		displays.remember_app(app)
	save_timer.start()


func _reopen_app(index: int) -> void:
	if index >= 0 and index < panel_ids.size() and window_sources[index].get("type") == "app":
		var source := window_sources[index]
		displays.restore_app_panel(panel_ids[index], source["app"], source.get("portrait") == true)


## A share that was cancelled in the dialog leaves no empty window behind.
func _check_pending_share() -> void:
	var index := panel_ids.find(pending_share)
	if index < 0 or displays.is_live_panel(pending_share):
		pending_share = -1
	elif displays.has_launch_failed(pending_share):
		pending_share = -1
		_delete_panel(index)
		if panel_ids.has(selected_before_share):
			selected = panel_ids.find(selected_before_share)
			_update_status()


func _screen_label() -> String:
	var used := window_sources.map(func(source: Dictionary) -> String: return str(source.get("label", "")))
	var number := 1
	while tr("Screen %d") % number in used:
		number += 1
	return tr("Screen %d") % number


func _panel_id(index: int) -> int:
	return panel_ids[index] if index >= 0 and index < panel_ids.size() else -1


func _workspace_action(action: String, index: int) -> void:
	if displays.view_hidden and action in ["select", "maximize", "follow"]:
		# Plasma and global shortcuts still send these, but all must come back as it was.
		return
	match action:
		"select":
			# The other windows are hidden while one is maximized. Bring them back first.
			if _panel_id(index) != zoomed_id:
				_restore_zoom()
			selected = index
		"delete": _delete_panel(index)
		"edit": save_timer.start()
		"recenter": _recenter()
		"stop_output": _stop_desktop_output()
		"hide": _set_view_hidden(not displays.view_hidden)
		"maximize": _toggle_zoom(index)
		"follow": _toggle_follow(index)
		"turn": _turn_window(index)
		"reopen": _reopen_app(index)
		"profiles": _open_profiles()
		"reset": _reset_layout()
		"spacing": _set_spacing(clampf(spacing + index, 42, 67))


## Only the glasses can show the room. A headset would just go dark.
func _set_view_hidden(hidden: bool) -> void:
	hidden = hidden and _is_output_visible() and (vr == null or not vr.active)
	if hidden == displays.view_hidden:
		return
	displays.set_view_hidden(hidden)
	_update_visibility()
	if is_instance_valid(profile_dialog):
		profile_dialog.visible = not hidden
	if hidden and displays is WindowsDisplays:
		# An app on a virtual screen can have the keyboard.
		displays.output.grab_focus()


func _update_visibility() -> void:
	for index in range(panel_ids.size()):
		workspace.panels[index].visible = not displays.view_hidden and zoomed_id in [-1, panel_ids[index]]


func _delete_panel(index: int) -> void:
	if index < 0:
		index = selected
	if index < 0 or index >= panel_ids.size():
		return
	_restore_zoom()
	var id := panel_ids[index]
	var kept := _panel_id(selected)
	panel_ids.remove_at(index)
	window_sources.remove_at(index)
	restore_ids.erase(id)
	requested_screen_ids.erase(id)
	if restoring_id == id:
		restoring_id = -1
	if displays != null:
		displays.stop_app_panel(id)
		displays.captured.erase(id)
		displays.screen_sizes.erase(id)
	workspace.remove_panel(index)
	if is_instance_valid(demo_surfaces[index]):
		demo_surfaces[index].queue_free()
	demo_surfaces.remove_at(index)
	demo_textures.remove_at(index)
	source_names.remove_at(index)
	selected = panel_ids.find(kept) if panel_ids.has(kept) else mini(index, panel_ids.size() - 1)
	_update_status()
	save_timer.start()


func _add_panel(source: Dictionary = {}) -> void:
	_set_view_hidden(false)
	var index := workspace.panels.size()
	workspace.add_panel()
	panel_ids.append(next_id)
	next_id += 1
	if source.get("type") == "app":
		var size: Variant = source.get("resolution")
		if size not in DisplayPanels.CAPTURE_SIZES:
			size = displays.capture_size
		displays.screen_sizes[panel_ids[index]] = size
	window_sources.append(source)
	source_names.append("Demo" if test_mode else str(source.get("label", "")))
	if not test_mode:
		demo_surfaces.append(null)
		demo_textures.append(null)
		return
	var surface := SubViewport.new()
	surface.disable_3d = true
	surface.size = DemoPanel.SURFACE
	surface.render_target_update_mode = SubViewport.UPDATE_ONCE
	var demo := DemoPanel.new()
	demo.panel_index = index
	surface.add_child(demo)
	add_child(surface)
	var texture := surface.get_texture()
	demo_surfaces.append(surface)
	demo_textures.append(texture)
	workspace.set_panel_texture(index, texture)


func _button(row: Container, caption: String, action: Callable) -> Button:
	var button := Button.new()
	button.text = caption
	button.pressed.connect(action)
	row.add_child(button)
	return button


func _selected_desktop_screen() -> Dictionary:
	var selection := desktop_screens.get_selected_items()
	return desktop_screens.get_item_metadata(selection[0]) if not selection.is_empty() else {}


func _refresh_desktop_screens() -> void:
	var previous := _selected_desktop_screen()
	var excluded: Array[int] = displays.virtual_output_screens() if displays is WindowsDisplays else []
	desktop_screens.clear()
	var current := get_window().current_screen
	var suggested := 0
	var matching := -1
	for index in range(DisplayServer.get_screen_count()):
		if index in excluded:
			continue
		var area := _desktop_screen_rect(index)
		var item := displays.add_screen_item(desktop_screens, index, area.size, {"index": index, "area": area})
		if desktop_screens.get_item_metadata(suggested).index == current:
			suggested = item
		if previous.get("area") == area:
			matching = item
	if desktop_screens.item_count > 0:
		desktop_screens.select(matching if matching >= 0 else suggested)


func _desktop_screen_rect(index: int) -> Rect2i:
	return Rect2i(DisplayServer.screen_get_position(index), DisplayServer.screen_get_size(index))


func _present_desktop() -> void:
	var original := _selected_desktop_screen()
	_refresh_desktop_screens()
	if original.is_empty() or _selected_desktop_screen() != original:
		return
	var target: int = original.index
	if displays is WindowsDisplays:
		windows_output_key = displays.output_key(target)
	_present_desktop_screen(target)


func _present_desktop_screen(target: int) -> void:
	if displays is WindowsDisplays:
		windows_output_area = _desktop_screen_rect(target)
		displays.prepare_output(target)
		var adapter_name := RenderingServer.get_video_adapter_name()
		var manager_screen := get_window().current_screen if windows_view == null or not windows_view.visible else windows_manager_screen
		if target == manager_screen or windows_single_window.button_pressed or adapter_name.contains("Microsoft Basic Render Driver") \
				or "--single-window-output" in OS.get_cmdline_user_args():
			_present_windows_in_main_window(target)
			return
	desktop_output.present(scene, target)
	if displays is WindowsDisplays:
		desktop_output.grab_focus()


## The Windows software renderer can leave a second native viewport blank.
func _present_windows_in_main_window(target: int) -> void:
	var window := get_window()
	if windows_view == null or not windows_view.visible:
		windows_manager_screen = window.current_screen
		windows_position = window.position
		windows_size = window.size
		windows_mode = window.mode
	desktop_output.stop(false)
	if windows_view == null:
		windows_view = TextureRect.new()
		windows_view.texture = scene.get_texture()
		windows_view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		windows_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(windows_view)
		windows_view.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		windows_controls = GlassesControls.new()
		windows_controls.adapter = displays
		windows_controls.camera = scene.get_camera_3d()
		windows_controls.draw_cursor = false
		windows_view.add_child(windows_controls)
		windows_view.resized.connect(_resize_windows_view)
		window.focus_exited.connect(windows_controls.cancel_drag)
	shell.hide()
	if workspace_preview != null:
		workspace_preview.set_enabled(false)
	windows_view.show()
	displays.output = window
	window.mode = Window.MODE_WINDOWED
	window.current_screen = target
	window.mode = Window.MODE_FULLSCREEN
	_resize_windows_view()
	scene.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	windows_controls.reset_pointer.call_deferred()


func _resize_windows_view() -> void:
	if windows_view.visible:
		scene.size = Vector2i(windows_view.size).max(Vector2i(2, 2))


func _stop_desktop_output(forget := true) -> void:
	if forget:
		windows_output_key = ""
	if windows_view == null or not windows_view.visible:
		desktop_output.stop(forget)
		return
	windows_controls.cancel_drag()
	windows_controls.close_menu()
	windows_view.hide()
	shell.show()
	if workspace_preview != null:
		workspace_preview.set_enabled(displays.output_preferences.get_value("interface", "preview", false) == true)
	scene.render_target_update_mode = SubViewport.UPDATE_DISABLED
	displays.output = desktop_output
	var window := get_window()
	window.mode = Window.MODE_WINDOWED
	window.size = windows_size
	window.position = windows_position
	window.mode = windows_mode


func _check_windows_output() -> void:
	var now := Time.get_ticks_msec()
	if now < next_windows_poll:
		return
	next_windows_poll = now + 350
	var next: Array[Rect2i] = []
	for screen in range(DisplayServer.get_screen_count()):
		next.append(_desktop_screen_rect(screen))
	if next == windows_topology:
		return
	windows_topology = next
	_refresh_desktop_screens()
	var active: bool = displays.is_output_active()
	if windows_output_key.is_empty():
		if active and windows_output_area not in windows_topology:
			_stop_desktop_output(false)
		return
	var target: int = displays.screen_for_output(windows_output_key)
	if active and target >= 0 and displays.output.current_screen == target and windows_output_area == next[target]:
		return
	if active:
		_stop_desktop_output(false)
	if target >= 0:
		_present_desktop_screen(target)


func _process(delta: float) -> void:
	if displays is WindowsDisplays:
		_check_windows_output()
	_check_pending_share()
	_restore_next_app()
	if displays.view_hidden and not _is_output_visible():
		_set_view_hidden(false)
	if displays.stop_button != null:
		displays.stop_button.disabled = not _is_output_visible()
	if _driver_tracking_enabled():
		_poll_driver_pose()
	workspace.update_follow(_view_basis(), delta)


func _is_output_visible() -> bool:
	var output: Window = desktop_output if desktop_output != null else displays.workspace_window()
	return (is_instance_valid(output) and output.visible) or displays.is_output_active()


func _view_basis() -> Basis:
	return vr.head_basis() if vr != null and vr.active else workspace.camera.global_basis


func _toggle_follow(index: int) -> void:
	if index < 0 or index >= panel_ids.size():
		return
	if workspace.followed() >= 0:
		# The place it had before it was maximized must not replace the one it gets now.
		_restore_zoom()
	workspace.follow(-1 if workspace.followed() == index else index, _view_basis())
	save_timer.start()


## The window itself becomes tall or wide as soon as its picture does.
func _turn_window(index: int) -> void:
	if index < 0 or index >= panel_ids.size() or not displays.can_turn_window(panel_ids[index]):
		return
	var portrait: bool = not workspace.is_portrait(index)
	var id := panel_ids[index]
	displays.turn_window(id, portrait)
	if not displays.owns_screen_mode(id):
		window_sources[index]["portrait"] = portrait
		save_timer.start()


func _set_screen_resolution(id: int, size: Vector2i) -> bool:
	var index := panel_ids.find(id)
	if index < 0 or size not in DisplayPanels.CAPTURE_SIZES or not displays.can_resize_window(id):
		return false
	if not displays.resize_window(id, size):
		return false
	if not displays.owns_screen_mode(id):
		displays.screen_sizes[id] = size
		save_timer.start()
	return true


func _save_native_screen_mode(id: int, resolution: Vector2i, portrait: bool) -> void:
	var index := panel_ids.find(id)
	if index >= 0:
		window_sources[index]["portrait"] = portrait
		if resolution in DisplayPanels.CAPTURE_SIZES:
			displays.screen_sizes[id] = resolution
		save_timer.start()


func _driver_tracking_enabled() -> bool:
	return driver_toggle != null and driver_toggle.button_pressed


func _set_driver_tracking(enabled: bool) -> void:
	driver_error = ""
	driver_message = ""
	driver_live = false
	_clear_tracking_notice()
	if enabled:
		if workspace_preview != null:
			workspace_preview.cancel_pan()
		var error: Error = driver_pose.start()
		if error != OK:
			driver_error = driver_pose.localized_message()
			driver_toggle.set_pressed_no_signal(false)
			_update_status()
			return
	if not enabled:
		driver_pose.stop()
		_recenter()
	_update_status()


func _poll_driver_pose() -> void:
	var was_live: bool = driver_pose.is_live()
	var pose: Variant = driver_pose.poll()
	if pose != null:
		workspace.set_head_pose(pose)
		if not was_live:
			workspace.recenter()
			_center_zoomed()
	var live: bool = driver_pose.is_live()
	var message := driver_pose.localized_message()
	if live != driver_live or message != driver_message:
		driver_live = live
		driver_message = message
		_clear_tracking_notice()
		_update_status()


func _clear_tracking_notice() -> void:
	if displays is LinuxDisplays and displays.setup_pid <= 0:
		displays.tracking_notice = ""


func _rotate(degrees: Vector2) -> void:
	if _driver_tracking_enabled():
		return
	angles.x = wrapf(angles.x + degrees.x, -180.0, 180.0)
	angles.y = clampf(angles.y + degrees.y, -50.0, 50.0)
	var yaw := Quaternion(Vector3.UP, deg_to_rad(angles.x))
	var pitch := Quaternion(Vector3.RIGHT, deg_to_rad(angles.y))
	workspace.set_head_pose(yaw * pitch)


func _input(event: InputEvent) -> void:
	if windows_view != null and windows_view.visible:
		if desktop_output._is_close_shortcut(event):
			_stop_desktop_output()
			get_viewport().set_input_as_handled()
		elif not (is_instance_valid(profile_dialog) and profile_dialog.visible):
			if windows_controls.handle_event(event):
				get_viewport().set_input_as_handled()
			elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
				_stop_desktop_output()
				get_viewport().set_input_as_handled()
		return
	if is_instance_valid(vr) and vr.active and is_instance_valid(vr.controls):
		var hovered := get_viewport().gui_get_hovered_control()
		if (hovered is BaseButton or hovered is LineEdit or hovered is ItemList or recording_shortcut
				or (is_instance_valid(profile_dialog) and profile_dialog.visible)):
			if event is InputEventMouseButton and not event.pressed:
				vr.controls.cancel_input()
			return
		var desktop_size := get_viewport_rect().size
		if desktop_size.x > 0 and desktop_size.y > 0 and vr.controls.handle_desktop_input(event, desktop_size):
			get_viewport().set_input_as_handled()


func _start_vr_from_cli() -> void:
	if _vr_needs_renderer_restart():
		if "--vr-restarted" in OS.get_cmdline_user_args():
			# Godot fell back to OpenGL again. Another restart would only repeat that.
			_vr_changed(false, "VR needs a Vulkan graphics driver. Returned to desktop mode.")
		else:
			_restart_for_vr()
	else:
		vr.start(scene.find_world_3d())


func _toggle_vr() -> void:
	if vr.active:
		vr.stop()
	elif _vr_needs_renderer_restart():
		var confirmation := ConfirmationDialog.new()
		confirmation.title = tr("Enter VR")
		confirmation.ok_button_text = tr("Enter VR")
		confirmation.dialog_text = tr("RayLiminal needs to restart with the Mobile renderer to enter VR. Open app panels will close.")
		confirmation.confirmed.connect(_restart_for_vr)
		confirmation.canceled.connect(confirmation.queue_free)
		add_child(confirmation)
		confirmation.popup_centered()
	else:
		vr.start(scene.find_world_3d())


func _vr_needs_renderer_restart() -> bool:
	return DisplayServer.get_name() != "headless" and RenderingServer.get_current_rendering_method() == "gl_compatibility"


func _restart_for_vr() -> void:
	_save_layout()
	var args := PackedStringArray()
	if OS.has_feature("editor"):
		args.append_array(["--path", ProjectSettings.globalize_path("res://")])
	args.append_array(["--rendering-method", "mobile", "--xr-mode", "on", "--", "--vr", "--vr-restarted"])
	for argument in OS.get_cmdline_user_args():
		if argument not in args:
			args.append(argument)
	OS.set_restart_on_exit(true, args)
	get_tree().quit()


func _vr_changed(active: bool, message: String) -> void:
	vr_button.text = "Exit VR" if active else "Enter VR"
	vr_status.text = message if not message.is_empty() else VR_HINT
	if active:
		_set_view_hidden(false)


func _recenter() -> void:
	if vr != null and vr.active:
		vr.recenter()
	if _driver_tracking_enabled():
		workspace.recenter()
	else:
		# Without tracking, return to the straight-ahead pose.
		angles = Vector2.ZERO
		workspace.set_head_pose(Quaternion.IDENTITY)
		workspace.recenter()
	_center_zoomed()


func _center_zoomed() -> void:
	zoomed_view = Vector2.ZERO
	var index := panel_ids.find(zoomed_id)
	if index >= 0:
		workspace.set_layout(index, _zoom_layout(index))


func _update_status() -> void:
	var message := tr("Turn your head to look around the workspace." if _driver_tracking_enabled() else "Connect the glasses over USB, then turn this on to look around by moving your head.")
	if not driver_message.is_empty():
		message = tr(driver_message)
	if not driver_error.is_empty():
		message = tr(driver_error)
	if displays is LinuxDisplays:
		var notice: String = displays.tracking_notice
		var denied := _driver_tracking_enabled() and driver_pose.message == RayNeoUsbPose.PERMISSION_DENIED
		displays.allow_tracking.visible = denied and notice != LinuxDisplays.TRACKING_READY
		if not notice.is_empty() and not driver_live:
			message = tr(notice)
	status.text = message


func _reset_layout() -> void:
	_restore_zoom()
	spacing = 47.0
	workspace.set_spacing(spacing)
	workspace.follow(-1)
	workspace.reset_layout()
	_save_layout()


func _dialog_host() -> Node:
	# A dialog inside a hidden window never appears, for example in VR without a second display.
	var output: Window = desktop_output if desktop_output != null else displays.workspace_window()
	return output if is_instance_valid(output) and output.visible else self


func _show_platform_frame(id: int, texture: Texture2D, ratio := 0.0) -> void:
	var index := panel_ids.find(id)
	if index < 0:
		return
	var shape := workspace.panel_size(index)
	workspace.set_panel_texture(index, texture, ratio)
	if shape != workspace.panel_size(index):
		if zoomed_id >= 0:
			var zoomed := panel_ids.find(zoomed_id)
			workspace.set_layout(zoomed, _zoom_layout(zoomed))
		save_timer.start()
	if source_names[index] != "Live display":
		source_names[index] = "Live display"
		if selected == index:
			_update_status()


func _restore_platform_panel(id: int) -> void:
	var index := panel_ids.find(id)
	if index >= 0:
		_restore_panel(index)


func _restore_demo() -> void:
	_restore_panel(selected)


func _restore_panel(index: int) -> void:
	workspace.set_panel_texture(index, demo_textures[index])
	source_names[index] = "Demo" if test_mode else str(window_sources[index].get("label", ""))
	if selected == index:
		_update_status()


func _load_layout(config: ConfigFile = null) -> void:
	if config == null:
		config = ConfigFile.new()
		config.load(settings_path)
	var saved_spacing: Variant = config.get_value("workspace", "spacing", 47.0)
	spacing = 47.0
	if (saved_spacing is float or saved_spacing is int) and is_finite(float(saved_spacing)):
		spacing = clampf(float(saved_spacing), 42.0, 67.0)
	var saved_count: Variant = config.get_value("workspace", "panel_count", 0)
	var saved_keys := config.get_section_keys("panels") if config.has_section("panels") else PackedStringArray()
	var count := mini(saved_count, saved_keys.size()) if saved_count is int and saved_count > 0 else 0
	var saved_indexes: Array[int] = []
	if test_mode:
		while workspace.panels.size() < count:
			_add_panel()
		for index in range(count):
			saved_indexes.append(index)
	else:
		for index in range(count):
			var source: Variant = config.get_value("sources", str(index), {})
			if not source is Dictionary:
				continue
			if source.get("type") == "app" and source.get("app") is String:
				var app: String = displays.saved_app(source["app"])
				if app != source["app"]:
					source["app"] = app
					source["label"] = _screen_label()
				_add_panel(source)
				restore_ids.append(panel_ids[-1])
			else:
				continue
			saved_indexes.append(index)
		selected = 0 if not panel_ids.is_empty() else -1
	var slots: Variant = config.get_value("workspace", "layout_slots", [])
	if slots is Array:
		# Skipped windows, such as images from older versions, must not move the remaining ones.
		var unique := {}
		for index in saved_indexes:
			if index < slots.size() and slots[index] is int and slots[index] >= 0:
				unique[slots[index]] = true
		if unique.size() == workspace.panels.size():
			workspace.layout_slots.assign(unique.keys())
	var shapes: Variant = config.get_value("workspace", "shapes", PackedFloat32Array())
	if shapes is PackedFloat32Array:
		for index in range(saved_indexes.size()):
			if saved_indexes[index] < shapes.size():
				workspace.set_shape(index, shapes[saved_indexes[index]])
	workspace.set_spacing(spacing)
	for index in range(saved_indexes.size()):
		var values: Variant = config.get_value("panels", str(saved_indexes[index]), PackedFloat32Array())
		if values is PackedFloat32Array:
			workspace.set_layout(index, values)
	var following: Variant = config.get_value("workspace", "follow", -1)
	if following is int and saved_indexes.has(following):
		workspace.follow(saved_indexes.find(following), _view_basis())
		var anchor: Variant = config.get_value("workspace", "follow_anchor", Vector2.ZERO)
		workspace.follow_anchor = anchor if anchor is Vector2 and anchor.is_finite() else Vector2.ZERO


func _restore_next_app() -> void:
	var pending := requested_screen_ids
	if pending.is_empty():
		if not (_is_output_visible() or (vr != null and vr.active)):
			return
		pending = restore_ids
	var now := Time.get_ticks_msec()
	if (panel_ids.has(restoring_id) and not displays.is_live_panel(restoring_id)
			and not displays.has_launch_failed(restoring_id) and now < restore_deadline):
		return
	restoring_id = -1
	while not pending.is_empty():
		var id: int = pending.pop_front()
		var index := panel_ids.find(id)
		if index >= 0:
			var source := window_sources[index]
			displays.restore_app_panel(id, source["app"], source.get("portrait") == true)
			restoring_id = id
			restore_deadline = now + 120000
			return


func _toggle_zoom(index: int) -> void:
	if index < 0 or index >= panel_ids.size():
		return
	var id := panel_ids[index]
	var restore := zoomed_id == id
	_restore_zoom()
	if restore:
		return
	zoomed_id = id
	zoomed_layout = workspace.layouts[index].duplicate()
	zoomed_view = workspace.view_angles(_view_basis())
	_update_visibility()
	workspace.set_layout(index, _zoom_layout(index))


func _zoom_layout(index: int) -> PackedFloat32Array:
	var layout := PackedFloat32Array(Workspace.DEFAULT_LAYOUT)
	var home: Vector2 = workspace.home(index)
	layout[0] = wrapf(zoomed_view.x - home.x, -180.0, 180.0)
	layout[1] = zoomed_view.y - home.y
	# As large as the view allows with room for the title bar, whichever side reaches its edge first.
	var room := Workspace.DEFAULT_SIZE / workspace.panel_size(index)
	layout[3] = MAXIMIZED_SIZE * minf(room.x, room.y)
	return layout


func _restore_zoom() -> void:
	if zoomed_id == -1:
		return
	var index := panel_ids.find(zoomed_id)
	if index >= 0:
		workspace.set_layout(index, zoomed_layout)
	zoomed_id = -1
	_update_visibility()


func _open_profiles() -> void:
	if is_instance_valid(profile_dialog) and profile_dialog.visible:
		if profile_dialog.get_parent() == _dialog_host():
			return
		# The output was closed with the dialog, which nobody can see there.
		profile_dialog.queue_free()
	const FOLDER := "user://workspaces"
	if DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(FOLDER)) != OK:
		return
	var dialog := ConfirmationDialog.new()
	profile_dialog = dialog
	dialog.title = tr("Workspaces")
	dialog.ok_button_text = tr("Save workspace")
	var fields := VBoxContainer.new()
	fields.custom_minimum_size.x = 320
	dialog.add_child(fields)
	var name_field := LineEdit.new()
	name_field.placeholder_text = tr("Workspace name")
	fields.add_child(name_field)
	var save_button := dialog.get_ok_button()
	save_button.disabled = true
	dialog.register_text_enter(name_field)
	dialog.dialog_hide_on_ok = false
	name_field.max_length = 60
	name_field.text_changed.connect(func(text: String) -> void:
		save_button.disabled = text.strip_edges().is_empty()
	)
	var names := OptionButton.new()
	for file in DirAccess.get_files_at(FOLDER):
		if file.ends_with(".cfg"):
			names.add_item(file.get_basename())
	fields.add_child(names)
	var load_button := Button.new()
	load_button.text = tr("Load workspace")
	load_button.disabled = names.item_count == 0
	fields.add_child(load_button)
	var problem := Shell.paragraph()
	problem.hide()
	fields.add_child(problem)
	dialog.confirmed.connect(func() -> void:
		# A file name that starts with a dot would be hidden.
		var name := name_field.text.strip_edges().validate_filename().lstrip(".")
		if not name.is_empty() and _write_layout(FOLDER.path_join(name + ".cfg")):
			dialog.queue_free()
		else:
			problem.text = tr("This workspace could not be saved. Try another name.")
			problem.show()
	)
	load_button.pressed.connect(func() -> void:
		if _open_profile(FOLDER.path_join(names.get_item_text(names.selected) + ".cfg")):
			dialog.queue_free()
		else:
			problem.text = tr("This workspace could not be opened.")
			problem.show()
	)
	dialog.canceled.connect(dialog.queue_free)
	_dialog_host().add_child(dialog)
	dialog.popup_centered()
	name_field.grab_focus()


## Keeps the current screens if the file is missing or damaged.
func _open_profile(path: String) -> bool:
	var config := ConfigFile.new()
	if config.load(path) != OK or not config.has_section("workspace"):
		return false
	_restore_zoom()
	while not panel_ids.is_empty():
		_delete_panel(panel_ids.size() - 1)
	_load_layout(config)
	save_timer.start()
	return true


func _set_spacing(value: float) -> void:
	_restore_zoom()
	spacing = value
	workspace.set_spacing(value)
	save_timer.start()


func _exit_tree() -> void:
	if _driver_tracking_enabled():
		driver_pose.stop()
	if instance != null:
		instance.release()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready():
		# Drop a previously formatted error and refresh the active tracking status.
		driver_error = ""
		if _driver_tracking_enabled():
			driver_message = driver_pose.localized_message()
		if displays != null:
			_update_status()
		# These lists contain text that was translated when they were filled.
		if displays is LinuxDisplays:
			displays._list_screens()
		elif desktop_screens != null:
			_refresh_desktop_screens()
	# Android can end a paused app without closing its window first.
	if what in [NOTIFICATION_WM_CLOSE_REQUEST, NOTIFICATION_WM_GO_BACK_REQUEST, NOTIFICATION_APPLICATION_PAUSED] \
			and not save_timer.is_stopped():
		_save_layout()


func _save_layout() -> void:
	save_timer.stop()
	if not _write_layout(settings_path):
		status.text = tr("Layout could not be saved.")


func _write_layout(path: String) -> bool:
	var config := ConfigFile.new()
	config.set_value("workspace", "spacing", spacing)
	config.set_value("workspace", "panel_count", workspace.panels.size())
	config.set_value("workspace", "layout_slots", workspace.layout_slots)
	config.set_value("workspace", "follow", workspace.followed())
	config.set_value("workspace", "follow_anchor", workspace.follow_anchor)
	config.set_value("workspace", "shapes", workspace.shapes())
	for index in range(workspace.panels.size()):
		var layout: PackedFloat32Array = zoomed_layout if panel_ids[index] == zoomed_id else workspace.layouts[index]
		config.set_value("panels", str(index), layout)
		var source := window_sources[index].duplicate()
		if displays.screen_sizes.has(panel_ids[index]):
			source["resolution"] = displays.screen_size(panel_ids[index])
		config.set_value("sources", str(index), source)
	# Replace the old file only when the new one is complete.
	var pending := path + ".tmp"
	return config.save(pending) == OK and DirAccess.rename_absolute(pending, path) == OK


## Installed copies run this before an update and look for its last line, so keep both.
func _smoke_test() -> void:
	await get_tree().process_frame
	var center := Vector2(scene.size) / 2.0
	var starts_empty := workspace.panels.is_empty()
	for i in range(5):
		_add_panel()
	selected = 0
	var hit := workspace.panel_hit(center)
	var straight := int(hit.z) == 0 and Vector2(hit.x, hit.y).is_equal_approx(Vector2(0.5, 0.5))
	var side_angle := atan2(workspace.panels[1].position.x, -workspace.panels[1].position.z)
	_rotate(Vector2(-rad_to_deg(side_angle), 0))
	var left := workspace.panel_at(center) == 1
	_recenter()
	var reset := workspace.panel_at(center) == 0
	_rotate(Vector2(40, 20) * 0.22)
	var reversed_pan := angles.x > 0.0 and angles.y > 0.0
	_recenter()
	var test_image := Image.create_empty(32, 64, false, Image.FORMAT_RGBA8)
	test_image.fill(Color.DARK_CYAN)
	_show_platform_frame(panel_ids[0], ImageTexture.create_from_image(test_image))
	var shown: bool = source_names[0] == "Live display" and workspace.materials[0].albedo_texture is ImageTexture
	_restore_demo()
	var restored := workspace.materials[0].albedo_texture == demo_textures[0]
	var edited := _test_layout(center)
	var recovered := _test_layout_recovery()
	var still := _test_view_stays_still()
	var survivor := panel_ids[2]
	var position_before_delete := workspace.panels[2].position
	_delete_panel(1)
	var deleted_cleanly := panel_ids.size() == 4 and panel_ids[1] == survivor and workspace.panels[1].position.is_equal_approx(position_before_delete)
	save_timer.stop()
	var rendered := true
	if DisplayServer.get_name() != "headless":
		# The demo pictures are black until the second frame, like the background.
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var frame := scene.get_texture().get_image()
		var pixel := frame.get_pixel(frame.get_width() / 2, frame.get_height() / 2)
		var corner := frame.get_pixel(0, 0)
		rendered = Vector3(pixel.r, pixel.g, pixel.b).distance_to(Vector3(corner.r, corner.g, corner.b)) > 0.04
	var passed: bool = starts_empty and straight and left and reset and reversed_pan and shown and restored and edited and recovered and still and deleted_cleanly and rendered
	await get_tree().process_frame
	print("RayLiminal smoke test: ", "passed" if passed else [straight, left, reset, reversed_pan, shown, restored, edited, recovered, still, deleted_cleanly, rendered])
	get_tree().quit(0 if passed else 1)



func _test_layout(center: Vector2) -> bool:
	var panel: Node3D = workspace.panels[0]
	var before := workspace.panels[0].position
	workspace.set_layout(0, PackedFloat32Array([14.0, -7.0, 3.0, 1.5, 18.0, -12.0, 25.0]))
	var pose_matches := panel.position.distance_to(before) > 0.5 and is_equal_approx(panel.position.length(), 3.0)
	var size_matches := is_equal_approx(panel.scale.x, 1.5)
	var rotated := absf(panel.global_basis.x.y) > 0.1
	var picked := workspace.panel_at(workspace.camera.unproject_position(panel.position)) == 0
	var expected := workspace.layouts[0].duplicate()
	_save_layout()
	workspace.reset_layout()
	_load_layout()
	var restored := workspace.layouts[0] == expected
	_reset_layout()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(settings_path))
	return pose_matches and size_matches and rotated and picked and restored and workspace.panel_at(center) == 0


func _test_layout_recovery() -> bool:
	var count := workspace.panels.size()
	var broken := ConfigFile.new()
	broken.set_value("workspace", "panel_count", count + 4)
	broken.set_value("workspace", "spacing", NAN)
	broken.set_value("workspace", "layout_slots", [1, 0, 2, 3, 4])
	for index in range(count):
		broken.set_value("panels", str(index), "invalid layout")
	if broken.save(settings_path) != OK:
		return false
	_load_layout()
	var recovered := workspace.panels.size() == count and is_equal_approx(spacing, 47.0)
	recovered = recovered and workspace.panels[1].position.is_equal_approx(Vector3(0, 0, -Workspace.DISTANCE))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(settings_path))
	workspace.layout_slots.assign(range(count))
	workspace.set_spacing(spacing)
	return recovered


func _test_view_stays_still() -> bool:
	workspace.set_head_pose(Quaternion(Vector3.UP, 0.3))
	var before := workspace.camera.quaternion
	_process(0.5)
	return workspace.camera.quaternion.is_equal_approx(before)
