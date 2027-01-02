extends Control
## Input and on-screen controls for a presented workspace.

signal menu_closed

# The same actions also serve the Android trackpad and shortcut handlers.
enum Action { APP, LAYOUT, OPEN, CLOSE, RECENTER, TOOLS }
const MENU_ROW := 36.0
const Workspace = preload("res://spatial/spatial_workspace.gd")
const Icons = preload("res://ui/icons.gd")
# By the id of a menu entry. Entries without an icon keep their text in line with the others.
const ENTRY_ICONS := {
	"open_app": "apps", "switch_app": "switch", "resolution": "resolution", "restart_capture": "refresh",
	"follow": "eye", "maximize": "maximize", "delete": "close", "keyboard": "keyboard", "workspace": "layers",
	"window_tools": "tools", "profiles": "folder", "reset": "reset", "performance": "gauge", "pin": "pin",
	"cancel": "close", "": "close", "capture_existing": "monitor", "stop_output": "stop", "size": "resolution",
	"hide": "eye_off", "clock": "clock",
	"layout": "resolution", "rayliminal:desktop-window": "maximize", "rayliminal:desktop-monitor": "monitor",
}
const KEY_ROWS := ["1234567890", "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM"]
const MINT := Color("#36ecc7")
const INK := Color("#0d151e")
const TEXT := Color("#e8edf2")
const QUIET := Color("#9fb0c0")
const AMBER := Color("#ffc46b")
const APP_ROW := 48.0
const SEARCH_ROW := 52.0
var adapter: Node
var camera: Camera3D
var cursor := Vector2.ZERO
var arranging := false
var show_apps := false
var showing_tools := false
var resolution_target := -1
var launch_target := -1
var layout_app := ""
var app_option_buttons: Array[Rect2] = []
var menu_title := ""
var tools_target := -1
var workspace_tools := false
var looking := false
var entries: Array = []
var first_app := 0
var highlighted := 0
var search := ""
var apps: Array = []
var icons: Dictionary[String, Texture2D] = {}
var buttons: Array[Rect2] = []
var dock_actions: Array[int] = []
var surface_style := StyleBoxFlat.new()
var title_bars: Array[Dictionary] = []
var chrome_drag := ""
var vr_controls := false
var keyboard_visible := false
var keyboard_keys: Array[Dictionary] = []
var app_rows: Array[Rect2] = []
var dragging := 0
var start_hit := Vector3(0, 0, -1)
var last_hit := Vector3(0, 0, -1)
var pressed_at := 0
var pressed_point := Vector2.ZERO
var captured_id := -1
var started := false
var draw_cursor := true
var drawn_view: Array = []
var message := ""
var show_status_until := 0
var notice := ""
var notice_until := 0
var away := ""
var last_status := ""
var blank := false
var mouse_inside := false
var mouse_hidden := false
var clock_minute := -1
var battery := -1


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	resized.connect(queue_redraw)
	surface_style.bg_color = INK
	surface_style.border_color = INK.lightened(0.25)
	surface_style.set_border_width_all(1)
	surface_style.set_corner_radius_all(9)


func _process(_delta: float) -> void:
	if not visible or not is_instance_valid(adapter):
		return
	if blank != adapter.view_hidden:
		blank = adapter.view_hidden
		cancel_drag()
		_update_mouse()
		queue_redraw()
	if blank:
		# News waits until it can be seen.
		return
	_follow_view()
	if adapter.clock_enabled and clock_minute != _minute():
		clock_minute = _minute()
		battery = adapter.battery_percent()
		queue_redraw()
	if adapter.sample_performance():
		queue_redraw()
	var latest: String = adapter.output_status()
	if latest != last_status:
		# News such as a failed app must be readable here, not only on the desktop.
		last_status = latest
		show_status_until = maxi(show_status_until, Time.get_ticks_msec() + 8000)
	var current := latest if Time.get_ticks_msec() < show_status_until else ""
	if Time.get_ticks_msec() < notice_until:
		current = notice
	if current != message:
		message = current
		queue_redraw()


## Say that keyboard and mouse are somewhere else, or nothing if they are here.
func set_away(text: String) -> void:
	away = text
	if text.is_empty():
		# They would be in a view that shows nothing.
		_show_again()
	queue_redraw()


## Explain a click that had no effect. News about the app cannot replace it while it shows.
func show_notice(text: String) -> void:
	notice = tr(text)
	notice_until = Time.get_ticks_msec() + 8000


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED:
		if show_apps:
			close_menu()
		queue_redraw()
	elif what in [NOTIFICATION_WM_MOUSE_ENTER, NOTIFICATION_WM_MOUSE_EXIT]:
		mouse_inside = what == NOTIFICATION_WM_MOUSE_ENTER
		_update_mouse()


## The system draws the mouse over a real window. It must stay visible in the main window.
func _update_mouse() -> void:
	var hide_mouse := blank and mouse_inside and get_viewport() is Window and is_visible_in_tree()
	if hide_mouse != mouse_hidden:
		mouse_hidden = hide_mouse
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN if hide_mouse else Input.MOUSE_MODE_VISIBLE


static func _minute() -> int:
	return int(Time.get_unix_time_from_system() / 60.0)


## While everything is hidden, a click or key only brings it back.
func _show_again() -> bool:
	if not adapter.view_hidden:
		return false
	adapter.workspace_action.emit("hide", -1)
	return true


func _follow_view() -> void:
	# Title bars are drawn where the windows appear, so they move with the head too.
	if not is_instance_valid(camera):
		return
	var view: Array = [camera.global_transform, adapter.panel_ids.duplicate(), adapter.panel_index.call()]
	for index in adapter.panel_ids.size():
		var window: Node3D = adapter.workspace.panels[index]
		if window.visible:
			# An Android display can become ready and change shape without moving the window.
			view.append([window.global_transform, adapter.workspace.panel_size(index),
				adapter.can_turn_window(adapter.panel_ids[index])])
		else:
			view.append(null)
	if view != drawn_view:
		drawn_view = view
		queue_redraw()


