extends SceneTree

const Main = preload("res://ui/main.tscn")
const AndroidDisplays = preload("res://displays/android_displays.gd")
const WindowsDisplays = preload("res://displays/windows_displays.gd")


class FakeBridge:
	var displays := PackedStringArray()
	var presenting := false

	func externalDisplays() -> PackedStringArray:
		return displays

	func isPresenting() -> bool:
		return presenting

	func hasLaunchFailed(_id: int) -> bool:
		return false


var failures: Array[String] = []
var main: Control


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


## Which lines are done. Every other one must have a hint or a button.
func done() -> Array:
	var lines: Array = main._checks()
	for line: Array in lines:
		check("help for: " + line[1], line[0] or line.size() > 2)
	return lines.map(func(line: Array) -> bool: return line[0])


func shown() -> bool:
	# The list waits until nothing has changed for one round.
	main._update_checklist()
	main._update_checklist()
	return main.checklist.get_parent().visible


func buttons() -> Array:
	return main.checklist.find_children("*", "Button", true, false).filter(
		func(button: Button) -> bool: return not button.disabled).map(func(button: Button) -> String: return button.text)


func run() -> void:
	main = Main.instantiate()
	main.settings_path = "user://checklist-%d.cfg" % Time.get_ticks_usec()
	root.add_child(main)
	main.set_process(false)
	var linux: Node = main.displays
	var output: Window = linux.workspace_window()
	linux.screens.clear()
	linux.missing_dependencies.clear()
	linux.dependency_problem = ""
	linux.add_screen_item(linux.screens, 0, Vector2i(2560, 1600), 0)
	check("does not flash up", not main.checklist.get_parent().visible)
	check("one display, no screens", done() == [false, true, false, false] and shown())
	check("nothing to present on yet", buttons() == ["Turn on", "Add screen"])
	linux.add_screen_item(linux.screens, 1, Vector2i(1920, 1080), 1)
	check("glasses connected", done() == [true, true, false, false] and shown() and "Present 3D scene" in buttons())

	main.driver_toggle.set_pressed_no_signal(true)
	main.driver_message = tr("Connect RayNeo GT or GT Max over USB.")
	main._update_status()
	check("tracking says what it waits for", done()[1] == false and main._checks()[1][2] == main.driver_message)
	main.driver_pose.message = main.RayNeoUsbPose.PERMISSION_DENIED
	main._update_status()
	check("tracking needs permission", shown() and "Allow glasses tracking" in buttons())
	main.driver_live = true
	check("tracking is live", done()[1])

	linux.missing_dependencies.append("GStreamer")
	check("screens need the setup", shown() and "Open Setup" in buttons())
	linux.missing_dependencies.clear()
	main._add_panel({"type": "app", "app": linux.SCREEN, "label": "Screen 1"})
	linux.refused_launches.append(main.panel_ids[0])
	check("a failed screen is not enough", not done()[3])
	main.restore_ids.append(main.panel_ids[0])
	check("a saved screen opens with the view", done() == [true, true, false, true])
	output.show()
	check("gone when all is ready", done() == [true, true, true, true] and not shown())
	main._workspace_action("hide", -1)
	check("a hidden view is not ready", done() == [true, true, false, true] and shown() and "Show again" in buttons())
	main.vr.active = true
	check("not for a headset", not shown())
	main.vr.active = false
	main._workspace_action("hide", -1)
	main._delete_panel(0)
	main.driver_live = false
	main.driver_toggle.set_pressed_no_signal(false)
	output.hide()

	var android := AndroidDisplays.new()
	var bridge := FakeBridge.new()
	android.java = bridge
	main.displays = android
	check("phone without glasses", done() == [false, true, false, false] and shown() and buttons() == ["Turn on", "Choose display"])
	bridge.displays.append("2:Glasses")
	check("phone with glasses", done() == [true, true, false, false])
	bridge.presenting = true
	main.panel_ids.append(0)
	check("phone ready", done() == [true, true, true, true] and not shown())
	main.panel_ids.clear()

	var windows := WindowsDisplays.new()
	main.displays = windows
	main.desktop_screens = ItemList.new()
	main.desktop_screens.add_item("Display 1")
	check("Windows without the driver", done() == [false, true, false, false] and shown() and buttons() == ["Turn on", "Open Setup"])
	windows.driver_ready = true
	main.desktop_screens.add_item("Display 2")
	check("Windows with both", done() == [true, true, false, false] and shown() and buttons() == ["Turn on", "Present 3D scene", "Add screen"])

	main.displays = linux
	main.desktop_screens.free()
	android.free()
	windows.free()
	main.save_timer.stop()
	print("Checklist before the glasses go on: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)
