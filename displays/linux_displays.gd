extends "res://displays/display_panels.gd"

signal tracking_setup_changed
signal login_needed_changed
signal screens_removed

const Workspace = preload("res://spatial/spatial_workspace.gd")
const SpatialOutput = preload("res://displays/spatial_output.gd")
const HELPER := "res://linux_bridge/panel_host.py"
const GPU_HELPER := "res://linux_bridge/gpu_capture.py"
const WINDOW_HELPER := "res://linux_bridge/desktop_window.py"
const KWIN_HELPER := "res://linux_bridge/kwin_workspace.py"
const APP_ICON = preload("res://assets/rayliminal.png")
const SETUP_HELPER := "res://linux_bridge/setup-linux.sh"
const TRACKING_RULE := "res://linux_bridge/70-rayliminal.rules"
const POINTER_SETUP := "--kwin-pointer"
const KWIN_SOURCE := "res://linux_bridge/kwin_effect/"
const KWIN_FILES := ["CMakeLists.txt", "metadata.json", "spatial_pointer.cpp"]
const TRACKING_SETUP := "--tracking"
const TRACKING_READY := "Glasses tracking is allowed. Unplug the glasses and reconnect them."
const POINTER_INSTALL := "Clicks cannot reach this screen yet. Open Setup in the main window and choose Install required components."
const SWITCH_HINT := "%s switches keyboard and mouse between the glasses and the desktop."
const INPUT_AWAY := "Keyboard and mouse are on the desktop. Press %s or click here to come back."
const FRAME_HEADER := 20
var switch_key := ""
var switch_serial := 0
var published_input_side: Dictionary = {}
var next_arrangement_check := 0
var seen_arrangement := ""
var published_arrangement := ""
var panel_sizes: Dictionary[int, Vector2i] = {}
var presented_screen := Rect2i()
var presented_connector := ""
var was_input_away := false
var placement_pid := 0
var pending_placement := ""
var screen_topology: Array[Rect2i] = []
var physical_connectors: Dictionary = {}
var monitor_edids: Dictionary = {}
var connector_query: Thread
var queried_topology: Array[Rect2i] = []
# What Godot said when screen_topology was made from it.
var known_topology: Array[Rect2i] = []
var connector_failures := 0

var status := Label.new()
var setup_status := Label.new()
var setup_hint := Label.new()
var install_setup: Button
var shortcut_buttons: Array[Button] = []
var shortcut_hint := Shell.paragraph()
var consent_hint := Shell.paragraph()
# What does not work until the user has logged in again: "drag", "mouse" or nothing.
var login_needed := ""
var allow_tracking: Button
var tracking_notice := ""
var setup_option := ""
var setup_pid := -1
var setup_directory := ""
var pointer_query: Thread
var dependency_problem := ""
var missing_dependencies := PackedStringArray()
var screens := ItemList.new()
var listed_topology: Array[Rect2i] = []
var listed_connectors: Dictionary = {}
var spatial_output := SpatialOutput.new()
var instance_dir := ""
var frames_dir := ""
var pid := -1
var request_id := 0
var frame_ids: Dictionary[int, int] = {}
var pipewire_rates: Dictionary[int, int] = {}
var source_sizes: Dictionary[int, Dictionary] = {}
var active: Array = []
var desktop_windows: Array = []
var desktop_monitors: Array = []
var failed_launches: Array = []
var removals := 0
# Screens that the worker was never asked for.
var refused_launches: Array[int] = []
var spatial_input_tick := 0
var last_interaction_stamp := 0
var native_pointer_active := false
var gpu_receivers: Dictionary[int, Object] = {}
var gpu_serials: Dictionary[int, int] = {}
var app_query: Thread
var installed_apps: Array = []
var managed_desktop := (
	OS.get_environment("XDG_SESSION_TYPE").to_lower() == "wayland"
	and "KDE" in OS.get_environment("XDG_CURRENT_DESKTOP").to_upper().split(":")
)


func setup(view: SubViewport, selected: Callable, apply: Callable, restore: Callable) -> void:
	super.setup(view, selected, apply, restore)
	var contents := build_display_controls(screens, _present, spatial_output.stop)
	spatial_output.stopped.connect(func() -> void: remember_output("linux", null))
	spatial_output.input_wanted.connect(func() -> void: _switch_input(false))
	spatial_output.title = "RayLiminal Spatial Output"
	spatial_output.visible = false
	spatial_output.force_native = true
	spatial_output.escape_closes = false
	spatial_output.shortcut_closes = not managed_desktop
	spatial_output.controls.adapter = self
	add_child(spatial_output)
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.theme_type_variation = &"QuietLabel"
	status.text = "Use Add screen on the glasses display."
	contents.add_child(status)
	_build_setup()
	# The main window shows this button beside its tracking status.
	allow_tracking = Button.new()
	allow_tracking.text = "Allow glasses tracking"
	allow_tracking.pressed.connect(_run_setup.bind(TRACKING_SETUP))
	allow_tracking.hide()
	var setup_timer := Timer.new()
	setup_timer.wait_time = 0.3
	setup_timer.autostart = true
	setup_timer.timeout.connect(_poll_setup)
	setup_timer.timeout.connect(_poll_pointer_query)
	setup_timer.timeout.connect(_restore_output)
	setup_timer.timeout.connect(_poll_placement)
	add_child(setup_timer)
	_list_screens()
	set_process(false)
	for folder in [OS.get_user_data_dir(), OS.get_environment("XDG_RUNTIME_DIR")]:
		if not folder.is_empty():
			clear_leftovers(folder)
	if managed_desktop:
		_repair_shortcut()
	if managed_desktop and DisplayServer.get_name().to_lower() == "wayland":
		_start_pointer_query()
	elif not managed_desktop:
		_refresh_apps()


func _build_setup() -> void:
	setup_controls = VBoxContainer.new()
	setup_controls.add_theme_constant_override("separation", 14)
	var parts := Shell.card(setup_controls, "Required components", "download")
	parts.add_child(Shell.paragraph("RayLiminal uses a few system packages to show your screens in the glasses, and a KDE effect that moves the mouse between them." if managed_desktop
		else "RayLiminal uses a few system packages to open apps in the glasses."))
	setup_hint.theme_type_variation = &"QuietLabel"
	for label in [setup_status, setup_hint]:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.custom_minimum_size.x = 160
		parts.add_child(label)
	var row := Shell.button_row(parts)
	install_setup = add_button(row, "Install required components", _run_setup.bind(""))
	install_setup.icon = Icons.get_icon("download")
	add_button(row, "Check again", _check_dependencies).icon = Icons.get_icon("refresh")
	if not managed_desktop:
		return
	var consent := Shell.card(setup_controls, "Screen permissions", "shield")
	consent.add_child(Shell.paragraph("KDE asks before RayLiminal may add a screen. You can allow this once for all screens."))
	consent.add_child(consent_hint)
	add_button(Shell.button_row(consent), "Change permissions…", manage_screen_consent)
	var launcher := Shell.card(setup_controls, "App launcher", "apps")
	launcher.add_child(Shell.paragraph("Open RayLiminal from the KDE app launcher."))
	launcher.add_child(shortcut_hint)
	row = Shell.button_row(launcher)
	shortcut_buttons.append(add_button(row, "Create Shortcut", _run_setup.bind("--create-shortcut")))
	shortcut_buttons.append(add_button(row, "Remove Shortcut", _run_setup.bind("--remove-shortcut")))
	consent_hint.hide()
	shortcut_hint.hide()


