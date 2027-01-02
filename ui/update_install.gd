extends Node
## Downloads a release and replaces this copy of RayLiminal with it. Linux only.

const HELPER := "res://linux_bridge/update_app.py"
const DOWNLOADS := "https://github.com/rikka-chunibyo/RayLiminal/releases/download/"
# Give up when nothing arrives for this long.
const STALL_SECONDS := 30.0

signal progressed(fraction: float)
signal failed(message: String)
signal installing
## The app should close now. The helper waits for that.
signal ready_to_restart

var version := ""
var release := {}
var executable := OS.get_executable_path()
var request: HTTPRequest
var worker: Thread
var package := ""
var _received := 0
var _quiet := 0.0


func _ready() -> void:
	set_process(false)


## Exported Linux builds can replace themselves if their folder belongs to the user.
func is_possible(candidate: Dictionary) -> bool:
	return (OS.get_name() == "Linux" and OS.has_feature("template") and has_package(candidate)
		and _run_helper({"action": "check"}).is_empty())


static func has_package(candidate: Dictionary) -> bool:
	return (str(candidate.get("package", "")).begins_with(DOWNLOADS) and str(candidate.get("package", "")).ends_with(".tar.gz")
		and RegEx.create_from_string("^[0-9a-f]{64}$").search(str(candidate.get("digest", ""))) != null
		and RegEx.create_from_string("^[0-9]+(\\.[0-9]+)*$").search(str(candidate.get("version", ""))) != null)


func start(candidate: Dictionary) -> void:
	if request != null or worker != null:
		return
	release = candidate
	package = ProjectSettings.globalize_path("user://rayliminal-update.tar.gz")
	_received = 0
	_quiet = 0.0
	request = HTTPRequest.new()
	request.use_threads = true
	request.download_chunk_size = 256 * 1024
	request.download_file = package
	request.request_completed.connect(_downloaded)
	add_child(request)
	if request.request(release["package"], ["User-Agent: RayLiminal"]) != OK:
		_fail("The download did not finish. Check your internet connection and try again.")
		return
	set_process(true)


## Only the download can be cancelled.
func cancel() -> void:
	if request != null:
		_end_download()
		_remove_package()


func _process(delta: float) -> void:
	if worker != null:
		if not worker.is_alive():
			_prepared(worker.wait_to_finish())
		return
	var received := request.get_downloaded_bytes()
	_quiet = 0.0 if received != _received else _quiet + delta
	_received = received
	if _quiet > STALL_SECONDS:
		_fail("The download did not finish. Check your internet connection and try again.")
	elif request.get_body_size() > 0:
		progressed.emit(float(received) / request.get_body_size())


func _downloaded(outcome: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
	if outcome != HTTPRequest.RESULT_SUCCESS or code != 200:
		_fail("The download did not finish. Check your internet connection and try again.")
		return
	_end_download()
	installing.emit()
	worker = Thread.new()
	set_process(true)
	worker.start(_run_helper.bind({"action": "prepare", "package": package, "digest": release["digest"]}))


func _prepared(problem: String) -> void:
	worker = null
	set_process(false)
	_remove_package()
	if not problem.is_empty():
		failed.emit(problem)
		return
	var arguments := OS.get_cmdline_args()
	if not OS.get_cmdline_user_args().is_empty():
		arguments.append("--")
		arguments.append_array(OS.get_cmdline_user_args())
	var job := _job({"action": "finish", "pid": OS.get_process_id(), "arguments": arguments})
	if OS.create_process("python3", job) <= 0:
		_run_helper({"action": "discard"})
		failed.emit("The update could not be started.")
		return
	ready_to_restart.emit()


func _job(job: Dictionary) -> PackedStringArray:
	job.merge({"app": executable, "current": version, "version": release.get("version", "")})
	# Godot passes these through sh without escaping.
	var source := Marshalls.raw_to_base64(FileAccess.get_file_as_bytes(HELPER))
	# Without -I, Python would import modules from the folder that RayLiminal was started in.
	return ["-I", "-c", "import base64; exec(base64.b64decode('%s'))" % source, Marshalls.utf8_to_base64(JSON.stringify(job))]


## Returns what went wrong, or nothing.
func _run_helper(job: Dictionary) -> String:
	var output: Array = []
	var code := OS.execute("python3", _job(job), output)
	var answer: Variant = JSON.parse_string("".join(output)) if code == 0 else null
	return str(answer.get("problem", "")) if answer is Dictionary else "The update could not be started."


func _fail(message: String) -> void:
	_end_download()
	_remove_package()
	failed.emit(message)


func _end_download() -> void:
	set_process(false)
	if request != null:
		request.cancel_request()
		request.queue_free()
		request = null


func _remove_package() -> void:
	if FileAccess.file_exists(package):
		DirAccess.remove_absolute(package)


func _exit_tree() -> void:
	cancel()
	if worker != null:
		# Nobody will finish this update.
		worker.wait_to_finish()
		_remove_package()
		_run_helper({"action": "discard"})
