extends SceneTree

const LinuxDisplays = preload("res://displays/linux_displays.gd")
const WindowsDisplays = preload("res://displays/windows_displays.gd")
const AndroidDisplays = preload("res://displays/android_displays.gd")
const Controls = preload("res://displays/glasses_controls.gd")


class OfflineWindowsDisplays extends WindowsDisplays:
	var launched: Array[int] = []

	func _launch_capture(id: int, _app: String) -> void:
		launched.append(id)


class FlakyLinuxDisplays extends LinuxDisplays:
	var report: Variant = null
	var answers: Semaphore

	func _query_connectors() -> Variant:
		if answers != null:
			answers.wait()
		return report

	## Ask, and use the answer as soon as it is there.
	func refresh() -> bool:
		if connector_query == null and _refresh_output_topology():
			return true
		while connector_query.is_alive():
			OS.delay_msec(1)
		return _refresh_output_topology()


class Bridge:
	var events: PackedInt32Array
	var calls: Array = []
	var started: Array[int] = []
	var candidates := ["12:Glasses"]

	func pollOutputInput() -> PackedInt32Array:
		return events

	func isAppPanel(id: int) -> bool:
		return id in [10, 20]

	func panelKey(id: int, key: int, modifiers: int) -> void:
		calls.append([id, key, modifiers])

	func isPresenting() -> bool:
		return false

	func externalDisplays() -> Array:
		return candidates

	func startOutput(id: int) -> void:
		started.append(id)


class AndroidControls extends Controls:
	var events: Array = []
	var selected := 10

	func set_cursor(point: Vector2) -> void:
		events.append(point)

	func click(button: int, pressed: bool) -> void:
		events.append([button, pressed])
		if pressed:
			selected = 20

	func scroll(steps: int, _horizontal := false, _from_output := false) -> void:
		events.append(steps)

	func handle_event(event: InputEvent) -> bool:
		return adapter.send_key(event, true)


func _initialize() -> void:
	run.call_deferred()


func test_disconnected_windows_leases() -> bool:
	var helper := "cmd.exe" if OS.get_name() == "Windows" else "/bin/sh"
	var args := ["/C", "exit 0"] if OS.get_name() == "Windows" else ["-c", "exit 0"]
	var pid := OS.create_process(helper, args)
	if pid <= 0:
		return false
	for attempt in 30:
		if not OS.is_process_running(pid):
			break
		await create_timer(0.02).timeout

	var displays := OfflineWindowsDisplays.new()
	var directory := ProjectSettings.globalize_path("user://dead-lease-%d" % Time.get_ticks_usec())
	for id in [1, 2]:
		var path := directory.path_join(str(id))
		DirAccess.make_dir_recursive_absolute(path)
		var result := FileAccess.open(path.path_join("result"), FileAccess.WRITE)
		result.store_string("DISPLAY2")
		result.close()
		displays.leases[id] = {"pid": pid, "directory": path, "pending": id == 1,
			"deadline": Time.get_ticks_msec() + 5000, "portrait": false}
	displays._poll_leases()
	var passed := displays.leases.is_empty() and displays.released.is_empty() and displays.launched.is_empty()
	for id in [1, 2]:
		passed = passed and not DirAccess.dir_exists_absolute(directory.path_join(str(id)))
	DirAccess.remove_absolute(directory)
	await process_frame
	displays.free()
	return passed


func test_failed_connector_query() -> bool:
	var displays := FlakyLinuxDisplays.new()
	displays.managed_desktop = true
	var known := {Vector2i(1920, 0): "DP-1"}
	displays.physical_connectors = known.duplicate()
	displays.screen_topology = [Rect2i(9, 9, 9, 9)]
	# One failed query keeps the known connectors and is tried again on the same topology.
	var passed := not displays.refresh() and displays.physical_connectors == known
	displays.report = {"outputs": [{"enabled": true, "name": "HDMI-1", "pos": {"x": 0, "y": 0}}]}
	passed = passed and displays.refresh() and displays.physical_connectors.values() == ["HDMI-1"]
	# Without the tool, stop asking and fall back to the screen size.
	displays.report = null
	displays.screen_topology = [Rect2i(9, 9, 9, 9)]
	for attempt in 4:
		passed = passed and not displays.refresh()
	passed = passed and displays.refresh() and displays.physical_connectors.is_empty()
	displays.free()
	return passed