## After an update the shortcut can point to a deleted version. This copy then takes it over.
func _repair_shortcut() -> void:
	var entry := OS.get_data_dir().path_join("applications/io.github.rikka_chunibyo.RayLiminal.desktop")
	if OS.has_feature("template") and not "--smoke-test" in OS.get_cmdline_user_args() and FileAccess.file_exists(entry) and is_shortcut_broken(FileAccess.get_file_as_string(entry)):
		_run_setup("--create-shortcut")


static func is_shortcut_broken(entry: String) -> bool:
	var lines := entry.split("\n")
	if not lines.has("X-RayLiminal-Managed=true"):
		return false
	for line: String in lines:
		if line.begins_with("Exec=\"") and line.ends_with("\""):
			# Undo the escapes of desktop entry strings, then those of the quoted command.
			var path := line.trim_prefix("Exec=\"").trim_suffix("\"").c_unescape()
			path = RegEx.create_from_string("\\\\(.)").sub(path, "$1", true).replace("%%", "%")
			return path.is_absolute_path() and not FileAccess.file_exists(path)
	return false


func _start_pointer_query() -> void:
	if pointer_query != null:
		pointer_query.wait_to_finish()
	pointer_query = Thread.new()
	if pointer_query.start(_query_pointer_state.bind(FileAccess.get_file_as_string(SETUP_HELPER))) != OK:
		pointer_query = null


## "update VERSION" for an outdated pointer, "login drag" or "login mouse" for one that waits for a login.
func _query_pointer_state(source: String) -> String:
	if source.is_empty():
		return ""
	var output: Array = []
	# Godot passes this through sh without escaping, so the script itself must not appear in it.
	var encoded := Marshalls.raw_to_base64(source.to_utf8_buffer())
	if OS.execute("bash", ["-c", "echo %s | base64 -d | bash -s -- --pointer-state" % encoded], output) != 0:
		return ""
	return "".join(output).strip_edges()


func _poll_pointer_query() -> void:
	if pointer_query == null or pointer_query.is_alive() or setup_pid > 0:
		return
	var state: String = pointer_query.wait_to_finish()
	pointer_query = null
	login_needed = state.trim_prefix("login ") if state.begins_with("login ") else ""
	login_needed_changed.emit()
	if not state.begins_with("update "):
		return
	var version := state.trim_prefix("update ")
	var dialog := ConfirmationDialog.new()
	dialog.title = tr("KDE pointer needs an update")
	dialog.dialog_text = tr("The RayLiminal pointer needs an update for KWin %s. Install it now?") % version
	dialog.get_label().autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dialog.get_label().custom_minimum_size.x = 400
	dialog.ok_button_text = tr("Update")
	dialog.cancel_button_text = tr("Later")
	dialog.confirmed.connect(func() -> void:
		dialog.queue_free()
		setup_requested.emit()
		_run_setup(POINTER_SETUP)
	)
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()


## KDE asks for confirmation itself.
func log_out() -> void:
	OS.create_process("gdbus", ["call", "--session", "--dest", "org.kde.LogoutPrompt", "--object-path", "/LogoutPrompt",
		"--method", "org.kde.LogoutPrompt.promptLogout"])


func refresh_setup() -> void:
	if setup_pid <= 0:
		_check_dependencies()


func _list_screens() -> void:
	var chosen := screens.get_selected_items()
	var previous: Variant = listed_topology[screens.get_item_metadata(chosen[0])] if not chosen.is_empty() else null
	screens.clear()
	listed_topology = screen_topology.duplicate()
	listed_connectors = physical_connectors.duplicate()
	var control_screen := get_window().current_screen
	var suggested := 0
	var matching := -1
	for index in range(screen_topology.size()):
		if not _can_present(index):
			continue
		var item := add_screen_item(screens, index, screen_topology[index].size, index)
		if screen_topology[index] == previous:
			matching = item
		if (spatial_output.visible and screen_topology[index] == presented_screen) or (
				not spatial_output.visible and screens.get_item_metadata(suggested) == control_screen):
			suggested = item
	if screens.item_count > 0:
		screens.select(matching if matching >= 0 else suggested)


func _check_dependencies() -> bool:
	missing_dependencies.clear()
	dependency_problem = ""
	var source := FileAccess.get_file_as_string(HELPER)
	if source.is_empty():
		dependency_problem = "The Linux display worker is missing from this build."
	else:
		var dependency_source := FileAccess.get_file_as_string(WINDOW_HELPER) if managed_desktop else source
		var report: Variant = _query_helper(dependency_source, "--check-json" if managed_desktop else "--check")
		if report is int and report in [127, -1]:
			missing_dependencies.append("Python 3.8+")
		elif report is Array:
			missing_dependencies = PackedStringArray(report)
		else:
			dependency_problem = "Could not check Linux app panel dependencies."
	_update_setup_notice()
	return missing_dependencies.is_empty() and dependency_problem.is_empty()


## Python looks in the current folder first, where any base64.py would be taken for its own. The option -I
## would also hide packages of the user that the helpers can use, and then report them as missing.
static func python_bootstrap(source: String) -> String:
	var encoded := Marshalls.raw_to_base64(source.to_utf8_buffer())
	return "import sys; sys.path = [p for p in sys.path if p]; import base64; exec(base64.b64decode('%s'))" % encoded


func _query_helper(source: String, option: String) -> Variant:
	var output: Array = []
	var code := OS.execute("python3", PackedStringArray(["-W", "ignore", "-c", python_bootstrap(source), option]), output)
	var report := JSON.new()
	if code in [0, 1] and not output.is_empty() and report.parse(str(output[0])) == OK:
		return report.data
	return code


func _update_setup_notice() -> void:
	if setup_pid > 0:
		return
	var missing := not missing_dependencies.is_empty()

	setup_status.text = ", ".join(missing_dependencies) if managed_desktop and missing else (
		tr("App panel dependencies missing: %s") % ", ".join(missing_dependencies) if missing
		else tr(dependency_problem) if not dependency_problem.is_empty() else tr("Required components are installed.")
	)
	install_setup.disabled = false
	install_setup.theme_type_variation = &"PrimaryButton" if missing else &""
	setup_hint.text = "Approve the system prompt to install the required Linux packages."
	setup_hint.visible = missing