func reset_pointer() -> void:
	cancel_drag()
	cursor = size / 2.0
	started = true
	queue_redraw()


func set_cursor(point: Vector2) -> void:
	if size.x <= 0 or size.y <= 0:
		return
	var old := cursor
	cursor = point.clamp(Vector2.ZERO, size - Vector2.ONE)
	var delta := cursor - old
	started = true
	if looking:
		adapter.look_requested.emit(delta * 0.22)
	elif dragging != 0 and captured_id in adapter.panel_ids:
		if arranging or not chrome_drag.is_empty():
			_adjust_panel(adapter.panel_ids.find(captured_id), delta)
		else:
			var hit: Vector3 = adapter.workspace.panel_coordinates(cursor, camera, adapter.panel_ids.find(captured_id))
			if hit.z >= 0:
				last_hit = Vector3(clampf(hit.x, 0, 1), clampf(hit.y, 0, 1), captured_id)
			adapter.output_pointer(last_hit, 0, false)
	elif show_apps:
		for i in range(app_rows.size()):
			if app_rows[i].has_point(cursor):
				highlighted = first_app + i
	elif not arranging and _button_at() < 0:
		adapter.output_pointer(_device_hit(_hit()), 0, false)
	queue_redraw()


func move_cursor(delta: Vector2) -> void:
	if not started:
		reset_pointer()
	set_cursor(cursor + delta)


func handle_event(event: InputEvent) -> bool:
	if not visible:
		return false
	if event is InputEventMouseMotion:
		set_cursor(event.position)
		return true
	if event is InputEventMouseButton:
		set_cursor(event.position)
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			if event.pressed:
				scroll(1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1, event.shift_pressed)
		else:
			click(event.button_index, event.pressed)
		return true
	if event is InputEventKey and event.pressed:
		var binding: int = event.get_keycode_with_modifiers()
		if adapter.view_hidden:
			# Nothing typed may reach an app that the user cannot see.
			if not event.echo and (binding == adapter.shortcuts["hide"] or event.keycode == KEY_ESCAPE):
				_show_again()
		elif not event.echo and binding == adapter.shortcuts["hide"]:
			adapter.workspace_action.emit("hide", -1)
		elif not event.echo and binding == adapter.shortcuts["layout"]:
			toggle_mode()
		elif not event.echo and binding == adapter.shortcuts["recenter"]:
			fire_action(4)
		elif not event.echo and binding == adapter.shortcuts["maximize"]:
			adapter.workspace_action.emit("maximize", adapter.panel_ids.find(adapter.panel_index.call()))
		elif not event.echo and binding == adapter.shortcuts["open"]:
			fire_action(2)
		elif show_apps:
			# Nothing typed into a menu may reach the app behind it.
			_menu_key(event)
		elif event.keycode == KEY_ESCAPE and arranging:
			toggle_mode()
		elif not arranging and adapter.send_key(event, true):
			return true
		elif not adapter.is_live_panel(adapter.panel_index.call()):
			var direction: Vector2 = {
				KEY_A: Vector2(4, 0), KEY_D: Vector2(-4, 0),
				KEY_W: Vector2(0, 4), KEY_S: Vector2(0, -4),
			}.get(event.physical_keycode, Vector2.ZERO)
			if direction == Vector2.ZERO:
				return false
			adapter.look_requested.emit(direction)
		else:
			return false
		return true
	return false


func click(button: int, pressed: bool) -> void:
	if not pressed:
		if button == MOUSE_BUTTON_LEFT:
			looking = false
		if dragging == button:
			if arranging and chrome_drag.is_empty() and cursor.distance_to(pressed_point) < 5.0 and adapter.is_live_panel(captured_id):
				show_notice("Layout mode is on, so clicks do not reach the app. Choose App in the toolbar to use it.")
			if not arranging and chrome_drag.is_empty() and last_hit.z >= 0:
				adapter.finish_output_gesture(start_hit, last_hit, button, Time.get_ticks_msec() - pressed_at)
			dragging = 0
			captured_id = -1
			chrome_drag = ""
		return
	if dragging != 0 or button not in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE] or _show_again():
		return
	var action := _button_at()
	if button == MOUSE_BUTTON_LEFT and action >= 0:
		fire_action(action)
		return
	if keyboard_visible and button == MOUSE_BUTTON_LEFT:
		for key in keyboard_keys:
			if key["rect"].has_point(cursor):
				_type_key(key["label"])
				return
	if show_apps:
		if button == MOUSE_BUTTON_LEFT:
			if is_launching():
				for i in range(app_option_buttons.size()):
					if app_option_buttons[i].has_point(cursor):
						_open_app_options(entries[first_app + i])
						return
			for i in range(app_rows.size()):
				if app_rows[i].has_point(cursor):
					activate(first_app + i)
					return
		queue_redraw()
		return
	if button == MOUSE_BUTTON_LEFT:
		for chrome in title_bars:
			var index: int = chrome["index"]
			if _over(chrome, "close"):
				adapter.workspace_action.emit("delete", index)
				return
			if _over(chrome, "follow"):
				adapter.workspace_action.emit("select", index)
				adapter.workspace_action.emit("follow", index)
				return
			if _over(chrome, "turn"):
				adapter.workspace_action.emit("select", index)
				adapter.workspace_action.emit("turn", index)
				return
			if _over(chrome, "maximize"):
				adapter.workspace_action.emit("select", index)
				adapter.workspace_action.emit("maximize", index)
				return
			var resize := _over(chrome, "resize")
			if resize or _over(chrome, "title"):
				adapter.workspace_action.emit("select", index)
				captured_id = adapter.panel_ids[index]
				dragging = button
				chrome_drag = "resize" if resize else "move"
				return
	var hit := _hit()
	if hit.z < 0:
		looking = button == MOUSE_BUTTON_LEFT
		return
	adapter.workspace_action.emit("select", int(hit.z))
	if not arranging and not adapter.is_live_panel(adapter.panel_index.call()):
		return
	dragging = button
	start_hit = _device_hit(hit)
	last_hit = start_hit
	captured_id = int(last_hit.z)
	pressed_at = Time.get_ticks_msec()
	pressed_point = cursor
	if not arranging:
		adapter.output_pointer(last_hit, button, true)


