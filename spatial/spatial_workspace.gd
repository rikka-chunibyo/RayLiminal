extends Node3D

# A window without a picture yet. Every picture gets about this area, in its own shape.
const DEFAULT_SIZE := Vector2(1.52, 0.855)
const LONGEST_SIDE := 1.52
const DISTANCE := 2.05
const ROW_SPACING := 23.0
# The view is this many degrees wide. A view wider than 16:9 keeps the height of 16:9 and shows more at the sides.
const VIEW_WIDTH := 47.0
const VIEW_ASPECT := 16.0 / 9.0

var camera := Camera3D.new()
var panels: Array[MeshInstance3D] = []
var materials: Array[StandardMaterial3D] = []
const DEFAULT_LAYOUT := [0.0, 0.0, DISTANCE, 1.0, 0.0, 0.0, 0.0]
const MIN_LAYOUT := [-180.0, -110.0, 0.8, 0.35, -70.0, -70.0, -180.0]
const MAX_LAYOUT := [180.0, 110.0, 8.0, 2.5, 70.0, 70.0, 180.0]

# A window that follows the head rests until it leaves this zone, then glides back.
const FOLLOW_REST := Vector2(6.0, 4.0)
const FOLLOW_SECONDS := 0.3
# Room for the title bar above and the toolbar below a following window, in degrees.
const FOLLOW_MARGIN := Vector2(0.8, 1.4)


class Glide:
	## Where a window is right now, relative to its place in the layout.
	var turn := Vector2.ZERO
	var speed := Vector2.ZERO
	var nearness := 1.0
	# 0 faces the user like the other windows, 1 stands upright in the view.
	var upright := 0.0
	var moving := true


var follow_panel: MeshInstance3D
var follow_anchor := Vector2.ZERO
var follow_view := Vector2.ZERO
var follow_pose := Quaternion.IDENTITY
var keep_view := false
var glides: Dictionary[MeshInstance3D, Glide] = {}

var layout_slots: Array[int] = []
var layouts: Array[PackedFloat32Array] = []
var spacing := 47.0
var reference_pose := Quaternion.IDENTITY
var latest_pose := Quaternion.IDENTITY


func _ready() -> void:
	camera.cull_mask &= ~(1 << 19)
	camera.current = true
	# The glasses show black as see-through. Any other color, however dark, would lie over the room.
	camera.environment = Environment.new()
	camera.environment.background_mode = Environment.BG_COLOR
	camera.environment.background_color = Color.BLACK
	add_child(camera)
	fit_view(camera)
	get_viewport().size_changed.connect(fit_view.bind(camera))


static func fit_view(view: Camera3D) -> void:
	var wide := view.get_viewport().get_visible_rect().size.aspect() > VIEW_ASPECT + 0.001
	view.keep_aspect = Camera3D.KEEP_HEIGHT if wide else Camera3D.KEEP_WIDTH
	view.fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(VIEW_WIDTH / 2.0)) / VIEW_ASPECT)) if wide else VIEW_WIDTH


static func copy_view(source: Camera3D, target: Camera3D) -> void:
	target.global_transform = source.global_transform
	target.cull_mask = source.cull_mask
	target.near = source.near
	target.far = source.far
	target.environment = source.environment
	fit_view(target)


func add_panel() -> void:
	var panel := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = DEFAULT_SIZE
	panel.mesh = quad
	var material := StandardMaterial3D.new()
	material.albedo_color = Color("#192332")
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	panel.material_override = material
	add_child(panel)
	panels.append(panel)
	materials.append(material)
	layouts.append(PackedFloat32Array(DEFAULT_LAYOUT))
	var slot := 0
	while slot in layout_slots:
		slot += 1
	layout_slots.append(slot)
	_apply_layout(panels.size() - 1)


func panel_size(index: int) -> Vector2:
	return (panels[index].mesh as QuadMesh).size


## The front-facing quad in normalized viewport coordinates, clockwise from top left.
func project_panel(index: int, view: Camera3D, viewport_size: Vector2) -> PackedVector2Array:
	var panel := panels[index]
	var half := panel_size(index) / 2.0
	var corners := PackedVector2Array()
	for corner: Vector2 in [Vector2(-1, 1), Vector2(1, 1), Vector2(1, -1), Vector2(-1, -1)]:
		var point := panel.to_global(Vector3(corner.x * half.x, corner.y * half.y, 0))
		if view.is_position_behind(point):
			return PackedVector2Array()
		corners.append(view.unproject_position(point) / viewport_size)
	return corners


func is_portrait(index: int) -> bool:
	var size := panel_size(index)
	return size.y > size.x