func _run_setup(option: String) -> void:
	if setup_pid > 0:
		return
	setup_option = option
	if not _write_setup_files():
		_report_setup("Could not prepare Linux setup.")
		return
	var log_path := setup_directory.path_join("setup.log")
	var result_path := setup_directory.path_join("result")
	if FileAccess.file_exists(result_path):
		DirAccess.remove_absolute(result_path)
	if option.is_empty():
		option = "--full-kde" if managed_desktop else "--full-linux"
	var wrapper := 'RAYLIMINAL_GUI_SETUP=1 bash "$1" "$2" "$5" "$6" "$7" "$8" >"$3" 2>&1; printf "%s" "$?" >"$4"'
	setup_pid = OS.create_process("bash", PackedStringArray(["-c", wrapper, "rayliminal-setup",
		setup_directory.path_join(SETUP_HELPER.get_file()), option,
		log_path, result_path, OS.get_executable_path().get_base_dir(),
		"--gpu-capture" if managed_desktop and _gpu_capture_available() else "", OS.get_executable_path(),
		setup_directory.path_join("rayliminal.png")]))
	_update_setup_buttons()
	setup_hint.visible = not setup_option.ends_with("-shortcut")
	if setup_pid <= 0:
		_report_setup("Could not start Linux setup.")
	elif setup_option == POINTER_SETUP:
		_report_setup("Approve the system prompt to install the KDE spatial pointer.")
	elif setup_option == TRACKING_SETUP:
		_report_setup("Approve the system prompt to allow glasses tracking.")
	elif not setup_option.ends_with("-shortcut"):
		_report_setup("Installing Linux support…")


func _write_setup_files() -> bool:
	setup_directory = ProjectSettings.globalize_path("user://linux-setup-%d" % OS.get_process_id())
	if DirAccess.make_dir_recursive_absolute(setup_directory) != OK:
		return false
	for resource: String in [SETUP_HELPER, HELPER, WINDOW_HELPER, TRACKING_RULE, GPU_HELPER]:
		var contents := FileAccess.get_file_as_string(resource)
		var file := FileAccess.open(setup_directory.path_join(resource.get_file()), FileAccess.WRITE)
		if file == null or contents.is_empty():
			return false
		file.store_string(contents)
		file.close()
	if setup_option == "--create-shortcut":
		var icon := APP_ICON.get_image()
		icon.resize(256, 256, Image.INTERPOLATE_LANCZOS)
		if icon.save_png(setup_directory.path_join("rayliminal.png")) != OK:
			return false
	if managed_desktop:
		var source_directory := setup_directory.path_join("kwin_effect")
		if DirAccess.make_dir_recursive_absolute(source_directory) != OK:
			return false
		for filename: String in KWIN_FILES:
			var source := FileAccess.get_file_as_bytes(KWIN_SOURCE.path_join(filename))
			var destination := FileAccess.open(source_directory.path_join(filename), FileAccess.WRITE)
			if source.is_empty() or destination == null:
				return false
			destination.store_buffer(source)
			destination.close()
	return true


func _update_setup_buttons() -> void:
	for button: Button in [install_setup, allow_tracking] + shortcut_buttons:
		button.disabled = setup_pid > 0


# Each setup reports next to the button that started it.
func _report_setup(message: String) -> void:
	if setup_option == TRACKING_SETUP:
		tracking_notice = message
		tracking_setup_changed.emit()
	elif setup_option.ends_with("-shortcut"):
		shortcut_hint.text = message
		shortcut_hint.visible = not message.is_empty()
	elif setup_option == POINTER_SETUP:
		status.text = message
		setup_hint.text = message
		setup_hint.show()
	else:
		setup_hint.text = message


func _setup_result(fallback: String) -> String:
	var lines := FileAccess.get_file_as_string(setup_directory.path_join("setup.log")).strip_edges().split("\n", false)
	# pkexec ends a refusal with this line; the reason stands above it.
	if lines.size() > 1 and lines[-1].begins_with("This incident has been reported"):
		lines.remove_at(lines.size() - 1)
	return fallback if lines.is_empty() else lines[-1]


func _poll_setup() -> void:
	if setup_pid <= 0 or OS.is_process_running(setup_pid):
		return
	setup_pid = -1
	_update_setup_buttons()
	var result_path := setup_directory.path_join("result")
	var succeeded := FileAccess.file_exists(result_path) and FileAccess.get_file_as_string(result_path).strip_edges() == "0"
	if managed_desktop and setup_option in ["", POINTER_SETUP]:
		_start_pointer_query()
	if setup_option == TRACKING_SETUP:
		_report_setup(TRACKING_READY if succeeded else _setup_result("Glasses tracking setup did not finish."))
		return
	if setup_option == POINTER_SETUP:
		_report_setup(_setup_result("KDE pointer setup did not finish."))
		return
	if setup_option.ends_with("-shortcut"):
		_report_setup(tr(_setup_result("Could not update the application shortcut.")))
		return
	_check_dependencies()
	setup_hint.visible = not succeeded
	_report_setup("" if succeeded else _setup_result("Linux setup did not finish."))


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED and is_node_ready() and install_setup != null:
		_update_setup_notice()


func _present() -> void:
	var selection := screens.get_selected_items()
	if selection.is_empty():
		return
	var target: int = screens.get_item_metadata(selection[0])
	var original := screen_topology.duplicate()
	if not _refresh_output_topology() or original != screen_topology or not _can_present(target):
		_list_screens()
		return
	if _needs_kwin_placement() or target != get_window().current_screen:
		_remember_screen(target)
	else:
		remember_output("linux", null)
	_present_screen(target)


func _remember_screen(screen: int) -> void:
	var connector := _connector(screen)
	remember_output("linux", {"size": screen_topology[screen].size, "connector": connector,
		"edid": monitor_edids.get(connector, "")})


func _present_screen(target: int, away := false) -> void:
	presented_screen = screen_topology[target]
	presented_connector = _connector(target)
	var place_with_kwin := _needs_kwin_placement() and not presented_connector.is_empty()
	spatial_output.present(preview, target, not place_with_kwin)
	if place_with_kwin:
		pending_placement = presented_connector
		_poll_placement()
	spatial_output.is_input_away = away
	spatial_output.controls.set_away(_away_text() if away else "")
	switch_serial += 1
	if managed_desktop:
		# The shortcut must work before the first screen is added, because the pointer is already held.
		_command("shortcuts", 0)
	output_started.emit()


func _needs_kwin_placement() -> bool:
	return managed_desktop and DisplayServer.get_name().to_lower() == "wayland"


