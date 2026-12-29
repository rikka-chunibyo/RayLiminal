extends SceneTree
## Follow, maximize and turn in many orders. Every window must stay a sensible window in front of the user.

const Main = preload("res://ui/main.tscn")

var main: Node
var space: Node3D
var wide := ImageTexture.create_from_image(Image.create_empty(16, 9, false, Image.FORMAT_RGBA8))
var tall := ImageTexture.create_from_image(Image.create_empty(9, 16, false, Image.FORMAT_RGBA8))
var random := RandomNumberGenerator.new()
var steps: Array[String] = []
var failure := ""


func _initialize() -> void:
	run.call_deferred()


func frames(count: int) -> void:
	for step in count:
		space.update_follow(space.camera.global_basis, 1.0 / 60.0)
		check()


func away(index: int) -> float:
	return rad_to_deg((-space.camera.global_basis.z).angle_to(space.panels[index].global_position))


func fail(reason: String) -> void:
	if failure.is_empty():
		failure = "%s after %s" % [reason, steps.slice(-12)]


func check() -> void:
	var shown := 0
	for index in space.panels.size():
		var panel: MeshInstance3D = space.panels[index]
		if not panel.global_transform.is_finite():
			fail("window %d has no place" % index)
			return
		shown += int(panel.visible)
		var distance := panel.global_position.length()
		var size: Vector2 = space.panel_size(index) * panel.scale.x
		var seen := rad_to_deg(2.0 * atan(size.length() / 2.0 / distance))
		if distance < 0.1 or distance > 8.5:
			fail("window %d is %.2f away" % [index, distance])
		if seen < 5.0 or seen > 100.0:
			fail("window %d looks %.0f degrees large" % [index, seen])
		if away(index) < 45.0 and panel.global_basis.z.dot(-panel.global_position) <= 0.0:
			fail("window %d shows its back" % index)
	var zoomed: int = main.panel_ids.find(main.zoomed_id)
	if shown != (1 if zoomed >= 0 else space.panels.size()):
		fail("%d windows are visible" % shown)


func step() -> void:
	var index := random.randi_range(0, space.panels.size() - 1)
	var zoomed: int = main.panel_ids.find(main.zoomed_id)
	if zoomed >= 0:
		index = zoomed
	match random.randi_range(0, 10):
		0, 1:
			var before := away(index)
			var on: bool = space.followed() != index
			steps.append("follow %d %s" % [index, "on" if on else "off"])
			main._toggle_follow(index)
			check()
			if not on and absf(away(index) - before) > 0.5:
				fail("window %d jumped from %.1f to %.1f degrees" % [index, before, away(index)])
			if not on:
				frames(90)
				if absf(away(index) - before) > 0.5:
					fail("window %d drifted off" % index)
		2, 3:
			steps.append("maximize %d" % index)
			main._toggle_zoom(index)
			check()
		4:
			var portrait: bool = not space.is_portrait(index)
			steps.append("turn %d" % index)
			main._show_platform_frame(main.panel_ids[index], tall if portrait else wide)
			check()
		5:
			var pose := Quaternion.from_euler(Vector3(random.randf_range(-0.9, 0.9), random.randf_range(-PI, PI), random.randf_range(-0.2, 0.2)))
			steps.append("look %s" % pose)
			space.set_head_pose(pose)
		6:
			steps.append("recenter")
			main._recenter()
		7:
			steps.append("drag")
			space.move_follow(Vector2(random.randf_range(-40, 40), random.randf_range(-40, 40)))
		8:
			steps.append("spacing")
			space.set_spacing(random.randf_range(30, 80))
		9:
			steps.append("reset")
			main._reset_layout()
		10:
			if space.panels.size() > 1:
				steps.append("remove %d" % index)
				main._delete_panel(index)
				check()
	frames(random.randi_range(0, 1) * 150 + 1)
	if steps.size() > 1 and space.followed() >= 0:
		frames(150)
		if away(space.followed()) > 32.0:
			fail("the following window is %.0f degrees away" % away(space.followed()))


func run() -> void:
	main = Main.instantiate()
	main.settings_path = "user://window-orders-%d.cfg" % Time.get_ticks_usec()
	root.add_child(main)
	main.set_process(false)
	space = main.workspace
	for run in 120:
		random.seed = run
		while not main.panel_ids.is_empty():
			main._delete_panel(0)
		space.set_head_pose(Quaternion.IDENTITY)
		space.recenter()
		steps = ["run %d" % run]
		for count in random.randi_range(1, 4):
			main._add_panel()
			main._show_platform_frame(main.panel_ids[-1], wide)
			var distance := random.randf_range(0.9, 5.0)
			space.set_layout(space.panels.size() - 1, PackedFloat32Array([random.randf_range(-60, 60), random.randf_range(-60, 60),
				distance, distance * random.randf_range(0.4, 0.6), random.randf_range(-30, 30), random.randf_range(-30, 30), 0]))
		for count in 14:
			step()
			if not failure.is_empty():
				break
		if not failure.is_empty():
			break
	main.save_timer.stop()
	main.queue_free()
	await process_frame
	print("Follow, maximize and turn in any order: ", "passed" if failure.is_empty() else failure)
	quit(0 if failure.is_empty() else 1)