func test_slow_connector_query() -> bool:
	var displays := FlakyLinuxDisplays.new()
	displays.managed_desktop = true
	displays.answers = Semaphore.new()
	displays.report = {"outputs": [{"enabled": true, "name": "HDMI-1", "pos": {"x": 0, "y": 0}}]}
	var known := {Vector2i(1920, 0): "DP-1"}
	var places: Array[Rect2i] = [Rect2i(9, 9, 9, 9)]
	displays.physical_connectors = known.duplicate()
	displays.screen_topology = places.duplicate()
	# The query does not hold up the picture, and the known displays stay until it ends.
	var passed := true
	for attempt in 3:
		passed = passed and not displays._refresh_output_topology() and displays.connector_query.is_alive()
	passed = passed and displays.physical_connectors == known and displays.screen_topology == places
	# An answer about displays that have changed again is not used.
	displays.queried_topology = places.duplicate()
	displays.answers.post()
	passed = passed and not displays.refresh() and displays.physical_connectors == known
	displays.answers.post()
	passed = passed and displays.refresh() and displays.physical_connectors.values() == ["HDMI-1"]
	# Closing RayLiminal waits for a query that still runs.
	displays.screen_topology = places
	passed = passed and not displays._refresh_output_topology() and displays.connector_query.is_alive()
	displays.answers.post()
	displays._exit_tree()
	passed = passed and displays.connector_query == null
	displays.free()
	return passed


func test_mirrored_displays() -> bool:
	var area := Rect2i(0, 0, 1920, 1080)
	var larger := Rect2i(0, 0, 2560, 1440)
	return (LinuxDisplays.output_to_keep([area, area], [0, 1], area) == 0
		and LinuxDisplays.output_to_keep([larger, larger], [0, 1], area) == 0
		and LinuxDisplays.output_to_keep([area, larger], [1], area) == 1
		and LinuxDisplays.output_to_keep([area], [], area) == -1)


func run() -> void:
	if not test_failed_connector_query():
		push_error("A failed display query must keep the known connectors and be tried again.")
		quit(1)
		return
	if not test_slow_connector_query():
		push_error("A slow display query must not hold up the app or outlive it.")
		quit(1)
		return
	if not test_mirrored_displays():
		push_error("The view must stay open on mirrored displays, and close when its display is gone.")
		quit(1)
		return
	if not await test_disconnected_windows_leases():
		push_error("Windows must discard disconnected leases and their stale capture targets.")
		quit(1)
		return
	var laptop := Rect2i(0, 0, 1920, 1080)
	var glasses := Rect2i(1920, 0, 1920, 1080)
	var virtual := Rect2i(3840, 0, 1920, 1080)
	var connectors := LinuxDisplays.classify_connectors([
		{"enabled": true, "name": "eDP-1", "pos": {"x": 0, "y": 0}},
		{"enabled": true, "name": "DP-1", "pos": {"x": 1920, "y": 0}},
		{"enabled": true, "name": "Virtual-virtual-xdp-kde-RayLiminal", "pos": {"x": 3840, "y": 0}},
	])
	var connected := LinuxDisplays.matching_outputs([laptop, glasses, virtual], connectors, "DP-1", glasses.size, 0)
	var disconnected := LinuxDisplays.matching_outputs([laptop, virtual], connectors, "DP-1", glasses.size, 0)
	var reconnected := LinuxDisplays.matching_outputs([laptop, virtual, glasses], connectors, "DP-1", glasses.size, 0)
	var legacy := LinuxDisplays.matching_outputs([laptop, virtual, glasses], connectors, "", glasses.size, 0)

	var android := AndroidDisplays.new()
	var bridge := Bridge.new()
	var controls := AndroidControls.new()
	android.output_controls.free()
	android.output_controls = controls
	controls.adapter = android
	controls.size = Vector2(100, 100)
	android.java = bridge
	android.panel_index = func() -> int: return controls.selected
	bridge.events = PackedInt32Array([
		3, 31, 0, 4096, 0, # Ctrl+C in the first app
		0, 2000, 2000, 0, 0,
		0, 3000, 2000, 0, 0,
		1, 4000, 2000, 1, 1, # Click to focus the second app
		1, 11000, 2000, 1, 0, # Release outside the picture
		2, 4100, 2000, 0, -2,
		3, 50, 0, 4096, 0, # Ctrl+V in the second app
	])
	android._handle_external_input()
	var focus := bridge.calls == [[10, 31, 4096], [20, 50, 4096]]
	var mouse := controls.events.has([1, false]) and controls.events.has(-2)
	android.output_preferences.set_value("android", "target", "Glasses")
	android._restore_output()
	var restored := bridge.started == [12]
	bridge.candidates = ["13:Glasses", "14:Glasses"]
	android.next_output_poll = 0
	android._restore_output()
	var ambiguous := bridge.started == [12]
	controls.adapter = null
	controls.free()
	android.trackpad_button.free()
	android.trackpad_page.free()
	android.pad.hold.free()
	android.pad.free()
	android.menu.free()
	android.displays.free()
	android.status.free()
	android.free()

	var result := [connected == [1], disconnected.is_empty(), reconnected == [2],
		legacy == [2], focus, mouse, restored, ambiguous]
	print("Display recovery and Android input: ", "passed" if not result.has(false) else result)
	quit(1 if result.has(false) else 0)