func _poll_placement() -> void:
	if placement_pid > 0:
		if OS.is_process_running(placement_pid):
			return
		placement_pid = 0
		var result_path := instance_dir.path_join("presentation-result.json")
		var result: Variant = JSON.parse_string(FileAccess.get_file_as_string(result_path)) if FileAccess.file_exists(result_path) else null
		if spatial_output.visible and pending_placement.is_empty() and (not result is Dictionary or not result.get("placed", false)):
			spatial_output.size = presented_screen.size
			spatial_output.controls.show_notice("KDE could not move the presentation to the selected display.")
	if not spatial_output.visible:
		pending_placement = ""
	if pending_placement.is_empty() or not _ensure_backend():
		return
	var result_path := instance_dir.path_join("presentation-result.json")
	if FileAccess.file_exists(result_path):
		DirAccess.remove_absolute(result_path)
	placement_pid = OS.create_process("python3", [instance_dir.path_join("desktop_window.py"),
		"--place-presentation", result_path, "--output-name", pending_placement, "--parent", str(OS.get_process_id())])
	pending_placement = ""


func _restore_output() -> void:
	if DisplayServer.get_name() == "headless":
		return
	var connectors_known := _refresh_output_topology()
	if listed_topology != screen_topology or listed_connectors != physical_connectors:
		_list_screens()
	if not connectors_known:
		return
	if spatial_output.visible:
		var candidates := matching_outputs(screen_topology, physical_connectors, presented_connector,
			presented_screen.size, -1, presented_screen)
		var kept := output_to_keep(screen_topology, candidates, presented_screen)
		if kept >= 0:
			# Wayland reports screen zero regardless of where KWin placed the window.
			if screen_topology[kept] != presented_screen:
				_present_screen(kept, spatial_output.is_input_away)
		else:
			_lose_output()
		return
	var target: Variant = preferred_output("linux")
	if target is Dictionary:
		var candidates := matching_outputs(screen_topology, physical_connectors,
			target.get("connector", ""), target.get("size", Vector2i.ZERO),
			-1 if _needs_kwin_placement() else get_window().current_screen, Rect2i(),
			monitor_edids, target.get("edid", ""))
		if candidates.size() == 1:
			if target.get("edid", "").is_empty():
				# Older versions only saved the port.
				_remember_screen(candidates[0])
			_present_screen(candidates[0], was_input_away)


## The display is gone, but stays remembered. The view opens again when it is back.
func _lose_output() -> void:
	was_input_away = spatial_output.is_input_away
	# The keyboard must not stay in an app that nobody can see.
	_switch_input(true)
	spatial_output.stop(false)


## Returns false while the connector names are unknown. An output must not count as lost then.
func _refresh_output_topology() -> bool:
	var next: Array[Rect2i] = []
	for index in range(DisplayServer.get_screen_count()):
		next.append(Rect2i(DisplayServer.screen_get_position(index), DisplayServer.screen_get_size(index)))
	if not managed_desktop:
		screen_topology = next
		physical_connectors.clear()
		return true
	# The places and the names change together. Until then, the last known ones stay.
	if connector_query != null:
		if connector_query.is_alive():
			return false
		var report: Variant = connector_query.wait_to_finish()
		connector_query = null
		# If the displays changed again in the meantime, the answer may be outdated.
		if next == queried_topology:
			if report is Dictionary:
				connector_failures = 0
				physical_connectors = classify_connectors(report.get("outputs", []))
				monitor_edids.clear()
				for output: Dictionary in report.get("outputs", []):
					monitor_edids[output.get("name", "")] = output.get("edid", "")
				known_topology = next
				screen_topology = correct_places(next, report.get("outputs", [])) if _needs_kwin_placement() else next
				return true
			# The query can fail while KDE changes its displays. Without the tool at all, match by size instead.
			connector_failures += 1
			if connector_failures >= 5:
				connector_failures = 0
				physical_connectors.clear()
				monitor_edids.clear()
				known_topology = next
				screen_topology = next
				return true
	elif next == known_topology:
		return true
	# Waiting for the tool here would freeze the picture in the glasses.
	queried_topology = next
	connector_query = Thread.new()
	if connector_query.start(_query_connectors) != OK:
		connector_query = null
	return false


func _query_connectors() -> Variant:
	var response: Array = []
	if OS.execute("timeout", ["-k", "1", "3", "kscreen-doctor", "-j"], response) != 0:
		return null
	var parser := JSON.new()
	if parser.parse("".join(response)) != OK or not parser.data is Dictionary:
		return null
	for output: Dictionary in parser.data.get("outputs", []):
		output["edid"] = read_edid(output.get("name", ""))
	return parser.data


## The maker, product, serial number and date of the monitor on a connector, or nothing if it does not tell.
static func read_edid(connector: String, folder := "/sys/class/drm") -> String:
	for name in DirAccess.get_directories_at(folder):
		# Such as card1-DP-1. The name of the connector can contain more dashes.
		if name.begins_with("card") and name.substr(name.find("-") + 1) == connector:
			var file := FileAccess.open(folder.path_join(name).path_join("edid"), FileAccess.READ)
			return file.get_buffer(18).slice(8).hex_encode() if file != null else ""
	return ""


## Godot can miss the places of displays while it starts, and then keeps them all at (0, 0). KDE knows better.
static func correct_places(topology: Array[Rect2i], outputs: Array) -> Array[Rect2i]:
	var areas: Array[Rect2i] = []
	var missed := false
	for output: Dictionary in outputs:
		if output.get("enabled", false) and output.get("connected", true) and output.has("pos") and output.has("size"):
			var area := Rect2i(int(output.pos.x), int(output.pos.y), int(output.size.width), int(output.size.height))
			areas.append(area)
			missed = missed or not topology.any(func(known: Rect2i) -> bool: return known.position == area.position)
	return areas if missed and areas.size() == topology.size() else topology


static func classify_connectors(outputs: Array) -> Dictionary:
	var connectors := {}
	for output: Dictionary in outputs:
		if not output.get("enabled", false) or not output.get("connected", true):
			continue
		var offset: Dictionary = output.get("pos", {})
		if not offset.has("x") or not offset.has("y"):
			continue
		var position := Vector2i(int(offset.x), int(offset.y))
		var name: String = output.get("name", "")
		if name.begins_with("Virtual-virtual-xdp-"):
			if not connectors.has(position):
				connectors[position] = false
		else:
			connectors[position] = name
	return connectors


func _can_present(screen: int) -> bool:
	return screen >= 0 and screen < screen_topology.size() and not physical_connectors.get(screen_topology[screen].position) is bool


func _connector(screen: int) -> String:
	var connector: Variant = physical_connectors.get(screen_topology[screen].position)
	return connector if connector is String else ""


