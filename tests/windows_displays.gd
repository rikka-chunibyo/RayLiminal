extends SceneTree
## The Windows adapter with a stand-in for its helper. The helper itself is tested on GitHub, on Windows.

const WindowsDisplays = preload("res://displays/windows_displays.gd")
const HELPER := """#!/bin/sh
here="${0%/*}"
case "$1" in
	--monitors) cat "$here/monitors" ;;
	--shortcuts)
		echo "$3" >"$here/letters"
		printf 'Rh'
		sleep 0.1
		printf 'MMF'
		exec sleep 30 ;;
	--capture)
		while [ ! -e "$3/stop" ]; do sleep 0.02; done
		rm -r "$3" ;;
esac
"""


class FakeWindows extends WindowsDisplays:
	var helper := ""

	func _helper() -> String:
		return helper


func _initialize() -> void:
	run.call_deferred()


func wait_for(condition: Callable) -> bool:
	for attempt in 200:
		if condition.call():
			return true
		await create_timer(0.02).timeout
	return false


func run() -> void:
	var checks := {}
	var folder := ProjectSettings.globalize_path("user://windows test ü")
	DirAccess.make_dir_recursive_absolute(folder)
	var displays := FakeWindows.new()
	displays.helper = folder.path_join("helper.sh")
	FileAccess.open(displays.helper, FileAccess.WRITE).store_string(HELPER)
	FileAccess.set_unix_permissions(displays.helper, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER | FileAccess.UNIX_EXECUTE_OWNER)
	FileAccess.open(folder.path_join("monitors"), FileAccess.WRITE).store_string(
		'[{"id":"DISPLAY1","x":0,"y":0,"width":2560,"height":1440,"key":"main"},'
		+ '{"id":"DISPLAY2","x":-1920,"y":-200,"width":1920,"height":1080,"key":"left"},'
		+ '{"id":"DISPLAY3","x":-1920,"y":900,"width":1920,"height":1080,"key":""}]')
	displays.panel_ids = [5, 7]
	displays.panel_index = func() -> int: return 7
	displays.restore_panel = func(_id: int) -> void: pass
	displays.output = Window.new()
	displays.output.visible = false
	root.add_child(displays)

	# Godot calls the corner of the whole desktop 0, 0. Here that is the left display.
	checks["displays are found beside the main one"] = displays._monitors().map(
		func(monitor: Dictionary) -> Vector2i: return Vector2i(int(monitor.x), int(monitor.y))) == [Vector2i(1920, 200), Vector2i(0, 0), Vector2i(0, 1100)]
	displays.workers[5] = {"monitor": "main"}
	checks["a captured display is known by more than its number"] = displays.app_entries().map(
		func(entry: Dictionary) -> String: return entry.id) == ["DISPLAY2", "DISPLAY3"]
	displays.workers.clear()

	var requests: Array[String] = []
	displays._launch_capture(7, "DISPLAY3")
	var worker: Dictionary = displays.workers.get(7, {})
	checks["a display without a key uses its number"] = worker.get("monitor") == "DISPLAY3"
	for combination: Array in [[true, true, 0x40], [true, true, 0], [true, false, 0x40], [false, false, 0x61]]:
		var event := InputEventKey.new()
		event.pressed = true
		event.keycode = KEY_Q
		event.ctrl_pressed = combination[0]
		event.alt_pressed = combination[1]
		event.unicode = combination[2]
		if displays.send_key(event):
			requests.append(FileAccess.get_file_as_string(worker.directory.path_join("%012d.request" % displays.request_number)))
	checks["AltGr types, shortcuts do not"] = requests == ["key 64 1", "key 97 1"]
	displays.stop_app_panel(7)
	checks["the capture helper ends by itself"] = displays.workers.is_empty() and OS.is_process_running(worker.pid) \
		and await wait_for(func() -> bool: return displays.released.is_empty())
	checks["it leaves no folder"] = not DirAccess.dir_exists_absolute(worker.directory)

	var actions: Array = []
	displays.workspace_action.connect(func(action: String, index: int) -> void: actions.append([action, index]))
	await create_timer(0.1).timeout
	checks["no global keys without an output"] = displays.global_keys.is_empty()
	displays.output.visible = true
	checks["each press arrives once"] = await wait_for(func() -> bool: return actions.size() >= 4) \
		and actions == [["recenter", 1], ["maximize", 1], ["maximize", 1], ["follow", 1]]
	checks["a taken key is named"] = displays.notice.contains("Ctrl+Alt+Shift+H")
	checks["the helper gets the letters"] = FileAccess.get_file_as_string(folder.path_join("letters")).strip_edges() == "RMFH"
	var pid: int = displays.global_keys.get("pid", 0)
	displays.output.visible = false
	checks["the keys are freed afterwards"] = pid > 0 and await wait_for(func() -> bool: return displays.global_keys.is_empty()) \
		and not DirAccess.dir_exists_absolute("/proc/%d" % pid)
	actions.clear()
	displays.output.visible = true
	checks["they return with the next output"] = await wait_for(func() -> bool: return actions.size() >= 4)
	OS.execute("kill", [str(displays.global_keys.pid)])
	checks["a helper that crashed is forgotten"] = await wait_for(func() -> bool: return displays.global_keys.is_empty())
	displays.output.free()
	displays.free()
	WindowsDisplays._remove_folder(folder)

	var failures := checks.keys().filter(func(name: String) -> bool: return not checks[name])
	print("Windows displays: ", "passed" if failures.is_empty() else "failed: %s" % [failures])
	quit(0 if failures.is_empty() else 1)
