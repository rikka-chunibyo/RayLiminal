extends SceneTree

const DisplayPanels = preload("res://displays/display_panels.gd")
const Toolbar = preload("res://displays/glasses_controls.gd")
const Workspace = preload("res://spatial/spatial_workspace.gd")


class FakeDisplays extends DisplayPanels:
	var leaked := 0
	var question := {}
	var answer := ""

	func app_entries() -> Array:
		return [
			{"id": "org.kde.dolphin.desktop", "label": "Dolphin"},
			{"id": "firefox.desktop", "label": "Firefox"},
			{"id": "org.kde.konsole.desktop", "label": "Konsole"},
			{"id": "off.desktop", "label": "LibreOffice Fire"},
			{"id": "web.desktop", "label": "Web Firewall"},
		]

	func share_entries() -> Array:
		return [{"id": "share", "label": "Share desktop window", "share": true}]

	func recent_apps() -> Array:
		return ["org.kde.konsole.desktop"]

	func send_key(_event: InputEventKey, _from_output := false) -> bool:
		leaked += 1
		return true

	func pending_window_choice() -> Dictionary:
		return question

	func choose_app_window(_id: int, _token: String, window: String) -> void:
		answer = window
		question = {}


var toolbar := Toolbar.new()


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var ranked := Toolbar.find_apps(
		[{"id": "one", "label": "One"}, {"id": "two", "label": "Two"}], "", ["one"], ["two"])
	if ranked.front()["id"] != "two":
		push_error("Pinned apps must appear ahead of recent apps")
		quit(1)
		return
	var displays := FakeDisplays.new()
	displays.workspace = Workspace.new()
	displays.panel_index = func() -> int: return -1
	displays.window_title = func(_id: int) -> String: return ""
	root.add_child(displays)
	root.add_child(displays.workspace)
	toolbar.adapter = displays
	root.add_child(toolbar)
	toolbar.set_deferred("size", Vector2(1920, 1080))
	var opened: Array = []
	var actions: Array = []
	displays.open_app_requested.connect(func(id: String, _label: String) -> void: opened.append(id))
	displays.workspace_action.connect(func(action: String, index: int) -> void: actions.append([action, index]))
	await process_frame

	var checks := {}
	toolbar.fire_action(2)
	checks["recent first"] = labels() == ["Konsole", "Dolphin", "Firefox", "LibreOffice Fire", "Web Firewall"]
	type("fIRe")
	checks["best match first"] = labels() == ["Firefox", "LibreOffice Fire", "Web Firewall"]
	press(KEY_DOWN)
	press(KEY_UP)
	press(KEY_UP)
	press(KEY_ENTER)
	checks["enter opens the first"] = opened == ["firefox.desktop"] and not toolbar.show_apps
	press(KEY_A, "a")
	checks["keys reach the app again"] = displays.leaked == 1

	toolbar.fire_action(2)
	type("fire")
	press(KEY_DOWN)
	press(KEY_ENTER)
	checks["arrows move"] = opened[-1] == "off.desktop"
	toolbar.fire_action(2)
	type("zz")
	press(KEY_ENTER)
	checks["no match opens nothing"] = labels().is_empty() and toolbar.show_apps and opened.size() == 2
	press(KEY_BACKSPACE)
	press(KEY_BACKSPACE)
	press(KEY_BACKSPACE)
	checks["backspace"] = labels().size() == 5
	press(KEY_ESCAPE)
	checks["escape closes"] = not toolbar.show_apps

	toolbar.vr_controls = true
	toolbar.fire_action(2)
	toolbar._type_key("D")
	checks["vr keyboard"] = toolbar.keyboard_visible and toolbar.search == "d" and labels()[0] == "Dolphin"
	await process_frame
	await process_frame
	checks["list above the keyboard"] = toolbar.app_rows.all(func(row: Rect2) -> bool:
		return toolbar.keyboard_keys.all(func(key: Dictionary) -> bool: return not row.intersects(key["rect"])))
	press(KEY_ESCAPE)
	toolbar.fire_action(5)
	var tools: Array = toolbar.entries.map(func(entry: Dictionary) -> String: return entry["id"])
	checks["four controls in the dock"] = toolbar.buttons.size() == 4
	checks["empty workspace hides window actions"] = not tools.has("maximize") and not tools.has("delete")
	toolbar.activate(tools.find("workspace"))
	press(KEY_ESCAPE)
	checks["escape returns from workspace tools"] = labels().has("Workspace")
	toolbar.activate(tools.find("workspace"))
	toolbar.activate(toolbar.entries.size() - 1)
	checks["sharing is in workspace tools"] = opened[-1] == "share" and not toolbar.show_apps and not toolbar.keyboard_visible
	checks["nothing leaked"] = displays.leaked == 1

	displays.panel_ids = [7]
	displays.workspace.add_panel()
	displays.question = {"panel": 7, "token": "t", "heading": "Notice", "entries": [{"id": "w", "label": "Window"}]}
	await process_frame
	press(KEY_ESCAPE)
	checks["cancelling leaves no empty window"] = displays.answer.is_empty() and actions == [["delete", 0]]

	var failed := checks.keys().filter(func(name: String) -> bool: return not checks[name])
	print("App launcher: ", "passed" if failed.is_empty() else "failed: %s" % ", ".join(failed))
	quit(0 if failed.is_empty() else 1)


func labels() -> Array:
	return toolbar.entries.map(func(entry: Dictionary) -> String: return entry["label"])


func type(text: String) -> void:
	for character in text:
		press(KEY_NONE, character)


func press(key: Key, character := "") -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = key
	event.unicode = character.unicode_at(0) if not character.is_empty() else 0
	toolbar.handle_event(event)
