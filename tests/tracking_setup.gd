extends SceneTree

const LinuxDisplays = preload("res://displays/linux_displays.gd")
const Main = preload("res://ui/main.gd")
const Tracking = preload("res://tracking/rayneo_usb_pose.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")
const FINISHED_PID := 2147483000


# Replaces the system queries that setup() and a finished installation run.
class OfflineDisplays extends LinuxDisplays:
	func _refresh_apps() -> void:
		pass

	func _check_dependencies() -> bool:
		_update_setup_notice()
		return false


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var main: Control = Main.new()
	main.status = Label.new()
	var displays := OfflineDisplays.new()
	displays.workspace = Workspace.new()
	root.add_child(displays.workspace)
	root.add_child(displays)
	displays.setup(SubViewport.new(), func() -> int: return -1, Callable(), Callable())
	main.displays = displays
	main.driver_pose = Tracking.new()
	main.driver_toggle = CheckButton.new()
	main.driver_toggle.set_pressed_no_signal(true)
	displays.tracking_setup_changed.connect(main._update_status)

	var checks := {}
	checks["files written"] = displays._write_setup_files() and files_match(displays)
	main._update_status()
	checks["hidden at first"] = not displays.allow_tracking.visible
	main.driver_pose._disconnected(Tracking.PERMISSION_DENIED)
	main.driver_message = main.driver_pose.localized_message()
	main._update_status()
	checks["offered when denied"] = displays.allow_tracking.visible and main.status.text.contains(tr("Allow glasses tracking"))

	# A second setup must not start, or change what the first one reports.
	displays.setup_option = LinuxDisplays.TRACKING_SETUP
	displays.setup_pid = OS.get_process_id()
	displays._update_setup_buttons()
	displays._run_setup(LinuxDisplays.POINTER_SETUP)
	checks["one setup at a time"] = (
		displays.setup_option == LinuxDisplays.TRACKING_SETUP
		and displays.install_setup.disabled and displays.allow_tracking.disabled
	)

	finish(displays, "1", "Error executing command as another user: Not authorized\n\nThis incident has been reported.\n")
	checks["error shown"] = (
		main.status.text == "Error executing command as another user: Not authorized"
		and displays.allow_tracking.visible and not displays.allow_tracking.disabled
		and not displays.install_setup.disabled
	)
	finish(displays, "1", "")
	checks["silent failure shown"] = main.status.text == tr("Glasses tracking setup did not finish.")
	finish(displays, "0", "RayLiminal USB permissions installed.\n")
	checks["asks to reconnect"] = main.status.text == tr(LinuxDisplays.TRACKING_READY) and not displays.allow_tracking.visible

	var pointer_status: String = main.status.text
	displays.setup_option = LinuxDisplays.POINTER_SETUP
	finish(displays, "1", "Pointer failed\n")
	checks["pointer reports apart"] = displays.status.text == "Pointer failed" and main.status.text == pointer_status
	main._clear_tracking_notice()
	main._update_status()
	checks["offered again"] = displays.allow_tracking.visible

	for file in DirAccess.get_files_at(displays.setup_directory):
		DirAccess.remove_absolute(displays.setup_directory.path_join(file))
	DirAccess.remove_absolute(displays.setup_directory)
	var failed := checks.keys().filter(func(name: String) -> bool: return not checks[name])
	print("Glasses tracking setup: ", "passed" if failed.is_empty() else "failed: %s" % ", ".join(failed))
	quit(0 if failed.is_empty() else 1)


func finish(displays: LinuxDisplays, result: String, log: String) -> void:
	for entry: Array in [["result", result], ["setup.log", log]]:
		var file := FileAccess.open(displays.setup_directory.path_join(entry[0]), FileAccess.WRITE)
		file.store_string(entry[1])
		file.close()
	displays.setup_pid = FINISHED_PID
	displays._poll_setup()


func files_match(displays: LinuxDisplays) -> bool:
	for name in ["setup-linux.sh", "panel_host.py", "desktop_window.py", "70-rayliminal.rules"]:
		var source := FileAccess.get_file_as_bytes("res://linux_bridge/" + name)
		if source.is_empty() or FileAccess.get_file_as_bytes(displays.setup_directory.path_join(name)) != source:
			return false
	return true
