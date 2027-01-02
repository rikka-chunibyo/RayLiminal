extends RefCounted
## Only one RayLiminal per desktop session. Two would share the shortcuts, screens, pointer and saved layout.
## The first to close would also take the shortcuts away from the other one.

var path := ""


func _init(directory: String) -> void:
	path = directory.path_join("rayliminal-instance") if not directory.is_empty() else ""


## Returns false if another RayLiminal is open.
func claim() -> bool:
	if path.is_empty():
		return true
	if is_taken():
		return false
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(identity(OS.get_process_id()))
	return true


func is_taken() -> bool:
	if not FileAccess.file_exists(path):
		return false
	var owner := FileAccess.get_file_as_string(path)
	var pid := owner.get_slice(" ", 0).to_int()
	return pid > 0 and pid != OS.get_process_id() and identity(pid) == owner


func release() -> void:
	if not path.is_empty() and FileAccess.file_exists(path) and FileAccess.get_file_as_string(path) == identity(OS.get_process_id()):
		DirAccess.remove_absolute(path)


## The start time tells a crashed RayLiminal from a later process with the same number.
static func identity(pid: int) -> String:
	if OS.get_name() == "Windows":
		var output: Array = []
		var helper := OS.get_executable_path().get_base_dir().path_join("rayliminal-desktop.exe")
		if not FileAccess.file_exists(helper) or OS.execute(helper, ["--identity", str(pid)], output) != 0:
			return ""
		return str(output[0]).strip_edges()
	var file := FileAccess.open("/proc/%d/stat" % pid, FileAccess.READ)
	if file == null:
		return ""
	# The name in parentheses may contain spaces. The start time is the 20th field after it.
	var line := file.get_line()
	var fields := line.substr(line.rfind(")") + 2).split(" ")
	return "%d %s" % [pid, fields[19]] if fields.size() > 19 else ""
