extends SceneTree

const Main = preload("res://ui/main.tscn")
const Workspace = preload("res://spatial/spatial_workspace.gd")
const LinuxDisplays = preload("res://displays/linux_displays.gd")
const AndroidDisplays = preload("res://displays/android_displays.gd")
const STEP := 1.0 / 60.0

var path := "user://panel-shape-%d.cfg" % Time.get_ticks_usec()
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func run() -> void:
	check_sizes()
	check_output_projection()
	check_rows()
	check_follow()
	check_wide_view()
	check_frames()
	await check_app()
	print("Windows in the shape of their picture: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)


func picture(width: int, height: int) -> ImageTexture:
	return ImageTexture.create_from_image(Image.create_empty(width, height, false, Image.FORMAT_RGBA8))


func check_sizes() -> void:
	var space := Workspace.new()
	root.add_child(space)
	space.add_panel()
	var area := Workspace.DEFAULT_SIZE.x * Workspace.DEFAULT_SIZE.y
	for shape: Vector2i in [Vector2i(16, 9), Vector2i(4, 3), Vector2i(1, 1), Vector2i(3, 4), Vector2i(9, 16), Vector2i(32, 9), Vector2i(9, 32)]:
		space.set_panel_texture(0, picture(shape.x * 10, shape.y * 10))
		var size := space.panel_size(0)
		check("shape %s" % shape, is_equal_approx(size.aspect(), float(shape.x) / shape.y))
		check("size %s" % shape, is_equal_approx(size.x * size.y, area) if maxi(shape.x, shape.y) < 32
			else is_equal_approx(maxf(size.x, size.y), Workspace.LONGEST_SIDE))
		# The middle of a side, just inside and just outside.
		for edge: Vector2 in [Vector2(0.49, 0), Vector2(0, 0.49)]:
			var inside := space.camera.unproject_position(space.panels[0].to_global(Vector3(edge.x * size.x, edge.y * size.y, 0)))
			var outside := space.camera.unproject_position(space.panels[0].to_global(Vector3(edge.x * size.x, edge.y * size.y, 0) * 1.05))
			var hit := space.panel_hit(inside)
			check("hit %s" % shape, Vector2(hit.x, hit.y).is_equal_approx(Vector2(0.5 + edge.x, 0.5 - edge.y)))
			check("beside %s" % shape, space.panel_at(outside) == -1)
	for bad: float in [NAN, INF, 0.0, -1.0]:
		var before := space.panel_size(0)
		space.set_shape(0, bad)
		check("invalid shape", space.panel_size(0) == before)
	space.free()


func check_output_projection() -> void:
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1200, 800)
	root.add_child(viewport)
	var space := Workspace.new()
	viewport.add_child(space)
	space.add_panel()
	space.add_panel()
	space.panels[1].position = Vector3(0, 0, -3.0)
	var displays := AndroidDisplays.new()
	displays.preview = viewport
	displays.workspace = space
	displays.panel_ids.assign([11, 12])
	displays.captured[11] = picture(48, 27)
	displays.captured[12] = picture(48, 27)
	var projection := displays._output_projection()
	check("background panels draw far to near", projection.ids == PackedInt32Array([12, 11]))
	if projection.corners.size() == 16:
		var quad: PackedFloat32Array = projection.corners.slice(8)
		check("quad corners map clockwise from top left", quad[0] < quad[2] and quad[1] < quad[7]
			and is_equal_approx(quad[0], quad[6]) and is_equal_approx(quad[1], quad[3]))
	else:
		check("four projected corners for each window", false)
	space.panels[1].hide()
	space.panels[0].position.z = 1.0
	check("hidden and behind-camera windows are skipped", displays._output_projection().ids.is_empty())
	displays.output_controls.free()
	displays.trackpad_button.free()
	displays.trackpad_page.free()
	displays.pad.free()
	displays.menu.free()
	displays.displays.free()
	displays.status.free()
	displays.free()
	viewport.free()


func check_rows() -> void:
	var space := Workspace.new()
	root.add_child(space)
	for index in 22:
		space.add_panel()
	check("rows as before", space.home(0) == Vector2.ZERO and space.home(7) == Vector2(0, 23)
		and space.home(14) == Vector2(0, -23) and space.home(21) == Vector2(0, 46))
	space.set_shape(0, 9.0 / 16.0)
	check("rows make room", space.home(7).y > 31.0 and space.home(14).y < -31.0 and space.home(1).y == 0.0)
	space.set_shape(7, 9.0 / 16.0)
	check("each row counts", space.home(7).y > 40.0 and space.home(21).y > 70.0 and space.home(14).y > -32.0)
	space.set_shape(14, 3.0)
	check("a flat window needs no room", space.home(14).y < -31.0)
	space.remove_panel(7)
	space.remove_panel(0)
	check("rows return", space.home(5) == Vector2(0, -23) or space.home(12) == Vector2(0, -23))
	space.free()