func cancel_drag() -> void:
	looking = false
	if dragging != 0 and not arranging and chrome_drag.is_empty() and last_hit.z >= 0:
		# Release a button already sent to a live pointer, without synthesizing
		# a tap or swipe on platforms that commit gestures on completion.
		adapter.output_pointer(last_hit, dragging, false)
	dragging = 0
	captured_id = -1
	chrome_drag = ""


func is_launching() -> bool:
	return show_apps and not showing_tools


func close_menu() -> void:
	if is_launching() and vr_controls:
		keyboard_visible = false
	show_apps = false
	showing_tools = false
	resolution_target = -1
	launch_target = -1
	layout_app = ""
	menu_title = ""
	tools_target = -1
	workspace_tools = false
	search = ""
	menu_closed.emit()
	queue_redraw()


func set_search(text: String) -> void:
	search = text.left(40)
	entries = find_apps(apps, search, adapter.recent_apps(), adapter.pinned_apps())
	first_app = 0
	highlighted = 0
	queue_redraw()


## Best matches first: the name starts with the text, then a word in it, then any part of it.
static func find_apps(all: Array, text: String, recent: Array, pinned: Array = []) -> Array:
	var query := text.strip_edges().to_lower()
	var found: Array = []
	for i in range(all.size()):
		var label := str(all[i]["label"]).to_lower()
		var id := str(all[i]["id"])
		var rank := 0
		if label.begins_with(query):
			rank = 0
		elif label.contains(" " + query):
			rank = 1
		elif label.contains(query):
			rank = 2
		elif id.to_lower().contains(query):
			rank = 3
		else:
			continue
		var used := recent.find(id)
		var pin := pinned.find(id)
		found.append([pin if pin >= 0 else pinned.size(), rank, used if used >= 0 else recent.size(), i])
	found.sort()
	return found.map(func(match: Array) -> Dictionary: return all[match[3]])


## Open the marked entry. Without a selection that is the first one.
func activate(index := -1) -> void:
	if index < 0:
		index = highlighted
	if not show_apps or index >= entries.size():
		return
	var entry: Dictionary = entries[index]
	var id: String = entry["id"]
	if not layout_app.is_empty():
		if id == "pin":
			adapter.toggle_pinned_app(layout_app)
		_return_from_app_layout(entry.get("mode", -1))
	elif resolution_target >= 0:
		var target := resolution_target
		close_menu()
		if not adapter.change_screen_resolution.call(target, entry["size"]):
			show_notice(tr("Could not change this screen's resolution."))
	elif not showing_tools or entry.get("share", false):
		_open_app(entry)
	elif id == "spacing":
		# Stays open, because one step is small.
		adapter.workspace_action.emit(id, entry["value"])
	else:
		var panel := tools_target
		close_menu()
		match id:
			"workspace": _open_workspace_tools(panel)
			"performance":
				adapter.set_performance_enabled(not adapter.performance_enabled)
				queue_redraw()
			"clock":
				adapter.set_clock_enabled(not adapter.clock_enabled)
				clock_minute = -1
				queue_redraw()
			"window_tools": _open_window_tools(panel)
			"keyboard": keyboard_visible = not keyboard_visible
			"resolution": _open_resolution(panel)
			"restart_capture":
				if adapter.restart_capture(panel):
					show_notice("Restarting capture…")
				else:
					show_notice("Could not restart capture.")
			"open_app": _open_launcher(panel)
			"capture_existing": _open_launcher()
			"switch_app": adapter.switch_app(panel)
			"delete":
				var index_on_screen: int = adapter.panel_ids.find(panel)
				if index_on_screen >= 0:
					adapter.workspace_action.emit("delete", index_on_screen)
			_: adapter.workspace_action.emit(id, entry.get("value", adapter.panel_ids.find(panel)))


func _open_app(entry: Dictionary) -> void:
	var target := launch_target
	close_menu()
	var id := str(entry["id"])
	if target >= 0 and not id.begins_with("rayliminal:"):
		if adapter.can_open_on_screen(target):
			adapter.open_on_screen(target, id)
		else:
			show_notice(tr("This screen is unavailable."))
	else:
		adapter.open_app_requested.emit(id, str(entry["label"]))
	show_status_until = Time.get_ticks_msec() + 12000


func _menu_key(event: InputEventKey) -> void:
	if event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
		return
	match event.keycode:
		KEY_ESCAPE:
			if not layout_app.is_empty():
				_return_from_app_layout(-1)
			elif workspace_tools:
				var panel := tools_target
				close_menu()
				_open_window_tools(panel)
			else:
				close_menu()
		KEY_ENTER, KEY_KP_ENTER:
			if not event.echo:
				activate()
		KEY_UP: _highlight(highlighted - 1)
		KEY_DOWN: _highlight(highlighted + 1)
		KEY_RIGHT:
			if is_launching() and highlighted < entries.size() and _has_app_options():
				_open_app_options(entries[highlighted])
		KEY_PAGEUP: _highlight(highlighted - _rows())
		KEY_PAGEDOWN: _highlight(highlighted + _rows())
		KEY_BACKSPACE:
			if is_launching():
				set_search(search.left(maxi(0, search.length() - 1)))
		_:
			if is_launching() and event.unicode >= 32 and event.unicode != 127:
				set_search(search + String.chr(event.unicode))


func _highlight(index: int) -> void:
	highlighted = clampi(index, 0, maxi(0, entries.size() - 1))
	first_app = clampi(first_app, maxi(0, highlighted - _rows() + 1), highlighted)
	queue_redraw()


