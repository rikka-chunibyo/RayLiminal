extends SceneTree
## What the Linux adapter asks its worker for, what it does with the answers, and how it runs Python.

const LinuxDisplays = preload("res://displays/linux_displays.gd")


class Displays extends LinuxDisplays:
	var sent: Array = []

	func _command(action: String, index: int, values: Dictionary = {}) -> bool:
		sent.append([action, index, values])
		return action != "launch"


var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func touch(folder: String, name: String) -> void:
	FileAccess.open(folder.path_join(name), FileAccess.WRITE).close()


## The files of the helper for the shortcuts in KDE.
func test_shortcuts_and_lost_glasses() -> void:
	var displays := Displays.new()
	displays.managed_desktop = true
	displays.instance_dir = ProjectSettings.globalize_path("user://events-%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(displays.instance_dir)
	displays.panel_ids = [4, 7]
	displays.panel_index = func() -> int: return 7
	var output := displays.spatial_output
	output.controls.adapter = displays
	output.stopped.connect(func() -> void: displays.remember_output("linux", null))
	output.show()
	var actions: Array = []
	displays.workspace_action.connect(func(action: String, index: int) -> void: actions.append([action, index]))
	for name in ["00000000000000000011-maximize.action", "00000000000000000009-maximize.action",
			"00000000000000000010-recenter.action", "00000000000000000012-hide.action"]:
		touch(displays.instance_dir, name)
	displays._poll_switch()
	displays._poll_switch()
	check("each press counts once and in order", actions == [["maximize", 1], ["recenter", 1], ["maximize", 1], ["hide", 1]])

	var target := {"size": Vector2i(1920, 1080), "connector": "DP-1", "edid": "4a520100"}
	var side := displays.instance_dir.path_join("input-side.json")
	for away: bool in [false, true]:
		displays.remember_output("linux", target)
		output.show()
		output.is_input_away = away
		DirAccess.remove_absolute(side)
		touch(displays.instance_dir, "output-lost")
		displays._poll_switch()
		check("the view closes with the glasses and stays remembered", not output.visible and displays.preferred_output("linux") == target)
		check("the keyboard leaves the glasses once", FileAccess.file_exists(side) != away
			and (away or JSON.parse_string(FileAccess.get_file_as_string(side))["side"] == "desktop"))
		check("it knows where the keyboard was", displays.was_input_away == away)
	touch(displays.instance_dir, "close-request")
	displays._poll_switch()
	check("closing it while it is away keeps it closed", displays.preferred_output("linux") == null)

	DirAccess.remove_absolute(side)
	output.show()
	displays.switch_serial += 1
	displays.placement_pid = 1
	displays._publish_input_side()
	check("the keyboard waits until the view is in its place", not FileAccess.file_exists(side))
	displays.placement_pid = 0
	displays._publish_input_side()
	check("and comes then", FileAccess.file_exists(side))
	DirAccess.remove_absolute(side)
	DirAccess.remove_absolute(displays.instance_dir)
	output.free()
	displays.free()

	var view := SubViewport.new()
	view.own_world_3d = true
	var camera := Camera3D.new()
	view.add_child(camera)
	root.add_child(view)
	camera.make_current()
	var window := LinuxDisplays.SpatialOutput.new()
	window.force_native = true
	window.visible = false
	root.add_child(window)
	window.present(view, 0, false)
	check("KWin makes the view large only on its own display", window.visible and window.size.x < 10)
	window.stop()
	window.free()
	view.free()


func run() -> void:
	var displays := Displays.new()
	displays.managed_desktop = true
	displays.pid = OS.get_process_id()

	# Nothing may wait for a screen that the worker was never asked for.
	displays.missing_dependencies = ["GStreamer"]
	displays.launch_app_panel(1, displays.SCREEN)
	check("a screen without its components has failed", displays.sent.is_empty() and displays.has_launch_failed(1))
	displays.missing_dependencies.clear()
	displays.launch_app_panel(2, displays.SCREEN)
	check("a screen that could not be asked for has failed", displays.sent.size() == 1 and displays.has_launch_failed(2))
	check("other screens have not", not displays.has_launch_failed(3))
	displays.stop_app_panel(1)
	check("a removed screen is forgotten", displays.refused_launches == [2])

	displays.sent.clear()
	displays.vr_input = true
	displays.desktop_monitors = [3]
	displays.panel_index = func() -> int: return 3
	for character in "aßя€":
		var event := InputEventKey.new()
		event.pressed = true
		event.unicode = character.unicode_at(0)
		displays.send_key(event)
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	displays.send_key(enter)
	check("characters become X11 keys", displays.sent.map(func(entry: Array) -> int: return entry[2]["keysym"])
		== [0x61, 0xdf, 0x0100044f, 0x010020ac, 0xff0d])
	displays.pid = -1
	displays.free()
	test_shortcuts_and_lost_glasses()

	# Files in the folder where RayLiminal was started must not replace Python's own modules.
	var folder := ProjectSettings.globalize_path("user://stray-%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(folder)
	var files := {"base64.py": "raise SystemExit(9)", "json.py": "raise SystemExit(9)",
		"plain.sh": "cd '%s' && python3 -B -c 'import base64'" % folder,
		"ours.sh": "cd '%s' && python3 -B -c \"%s\" --check" % [folder,
			LinuxDisplays.python_bootstrap("import json, sys; print(json.dumps(sys.argv[1:]))")]}
	for name: String in files:
		var file := FileAccess.open(folder.path_join(name), FileAccess.WRITE)
		file.store_string(files[name])
		file.close()
	var output: Array = []
	check("a stray module is found first", OS.execute("sh", [folder.path_join("plain.sh")]) == 9)
	check("but not by the helpers", OS.execute("sh", [folder.path_join("ours.sh")], output) == 0
		and str(output[0]).strip_edges() == '["--check"]')
	for name: String in files:
		DirAccess.remove_absolute(folder.path_join(name))
	DirAccess.remove_absolute(folder)

	print("Linux displays: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)
