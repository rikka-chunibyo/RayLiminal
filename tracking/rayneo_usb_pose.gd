extends RefCounted

const Imu = preload("res://tracking/rayneo_imu.gd")
const TIMEOUT_MS := 3000
const PERMISSION_DENIED := "USB permission denied. Click Allow glasses tracking."

var imu := Imu.new()
var java: Variant
var socket := PacketPeerUDP.new()
var peer_port := 0
var last_heartbeat := -1
var next_ping := 0
var session := -1
var stage := 0
var deadline := 0
var last_pose_ms := -1
var message := ""
var message_args: Array = []


func localized_message() -> String:
	var template := tr(message)
	return template if message_args.is_empty() else template % message_args


func _show_status(template: String, args: Array = []) -> void:
	message = template
	message_args = args


func start() -> Error:
	_reset()
	if OS.get_name() == "Android":
		if Engine.has_singleton("AndroidRuntime"):
			var wrapper := JavaClassWrapper.wrap("io.github.rikkachunibyo.rayliminal.RayNeoUsb")
			if wrapper:
				java = wrapper.RayNeoUsb(Engine.get_singleton("AndroidRuntime").getActivity())
				java.start()
				return OK
		_show_status("Android USB tracking bridge unavailable.")
		return ERR_UNAVAILABLE

	var linux := OS.get_name() == "Linux"
	var helper := ""
	var args := PackedStringArray()
	if linux:
		var source := FileAccess.get_file_as_string("res://linux_bridge/rayneo_hid.py")
		if source.is_empty():
			_show_status("Linux USB tracking helper unavailable.")
			return ERR_FILE_NOT_FOUND
		if OS.execute("python3", PackedStringArray(["-I", "-c", "import sys; sys.exit(sys.version_info < (3, 8))"])) != 0:
			_show_status("Python 3.8 or newer is required for Linux USB tracking.")
			return ERR_UNAVAILABLE
		helper = "python3"
		var encoded := Marshalls.raw_to_base64(source.to_utf8_buffer())
		args = PackedStringArray(["-I", "-c", "import base64; exec(base64.b64decode('%s'))" % encoded])
	else:
		helper = OS.get_executable_path().get_base_dir().path_join("rayliminal-tracking.exe")
		if not FileAccess.file_exists(helper):
			_show_status("Keep rayliminal-tracking.exe beside RayLiminal.exe.")
			return ERR_FILE_NOT_FOUND

	var error := socket.bind(0, "127.0.0.1")
	if error != OK:
		_show_status("Cannot open the local tracking connection.")
		return error
	args.append(str(socket.get_local_port()))
	if OS.create_process(helper, args) <= 0:
		socket.close()
		_show_status("Cannot start the USB tracking helper.")
		return ERR_CANT_FORK
	last_heartbeat = Time.get_ticks_msec()
	_show_status("Starting USB tracking…")
	return OK


func stop() -> void:
	if java != null:
		java.stop()
		java = null
	elif socket.is_bound():
		_send(0xff)
		socket.close()
	_reset()


func is_live() -> bool:
	return last_pose_ms >= 0 and Time.get_ticks_msec() - last_pose_ms < 1000


func poll() -> Variant:
	var now := Time.get_ticks_msec()
	if java != null:
		var id: int = java.getSession()
		var state: String = java.getStatus()
		if state.is_empty():
			_connected(id)
			imu.append(java.takeReports())
		else:
			_disconnected(state)
	else:
		_poll_desktop(now)

	var latest: Variant = null
	for frame in imu.frames():
		if stage == 1 and frame[1] == Imu.RESPONSE and frame.size() >= 22 and frame[8] == 0:
			imu.board = frame[21]
			if imu.board != Imu.GT and imu.board != Imu.GT_MAX:
				stage = 4
				_show_status("Unsupported RayNeo board 0x%02X.", [imu.board])
				break
			_send(1)
			stage = 2
			deadline = now + TIMEOUT_MS
			_show_status("Waiting for glasses IMU data…")
		elif stage in [2, 3] and frame[1] == Imu.SAMPLE:
			if stage == 3 and last_pose_ms >= 0 and now - last_pose_ms >= 1000:
				imu.reset_motion()
				last_pose_ms = -1
			var pose: Variant = imu.update(frame)
			if pose != null:
				latest = pose
				last_pose_ms = now
				stage = 3
				var model := "GT Max" if imu.board == Imu.GT_MAX else "GT"
				_show_status("RayNeo %s tracking live", [model])
	if stage in [1, 2] and now >= deadline:
		# Glasses that are still starting can miss the first request.
		_send(0 if stage == 1 else 1)
		deadline = now + TIMEOUT_MS
		_show_status("Glasses did not respond. Toggle tracking or reconnect USB.")
	elif stage == 3 and not is_live():
		# Wake notifications are firmware-dependent. Re-request the stream while connected.
		if now >= deadline:
			_send(1)
			deadline = now + TIMEOUT_MS
		_show_status("Glasses IMU paused · waiting for data")
	return latest


func _connected(id: int) -> void:
	if id == session:
		return
	_reset_session()
	session = id
	stage = 1
	deadline = Time.get_ticks_msec() + TIMEOUT_MS
	_send(0)
	_show_status("Identifying the RayNeo glasses…")


func _disconnected(state: String) -> void:
	if session != -1:
		_reset_session()
	_show_status(state)


func _reset_session() -> void:
	imu.reset()
	session = -1
	stage = 0
	last_pose_ms = -1


func _reset() -> void:
	_reset_session()
	peer_port = 0
	next_ping = 0
	last_heartbeat = -1
	_show_status("")


func _send(command: int) -> void:
	if java != null:
		java.send(command)
	elif peer_port != 0:
		socket.set_dest_address("127.0.0.1", peer_port)
		socket.put_packet(PackedByteArray([command]))


func _poll_desktop(now: int) -> void:
	for _index in range(mini(socket.get_available_packet_count(), 256)):
		var packet := socket.get_packet()
		var from := socket.get_packet_port()
		if packet.is_empty() or (peer_port != 0 and peer_port != from):
			continue
		if peer_port == 0 and packet[0] == 1:
			continue
		peer_port = from
		last_heartbeat = now
		match packet[0]:
			0: _disconnected("Connect RayNeo GT or GT Max over USB.")
			1:
				if session != -1:
					imu.append(packet.slice(1))
			2:
				if packet.size() == 5:
					_connected(packet.decode_u32(1))
			3: _disconnected("Cannot open the RayNeo HID interface. Close other glasses apps.")
			4: _disconnected(PERMISSION_DENIED)
	if peer_port != 0 and now >= next_ping:
		_send(0xfe)
		next_ping = now + 250
	if now - last_heartbeat >= TIMEOUT_MS:
		_disconnected("USB tracking helper stopped. Toggle tracking to restart it.")