func scroll(steps: int, depth := false, mouse_wheel := false) -> void:
	if adapter.view_hidden:
		return
	if show_apps:
		first_app = clampi(first_app - steps, 0, maxi(0, entries.size() - _rows()))
		highlighted = clampi(highlighted, first_app, first_app + _rows() - 1)
		queue_redraw()
		return
	if arranging:
		var hit := _hit()
		var index: int = int(hit.z) if hit.z >= 0 else adapter.panel_ids.find(adapter.panel_index.call())
		if index >= 0:
			var field := 2 if depth else 3
			var value: float = adapter.workspace.layouts[index][field]
			adapter.workspace.set_layout_value(index, field, value * pow(1.09, -steps if depth else steps))
			adapter.workspace_action.emit("edit", index)
		return
	var hit := _device_hit(_hit())
	if hit.z >= 0 and adapter.is_live_panel(int(hit.z)):
		adapter.workspace_action.emit("select", adapter.panel_ids.find(int(hit.z)))
		if mouse_wheel:
			adapter.wheel_output(hit, steps)
		else:
			adapter.scroll_output(hit, steps)


func toggle_mode() -> void:
	cancel_drag()
	arranging = not arranging
	close_menu()
	queue_redraw()


func fire_action(index: int) -> void:
	if _show_again():
		return
	var id: int = adapter.panel_index.call()
	var selected: int = adapter.panel_ids.find(id)
	match index:
		Action.APP, Action.LAYOUT:
			if arranging != (index == Action.LAYOUT):
				toggle_mode()
		Action.OPEN:
			cancel_drag()
			var opening := not is_launching()
			close_menu()
			if adapter.adds_screens():
				_open_app({"id": adapter.SCREEN, "label": ""})
				var new_screen: int = adapter.panel_index.call()
				if adapter.needs_launcher(new_screen):
					_open_launcher(new_screen)
			elif opening:
				_open_launcher()
		Action.CLOSE:
			if selected >= 0:
				cancel_drag()
				adapter.workspace_action.emit("delete", selected)
		Action.RECENTER:
			adapter.workspace_action.emit("recenter", -1)
		Action.TOOLS:
			cancel_drag()
			var opening := not showing_tools or not layout_app.is_empty()
			close_menu()
			if opening:
				_open_window_tools(id)
	queue_redraw()


func _open_window_tools(id: int) -> void:
	var selected: int = adapter.panel_ids.find(id)
	var title: String = adapter.window_title.call(id) if selected >= 0 else ""
	_open_tools_menu(id, title if not title.is_empty() else tr("Window tools"))
	if adapter.can_open_on_screen(id):
		var label := "Open app" if adapter.needs_launcher(id) else "Open app on this screen"
		entries.append({"id": "open_app", "label": tr(label)})
	if adapter.needs_launcher(id):
		entries.append({"id": "switch_app", "label": tr("Switch app")})
	if selected >= 0:
		if adapter.can_reopen_app(id):
			entries.append({"id": "reopen", "label": tr("Reopen app")})
		if adapter.can_resize_window(id):
			entries.append({"id": "resolution", "label": tr("Screen resolution")})
		if adapter.can_turn_window(id):
			entries.append({"id": "turn", "label": _turn_label(selected)})
		if adapter.can_restart_capture(id):
			entries.append({"id": "restart_capture", "label": tr("Restart capture")})
		entries.append({"id": "follow", "label": _follow_label(selected)})
		entries.append({"id": "maximize", "label": tr("Maximize or restore")})
		entries.append({"id": "delete", "label": tr(adapter.close_label(id))})
	if vr_controls:
		entries.append({"id": "keyboard", "label": tr("Keyboard")})
	else:
		# The name of the key tells how to come back.
		entries.append({"id": "hide", "label": "%s (%s)" % [tr("Hide everything"), OS.get_keycode_string(adapter.shortcuts["hide"])]})
	entries.append({"id": "workspace", "label": tr("Workspace")})
	queue_redraw()


func _open_workspace_tools(id: int) -> void:
	_open_tools_menu(id, tr("Workspace"))
	workspace_tools = true
	entries = [
		{"id": "window_tools", "label": tr("Window tools")},
		{"id": "profiles", "label": tr("Workspaces")},
		{"id": "spacing", "label": tr("Increase window spacing"), "value": 1},
		{"id": "spacing", "label": tr("Decrease window spacing"), "value": -1},
		{"id": "reset", "label": tr("Reset layout")},
		{"id": "performance", "label": tr("Hide performance" if adapter.performance_enabled else "Show performance")},
		{"id": "clock", "label": tr("Hide clock" if adapter.clock_enabled else "Show clock")},
	]
	entries.append_array(adapter.share_entries())
	queue_redraw()


func _open_tools_menu(id: int, title: String) -> void:
	tools_target = id
	menu_title = title
	show_apps = true
	showing_tools = true
	first_app = 0
	highlighted = 0
	entries = []


func _open_resolution(id: int) -> void:
	if not adapter.can_resize_window(id):
		return
	var index: int = adapter.panel_ids.find(id)
	if index < 0:
		return
	_open_tools_menu(id, tr("Screen resolution"))
	resolution_target = id
	var active_size: Vector2i = adapter.current_screen_resolution(id)
	var portrait: bool = adapter.workspace.is_portrait(index)
	for size: Vector2i in adapter.screen_resolution_choices(id, portrait):
		var dimensions := Vector2i(size.y, size.x) if portrait else size
		var caption := "%d × %d" % [dimensions.x, dimensions.y]
		if size == active_size:
			highlighted = entries.size()
			caption += " (" + tr("Current") + ")"
		entries.append({"id": "size", "label": caption, "size": size})
	_highlight(highlighted)


func _has_app_options() -> bool:
	return adapter.can_pin_apps() or (launch_target < 0 and not adapter.app_layout_choices().is_empty())


