extends "res://displays/display_panels.gd"

const NAVIGATION := {KEY_ENTER: 13, KEY_KP_ENTER: 13, KEY_BACKSPACE: 8, KEY_TAB: 9,
	KEY_ESCAPE: 27, KEY_PAGEUP: 33, KEY_PAGEDOWN: 34, KEY_END: 35, KEY_HOME: 36,
	KEY_LEFT: 37, KEY_UP: 38, KEY_RIGHT: 39, KEY_DOWN: 40, KEY_DELETE: 46}
var output: Window
var workers: Dictionary[int, Dictionary] = {}
var request_number := 0
var notice := ""


func _helper() -> String:
	return OS.get_executable_path().get_base_dir().path_join("rayliminal-desktop.exe")


func workspace_window() -> Window:
	return output


func is_output_active() -> bool:
	return is_instance_valid(output) and output.visible


func open_label() -> String:
	return "Add screen"


func share_entries() -> Array:
	if is_output_active():
		return [{"id": "stop_output", "label": tr("Stop output")}]
	return []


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
		entries.append({"id": monitor.id, "label": "%s · %d × %d" % [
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
	stop_app_panel(id)
	notice = ""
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
	var size := screen_size(id)
	var pid := OS.create_process(_helper(), ["--capture", app, directory, str(OS.get_process_id()),
		str(size.x), str(size.y), str(capture_rate)])
	if pid <= 0:
		DirAccess.remove_absolute(directory)
		_failed(id, "Could not start Windows desktop capture.")
		return
	workers[id] = {"pid": pid, "directory": directory, "monitor": app, "sequence": 0,
		"last_frame": Time.get_ticks_msec()}


func has_launch_failed(id: int) -> bool:
	return not workers.has(id)


func _process(_delta: float) -> void:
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
		return
	var worker := workers[id]
	workers.erase(id)
	if OS.is_process_running(worker.pid):
		OS.kill(worker.pid)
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


func can_resize_window(id: int) -> bool:
	return workers.has(id)


func resize_window(id: int, size: Vector2i) -> bool:
	return workers.has(id) and _request(workers[id], "resolution %d %d" % [size.x, size.y])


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