static func matching_outputs(topology: Array[Rect2i], connectors: Dictionary, connector: String, size: Vector2i,
		exclude: int, previous := Rect2i(), edids := {}, edid := "") -> Array[int]:
	var candidates: Array[int] = []
	var elsewhere: Array[int] = []
	for screen in range(topology.size()):
		var area := topology[screen]
		var name: Variant = connectors.get(area.position)
		if screen == exclude or name is bool:
			continue
		if not connector.is_empty():
			var found: String = edids.get(name, "")
			if name == connector:
				# Another monitor can be there now. Glasses can change their EDID with their mode, but not their maker.
				if found.is_empty() or edid.is_empty() or found.left(4) == edid.left(4):
					candidates.append(screen)
			elif not edid.is_empty() and found == edid:
				elsewhere.append(screen)
		elif previous != Rect2i():
			if area == previous:
				candidates.append(screen)
		elif area.size == size:
			candidates.append(screen)
	return candidates if not candidates.is_empty() else elsewhere


## Where the open view belongs now, or -1 if its display is gone. Mirrored displays share one place, so both match.
static func output_to_keep(topology: Array[Rect2i], candidates: Array[int], shown: Rect2i) -> int:
	for screen in candidates:
		if topology[screen] == shown:
			return screen
	return candidates[0] if not candidates.is_empty() else -1


