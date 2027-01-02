extends SceneTree

const UpdateCheck = preload("res://ui/update_check.gd")
var failures: Array[String] = []


func _initialize() -> void:
	run.call_deferred()


func check(name: String, passed: bool) -> void:
	if not passed:
		failures.append(name)


func release(tag: String, file: String, changes := {}) -> Dictionary:
	return {"tag_name": tag, "draft": false, "prerelease": false, "body": "## Fixes\n\n- **One** [link](https://example.com)",
		"html_url": UpdateCheck.RELEASE_PAGE + "tag/" + tag, "assets": [{"name": file, "browser_download_url": UpdateCheck.UpdateInstall.DOWNLOADS + tag + "/" + file,
			"digest": "sha256:" + "a".repeat(64)}]}.merged(changes, true)


## Answers one request like GitHub would.
func answer(updates: UpdateCheck, server: TCPServer, code: int, body: String) -> void:
	updates.check()
	var client: StreamPeerTCP
	for attempt in 200:
		await create_timer(0.01).timeout
		if client == null and server.is_connection_available():
			client = server.take_connection()
		if client != null and client.get_available_bytes() > 0:
			break
	check("a request arrives", client != null)
	if client == null:
		return
	var data := body.to_utf8_buffer()
	client.put_data(("HTTP/1.1 %d Answer\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [code, data.size()]).to_utf8_buffer() + data)
	for attempt in 200:
		await create_timer(0.01).timeout
		if not updates.button.disabled:
			break


func run() -> void:
	check("compares numbers", UpdateCheck.is_newer("0.10.0", "0.9.9") and UpdateCheck.is_newer("1.0", "0.9.9"))
	check("same or older is not newer", not UpdateCheck.is_newer("0.6.7", "0.6.7") and not UpdateCheck.is_newer("0.6.7", "0.6.7.1"))
	var releases := [
		release("v3.0.0", "RayLiminal-3.0.0-linux-x86_64.tar.gz", {"prerelease": true}),
		release("v2.9.0", "RayLiminal-2.9.0-linux-x86_64.tar.gz", {"html_url": "https://example.com/"}),
		release("v2.1.0", "RayLiminal-2.1.0-windows-x86_64.zip"),
		release("v1.9.0", "RayLiminal-1.9.0-linux-x86_64.tar.gz"),
		release("v2.0.0", "RayLiminal-2.0.0-linux-x86_64.tar.gz"), "broken", {}]
	check("newest for Linux", UpdateCheck.newest(releases, "Linux").get("version") == "2.0.0")
	check("newest for Windows", UpdateCheck.newest(releases, "Windows").get("version") == "2.1.0")
	check("nothing for Android", UpdateCheck.newest(releases, "Android").is_empty())
	var found := UpdateCheck.newest(releases, "Linux")
	check("package and checksum", UpdateCheck.UpdateInstall.has_package(found) and found["digest"] == "a".repeat(64))
	for change: Dictionary in [{"digest": ""}, {"package": "https://example.com/a.tar.gz"}, {"version": "2.0/../x"}]:
		check("not installable: %s" % change, not UpdateCheck.UpdateInstall.has_package(found.merged(change, true)))
	check("notes are formatted", UpdateCheck.format_notes("## A\n- **b** [c](d) [x]") == "[font_size=18]A[/font_size]\n• [color=#36ecc7]b[/color] c [lb]x]")
	check("the app knows its version", not str(ProjectSettings.get_setting("application/config/version", "")).is_empty())

	var server := TCPServer.new()
	server.listen(0, "127.0.0.1")
	var updates := UpdateCheck.new()
	var body := VBoxContainer.new()
	root.add_child(body)
	root.add_child(updates)
	updates.build(body)
	updates.version = "1.9.0"
	updates.address = "http://127.0.0.1:%d/" % server.get_local_port()
	var system := OS.get_name().to_lower()
	await answer(updates, server, 200, JSON.stringify([release("v1.9.0", system)]))
	check("latest version has no popup", updates.dialog == null and updates.result.text == "You have the latest version.")
	await answer(updates, server, 403, "{}")
	check("a refusal is explained", updates.result.text == "GitHub could not answer. Try again later.")
	await answer(updates, server, 200, JSON.stringify([release("v2.0.0", system)]))
	check("an update opens the popup", updates.dialog != null and updates.dialog.visible)
	server.stop()
	updates.check()
	for attempt in 300:
		await create_timer(0.01).timeout
		if not updates.button.disabled:
			break
	check("no connection is explained", updates.result.text.begins_with("Could not reach GitHub."))
	if OS.get_name() == "Linux":
		# Closing the app while an update is prepared must leave nothing behind.
		var folder := ProjectSettings.globalize_path("user://discard-%d/app" % Time.get_ticks_usec())
		var staging := folder.get_base_dir().path_join(".rayliminal-update")
		DirAccess.make_dir_recursive_absolute(folder)
		DirAccess.make_dir_recursive_absolute(staging)
		var installer: Node = updates.installer
		installer.executable = folder.path_join("RayLiminal.x86_64")
		installer.package = folder.get_base_dir().path_join("package.tar.gz")
		for file in [installer.executable, installer.package, staging.path_join("part")]:
			FileAccess.open(file, FileAccess.WRITE).store_string("x")
		installer.worker = Thread.new()
		installer.worker.start(func() -> String: return "")
		updates.remove_child(installer)
		installer.free()
		check("an unfinished update is removed", not DirAccess.dir_exists_absolute(staging)
			and DirAccess.get_files_at(folder.get_base_dir()).is_empty() and DirAccess.get_files_at(folder).size() == 1)
	print("Update check: ", "passed" if failures.is_empty() else failures)
	quit(0 if failures.is_empty() else 1)
