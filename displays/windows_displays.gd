extends "res://displays/display_panels.gd"

const NAVIGATION := {KEY_ENTER: 13, KEY_KP_ENTER: 13, KEY_BACKSPACE: 8, KEY_TAB: 9,
	KEY_ESCAPE: 27, KEY_PAGEUP: 33, KEY_PAGEDOWN: 34, KEY_END: 35, KEY_HOME: 36,
	KEY_LEFT: 37, KEY_UP: 38, KEY_RIGHT: 39, KEY_DOWN: 40, KEY_DELETE: 46}
var output: Window
var workers: Dictionary[int, Dictionary] = {}
var request_number := 0
var notice := ""

var driver_ready := false
var install_pid := 0
var install_result := ""
var install_button: Button
var install_status: Label
var leases: Dictionary[int, Dictionary] = {}
var released: Array[Dictionary] = []


func prepare_setup() -> void:
	clear_leftovers(OS.get_user_data_dir())
	setup_controls = VBoxContainer.new()
	var body := Shell.card(setup_controls, "Virtual screens", "screen_add")
	_refresh_driver()
	install_status = Label.new()
	install_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	install_status.custom_minimum_size.x = 240
	install_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	install_status.text = tr("Virtual display driver installed." if driver_ready else "The virtual display driver is required to add screens.")
	body.add_child(install_status)
	install_button = add_button(Shell.button_row(body), "Install virtual display driver", _install_driver, not driver_ready)
	install_button.theme_type_variation = &"PrimaryButton"
	install_button.icon = Icons.get_icon("download")


func _refresh_driver() -> void:
	driver_ready = FileAccess.file_exists(_helper()) and OS.execute(_helper(), ["--has-vdd"], []) == 0


func _install_driver() -> void:
	if install_pid > 0:
		return
	var script := _helper().get_base_dir().path_join("install-vdd.ps1")
	if not FileAccess.file_exists(script):
		install_status.text = tr("The virtual display installer is missing.")
		install_status.show()
		return
	install_result = ProjectSettings.globalize_path("user://vdd-install-%d.txt" % OS.get_process_id())
	DirAccess.remove_absolute(install_result)
	var shell := OS.get_environment("SystemRoot").path_join("System32/WindowsPowerShell/v1.0/powershell.exe")
	install_pid = OS.create_process(shell, ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, install_result])
	install_button.disabled = install_pid > 0
	install_status.text = tr("Approve the Windows driver installation prompt.") if install_pid > 0 else tr("Could not start the virtual display installer.")
	install_status.show()


func adds_screens() -> bool:
	return driver_ready


