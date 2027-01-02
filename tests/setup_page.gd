extends SceneTree

const Main = preload("res://ui/main.tscn")
const LinuxDisplays = preload("res://displays/linux_displays.gd")
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func run() -> void:
	var main: Control = Main.instantiate()
	main.settings_path = "user://setup-page-%d.cfg" % Time.get_ticks_usec()
	root.add_child(main)
	root.size = Vector2i(940, 720)
	await process_frame
	var displays: LinuxDisplays = main.displays
	var shell: Control = main.shell
	check("opens on the workspace", shell.pages["workspace"].visible and not shell.pages["setup"].visible)
	displays.setup_requested.emit()
	check("setup opens its page", shell.pages["setup"].visible and not shell.pages["workspace"].visible)
	check("one page is marked", shell.nav_buttons.values().filter(func(button: Button) -> bool: return button.button_pressed).size() == 1)

	var app := ProjectSettings.globalize_path("user://my $app %.x86_64")
	FileAccess.open(app, FileAccess.WRITE).store_string("app")
	var command := app.replace("%", "%%").replace("$", "\\\\$")
	var entry := "[Desktop Entry]\nExec=\"%s\"\nX-RayLiminal-Managed=true\n"
	check("working shortcut is left alone", not LinuxDisplays.is_shortcut_broken(entry % command))
	check("shortcut to a deleted version is repaired", LinuxDisplays.is_shortcut_broken(entry % (command + ".old")))
	check("other launchers are left alone", not LinuxDisplays.is_shortcut_broken((entry % (command + ".old")).replace("Managed=true", "Managed=false")))

	displays.setup_option = "--create-shortcut"
	check("shortcut setup writes the icon", displays._write_setup_files()
		and Image.load_from_file(displays.setup_directory.path_join("rayliminal.png")).get_size() == Vector2i(256, 256))
	displays.setup_option = ""

	# Long messages wrap at the width of the page.
	displays.setup_hint.text = "Desktop window capture requires PyGObject and GStreamer. ".repeat(3)
	displays.setup_hint.show()
	for _frame in 3:
		await process_frame
	check("messages wrap", displays.setup_hint.size.x > 400 and displays.setup_hint.size.y < 90)

	# The notice stays until KDE runs the new pointer, and says what does not work before that.
	check("no notice at first", not shell.is_notice_visible())
	for state: String in main.LOGIN_LIMITS:
		answer(displays, "login " + state)
		check("notice for " + state, shell.is_notice_visible() and shell.notice_body.text == main.LOGIN_LIMITS[state])
	answer(displays, "")
	check("notice goes away", not shell.is_notice_visible())

	# The script must reach bash unchanged, with its quotes and substitutions.
	var script := 'if [[ "$1" == "--pointer-state" ]]; then\n\tprintf "%s" "$(echo "update 6.6.8")"\nfi\n'
	check("the pointer check runs", displays._query_pointer_state(script) == "update 6.6.8")
	main.save_timer.stop()
	print("Pages, setup messages and the login notice: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)


func answer(displays: LinuxDisplays, state: String) -> void:
	if displays.pointer_query != null:
		displays.pointer_query.wait_to_finish()
	displays.pointer_query = Thread.new()
	displays.pointer_query.start(func() -> String: return state)
	while displays.pointer_query.is_alive():
		OS.delay_msec(1)
	displays._poll_pointer_query()