func _open_app_options(entry: Dictionary) -> void:
	_open_tools_menu(-1, entry["label"])
	layout_app = entry["id"]
	var choices: PackedStringArray = adapter.app_layout_choices() if launch_target < 0 else PackedStringArray()
	var current: int = adapter.app_layout(layout_app)
	for mode in choices.size():
		var caption := choices[mode]
		if current == mode:
			caption += " (" + tr("Current") + ")"
		entries.append({"id": "layout", "label": caption, "mode": mode})
	if adapter.can_pin_apps():
		var label := "Unpin" if layout_app in adapter.pinned_apps() else "Pin"
		entries.append({"id": "pin", "label": tr(label)})
	entries.append({"id": "cancel", "label": tr("Cancel")})
	_highlight(current)


func _return_from_app_layout(mode: int) -> void:
	var app := layout_app
	if mode >= 0:
		adapter.set_app_layout(app, mode)
	layout_app = ""
	menu_title = ""
	showing_tools = false
	set_search(search)
	for index in entries.size():
		if entries[index]["id"] == app:
			_highlight(index)
			break


func _open_launcher(target := -1) -> void:
	launch_target = target
	apps = adapter.app_entries()
	show_apps = true
	keyboard_visible = keyboard_visible or vr_controls
	set_search("")
	# The keys must arrive here and not in the app that was used last.
	if OS.get_name() != "Android" and not get_window().has_focus():
		get_window().grab_focus()


func _adjust_panel(index: int, delta: Vector2) -> void:
	var values: PackedFloat32Array = adapter.workspace.layouts[index].duplicate()
	var motion := delta * (120.0 / maxf(size.x, 1.0))
	if chrome_drag == "resize":
		values[3] *= exp((delta.x + delta.y) * 0.005)
	elif dragging == MOUSE_BUTTON_LEFT and adapter.workspace.followed() == index:
		adapter.workspace.move_follow(Vector2(motion.x, -motion.y))
	elif dragging == MOUSE_BUTTON_LEFT:
		values[0] += motion.x
		values[1] -= motion.y
	elif dragging == MOUSE_BUTTON_RIGHT:
		values[4] += motion.x
		values[5] += motion.y
	adapter.workspace.set_layout(index, values)
	adapter.workspace_action.emit("edit", index)


func _hit() -> Vector3:
	if not is_instance_valid(camera):
		return Vector3(0, 0, -1)
	return adapter.workspace.panel_hit(cursor, camera)


func _device_hit(hit: Vector3) -> Vector3:
	var index := int(hit.z)
	return Vector3(hit.x, hit.y, adapter.panel_ids[index] if index >= 0 and index < adapter.panel_ids.size() else -1)


func _button_at() -> int:
	for i in range(buttons.size()):
		if buttons[i].has_point(cursor):
			return dock_actions[i]
	return -1


func _rows() -> int:
	if is_launching():
		return clampi(int((_menu_bottom() - SEARCH_ROW - 20) / APP_ROW), 1, 7)
	return clampi(int((_menu_bottom() - 56) / MENU_ROW), 1, 9)


func _menu_bottom() -> float:
	return size.y - 60 if not keyboard_visible else size.y - 69 - _key_size() * 5


func _key_size() -> float:
	return minf(size.x / 12.0, 48.0)


