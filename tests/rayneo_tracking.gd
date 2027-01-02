extends SceneTree

const Imu = preload("res://tracking/rayneo_imu.gd")
const Tracking = preload("res://tracking/rayneo_usb_pose.gd")

class MockUsb:
	var id := 1
	var state := ""
	var reports := PackedByteArray()
	var commands: Array[int] = []

	func getSession() -> int:
		return id

	func getStatus() -> String:
		return state

	func send(code: int) -> void:
		commands.append(code)

	func takeReports() -> PackedByteArray:
		var current := reports
		reports = PackedByteArray()
		return current


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var success := check_parser() and check_session() and check_motion() and check_slow_turn()
	if success and "--loopback" in OS.get_cmdline_user_args():
		success = await check_desktop_bridge()
	print("RayNeo tracking tests: ", "passed" if success else "failed")
	quit(0 if success else 1)


func check_parser() -> bool:
	var imu := Imu.new()
	var packet := info(Imu.GT_MAX)
	imu.append(PackedByteArray([1, 0x99, 0x65, 20, 7]) + packet.slice(0, 10))
	if not imu.frames().is_empty():
		return false
	imu.append(packet.slice(10) + packet)
	return imu.frames() == [packet, packet] and imu.frames().is_empty()


func check_session() -> bool:
	var tracking := Tracking.new()
	var usb := MockUsb.new()
	tracking.java = usb
	tracking.poll()
	if usb.commands != [0]:
		return false
	tracking.deadline = 0
	tracking.poll()
	tracking.poll()
	if usb.commands != [0, 0]:
		return false
	usb.commands = [0]
	usb.reports = info(0x42)
	tracking.poll()
	if usb.commands != [0] or not tracking.localized_message().contains("Unsupported"):
		return false
	usb.id += 1
	usb.reports = info(Imu.GT_MAX) + sample(0, Vector3(0, 9.81, 0), Vector3.ZERO)
	if tracking.poll() == null or usb.commands != [0, 0, 1] or not tracking.is_live():
		return false
	tracking.last_pose_ms -= 1200
	tracking.deadline = 0
	tracking.poll()
	if tracking.is_live() or usb.commands != [0, 0, 1, 1]:
		return false
	usb.state = "Disconnected"
	tracking.poll()
	if tracking.is_live() or tracking.imu.board != 0:
		return false
	usb.id += 1
	usb.state = ""
	usb.reports = info(Imu.GT) + sample(0, Vector3(0, 0, 9.81), Vector3.ZERO)
	return tracking.poll() != null and tracking.localized_message().contains("RayNeo GT tracking")


func check_motion() -> bool:
	var imu := Imu.new()
	imu.board = Imu.GT_MAX
	var gravity := Vector3(0, 9.81, 0)
	var yaw := Vector3(0, 90, 0)
	var pose: Quaternion = imu.update(sample(0xffffff9c, gravity, yaw))
	for tick in range(0, 10000, 100):
		pose = imu.update(sample(tick, gravity, yaw))
	if pose.angle_to(Quaternion(Vector3.UP, PI / 2)) > 0.001:
		return false
	if imu.update(sample(9900, gravity, yaw)) != null:
		return false
	if imu.update(sample(10000, gravity, Vector3(NAN, 0, 0))) != null:
		return false
	return imu.update(sample(20000, gravity, yaw)).angle_to(pose) < 0.001


## A slow turn must stay, although the sensor reports a small turn of its own.
func check_slow_turn() -> bool:
	for rate: float in [4.0, 8.0]:
		var imu := Imu.new()
		imu.board = Imu.GT_MAX
		var heading: Array[float] = []
		for index in range(1300):
			var turning := index >= 500 and index < 800
			var pose: Quaternion = imu.update(sample(index * 100, Vector3(0, 9.81, 0), Vector3(0, 1.5 + (rate if turning else 0.0), 0)))
			if index in [499, 799, 1299]:
				heading.append(rad_to_deg(pose.get_euler().y))
		if absf(heading[1] - heading[0] - rate * 3.0) > 0.5 or absf(heading[2] - heading[1]) > 0.5:
			return false
	return true


func check_desktop_bridge() -> bool:
	var tracking := Tracking.new()
	if tracking.socket.bind(0, "127.0.0.1") != OK:
		return false
	var helper := PacketPeerUDP.new()
	if helper.connect_to_host("127.0.0.1", tracking.socket.get_local_port()) != OK:
		return false
	helper.put_packet(PackedByteArray([2, 1, 0, 0, 0]))
	await process_frame
	tracking.poll()
	if helper.get_available_packet_count() != 2 or helper.get_packet() != PackedByteArray([0]):
		return false
	if helper.get_packet() != PackedByteArray([0xfe]):
		return false
	helper.put_packet(PackedByteArray([1]) + info(Imu.GT_MAX))
	helper.put_packet(PackedByteArray([1]) + sample(1, Vector3(0, 9.81, 0), Vector3.ZERO))
	await process_frame
	if tracking.poll() == null or not tracking.is_live() or helper.get_packet() != PackedByteArray([1]):
		return false
	helper.put_packet(PackedByteArray([0]))
	await process_frame
	tracking.poll()
	if tracking.is_live() or not tracking.localized_message().contains("Connect RayNeo"):
		return false
	tracking.stop()
	return helper.get_packet() == PackedByteArray([0xff])


func info(board: int) -> PackedByteArray:
	var packet := PackedByteArray()
	packet.resize(64)
	packet[0] = 0x99
	packet[1] = Imu.RESPONSE
	packet[2] = 64
	packet[21] = board
	return packet


func sample(tick: int, accel: Vector3, gyro: Vector3) -> PackedByteArray:
	var packet := info(0)
	packet[1] = Imu.SAMPLE
	for axis in 3:
		packet.encode_float(4 + axis * 4, accel[axis])
		packet.encode_float(16 + axis * 4, gyro[axis])
	packet.encode_u32(40, tick)
	return packet
