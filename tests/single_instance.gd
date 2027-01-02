extends SceneTree

const SingleInstance = preload("res://ui/single_instance.gd")


func _initialize() -> void:
	var folder := ProjectSettings.globalize_path("user://instance-%d" % Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(folder)
	var first := SingleInstance.new(folder)
	var checks := {"free at first": first.claim() and FileAccess.file_exists(first.path)}
	checks["its own claim does not block it"] = not first.is_taken()
	# Another process that is still running: this one's parent.
	var parent := FileAccess.open("/proc/%d/stat" % OS.get_process_id(), FileAccess.READ).get_line().get_slice(") ", 1).get_slice(" ", 1).to_int()
	write(first.path, SingleInstance.identity(parent))
	checks["a running one blocks"] = first.is_taken() and not SingleInstance.new(folder).claim()
	first.release()
	checks["only the owner releases"] = FileAccess.file_exists(first.path)
	write(first.path, "%d 1" % parent)
	checks["a crashed one does not block"] = first.claim()
	first.release()
	checks["released"] = not FileAccess.file_exists(first.path)
	checks["works without a runtime folder"] = SingleInstance.new("").claim()
	DirAccess.remove_absolute(folder)
	var failed := checks.keys().filter(func(name: String) -> bool: return not checks[name])
	print("One RayLiminal at a time: ", "passed" if failed.is_empty() else failed)
	quit(0 if failed.is_empty() else 1)


func write(path: String, text: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