func _draw() -> void:
	buttons.clear()
	app_rows.clear()
	dock_actions.clear()
	app_option_buttons.clear()
	title_bars.clear()
	keyboard_keys.clear()
	if size.x < 24 or size.y < 52 or not is_instance_valid(adapter) or adapter.view_hidden:
		return
	var font := get_theme_default_font()
	_draw_titles(font)
	if keyboard_visible:
		_draw_keyboard(font)
	var width := minf(600.0, size.x - 12.0)
	var left := (size.x - width) / 2.0
	_draw_dock(font, left, width)
	if adapter.clock_enabled:
		_draw_clock(font, left + width + 8.0)
	if is_launching():
		_draw_launcher(font)
	elif show_apps:
		_draw_menu(font)
	if not show_apps and not message.is_empty():
		var height := font.get_multiline_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, width - 16, 14).y + 10
		var bottom := size.y - 53.0 if not keyboard_visible else size.y - 65.0 - _key_size() * 5.0
		var banner := Rect2(left, bottom - height, width, height)
		draw_rect(banner, INK)
		draw_multiline_string(font, banner.position + Vector2(8, 5 + font.get_ascent(14)), message,
			HORIZONTAL_ALIGNMENT_LEFT, width - 16, 14, -1, TEXT)
	if adapter.performance_enabled:
		_draw_performance(font)
	if not away.is_empty():
		var bar_width := clampf(font.get_string_size(away, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x + 18.0, width, size.x - 12.0)
		var bar := Rect2((size.x - bar_width) / 2.0, 12, bar_width, 34)
		draw_rect(bar, MINT)
		draw_string(font, bar.position + Vector2(8, 23), away, HORIZONTAL_ALIGNMENT_CENTER, bar_width - 16, 16, INK)
	if started and not show_apps and dragging == 0:
		_draw_hint(font)
	if started and draw_cursor:
		draw_circle(cursor, 6.0, INK, true, -1, true)
		draw_circle(cursor, 4.0, MINT, true, -1, true)


func _draw_performance(font: Font) -> void:
	var width := minf(size.x - 24.0, 284.0)
	var top := 12.0 if away.is_empty() else 54.0
	var row := 22.0
	var available := floori((size.y - top - 70.0) / row)
	if width < 100.0 or available < 2:
		return
	var render: int = adapter.render_fps
	var lines: Array[String] = [
		tr("Workspace FPS: %s") % (str(render) if render >= 0 else "—"),
		tr("Capture target: %d FPS") % adapter.capture_rate,
	]
	var ids: Array[int] = adapter.panel_ids
	var count := mini(ids.size(), maxi(0, available - 2))
	if count < ids.size() and count > 0:
		count -= 1 # Reserve one row to indicate screens beyond the available height.
	for index in range(count):
		var id := ids[index]
		var label: String = adapter.window_title.call(id) if adapter.window_title.is_valid() else ""
		if label.is_empty():
			label = tr("Screen %d") % (index + 1)
		var fps: int = adapter.screen_fps.get(id, -1)
		var source_fps: int = adapter.pipewire_fps(id)
		if source_fps >= 0:
			width = minf(size.x - 24.0, 410.0)
			var capture := tr("Capture %d FPS") % fps if fps >= 0 else "—"
			lines.append("%s · %s · %s" % [capture, tr("PipeWire %d FPS") % source_fps, label])
		else:
			lines.append("%s · %s" % [tr("%d FPS") % fps if fps >= 0 else "—", label])
	if count < ids.size() and available > 2:
		lines.append(tr("+%d more screens") % (ids.size() - count))
	var box := Rect2(12, top, width, row * lines.size() + 12)
	draw_style_box(surface_style, box)
	for index in lines.size():
		draw_string(font, box.position + Vector2(10, 23 + index * row), lines[index],
			HORIZONTAL_ALIGNMENT_LEFT, width - 20, 16, MINT if index == 0 else TEXT)


func _draw_dock(font: Font, left: float, width: float) -> void:
	dock_actions.assign([Action.OPEN, Action.APP if arranging else Action.LAYOUT, Action.RECENTER, Action.TOOLS])
	var captions := [tr(adapter.open_label()), tr("Layout mode" if arranging else "App mode"),
		tr("Recenter"), tr("Window tools")]
	var icon_names := ["screen_add" if adapter.adds_screens() else "apps", "move" if arranging else "pointer", "recenter", "tools"]
	var cell := (width - 12.0) / dock_actions.size()
	draw_style_box(surface_style, Rect2(left, size.y - 52.0, width, 46.0))
	var chosen := [show_apps and (is_launching() or not layout_app.is_empty()), arranging,
		false, showing_tools and layout_app.is_empty()]
	for i in dock_actions.size():
		var rect := Rect2(left + 6.0 + i * cell, size.y - 47.0, cell, 36.0)
		buttons.append(rect)
		if chosen[i] or (started and rect.has_point(cursor)):
			draw_rect(rect.grow(-2.0), INK.lightened(0.2))
		var color := MINT if chosen[i] or i == 0 else TEXT
		# Icon and text are centered together. A narrow toolbar keeps only the icons.
		var font_size := clampi(int(cell / 8.0), 10, 16)
		var text_width := font.get_string_size(captions[i], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		if cell < 76.0 or text_width + 26.0 > cell - 8.0:
			text_width = minf(text_width, cell - 34.0) if cell >= 76.0 else 0.0
		var start := rect.get_center().x - (18.0 + (7.0 + text_width if text_width > 0.0 else 0.0)) / 2.0
		Icons.draw(self, icon_names[i], Vector2(start + 9.0, rect.get_center().y), 18, color)
		if text_width > 0.0:
			draw_string(font, Vector2(start + 25.0, rect.position.y + 24), captions[i],
				HORIZONTAL_ALIGNMENT_LEFT, text_width + 1.0, font_size, color)


func _draw_clock(font: Font, left: float) -> void:
	var text := Time.get_time_string_from_system().left(5)
	var charge := "%d%%" % battery
	var time_width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	var width := time_width + 24.0
	if battery >= 0:
		width += font.get_string_size(charge, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x + 38.0
	var box := Rect2(left, size.y - 52.0, width, 46.0)
	if box.end.x > size.x:
		return
	draw_style_box(surface_style, box)
	draw_string(font, Vector2(left + 12.0, size.y - 23.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, QUIET)
	if battery >= 0:
		var color := AMBER if battery <= 15 else QUIET
		Icons.draw(self, "battery", Vector2(left + time_width + 35.0, size.y - 29.0), 18, color)
		draw_rect(Rect2(left + time_width + 29.5, size.y - 31.0, 8.5 * minf(battery, 100) / 100.0, 4.0), color)
		draw_string(font, Vector2(left + time_width + 50.0, size.y - 23.0), charge, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, color)


func _draw_menu(font: Font) -> void:
	var count := mini(_rows(), entries.size() - first_app)
	var width := minf(size.x - 20, 460)
	var left := (size.x - width) / 2.0
	var top := _menu_bottom() - count * MENU_ROW - 6.0
	var header := font.get_multiline_string_size(menu_title, HORIZONTAL_ALIGNMENT_LEFT, width - 28, 16).y + 14
	draw_style_box(surface_style, Rect2(left, top - header, width, count * MENU_ROW + header + 6.0))
	draw_multiline_string(font, Vector2(left + 14.0, top - header + 7.0 + font.get_ascent(16)), menu_title,
		HORIZONTAL_ALIGNMENT_LEFT, width - 28, 16, -1, MINT)
	for i in range(count):
		var row := Rect2(left + 6.0, top + i * MENU_ROW, width - 12.0, MENU_ROW)
		app_rows.append(row)
		var active := first_app + i == highlighted
		if active:
			draw_rect(row, INK.lightened(0.2))
		var entry: Dictionary = entries[first_app + i]
		var label: String = tr(entry["label"]) if entry.get("translate", false) else entry["label"]
		var icon := _entry_icon(entry)
		if not icon.is_empty():
			Icons.draw(self, icon, row.position + Vector2(19, MENU_ROW / 2.0), 18, MINT if active else QUIET)
		draw_string(font, row.position + Vector2(38, 23), label,
			HORIZONTAL_ALIGNMENT_LEFT, row.size.x - 46, 16, TEXT)


func _entry_icon(entry: Dictionary) -> String:
	match entry["id"]:
		"turn":
			var index: int = adapter.panel_ids.find(tools_target)
			return "landscape" if index >= 0 and adapter.workspace.is_portrait(index) else "portrait"
		"spacing": return "spread" if entry["value"] > 0 else "narrow"
	return ENTRY_ICONS.get(entry["id"], "")


func _draw_launcher(font: Font) -> void:
	var count := mini(_rows(), entries.size() - first_app)
	var width := minf(size.x - 20, 640)
	var left := (size.x - width) / 2.0
	var top := _menu_bottom() - maxi(1, count) * APP_ROW
	var field := Rect2(left, top - SEARCH_ROW, width, SEARCH_ROW)
	draw_style_box(surface_style, Rect2(left, field.position.y - 6, width, field.size.y + maxi(1, count) * APP_ROW + 12))
	draw_line(field.position + Vector2(12, SEARCH_ROW - 1), field.end - Vector2(12, 1), INK.lightened(0.25), 1)
	draw_string(font, field.position + Vector2(16, 34), search if not search.is_empty() else tr("Search apps on this screen" if launch_target >= 0 else "Type to search apps"),
		HORIZONTAL_ALIGNMENT_LEFT, width - 32, 22, TEXT if not search.is_empty() else QUIET)
	var caret := field.position.x + 12
	if not search.is_empty():
		caret += 6 + minf(font.get_string_size(search, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x, width - 32)
	draw_line(Vector2(caret, field.position.y + 13), Vector2(caret, field.position.y + 39), MINT, 2)
	if count == 0:
		draw_string(font, Vector2(left + 16, top + 31), tr("No launchable apps found") if apps.is_empty() else tr("No app matches"),
			HORIZONTAL_ALIGNMENT_LEFT, width - 32, 20, QUIET)
	var can_pin: bool = adapter.can_pin_apps()
	var layouts: PackedStringArray = adapter.app_layout_choices() if launch_target < 0 else PackedStringArray()
	var pinned: Array = adapter.pinned_apps() if can_pin else []
	for i in range(count):
		var row := Rect2(left, top + i * APP_ROW, width, APP_ROW)
		app_rows.append(row)
		if first_app + i == highlighted:
			draw_rect(row.grow(-4.0), INK.lightened(0.2))
		var entry: Dictionary = entries[first_app + i]
		var tile := Rect2(row.position + Vector2(14, 8), Vector2(32, 32))
		var icon := _app_icon(entry)
		if icon != null:
			var dimensions := icon.get_size()
			var fitted := dimensions * (tile.size.x / maxf(dimensions.x, dimensions.y))
			draw_texture_rect(icon, Rect2(tile.get_center() - fitted / 2.0, fitted), false)
		else:
			draw_rect(tile, INK.lightened(0.15))
			draw_string(font, tile.position + Vector2(0, 23), str(entry["label"]).left(1).to_upper(),
				HORIZONTAL_ALIGNMENT_CENTER, 32, 18, MINT)
		var label: String = entry["label"]
		var label_width := width - 76
		if can_pin or not layouts.is_empty():
			var button := Rect2(row.end.x - 56, row.position.y + 5, 50, row.size.y - 10)
			app_option_buttons.append(button)
			if button.has_point(cursor):
				draw_rect(button, INK.lightened(0.28))
			Icons.draw(self, "tools", button.get_center(), 20, MINT if button.has_point(cursor) else QUIET)
			label_width -= 52
		var detail := tr("Pinned") if entry["id"] in pinned else ""
		if not layouts.is_empty():
			var mode: int = adapter.app_layout(entry["id"])
			if mode > 0 and mode < layouts.size():
				detail = layouts[mode] if detail.is_empty() else detail + " · " + layouts[mode]
		var text_y := 31.0 if detail.is_empty() else 20.0
		draw_string(font, row.position + Vector2(60, text_y), label,
			HORIZONTAL_ALIGNMENT_LEFT, label_width, 18, TEXT)
		if not detail.is_empty():
			draw_string(font, row.position + Vector2(60, 38), detail,
				HORIZONTAL_ALIGNMENT_LEFT, label_width, 13, QUIET)


func _app_icon(entry: Dictionary) -> Texture2D:
	var path := str(entry.get("icon", ""))
	var app := str(entry["id"])
	var key := ("app:" + app) if path.is_empty() else ("file:" + path)
	if not icons.has(key):
		# Only visible rows request icons. Cache missing icons too.
		var picture: Image
		if path.is_empty():
			var png: PackedByteArray = adapter.app_icon_png(app)
			if not png.is_empty():
				picture = Image.new()
				if picture.load_png_from_buffer(png) != OK:
					picture = null
		else:
			picture = Image.load_from_file(path)
		if picture != null and not picture.is_empty():
			var edge := maxi(picture.get_width(), picture.get_height())
			if edge > 64:
				var dimensions := Vector2(picture.get_size()) * (64.0 / edge)
				picture.resize(maxi(1, roundi(dimensions.x)), maxi(1, roundi(dimensions.y)), Image.INTERPOLATE_LANCZOS)
			icons[key] = ImageTexture.create_from_image(picture)
		else:
			icons[key] = null
	return icons[key]


func show_routed_cursor(point: Vector2) -> void:
	cursor = point
	started = true
	queue_redraw()


func _draw_titles(font: Font) -> void:
	if not is_instance_valid(adapter) or not is_instance_valid(camera):
		return
	# Draw far to near, so the nearest title bar ends up on top.
	var order := range(adapter.panel_ids.size())
	var depths: Array = order.map(func(index: int) -> float:
		return adapter.workspace.panels[index].global_position.distance_squared_to(camera.global_position))
	order.sort_custom(func(a: int, b: int) -> bool: return depths[a] > depths[b])
	for i: int in order:
		var window: Node3D = adapter.workspace.panels[i]
		if not window.visible:
			continue
		var half: Vector2 = adapter.workspace.panel_size(i) / 2.0
		var top_left := window.to_global(Vector3(-half.x, half.y, 0))
		var top_right := window.to_global(Vector3(half.x, half.y, 0))
		var bottom_right := window.to_global(Vector3(half.x, -half.y, 0))
		if camera.is_position_behind(top_left) or camera.is_position_behind(top_right) or camera.is_position_behind(bottom_right):
			continue
		var left := camera.unproject_position(top_left)
		var right := camera.unproject_position(top_right)
		var corner := camera.unproject_position(bottom_right)
		var width := left.distance_to(right)
		if width < 90:
			continue
		# Everything on the title bar is measured along the top edge of the window.
		var frame := Transform2D((right - left).angle(), left)
		var title := Rect2(0, -26, width, 24)
		var can_turn: bool = adapter.can_turn_window(adapter.panel_ids[i])
		var button_width := 19.0 if can_turn and width < 115 else 25.0
		var close := Rect2(title.end.x - button_width, title.position.y, button_width, title.size.y)
		var maximize := Rect2(close.position.x - button_width, title.position.y, button_width, title.size.y)
		var follow := Rect2(maximize.position.x - button_width, title.position.y, button_width, title.size.y)
		var turn := Rect2()
		if can_turn:
			turn = Rect2(follow.position.x - button_width, title.position.y, button_width, title.size.y)
		var resize := Rect2(corner * frame + Vector2(2, 2), Vector2(18, 18))
		if _covered(frame * title.get_center(), i, depths) or _covered(frame * close.get_center(), i, depths):
			continue
		title_bars.push_front({"frame": frame, "title": title, "close": close, "maximize": maximize, "follow": follow, "turn": turn, "resize": resize, "index": i,
			"depth": depths[i]})
		draw_set_transform_matrix(frame)
		draw_rect(title, INK)
		for part: Rect2 in [close, maximize, follow, turn]:
			if started and part.has_area() and part.has_point(cursor * frame):
				draw_rect(part, INK.lightened(0.25))
		if adapter.panel_ids[i] == adapter.panel_index.call():
			draw_line(title.position + Vector2(0, 24), title.end, MINT, 1.0)
		draw_string(font, title.position + Vector2(7, 17), adapter.window_title.call(adapter.panel_ids[i]),
			HORIZONTAL_ALIGNMENT_LEFT, follow.position.x - 10 - turn.size.x, 14, TEXT)
		var following: bool = adapter.workspace.followed() == i
		var icon_size := 13 if button_width < 25.0 else 15
		Icons.draw(self, "eye", follow.get_center(), icon_size, MINT if following else TEXT)
		if turn.has_area():
			# The shape that the window gets.
			Icons.draw(self, "landscape" if adapter.workspace.is_portrait(i) else "portrait", turn.get_center(), icon_size, TEXT)
		Icons.draw(self, "maximize", maximize.get_center(), icon_size, TEXT)
		Icons.draw(self, "close", close.get_center(), icon_size, TEXT)
		draw_rect(resize, INK)
		draw_line(resize.end - Vector2(13, 3), resize.end - Vector2(3, 13), MINT, 2)
	draw_set_transform_matrix(Transform2D.IDENTITY)


## The name of the title bar button under the pointer.
func hint() -> String:
	for bar in title_bars:
		var index: int = bar["index"]
		if _over(bar, "close"):
			return tr(adapter.close_label(adapter.panel_ids[index]))
		if _over(bar, "maximize"):
			return tr("Maximize or restore")
		if _over(bar, "follow"):
			return _follow_label(index)
		if _over(bar, "turn"):
			return _turn_label(index)
		if _over(bar, "resize"):
			return tr("Drag to resize")
		if _over(bar, "title"):
			return ""
	return ""


func _over(bar: Dictionary, part: String) -> bool:
	return (bar[part] as Rect2).has_point(cursor * (bar["frame"] as Transform2D))


func _follow_label(index: int) -> String:
	return tr("Stop following my head") if adapter.workspace.followed() == index else tr("Follow my head")


func _turn_label(index: int) -> String:
	return tr("Turn to landscape") if adapter.workspace.is_portrait(index) else tr("Turn to portrait")


func _draw_hint(font: Font) -> void:
	var text := hint()
	if text.is_empty():
		return
	var box := Rect2(Vector2.ZERO, Vector2(font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x + 16, 26))
	box.position = Vector2(clampf(cursor.x - box.size.x / 2, 0, maxf(0, size.x - box.size.x)), cursor.y - 44)
	if box.position.y < 0:
		box.position.y = cursor.y + 22
	draw_rect(box, INK.lightened(0.25))
	draw_string(font, box.position + Vector2(8, 18), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, TEXT)


func _covered(point: Vector2, index: int, depths: Array) -> bool:
	var front := int(adapter.workspace.panel_hit(point, camera).z)
	return front >= 0 and front != index and depths[front] < depths[index]


func _draw_keyboard(font: Font) -> void:
	var unit := _key_size()
	var y := size.y - 61 - unit * 5.0
	for row: String in KEY_ROWS:
		var x := (size.x - row.length() * unit) / 2.0
		for letter in row:
			_draw_key(font, letter, Rect2(x, y, unit - 2, unit - 2))
			x += unit
		y += unit
	_draw_key(font, "Space", Rect2(size.x / 2 - unit * 3, y, unit * 3 - 2, unit - 2))
	_draw_key(font, "Backspace", Rect2(size.x / 2, y, unit * 2 - 2, unit - 2))
	_draw_key(font, "Enter", Rect2(size.x / 2 + unit * 2, y, unit * 1.5, unit - 2))


func _draw_key(font: Font, label: String, rect: Rect2) -> void:
	keyboard_keys.append({"label": label, "rect": rect})
	draw_rect(rect, INK.lightened(0.25) if rect.has_point(cursor) else INK)
	draw_string(font, rect.position + Vector2(0, rect.size.y * 0.66), label,
		HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, 15, TEXT)


func _type_key(label: String) -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = {"Space": KEY_SPACE, "Backspace": KEY_BACKSPACE, "Enter": KEY_ENTER}.get(label, KEY_NONE)
	if label.length() == 1:
		event.unicode = label.to_lower().unicode_at(0)
	elif label == "Space":
		event.unicode = 32
	if show_apps:
		_menu_key(event)
	else:
		adapter.send_key(event, true)