## Give a window the shape of its picture, as width divided by height. Its place stays the same.
func set_shape(index: int, ratio: float) -> void:
	if not is_finite(ratio) or ratio <= 0.0:
		return
	var width := minf(sqrt(DEFAULT_SIZE.x * DEFAULT_SIZE.y * ratio), LONGEST_SIDE * minf(1.0, ratio))
	var size := Vector2(width, width / ratio)
	if size.is_equal_approx(panel_size(index)):
		return
	var place := _followed_place()
	(panels[index].mesh as QuadMesh).size = size
	_places_changed(place)


func shapes() -> PackedFloat32Array:
	var ratios := PackedFloat32Array()
	for index in range(panels.size()):
		ratios.append(panel_size(index).aspect())
	return ratios


func remove_panel(index: int) -> void:
	glides.erase(panels[index])
	if follow_panel == panels[index]:
		follow_panel = null
	var place := _followed_place()
	panels[index].hide()
	panels[index].queue_free()
	panels.remove_at(index)
	materials.remove_at(index)
	layouts.remove_at(index)
	layout_slots.remove_at(index)
	_places_changed(place)


func set_spacing(degrees: float) -> void:
	var place := _followed_place()
	spacing = degrees
	_places_changed(place)


func _followed_place() -> Vector2:
	return _place(followed()) if follow_panel != null else Vector2.ZERO


## Move the windows to their new places. The following one stays where the user sees it.
func _places_changed(place: Vector2) -> void:
	if follow_panel != null:
		glides[follow_panel].turn += place - _place(followed())
	for index in range(panels.size()):
		_apply_layout(index)


func set_layout(index: int, values: PackedFloat32Array) -> void:
	if values.size() != DEFAULT_LAYOUT.size():
		return
	var safe := PackedFloat32Array(DEFAULT_LAYOUT)
	for field in range(values.size()):
		if is_finite(values[field]):
			safe[field] = clampf(values[field], MIN_LAYOUT[field], MAX_LAYOUT[field])
	var place := _place(index)
	layouts[index] = safe
	if panels[index] == follow_panel:
		# Its place changed, but the window itself stays where the user sees it.
		glides[follow_panel].turn += place - _place(index)
	_apply_layout(index)


func set_layout_value(index: int, field: int, value: float) -> void:
	var values := layouts[index].duplicate()
	values[field] = value
	set_layout(index, values)


func reset_layout() -> void:
	# Close the gaps that removed windows left, so that the first window is in front again.
	var order := layout_slots.duplicate()
	order.sort()
	layout_slots.assign(layout_slots.map(func(slot: int) -> int: return order.find(slot)))
	for index in range(panels.size()):
		set_layout(index, PackedFloat32Array(DEFAULT_LAYOUT))


func followed() -> int:
	return panels.find(follow_panel) if follow_panel != null else -1


## Let one window follow the head. Any other index leaves it where it is.
func follow(index: int, view: Basis = camera.global_basis) -> void:
	_stay_here()
	if index < 0 or index >= panels.size():
		return
	follow_panel = panels[index]
	follow_pose = view.get_rotation_quaternion()
	if not glides.has(follow_panel):
		glides[follow_panel] = Glide.new()
	glides[follow_panel].moving = true
	follow_view = view_angles(view)
	var seen := _from_view(index)
	var near := (seen - _in_view(index, seen)).abs()
	# A window that is already in view keeps its spot. Others come to the middle.
	follow_anchor = seen if near.x <= FOLLOW_REST.x and near.y <= FOLLOW_REST.y else Vector2.ZERO


## Make the spot where the following window is seen its new place.
func _stay_here() -> void:
	var index := followed()
	if index < 0:
		return
	var glide := glides[follow_panel]
	var values := layouts[index].duplicate()
	var offset := _shortest(_place(index) + glide.turn - home(index))
	var nearness := maxf(glide.nearness, maxf(MIN_LAYOUT[2] / values[2], MIN_LAYOUT[3] / values[3]))
	values[0] = offset.x
	values[1] = offset.y
	values[2] *= nearness
	values[3] *= nearness
	glide.turn = Vector2.ZERO
	glide.speed = Vector2.ZERO
	glide.nearness = 1.0
	glide.moving = false
	follow_panel = null
	set_layout(index, values)


## Move the following window within the view. Its place in the layout stays the same.
func move_follow(degrees: Vector2) -> void:
	var index := followed()
	if index < 0:
		return
	var before := _in_view(index, follow_anchor)
	follow_anchor = _in_view(index, before + degrees)
	glides[follow_panel].turn += follow_anchor - before
	_apply_layout(index)