func _ensure_backend() -> bool:
	if pid > 0:
		if OS.is_process_running(pid):
			return true
		_clear_backend()
	instance_dir = ProjectSettings.globalize_path("user://linux-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	if DirAccess.make_dir_recursive_absolute(instance_dir) != OK:
		status.text = "Could not create the Linux display workspace."
		return false
	for resource: String in [HELPER, WINDOW_HELPER, KWIN_HELPER, GPU_HELPER]:
		var source := FileAccess.get_file_as_string(resource)
		var script := FileAccess.open(instance_dir.path_join(resource.get_file()), FileAccess.WRITE)
		if source.is_empty() or script == null:
			status.text = "Could not prepare the Linux display worker."
			return false
		script.store_string(source)
		script.close()
	pid = OS.create_process("python3", PackedStringArray([instance_dir.path_join("panel_host.py"),
		instance_dir, str(OS.get_process_id())]))
	if pid <= 0:
		status.text = "Python 3 is required for Linux app panels."
		return false
	set_process(true)
	return true


func _command(action: String, index: int, values: Dictionary = {}) -> bool:
	if not _ensure_backend():
		return false
	request_id += 1
	var path := instance_dir.path_join("%012d.request" % request_id)
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		status.text = "Could not send the Linux display command."
		return false
	values.merge({"action": action, "index": index})
	file.store_string(JSON.stringify(values))
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		status.text = "Could not submit the Linux display command."
		return false
	return true


func _refresh_apps() -> void:
	# Reading every desktop file takes long enough to freeze the picture in the glasses.
	if app_query == null:
		app_query = Thread.new()
		app_query.start(_query_helper.bind(FileAccess.get_file_as_string(HELPER), "--apps"))


func _finish_app_query() -> void:
	if app_query != null:
		var entries: Variant = app_query.wait_to_finish()
		app_query = null
		if entries is Array:
			installed_apps = entries


func _exit_tree() -> void:
	_finish_app_query()
	for query in [pointer_query, connector_query]:
		if query != null:
			query.wait_to_finish()
	pointer_query = null
	connector_query = null


func app_entries() -> Array:
	if app_query != null and (installed_apps.is_empty() or not app_query.is_alive()):
		_finish_app_query()
	_refresh_apps()
	return installed_apps


func adds_screens() -> bool:
	return true


func needs_launcher(id: int) -> bool:
	return not managed_desktop and id >= 0 and id not in desktop_windows


func open_on_screen(id: int, app: String) -> void:
	remember_app(app)
	_command("open_app", id, {"app_id": app})


func switch_app(id: int) -> void:
	_command("switch_app", id)


func share_entries() -> Array:
	return [
		{"id": DESKTOP_WINDOW, "label": tr("Share desktop window"), "share": true},
		{"id": DESKTOP_MONITOR, "label": tr("Share entire monitor"), "share": true},
	]


func manage_screen_consent() -> void:
	var enabled: bool = output_preferences.get_value("linux", "preauthorize", false) == true
	var dialog := ConfirmationDialog.new()
	dialog.title = tr("Screen permissions")
	dialog.ok_button_text = tr("Revoke access") if enabled else tr("Allow")
	dialog.dialog_text = tr("Revoke RayLiminal's saved approval for prompt-free screens? KDE may ask again the next time you add a screen.") if enabled else tr("Allow RayLiminal to add virtual screens without further KDE prompts? KDE grants its screen helpers permission to capture the desktop and send keyboard and mouse input. You can revoke access here.")
	dialog.get_label().autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	dialog.get_label().custom_minimum_size.x = 430
	dialog.confirmed.connect(func() -> void:
		if enabled:
			var result: Variant = _query_helper(FileAccess.get_file_as_string(WINDOW_HELPER), "--revoke-preauthorization")
			if not result is Array or not result.is_empty():
				consent_hint.show()
				consent_hint.text = tr("KDE could not revoke RayLiminal's screen permissions.")
				dialog.queue_free()
				return
		output_preferences.set_value("linux", "preauthorize", not enabled)
		output_preferences.save("user://display.cfg")
		consent_hint.show()
		consent_hint.text = tr("Prompt-free screens are disabled.") if enabled else tr("Prompt-free screens are enabled.")
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()


## Workspaces from older versions have an app in each window.
func saved_app(app: String) -> String:
	return app if app in [DESKTOP_WINDOW, DESKTOP_MONITOR] else SCREEN


func close_label(id: int) -> String:
	if id in desktop_windows:
		return "Stop sharing"
	return "Remove screen"


func launch_app_panel(id: int, app: String) -> void:
	if id < 0:
		return
	var parent_window := ""
	if spatial_output.visible and DisplayServer.get_name() == "X11":
		var xid := DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, spatial_output.get_window_id())
		if xid > 0:
			parent_window = "x11:%x" % xid
	var dimensions := screen_size(id)
	var capture := {"app_id": app, "size": [dimensions.x, dimensions.y],
		"fps": capture_rate, "managed": managed_desktop, "parent_window": parent_window,
		"preauthorize": output_preferences.get_value("linux", "preauthorize", false) == true}
	if app == SCREEN and managed_desktop and not (missing_dependencies.is_empty() and dependency_problem.is_empty()):
		status.text = "Open Setup and install the required components first."
		refused_launches.append(id)
	elif managed_desktop or app != SCREEN or pid > 0 or _check_dependencies():
		if managed_desktop:
			var socket_path := _open_gpu_receiver(id)
			if not socket_path.is_empty():
				capture["gpu_socket"] = socket_path
		if not _command("launch", id, capture):
			_close_gpu_receiver(id)
			refused_launches.append(id)


func _gpu_extension_path() -> String:
	var override := OS.get_environment("RAYLIMINAL_GPU_EXTENSION")
	if not override.is_empty():
		return override
	return OS.get_executable_path().get_base_dir().path_join("rayliminal_gpu.gdextension")


func _gpu_capture_available() -> bool:
	return "--cpu-capture" not in OS.get_cmdline_user_args() and (
		ClassDB.class_exists("RayLiminalGpuReceiver") or FileAccess.file_exists(_gpu_extension_path())
	)


func _open_gpu_receiver(id: int) -> String:
	if not _gpu_capture_available():
		return ""
	var driver := RenderingServer.get_current_rendering_driver_name()
	var runtime := OS.get_environment("XDG_RUNTIME_DIR")
	if DisplayServer.get_name().to_lower() != "wayland" or driver not in ["opengl3", "opengl3_es"] or not runtime.is_absolute_path():
		return ""
	if not ClassDB.class_exists("RayLiminalGpuReceiver"):
		var extension := _gpu_extension_path()
		if not extension.is_absolute_path() or GDExtensionManager.load_extension(extension) != GDExtensionManager.LOAD_STATUS_OK:
			push_warning("GPU capture extension unavailable. Using CPU capture.")
			return ""
	if not ClassDB.class_exists("RayLiminalGpuReceiver"):
		return ""
	var receiver: Object = ClassDB.instantiate("RayLiminalGpuReceiver")
	var path := runtime.path_join("rl-gpu-%d-%d-%d.sock" % [OS.get_process_id(), id, Time.get_ticks_usec()])
	if not receiver.listen_for_frames(path):
		return ""
	gpu_receivers[id] = receiver
	return path


func _close_gpu_receiver(id: int) -> void:
	gpu_receivers.erase(id)
	gpu_serials.erase(id)


func _poll_gpu_receiver(id: int) -> void:
	var receiver: Object = gpu_receivers.get(id)
	if receiver == null:
		return
	var frame: Dictionary = receiver.snapshot()
	if frame.get("failed", false):
		_close_gpu_receiver(id)
		return
	var serial: int = frame.get("serial", 0)
	if serial > gpu_serials.get(id, 0) and id in panel_ids:
		var texture: ImageTexture = frame["texture"]
		gpu_serials[id] = serial
		panel_sizes[id] = Vector2i(texture.get_size())
		publish_capture(id, texture, texture.get_size().aspect())
	# The closure retains the receiver if the panel closes before this render call.
	RenderingServer.call_on_render_thread(func() -> void: receiver.receive_frame())


func high_rate_note() -> String:
	if managed_desktop:
		return "Plasma limits screens to 60 FPS. Shared monitors and windows can reach 120."
	return "Screens get as close to 120 FPS as this computer allows. A lower resolution helps."


func has_launch_failed(id: int) -> bool:
	return pid <= 0 or id in failed_launches or id in refused_launches


func stop_app_panel(id: int) -> void:
	_close_gpu_receiver(id)
	refused_launches.erase(id)
	if pid > 0 and id >= 0:
		_command("stop", id)


func output_pointer(hit: Vector3, button: int, pressed: bool) -> void:
	pointer_input(hit, button, pressed)


func workspace_window() -> Window:
	return spatial_output


func send_gesture(start: Vector3, finish: Vector3, duration: int) -> void:
	var index := int(start.z)
	if index in desktop_monitors:
		return
	if index not in active or index in desktop_windows:
		return
	var resolution := _panel_size(index)
	var from := panel_pixel(start, resolution)
	var to := panel_pixel(finish, resolution)
	_command("gesture", index, {"start": [from.x, from.y], "end": [to.x, to.y], "duration": duration})


func pointer_input(hit: Vector3, button: int, pressed: bool) -> void:
	var index := int(hit.z)
	if index in desktop_monitors:
		if vr_input:
			_command("portal_pointer", index, {"xy": [hit.x, hit.y], "button": button, "pressed": pressed})
			return
		if not native_pointer_active and button == MOUSE_BUTTON_LEFT and pressed:
			spatial_output.controls.show_notice(POINTER_INSTALL)
		return
	if index not in active or index in desktop_windows or button < 0 or button > 5:
		return
	var pixel := panel_pixel(hit, _panel_size(index))
	var x11_button := button
	if button == MOUSE_BUTTON_RIGHT:
		x11_button = 3
	elif button == MOUSE_BUTTON_MIDDLE:
		x11_button = 2
	_command("pointer", index, {"xy": [pixel.x, pixel.y], "button": x11_button, "pressed": pressed})


func send_key(event: InputEventKey, _from_output := false) -> bool:
	var index: int = panel_index.call()
	if vr_input and index in desktop_monitors and not (event.ctrl_pressed or event.alt_pressed or event.meta_pressed):
		# The numbers of X11 match Unicode only up to 0xff. All other characters start at 0x01000000.
		var character := event.unicode + (0x01000000 if event.unicode > 0xff else 0)
		var value: int = {KEY_BACKSPACE: 0xff08, KEY_TAB: 0xff09, KEY_ENTER: 0xff0d,
			KEY_ESCAPE: 0xff1b, KEY_LEFT: 0xff51, KEY_UP: 0xff52, KEY_RIGHT: 0xff53,
			KEY_DOWN: 0xff54, KEY_DELETE: 0xffff}.get(event.keycode, character)
		if value > 0:
			_command("portal_key", index, {"keysym": value})
			return true
	if index not in active or index in desktop_windows or index in desktop_monitors or event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
		return false
	var key: String = {
		KEY_BACKSPACE: "BackSpace", KEY_ENTER: "Return", KEY_TAB: "Tab", KEY_ESCAPE: "Escape",
		KEY_LEFT: "Left", KEY_RIGHT: "Right", KEY_UP: "Up", KEY_DOWN: "Down", KEY_DELETE: "Delete",
	}.get(event.keycode, "")
	if key.is_empty() and event.unicode >= 32 and event.unicode <= 126:
		key = "U%04X" % event.unicode
	if key.is_empty():
		return false
	_command("key", index, {"key": key})
	return true


func _poll_switch() -> void:
	var key_path := instance_dir.path_join("switch-key.json")
	if FileAccess.file_exists(key_path):
		switch_key = str(JSON.parse_string(FileAccess.get_file_as_string(key_path)))
		DirAccess.remove_absolute(key_path)
		if not switch_key.is_empty():
			spatial_output.controls.show_notice(tr(SWITCH_HINT) % switch_key)
	for file in DirAccess.get_files_at(instance_dir):
		if file.ends_with(".action"):
			DirAccess.remove_absolute(instance_dir.path_join(file))
			workspace_action.emit(file.get_basename().get_slice("-", 1), panel_ids.find(panel_index.call()))
	var lost := instance_dir.path_join("output-lost")
	if FileAccess.file_exists(lost):
		DirAccess.remove_absolute(lost)
		if spatial_output.visible:
			_lose_output()
	var close_request := instance_dir.path_join("close-request")
	if FileAccess.file_exists(close_request):
		DirAccess.remove_absolute(close_request)
		# Also while the glasses are unplugged. The view then stays closed when they come back.
		spatial_output.stop()
	var request := instance_dir.path_join("switch-request")
	if FileAccess.file_exists(request):
		var side: Variant = JSON.parse_string(FileAccess.get_file_as_string(request))
		DirAccess.remove_absolute(request)
		_switch_input(not spatial_output.is_input_away and side != "glasses")


## Give keyboard and mouse to the desktop, or take them back. All windows stay open.
func _switch_input(to_desktop: bool) -> void:
	if not spatial_output.visible or (to_desktop and spatial_output.is_input_away):
		return
	var controls := spatial_output.controls
	controls.cancel_drag()
	spatial_output.is_input_away = to_desktop
	controls.set_away(_away_text() if to_desktop else "")
	if to_desktop:
		# Without this file the KWin effect lets go of the pointer.
		DirAccess.remove_absolute(OS.get_environment("XDG_RUNTIME_DIR").path_join("rayliminal-spatial-layout.json"))
	else:
		controls.show_notice("Keyboard and mouse are in the glasses.")
	switch_serial += 1
	_publish_input_side()


func _away_text() -> String:
	return tr(INPUT_AWAY) % (switch_key if not switch_key.is_empty() else tr("the shortcut"))


## The pointer can rest on a screen and an app there can have the keyboard. Bring both to the view that shows nothing.
func set_view_hidden(hidden: bool) -> void:
	super(hidden)
	if not managed_desktop or not spatial_output.visible or spatial_output.is_input_away:
		return
	if hidden:
		# Without this file the KWin effect lets go of the pointer. Write it again when it has noticed.
		DirAccess.remove_absolute(OS.get_environment("XDG_RUNTIME_DIR").path_join("rayliminal-spatial-layout.json"))
		spatial_input_tick = Time.get_ticks_msec() + 300
	switch_serial += 1
	_publish_input_side()


func _publish_input_side() -> void:
	if not managed_desktop or instance_dir.is_empty() or not spatial_output.visible:
		return
	if placement_pid > 0 or not pending_placement.is_empty():
		return # A view that just opens takes the keyboard. Say who gets it after that.
	var side := "desktop" if spatial_output.is_input_away else "hidden" if view_hidden else "glasses"
	var id: int = panel_index.call()
	var output := ""
	if side == "glasses" and id in desktop_monitors:
		var monitor := instance_dir.path_join("panel-%d/monitor-name" % id)
		if FileAccess.file_exists(monitor):
			output = FileAccess.get_file_as_string(monitor)
	var state := {"serial": switch_serial, "side": side, "output": output}
	if state == published_input_side:
		return
	var path := instance_dir.path_join("input-side.json")
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify(state))
		file.close()
		if DirAccess.rename_absolute(path + ".tmp", path) == OK:
			published_input_side = state


