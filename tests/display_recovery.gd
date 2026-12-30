extends SceneTree

const LinuxDisplays = preload("res://displays/linux_displays.gd")
const AndroidDisplays = preload("res://displays/android_displays.gd")
const Controls = preload("res://displays/glasses_controls.gd")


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


func run() -> void:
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
