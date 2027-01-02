extends SceneTree

const LinuxDisplays = preload("res://displays/linux_displays.gd")


func _initialize() -> void:
	run.call_deferred()


func run() -> void:
	var displays := LinuxDisplays.new()
	displays.managed_desktop = true
	root.add_child(displays)
	displays.setup(SubViewport.new(), func() -> int: return -1, Callable(), Callable())
	var failures: Array[String] = []
	displays.setup_status.text = "Desktop window capture requires PyGObject and GStreamer. Open Displays and install Linux support."
	displays.setup_hint.text = displays.setup_status.text
	displays.setup_hint.show()
	displays.setup_dialog.popup_centered()
	for _frame in 3:
		await process_frame
	var tall: int = displays.setup_dialog.size.y
	if tall > 320 or displays.setup_dialog.size.x < 420:
		failures.append("size %s" % displays.setup_dialog.size)
	displays.setup_hint.text = "a\n".repeat(12)
	for _frame in 3:
		await process_frame
	var grown: int = displays.setup_dialog.size.y
	displays.setup_hint.text = "Done"
	for _frame in 3:
		await process_frame
	if grown <= tall or displays.setup_dialog.size.y > tall:
		failures.append("does not follow its text: %d, %d, %d" % [tall, grown, displays.setup_dialog.size.y])
	print("Setup dialog size: ", "passed" if failures.is_empty() else failures)
	displays.preview.free()
	displays.free()
	quit(0 if failures.is_empty() else 1)