func update_follow(view: Basis, delta: float) -> void:
	if glides.is_empty():
		keep_view = false
		return
	var seconds := clampf(delta, 0.0, 0.1)
	var angles := view_angles(view)
	if keep_view and follow_panel != null:
		glides[follow_panel].turn += _shortest(angles - follow_view)
		_apply_layout(followed())
	keep_view = false
	follow_view = angles
	follow_pose = view.get_rotation_quaternion()
	for panel: MeshInstance3D in glides.keys():
		var index := panels.find(panel)
		var glide := glides[panel]
		var following := panel == follow_panel
		var target := Vector2.ZERO
		var nearness := 1.0
		glide.upright = lerpf(glide.upright, 1.0 if following else 0.0, 1.0 - exp(-seconds * 8.0))
		if following:
			nearness = _nearness(index)
			var seen := _from_view(index)
			var room := _room(index)
			# Look up and down along a window that is taller than the view. It only follows past its ends.
			var anchor := follow_anchor if room.x < room.y else Vector2(follow_anchor.x, seen.y)
			var away := _shortest(_in_view(index, anchor) - seen)
			target = glide.turn + away
			if absf(away.x) > FOLLOW_REST.x or absf(away.y) > FOLLOW_REST.y:
				glide.moving = true
		glide.nearness = lerpf(glide.nearness, nearness, 1.0 - exp(-seconds * 8.0))
		if absf(glide.nearness - nearness) < 0.002:
			glide.nearness = nearness
		if glide.moving:
			_glide(glide, target, seconds)
			if (target - glide.turn).length() < 0.15 and glide.speed.length() < 0.5:
				glide.moving = false
				glide.speed = Vector2.ZERO
		if not following and glide.upright < 0.001:
			glides.erase(panel)
		_apply_layout(index)


static func _glide(glide: Glide, target: Vector2, seconds: float) -> void:
	# Critically damped spring: it starts and stops softly and does not overshoot.
	var strength := 2.0 / FOLLOW_SECONDS
	var step := strength * seconds
	var fade := 1.0 / (1.0 + step + 0.48 * step * step + 0.235 * step * step * step)
	var offset := glide.turn - target
	var push := (glide.speed + strength * offset) * seconds
	glide.speed = (glide.speed - strength * push) * fade
	glide.turn = target + (offset + push) * fade


static func _shortest(degrees: Vector2) -> Vector2:
	return Vector2(wrapf(degrees.x, -180.0, 180.0), degrees.y)


func view_angles(view: Basis) -> Vector2:
	var forward := -view.z.normalized()
	# Straight up or down has no heading. Keep the last one.
	var heading := follow_view.x if absf(forward.y) > 0.97 else rad_to_deg(atan2(forward.x, -forward.z))
	return Vector2(heading, rad_to_deg(asin(clampf(forward.y, -1.0, 1.0))))


func _from_view(index: int) -> Vector2:
	return _shortest(_place(index) + glides[panels[index]].turn - follow_view)


func _in_view(index: int, offset: Vector2) -> Vector2:
	var side := _side_room(index)
	var room := _room(index)
	return Vector2(clampf(offset.x, -side, side) if side > 0.0 else 0.0,
		clampf(offset.y, minf(room.x, room.y), maxf(room.x, room.y)))


func _side_room(index: int) -> float:
	return VIEW_WIDTH / 2.0 - rad_to_deg(atan(_seen_size(index).x))


## How low and how high the middle of a window can be with its bottom and top in view.
## A window that is taller than the view has them the other way round.
func _room(index: int) -> Vector2:
	var room := rad_to_deg(atan(tan(deg_to_rad(VIEW_WIDTH / 2.0)) / VIEW_ASPECT) - atan(_seen_size(index).y))
	return Vector2(FOLLOW_MARGIN.y - room, room - FOLLOW_MARGIN.x)


func _seen_size(index: int) -> Vector2:
	return panel_size(index) * layouts[index][3] / layouts[index][2] / 2.0


func _nearness(index: int) -> float:
	# Bring it in front of the windows it passes. The size in view stays the same.
	var nearest := INF
	for other in range(panels.size()):
		if other != index and panels[other].visible:
			nearest = minf(nearest, layouts[other][2])
	return minf(1.0, 0.75 * nearest / layouts[index][2])


func _place(index: int) -> Vector2:
	return home(index) + Vector2(layouts[index][0], layouts[index][1])