func check_follow() -> void:
	var space := Workspace.new()
	root.add_child(space)
	space.add_panel()
	space.set_shape(0, 9.0 / 16.0)
	space.follow(0)
	settle(space, 0)
	var place := space.panels[0].position
	settle(space, 10)
	check("look along a tall window", space.panels[0].position.is_equal_approx(place))
	settle(space, 45)
	var top := space.camera.unproject_position(space.panels[0].to_global(Vector3(0, space.panel_size(0).y / 2, 0)))
	check("its top stays in view", top.y > 0.0 and top.y < root.get_visible_rect().size.y / 3)
	space.free()


func settle(space: Workspace, pitch: float) -> void:
	space.set_head_pose(Quaternion(Vector3.RIGHT, deg_to_rad(pitch)))
	for frame in 200:
		space.update_follow(space.camera.global_basis, STEP)


## Read frames the way they arrive from the capture process.
## On every display the title bar above a window and the toolbar below it have to be in view.
func check_wide_view() -> void:
	for size: Vector2i in [Vector2i(1920, 1080), Vector2i(1920, 1200), Vector2i(3440, 1440), Vector2i(3840, 1080)]:
		var view := SubViewport.new()
		view.size = size
		root.add_child(view)
		var space := Workspace.new()
		view.add_child(space)
		space.add_panel()
		var corners := space.project_panel(0, space.camera, Vector2(size))
		check("whole window in view %s" % size, corners[0].y * size.y > 26 and corners[2].y * size.y < size.y - 52 and corners[0].x > 0)
		if size.x * 9 > size.y * 16:
			view.size = Vector2i(1920, 1080)
			check("view follows a new size", space.camera.keep_aspect == Camera3D.KEEP_WIDTH)
		view.free()


func check_frames() -> void:
	var displays := LinuxDisplays.new()
	displays.workspace = Workspace.new()
	displays.instance_dir = ProjectSettings.globalize_path("user://panel-shape-%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(displays.instance_dir)
	displays.frames_dir = displays.instance_dir
	displays.panel_ids = [3]
	displays.active = [3]
	var shown: Array = []
	displays.apply_frame = func(id: int, texture: Texture2D, ratio: float) -> void: shown.append([id, texture.get_size(), ratio])
	check("before the first frame", displays._panel_size(3) == displays.capture_size)
	var target := displays.instance_dir.path_join("panel-3.rgba")
	for frame: Array in [[1, 4, 2, 4, 2, 32], [2, 3, 5, 5, 10, 60], [3, 3, 5, 10, 8, 60], [4, 3, 5, 3, 5, 59]]:
		var file := FileAccess.open(target, FileAccess.WRITE)
		for value: int in frame.slice(0, 5):
			file.store_32(value)
		file.store_buffer(PackedByteArray(range(frame[5])))
		file.close()
		displays._process(0.0)
	check("each frame brings its size and shape", shown == [[3, Vector2(4, 2), 2.0], [3, Vector2(3, 5), 0.5], [3, Vector2(3, 5), 1.25]] and displays._panel_size(3) == Vector2i(3, 5))
	DirAccess.remove_absolute(target)
	DirAccess.remove_absolute(displays.instance_dir)
	displays.workspace.free()
	displays.free()


func check_app() -> void:
	var saved := ConfigFile.new()
	saved.set_value("workspace", "panel_count", 2)
	saved.set_value("workspace", "shapes", PackedFloat32Array([0.75, 2.0]))
	for index in 2:
		saved.set_value("panels", str(index), PackedFloat32Array(Workspace.DEFAULT_LAYOUT))
		saved.set_value("sources", str(index), {"type": "app", "app": "app-%d" % index, "label": "App"})
	saved.save(path)
	var main := Main.instantiate()
	main.settings_path = path
	root.add_child(main)
	main.set_process(false)
	var space: Workspace = main.workspace
	check("restored shapes", is_equal_approx(space.panel_size(0).aspect(), 0.75) and is_equal_approx(space.panel_size(1).aspect(), 2.0))
	main._toggle_zoom(0)
	main._show_platform_frame(main.panel_ids[0], picture(9, 16))
	check("maximized in view", is_equal_approx(space.panel_size(0).y * space.layouts[0][3], main.MAXIMIZED_SIZE * Workspace.DEFAULT_SIZE.y))
	main._show_platform_frame(main.panel_ids[0], picture(32, 9))
	check("maximized wide", is_equal_approx(space.panel_size(0).x * space.layouts[0][3], main.MAXIMIZED_SIZE * Workspace.DEFAULT_SIZE.x))
	main._restore_zoom()
	check("restored size", space.layouts[0][3] == 1.0)
	main._show_platform_frame(main.panel_ids[1], picture(300, 400))
	check("each window has its own shape", absf(space.panel_size(1).aspect() - 0.75) < 0.001)
	main._save_layout()
	saved.load(path)
	var shapes: PackedFloat32Array = saved.get_value("workspace", "shapes")
	check("saved", absf(shapes[0] - 32.0 / 9.0) < 0.001 and absf(shapes[1] - 0.75) < 0.001)
	main.save_timer.stop()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	main.queue_free()
	await process_frame
