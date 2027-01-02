extends RefCounted
## GT-series USB wire format and gravity-aided orientation shared by native hosts.

const GT := 0x40
const GT_MAX := 0x41
const SAMPLE := 0x65
const RESPONSE := 0xc8
# The gyroscope reports a small turn even at rest. Learn it only while the head is still, because a slow
# turn looks the same for a moment, and the view would slide back. In radians per second, and seconds.
const LARGEST_BIAS := 0.18
const STILL_RATE := 0.026
const STILL_AFTER := 0.5
# The head could already be turning at the start, so the first value counts only after this much rest.
const SETTLED_AFTER := 3.0
# A turn is never this even for so long. Then an earlier value was wrong.
const SURELY_STILL_AFTER := 10.0

var board := 0
var buffer := PackedByteArray()
var orientation := Quaternion.IDENTITY
var last_tick := -1
var leveled := false
var bias := Vector3.ZERO
var learned_for := 0.0
var still_for := 0.0
var smooth_rate := Vector3.ZERO
var slow_rate := Vector3.ZERO


func reset() -> void:
	board = 0
	buffer.clear()
	reset_motion()


func reset_motion() -> void:
	orientation = Quaternion.IDENTITY
	last_tick = -1
	leveled = false
	bias = Vector3.ZERO
	learned_for = 0.0
	still_for = 0.0


func append(bytes: PackedByteArray) -> void:
	if buffer.size() + bytes.size() > 32768:
		buffer.clear()
	buffer.append_array(bytes)


func frames() -> Array[PackedByteArray]:
	var result: Array[PackedByteArray] = []
	var cursor := 0
	while cursor + 3 <= buffer.size():
		var size := buffer[cursor + 2]
		var type := buffer[cursor + 1]
		if buffer[cursor] != 0x99 or not (
				(type == SAMPLE and size >= 56 and size <= 64)
				or (type == RESPONSE and size >= 9 and size <= 64)):
			cursor += 1
			continue
		if cursor + size > buffer.size():
			break
		result.append(buffer.slice(cursor, cursor + size))
		cursor += size
	buffer = buffer.slice(cursor)
	return result


func update(frame: PackedByteArray) -> Variant:
	var accel := axes(Vector3(frame.decode_float(4), frame.decode_float(8), frame.decode_float(12)))
	var rate := axes(Vector3(frame.decode_float(16), frame.decode_float(20), frame.decode_float(24))) * (PI / 180.0)
	if not accel.is_finite() or not rate.is_finite() or accel.length() > 250.0 or rate.length() > 80.0:
		return null
	var tick := frame.decode_u32(40)
	if tick == last_tick:
		return null
	var elapsed := 0.0 if last_tick < 0 else float((tick - last_tick) & 0xffffffff) * 0.0001
	last_tick = tick
	# Avoid integrating across a dropped burst or a device clock restart.
	var dt := elapsed if elapsed <= 0.1 else 0.0
	var gravity := accel.length()
	if absf(gravity - 9.81) < 1.25:
		var measured_up := accel / gravity
		if not leveled:
			orientation = Quaternion(measured_up, Vector3.UP)
			leveled = true
		_learn_bias(rate, dt)
		var predicted_up := orientation.inverse() * Vector3.UP
		rate += measured_up.cross(predicted_up) * 1.5
	if not leveled:
		return null
	rate -= bias
	var speed := rate.length()
	if speed > 0.00001 and dt > 0.0:
		orientation = (orientation * Quaternion(rate / speed, speed * dt)).normalized()
	return orientation


func _learn_bias(rate: Vector3, dt: float) -> void:
	# An even turn looks like rest for a moment. Until the head has rested once, only follow slow movements.
	if learned_for == 0.0 and rate.length() < LARGEST_BIAS:
		bias = bias.lerp(rate, dt * 0.5)
	if still_for == 0.0:
		smooth_rate = rate
		slow_rate = rate
	smooth_rate = smooth_rate.lerp(rate, 1.0 - exp(-dt / 0.05))
	slow_rate = slow_rate.lerp(rate, 1.0 - exp(-dt / 0.5))
	if smooth_rate.distance_to(slow_rate) > STILL_RATE or slow_rate.length() > LARGEST_BIAS:
		still_for = 0.0
		return
	still_for += dt
	if still_for < (STILL_AFTER if learned_for > 0.0 else SETTLED_AFTER):
		return
	if slow_rate.distance_to(bias) < STILL_RATE and learned_for > 0.0:
		learned_for += dt
		bias = bias.lerp(slow_rate, 1.0 - exp(-dt / 4.0))
	elif learned_for == 0.0 or still_for > SURELY_STILL_AFTER:
		learned_for = dt
		bias = slow_rate


func axes(raw: Vector3) -> Vector3:
	# Combine the upstream sensor-to-fusion and board-specific NWU mappings
	# with the NWU-to-Godot basis.
	if board == GT_MAX:
		return Vector3(-raw.z, raw.y, raw.x)
	return Vector3(-raw.x, raw.z, raw.y)