func _start_lease(id: int, portrait: bool) -> void:
	var directory := ProjectSettings.globalize_path("user://windows-lease-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		_failed(id, "Could not start the virtual screen.")
		return
	var pid := OS.create_process(_helper(), ["--lease-vdd", directory, str(OS.get_process_id())])
	if pid <= 0:
		DirAccess.remove_absolute(directory)
		_failed(id, "Could not start the virtual screen.")
		return
	leases[id] = {"pid": pid, "directory": directory, "pending": true, "portrait": portrait,
		"deadline": Time.get_ticks_msec() + 12000}
	notice = "Starting virtual screen…"


func _poll_leases() -> void:
	for id: int in leases.keys():
		var lease := leases[id]
		var running := OS.is_process_running(lease.pid)
		if not lease.pending:
			if running:
				_poll_mode(id, lease)
			else:
				stop_app_panel(id)
				_failed(id, "Windows virtual screen disconnected.")
			continue
		var path: String = lease.directory.path_join("result")
		var result := FileAccess.get_file_as_string(path).strip_edges() if FileAccess.file_exists(path) else ""
		if running and result.begins_with("DISPLAY") and result.substr(7).is_valid_int():
			lease.pending = false
			lease.modes = _read_modes(lease.directory)
			_launch_capture(id, result)
			if workers.has(id):
				var size := screen_size(id)
				if size in screen_resolution_choices(id, lease.portrait):
					_queue_mode(id, size, lease.portrait)
				elif lease.portrait and not _queue_mode(id, current_screen_resolution(id), true):
					notice = "This Windows screen does not support portrait at its current resolution."
		elif not result.is_empty() or not running or Time.get_ticks_msec() >= int(lease.deadline):
			_release_lease(id)
			if result == "error 259":
				for entry: Dictionary in app_entries():
					if entry.get("virtual", false):
						_launch_capture(id, entry.id)
						break
				if workers.has(id):
					continue
			_failed(id, tr("Could not create a virtual screen (%s). Use Capture existing display in Workspace tools.") % (result if not result.is_empty() else "timeout"))
	for index in range(released.size() - 1, -1, -1):
		var lease := released[index]
		if not OS.is_process_running(lease.pid):
			var path: String = lease.directory.path_join("result")
			if FileAccess.file_exists(path):
				var result := FileAccess.get_file_as_string(path).strip_edges()
				if lease.report_release and result.begins_with("error "):
					notice = tr("Windows could not remove the virtual screen (%s).") % result.trim_prefix("error ")
			for file in DirAccess.get_files_at(lease.directory):
				DirAccess.remove_absolute(lease.directory.path_join(file))
			DirAccess.remove_absolute(lease.directory)
			released.remove_at(index)


func _release_lease(id: int) -> void:
	if not leases.has(id):
		return
	var lease := leases[id]
	leases.erase(id)
	var signal_file := FileAccess.open(lease.directory.path_join("stop"), FileAccess.WRITE)
	if signal_file != null:
		signal_file.close()
	lease.report_release = not lease.pending
	released.append(lease)


func _helper() -> String:
	return OS.get_executable_path().get_base_dir().path_join("rayliminal-desktop.exe")


func workspace_window() -> Window:
	return output


func is_output_active() -> bool:
	return is_instance_valid(output) and output.visible


func open_label() -> String:
	return "Add screen"


func share_entries() -> Array:
	var entries: Array = []
	if driver_ready:
		entries.append({"id": "capture_existing", "label": tr("Capture existing display")})
	if is_output_active():
		entries.append({"id": "stop_output", "label": tr("Stop output")})
	return entries


func close_label(_id: int) -> String:
	return "Remove screen"


func output_status() -> String:
	return notice


func _monitors() -> Array:
	var response: Array = []
	if not FileAccess.file_exists(_helper()) or OS.execute(_helper(), ["--monitors"], response) != 0:
		notice = "Windows desktop capture helper is unavailable."
		return []
	var parsed: Variant = JSON.parse_string("".join(response))
	return parsed if parsed is Array else []


func _is_output_monitor(monitor: Dictionary, screen: int) -> bool:
	if screen < 0 or screen >= DisplayServer.get_screen_count():
		return false
	return Vector2i(int(monitor.x), int(monitor.y)) == DisplayServer.screen_get_position(screen)


func virtual_output_screens() -> Array[int]:
	var excluded: Array[int] = []
	for monitor: Dictionary in _monitors():
		if monitor.get("virtual", false):
			for screen in range(DisplayServer.get_screen_count()):
				if _is_output_monitor(monitor, screen):
					excluded.append(screen)
	return excluded


func output_key(screen: int) -> String:
	for monitor: Dictionary in _monitors():
		if not monitor.get("virtual", false) and _is_output_monitor(monitor, screen):
			return monitor.get("key", "")
	return ""


func screen_for_output(key: String) -> int:
	for monitor: Dictionary in _monitors():
		if monitor.get("virtual", false) or monitor.get("key", "") != key:
			continue
		for screen in range(DisplayServer.get_screen_count()):
			if _is_output_monitor(monitor, screen):
				return screen
	return -1


func app_entries() -> Array:
	notice = ""
	var entries := []
	for monitor: Dictionary in _monitors():
		if is_output_active() and _is_output_monitor(monitor, output.current_screen):
			continue
		if workers.values().any(func(worker: Dictionary) -> bool: return worker.monitor == monitor.id):
			continue
		entries.append({"id": monitor.id, "virtual": monitor.get("virtual", false), "label": "%s · %d × %d" % [
			monitor.id, monitor.width, monitor.height]})
	notice = "Extend your Windows desktop to add another screen." if entries.is_empty() and notice.is_empty() else notice
	return entries


func prepare_output(screen: int) -> void:
	for monitor: Dictionary in _monitors():
		if not _is_output_monitor(monitor, screen):
			continue
		# Moving the output onto a captured screen would capture RayLiminal itself.
		for id: int in workers.keys():
			if workers[id].monitor == monitor.id:
				_remove_screen(id)


func _remove_screen(id: int) -> void:
	var index := panel_ids.find(id)
	if index >= 0:
		workspace_action.emit("delete", index)


func _failed(id: int, reason: String) -> void:
	notice = reason
	_remove_screen.call_deferred(id)


func launch_app_panel(id: int, app: String) -> void:
	restore_app_panel(id, app, false)


func restore_app_panel(id: int, app: String, portrait: bool) -> void:
	stop_app_panel(id)
	notice = ""
	if app == SCREEN:
		_start_lease(id, portrait)
	else:
		_launch_capture(id, app)


func _launch_capture(id: int, app: String) -> void:
	var monitor := {}
	for candidate: Dictionary in _monitors():
		if candidate.id == app:
			monitor = candidate
			break
	if monitor.is_empty() or (is_output_active() and _is_output_monitor(monitor, output.current_screen)):
		if notice.is_empty():
			notice = "This Windows screen is unavailable."
		_failed(id, notice)
		return
	var directory := ProjectSettings.globalize_path("user://windows-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	if DirAccess.make_dir_recursive_absolute(directory) != OK:
		_failed(id, "Could not create the Windows capture directory.")
		return
	var size := Vector2i(3840, 2160) if owns_screen_mode(id) else screen_size(id)
	var pid := OS.create_process(_helper(), ["--capture", app, directory, str(OS.get_process_id()),
		str(size.x), str(size.y), str(capture_rate)])
	if pid <= 0:
		DirAccess.remove_absolute(directory)
		_failed(id, "Could not start Windows desktop capture.")
		return
	notice = ""
	workers[id] = {"pid": pid, "directory": directory, "monitor": app, "size": Vector2i(int(monitor.width), int(monitor.height)), "sequence": 0,
		"last_frame": Time.get_ticks_msec()}


func has_launch_failed(id: int) -> bool:
	return not workers.has(id) and not leases.has(id)


func _process(_delta: float) -> void:
	if install_pid > 0 and not OS.is_process_running(install_pid):
		install_pid = 0
		_refresh_driver()
		install_button.disabled = driver_ready
		install_status.text = tr(FileAccess.get_file_as_string(install_result) if FileAccess.file_exists(install_result)
			else "The virtual display driver could not be installed.")
		DirAccess.remove_absolute(install_result)
	_poll_leases()
	for id: int in workers.keys():
		var worker := workers[id]
		var file := FileAccess.open(worker.directory.path_join("frame.rgba"), FileAccess.READ)
		if file != null:
			var sequence := file.get_32()
			var size := Vector2i(file.get_32(), file.get_32())
			var native_size := Vector2i(file.get_32(), file.get_32())
			if sequence != worker.sequence and size.x > 0 and size.y > 0 \
					and maxi(size.x, size.y) <= 3840 and mini(size.x, size.y) <= 2160 \
					and native_size.x > 0 and native_size.y > 0 and file.get_length() == 20 + size.x * size.y * 4:
				worker.sequence = sequence
				worker.size = native_size
				worker.last_frame = Time.get_ticks_msec()
				upload_frame(id, file.get_buffer(size.x * size.y * 4), size, native_size.aspect())
			file.close()
		if Time.get_ticks_msec() - int(worker.last_frame) > 5000 and (worker.sequence == 0 or not OS.is_process_running(worker.pid)):
			stop_app_panel(id)
			_failed(id, "Windows desktop capture stopped.")


func stop_app_panel(id: int) -> void:
	if not workers.has(id):
		_release_lease(id)
		return
	var worker := workers[id]
	workers.erase(id)
	if OS.is_process_running(worker.pid):
		OS.kill(worker.pid)
	_release_lease(id)
	for filename in DirAccess.get_files_at(worker.directory):
		DirAccess.remove_absolute(worker.directory.path_join(filename))
	DirAccess.remove_absolute(worker.directory)
	if captured.has(id):
		restore_texture(id)


func _exit_tree() -> void:
	for id: int in workers.keys():
		# The workspace may already be leaving the tree.
		captured.erase(id)
		stop_app_panel(id)
	for id in leases.keys():
		_release_lease(id)


func owns_screen_mode(id: int) -> bool:
	return leases.has(id) and not leases[id].pending


func _read_modes(directory: String) -> Array[PackedStringArray]:
	var modes: Array[PackedStringArray] = []
	var path := directory.path_join("modes")
	if FileAccess.file_exists(path):
		for line in FileAccess.get_file_as_string(path).split("\n", false):
			var mode := line.strip_edges().split(" ", false)
			if mode.size() == 3:
				modes.append(mode)
	return modes


func screen_resolution_choices(id: int, portrait: bool) -> Array[Vector2i]:
	var sizes := super.screen_resolution_choices(id, portrait)
	if not owns_screen_mode(id):
		return sizes
	var choices: Array[Vector2i] = []
	for size in sizes:
		if _supports_mode(id, size, portrait):
			choices.append(size)
	return choices


func _supports_mode(id: int, size: Vector2i, portrait: bool) -> bool:
	return PackedStringArray([str(size.x), str(size.y), str(int(portrait))]) in leases[id].modes


func current_screen_resolution(id: int) -> Vector2i:
	if not owns_screen_mode(id) or not workers.has(id):
		return screen_size(id)
	var native: Vector2i = workers[id].size
	return Vector2i(maxi(native.x, native.y), mini(native.x, native.y))


func can_resize_window(id: int) -> bool:
	if not workers.has(id):
		return false
	if not owns_screen_mode(id):
		return true
	var native: Vector2i = workers[id].size
	return not screen_resolution_choices(id, native.y > native.x).is_empty()


func resize_window(id: int, size: Vector2i) -> bool:
	if not workers.has(id):
		return false
	if not owns_screen_mode(id):
		return _request(workers[id], "resolution %d %d" % [size.x, size.y])
	var native: Vector2i = workers[id].size
	return _queue_mode(id, size, native.y > native.x)


func can_turn_window(id: int) -> bool:
	if not owns_screen_mode(id) or not workers.has(id):
		return false
	var native: Vector2i = workers[id].size
	return _supports_mode(id, current_screen_resolution(id), native.y <= native.x)


func turn_window(id: int, portrait: bool) -> void:
	if owns_screen_mode(id) and not _queue_mode(id, current_screen_resolution(id), portrait):
		notice = "Could not change this screen's orientation."


func _queue_mode(id: int, size: Vector2i, portrait: bool) -> bool:
	var lease := leases[id]
	if lease.has("mode_change") or not _supports_mode(id, size, portrait):
		return false
	var path: String = lease.directory.path_join("mode.request")
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return false
	file.store_string("%d %d %d" % [size.x, size.y, int(portrait)])
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		return false
	lease.mode_change = {"size": size, "portrait": portrait}
	return true


func _poll_mode(id: int, lease: Dictionary) -> void:
	if not lease.has("mode_change"):
		return
	var path: String = lease.directory.path_join("mode.result")
	if not FileAccess.file_exists(path):
		return
	var result := FileAccess.get_file_as_string(path).strip_edges()
	if DirAccess.remove_absolute(path) != OK:
		return
	var change: Dictionary = lease.mode_change
	lease.erase("mode_change")
	if result == "0":
		notice = ""
		native_screen_mode_changed.emit(id, change.size, change.portrait)
	else:
		notice = tr("Windows rejected the display mode (%s).") % result


func _request(worker: Dictionary, command: String) -> bool:
	request_number += 1
	var path: String = worker.directory.path_join("%012d" % request_number)
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(command)
	file.close()
	return DirAccess.rename_absolute(path + ".tmp", path + ".request") == OK


func output_pointer(hit: Vector3, button: int, pressed: bool) -> void:
	if not workers.has(int(hit.z)):
		return
	var worker := workers[int(hit.z)]
	if not worker.has("size"):
		return
	var pixel := panel_pixel(hit, worker.size)
	_request(worker, "pointer %d %d %d %d" % [pixel.x, pixel.y, button, int(pressed)])


func send_key(event: InputEventKey, _from_output := false) -> bool:
	var id: int = panel_index.call()
	if not workers.has(id) or not event.pressed or event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
		return false
	var worker := workers[id]
	if event.unicode >= 32:
		return _request(worker, "key %d 1" % event.unicode)
	if NAVIGATION.has(event.keycode):
		return _request(worker, "key %d 0" % NAVIGATION[event.keycode])
	return false