## Tell the worker where the screens are, so that KDE's display layout can match. Wait until they rest.
func _publish_arrangement() -> void:
	var now := Time.get_ticks_msec()
	if not managed_desktop or now < next_arrangement_check or not spatial_output.visible or spatial_output.controls.dragging != 0:
		return
	next_arrangement_check = now + 400
	var screens_in_view: Array[Dictionary] = []
	for index in range(panel_ids.size()):
		if not workspace.panels[index].visible:
			return # One window is maximized for now. Its place is not its own.
		var monitor := instance_dir.path_join("panel-%d/monitor-name" % panel_ids[index])
		if panel_ids[index] in desktop_monitors and FileAccess.file_exists(monitor):
			var entry: Dictionary = workspace.footprint(index)
			entry["output"] = FileAccess.get_file_as_string(monitor)
			screens_in_view.append(entry)
	var arrangement := JSON.stringify(screens_in_view)
	var resting := arrangement == seen_arrangement
	seen_arrangement = arrangement
	if not resting or arrangement == published_arrangement:
		return
	var path := instance_dir.path_join("arrangement.json")
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file:
		file.store_string(arrangement)
		file.close()
		if DirAccess.rename_absolute(path + ".tmp", path) == OK:
			published_arrangement = arrangement


func _process(_delta: float) -> void:
	_poll_switch()
	_update_spatial_pointer()
	_publish_input_side()
	_publish_arrangement()
	var state: Variant
	var state_path := instance_dir.path_join("status.json")
	if FileAccess.file_exists(state_path):
		var content := FileAccess.get_file_as_string(state_path)
		if not content.is_empty():
			state = JSON.parse_string(content)
	if state is Dictionary:
		frames_dir = str(state.get("frames", instance_dir))
		var next: Array = state.get("panels", []).map(func(id: Variant) -> int: return int(id))
		desktop_windows = state.get("desktop_windows", []).map(func(id: Variant) -> int: return int(id))
		desktop_monitors = state.get("desktop_monitors", []).map(func(id: Variant) -> int: return int(id))
		failed_launches = state.get("failed", []).map(func(id: Variant) -> int: return int(id))
		if int(state.get("removals", 0)) > removals:
			screens_removed.emit()
		removals = int(state.get("removals", 0))
		for index: int in gpu_receivers.keys():
			if index in failed_launches:
				_close_gpu_receiver(index)
		for index: int in active:
			if index not in next:
				_close_gpu_receiver(index)
				restore_texture(index)
				frame_ids.erase(index)
				source_sizes.erase(index)
				panel_sizes.erase(index)
		active = next
		var message := tr(str(state.get("message_template", state.get("message", ""))))
		var args: Array = state.get("message_args", [])
		if not args.is_empty():
			message = message % args
		if status.text != message:
			status.text = message
	for index: int in active:
		_poll_gpu_receiver(index)
		var file := FileAccess.open(frames_dir.path_join("panel-%d.rgba" % index), FileAccess.READ)
		if file == null or file.get_length() < FRAME_HEADER:
			continue
		var serial := file.get_32()
		var resolution := Vector2i(file.get_32(), file.get_32())
		var shape := Vector2(file.get_32(), file.get_32())
		var pixel_bytes := resolution.x * resolution.y * 4
		if file.get_length() != FRAME_HEADER + pixel_bytes:
			continue
		if serial != frame_ids.get(index, 0):
			_close_gpu_receiver(index)
			frame_ids[index] = serial
			panel_sizes[index] = resolution
			_read_source_size(index, resolution)
			var limit := Vector2i.ZERO if index in desktop_windows or index in desktop_monitors else screen_size(index)
			upload_frame(index, file.get_buffer(pixel_bytes), resolution, shape.aspect(), limit)
	if pid > 0 and not OS.is_process_running(pid):
		_clear_backend()
		status.text = "The Linux display worker stopped. Add a screen to restart it."