## The middle of a window's slot, in degrees.
func home(index: int) -> Vector2:
	var slot := layout_slots[index]
	var column := slot % 7
	var row := floori(slot / 7.0)
	var height := ceili(row / 2.0) * ROW_SPACING
	# Tall windows push the rows apart: those in the middle row, in this row, and in the rows between.
	var tallest: Dictionary[int, float] = {}
	for other in range(panels.size()):
		var other_row := floori(layout_slots[other] / 7.0)
		if row > 0 and other_row <= row and (other_row == 0 or other_row % 2 == row % 2):
			var extra := _angular_height(panel_size(other).y) - _angular_height(DEFAULT_SIZE.y)
			tallest[other_row] = maxf(tallest.get(other_row, 0.0), extra)
	for other_row: int in tallest:
		height += tallest[other_row] * (0.5 if other_row in [0, row] else 1.0)
	return Vector2(ceili(column / 2.0) * (-1 if column % 2 == 1 else 1) * spacing, height * (1 if row % 2 == 1 else -1))


## Where a window belongs in the layout and how large it looks there, in degrees with y up.
## This leaves out where a following window is right now.
func footprint(index: int) -> Dictionary:
	var place := _shortest(_place(index))
	var seen := _seen_size(index)
	return {"x": place.x, "y": place.y, "width": rad_to_deg(2.0 * atan(seen.x)), "height": rad_to_deg(2.0 * atan(seen.y))}


static func _angular_height(height: float) -> float:
	return rad_to_deg(2.0 * atan(height / 2.0 / DISTANCE))


func _apply_layout(index: int) -> void:
	var values := layouts[index]
	var panel := panels[index]
	var glide: Glide = glides.get(panel)
	var direction := _place(index) + (glide.turn if glide != null else Vector2.ZERO)
	var nearness := glide.nearness if glide != null else 1.0
	var azimuth := deg_to_rad(direction.x)
	var elevation := deg_to_rad(clampf(direction.y, -86.0, 86.0))
	panel.position = Vector3(sin(azimuth) * cos(elevation), sin(elevation), -cos(azimuth) * cos(elevation)) * values[2] * nearness
	panel.scale = Vector3.ONE
	panel.look_at(Vector3.ZERO, Vector3.UP, true)
	if glide != null:
		# Facing the world, it would look tilted whenever it is beside the middle of a raised or lowered view.
		panel.basis = Basis(panel.quaternion.slerp(follow_pose, glide.upright))
	panel.rotate_object_local(Vector3.UP, deg_to_rad(values[4]))
	panel.rotate_object_local(Vector3.RIGHT, deg_to_rad(values[5]))
	panel.rotate_object_local(Vector3.BACK, deg_to_rad(values[6]))
	panel.scale = Vector3.ONE * values[3] * nearness


func set_panel_texture(index: int, texture: Texture2D, ratio := 0.0) -> void:
	assert(index >= 0 and index < materials.size())
	if texture != null:
		set_shape(index, ratio if ratio > 0.0 else texture.get_size().aspect())
	materials[index].albedo_texture = texture
	materials[index].albedo_color = Color.WHITE if texture != null else Color("#192332")


# Adapters should supply a normalized Godot-space head orientation, Y up and -Z forward.
func set_head_pose(pose: Quaternion) -> void:
	latest_pose = pose.normalized()
	camera.quaternion = (reference_pose.inverse() * latest_pose).normalized()


func recenter() -> void:
	# The world turns under the user. The following window stays put in view.
	keep_view = true
	reference_pose = latest_pose
	set_head_pose(latest_pose)


func panel_at(pixel: Vector2) -> int:
	return int(panel_hit(pixel).z)


func panel_hit(pixel: Vector2, view: Camera3D = camera) -> Vector3:
	var closest := INF
	var picked := Vector3(0, 0, -1)
	for index in range(panels.size()):
		var candidate := panel_coordinates(pixel, view, index)
		if candidate.z < 0 or candidate.x < 0 or candidate.x > 1 or candidate.y < 0 or candidate.y > 1:
			continue
		var size := panel_size(index)
		var local := Vector3((candidate.x - 0.5) * size.x, (0.5 - candidate.y) * size.y, 0)
		var distance := panels[index].to_global(local).distance_squared_to(view.global_position)
		if distance < closest:
			picked = candidate
			closest = distance
	return picked


func panel_coordinates(pixel: Vector2, view: Camera3D, index: int) -> Vector3:
	if index < 0 or index >= panels.size() or not panels[index].visible:
		return Vector3(0, 0, -1)
	var panel := panels[index]
	var plane := Plane(panel.global_basis.z.normalized(), panel.global_position)
	var point: Variant = plane.intersects_ray(view.project_ray_origin(pixel), view.project_ray_normal(pixel))
	if point == null:
		return Vector3(0, 0, -1)
	var local := panel.to_local(point)
	var size := panel_size(index)
	return Vector3(local.x / size.x + 0.5, 0.5 - local.y / size.y, index)