func _read_source_size(index: int, resolution: Vector2i) -> void:
	var path := instance_dir.path_join("panel-%d/sizes.json" % index)
	if not FileAccess.file_exists(path):
		return
	var content := FileAccess.get_file_as_string(path)
	var sizes: Variant = JSON.parse_string(content) if not content.is_empty() else null
	if sizes is Dictionary and sizes != source_sizes.get(index, {}):
		source_sizes[index] = sizes
		# The log is what a report about a wrong picture needs.
		print("Panel %d: picture %s, received %s, virtual monitor %s" % [index + 1, resolution, sizes["stream"], sizes["monitor"]])


func _panel_size(index: int) -> Vector2i:
	return panel_sizes.get(index, screen_size(index))


func _clear_backend() -> void:
	gpu_receivers.clear()
	gpu_serials.clear()
	for index: int in active:
		restore_texture(index)
	active.clear()
	frame_ids.clear()
	published_input_side.clear()
	published_arrangement = ""
	source_sizes.clear()
	panel_sizes.clear()
	desktop_windows.clear()
	desktop_monitors.clear()
	failed_launches.clear()
	removals = 0
	pid = -1
	set_process(false)


func sample_performance() -> bool:
	if not super.sample_performance():
		return false
	pipewire_rates.clear()
	var now := Time.get_unix_time_from_system()
	for id: int in active:
		var path := frames_dir.path_join("panel-%d-pipewire-fps.json" % id)
		var modified := FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0
		if modified > 0 and now - modified < 3.0:
			var value := FileAccess.get_file_as_string(path).strip_edges()
			if value.is_valid_int():
				pipewire_rates[id] = value.to_int()
	return true


func pipewire_fps(id: int) -> int:
	return pipewire_rates.get(id, -1) if screen_fps.has(id) and id in active else -1


func output_status() -> String:
	return status.text


func can_resize_window(id: int) -> bool:
	return id in active


func resize_window(id: int, size: Vector2i) -> bool:
	if id in desktop_windows or id in desktop_monitors:
		return _command("resolution", id, {"size": [size.x, size.y]})
	# Xvfb's framebuffer is fixed while its apps are running. Scale its picture.
	frame_ids.erase(id)
	return true


func can_restart_capture(id: int) -> bool:
	return id in desktop_monitors


func restart_capture(id: int) -> bool:
	return can_restart_capture(id) and _command("restart_capture", id)


func can_turn_window(id: int) -> bool:
	return id in desktop_monitors


func turn_window(id: int, portrait: bool) -> void:
	if pid > 0 and managed_desktop:
		_command("turn", id, {"portrait": portrait})


## Title bars can lie over another window. Without an output name the pointer stays on them.
static func title_targets(bars: Array[Dictionary], view: Vector2) -> Array[Dictionary]:
	var targets: Array[Dictionary] = []
	for bar in bars:
		for part in ["title", "resize"]:
			var area: Rect2 = bar[part]
			var corners: Array = []
			for corner in [area.position, Vector2(area.end.x, area.position.y), area.end, Vector2(area.position.x, area.end.y)]:
				var point: Vector2 = (bar["frame"] as Transform2D) * corner
				corners.append([point.x / view.x, point.y / view.y])
			targets.append({"output": "", "corners": corners, "depth": float(bar["depth"]) - 0.001})
	return targets


func _select_interacted_output(pointer: Dictionary) -> void:
	var stamp := int(pointer.get("interaction_stamp", 0))
	var output := str(pointer.get("interacted_output", ""))
	if stamp <= last_interaction_stamp or output.is_empty():
		return
	last_interaction_stamp = stamp
	for id: int in desktop_monitors:
		var index := panel_ids.find(id)
		var path := instance_dir.path_join("panel-%d/monitor-name" % id)
		if index >= 0 and FileAccess.file_exists(path) and FileAccess.get_file_as_string(path) == output:
			workspace_action.emit("select", index)
			return


func _update_spatial_pointer() -> void:
	var runtime := OS.get_environment("XDG_RUNTIME_DIR")
	if runtime.is_empty() or not managed_desktop or not spatial_output.visible:
		native_pointer_active = false
		spatial_output.controls.draw_cursor = false
		if spatial_output.is_input_away and not spatial_output.visible:
			spatial_output.is_input_away = false
			spatial_output.controls.set_away("")
		return
	if spatial_output.is_input_away:
		spatial_output.controls.draw_cursor = false
		return
	var ticks := Time.get_ticks_msec()
	var status_path := runtime.path_join("rayliminal-spatial-pointer.json")
	var fresh := FileAccess.file_exists(status_path) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(status_path) < 2.0
	var pointer: Variant = JSON.parse_string(FileAccess.get_file_as_string(status_path)) if fresh else null
	native_pointer_active = pointer is Dictionary and int(pointer.get("pid", 0)) == OS.get_process_id()
	if native_pointer_active:
		_select_interacted_output(pointer)
	var routed: bool = native_pointer_active and pointer.get("routed", false)
	spatial_output.controls.draw_cursor = routed
	if routed:
		var position := Vector2(pointer["x"], pointer["y"]) * spatial_output.controls.size
		spatial_output.controls.show_routed_cursor(position)
	if ticks - spatial_input_tick < 25:
		return
	spatial_input_tick = ticks
	var target := runtime.path_join("rayliminal-spatial-layout.json")
	var host := spatial_output.controls
	var camera := spatial_output.output_camera
	if host.size.x <= 0.0 or host.size.y <= 0.0:
		return
	var panels: Array[Dictionary] = []
	# Without targets the pointer stays in this window, where menus and dialogs are.
	var has_dialog := spatial_output.has_dialog()
	if not host.arranging and not host.show_apps and not has_dialog:
		for id: int in desktop_monitors:
			var index := panel_ids.find(id)
			var path := instance_dir.path_join("panel-%d/monitor-name" % id)
			if index < 0 or not FileAccess.file_exists(path):
				continue
			var panel: Node3D = workspace.panels[index]
			if not panel.visible:
				continue
			var corners: Array = []
			for point: Vector2 in workspace.project_panel(index, camera, host.size):
				corners.append([point.x, point.y])
			if corners.size() == 4:
				panels.append({"output": FileAccess.get_file_as_string(path), "corners": corners,
					"depth": panel.global_position.distance_squared_to(camera.global_position)})
	if not has_dialog:
		panels.append_array(title_targets(host.title_bars, host.size))
	panels.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["depth"] < b["depth"])
	var pending := target + ".tmp"
	var file := FileAccess.open(pending, FileAccess.WRITE)
	if file:
		file.store_string(JSON.stringify({"pid": OS.get_process_id(), "panels": panels,
			"toolbar_start": maxf(0.0, 1.0 - 52.0 / host.size.y)}))
		file.close()
		DirAccess.rename_absolute(pending, target)
