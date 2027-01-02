extends Node
## Looks for a newer RayLiminal on GitHub, only when asked.

const Shell = preload("res://ui/shell.gd")
const Icons = preload("res://ui/icons.gd")
const RELEASE_PAGE := "https://github.com/rikka-chunibyo/RayLiminal/releases/"
# Not every release has a file for every system.
const PACKAGES := {"Linux": "linux", "Windows": "windows", "Android": ".apk"}

var address := "https://api.github.com/repos/rikka-chunibyo/RayLiminal/releases?per_page=30"
var version: String = ProjectSettings.get_setting("application/config/version", "")
var button := Button.new()
var result := Shell.paragraph()
var dialog: ConfirmationDialog
var request := HTTPRequest.new()


func build(body: VBoxContainer) -> void:
	request.timeout = 15
	request.use_threads = true
	request.body_size_limit = 4 * 1024 * 1024
	request.request_completed.connect(_finish)
	add_child(request)
	result.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	result.hide()
	button.text = "Check for updates"
	button.icon = Icons.get_icon("refresh")
	button.pressed.connect(check)
	Shell.setting(body, "RayLiminal %s" % version, "", button)
	body.add_child(result)


func check() -> void:
	button.disabled = true
	_report(tr("Checking GitHub…"))
	# GitHub requires a user agent. This one says nothing about the computer.
	if request.request(address, ["Accept: application/vnd.github+json", "User-Agent: RayLiminal"]) != OK:
		_finish(HTTPRequest.RESULT_CANT_CONNECT, 0, PackedStringArray(), PackedByteArray())


func _report(text: String) -> void:
	result.text = text
	result.show()


func _finish(outcome: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	button.disabled = false
	if outcome != HTTPRequest.RESULT_SUCCESS:
		_report(tr("Could not reach GitHub. Check your internet connection and try again."))
		return
	var json := JSON.new()
	if code != 200 or json.parse(body.get_string_from_utf8()) != OK or not json.data is Array:
		_report(tr("GitHub could not answer. Try again later."))
		return
	var release := newest(json.data, OS.get_name())
	if release.is_empty() or not is_newer(release["version"], version):
		_report(tr("You have the latest version."))
		return
	_report(tr("RayLiminal %s is available.") % release["version"])
	_show_release(release)


## The newest finished release that has a file for this system, or nothing.
static func newest(releases: Array, system: String) -> Dictionary:
	var found := {}
	for release: Variant in releases:
		if not release is Dictionary or release.get("draft") != false or release.get("prerelease") != false:
			continue
		var number := str(release.get("tag_name", "")).trim_prefix("v")
		var page := str(release.get("html_url", ""))
		var files: Variant = release.get("assets")
		if not page.begins_with(RELEASE_PAGE) or not files is Array or not files.any(func(file: Variant) -> bool:
				return file is Dictionary and str(file.get("name", "")).to_lower().contains(PACKAGES.get(system, ""))):
			continue
		if found.is_empty() or is_newer(number, found["version"]):
			var notes: Variant = release.get("body")
			found = {"version": number, "page": page, "notes": notes if notes is String else ""}
	return found


static func is_newer(candidate: String, current: String) -> bool:
	var left := candidate.split(".")
	var right := current.split(".")
	for index in maxi(left.size(), right.size()):
		var difference := (left[index].to_int() if index < left.size() else 0) - (right[index].to_int() if index < right.size() else 0)
		if difference != 0:
			return difference > 0
	return false


## Release notes use little Markdown: headings, lists, bold, code and links.
static func format_notes(markdown: String) -> String:
	var text := markdown.replace("\r", "").strip_edges()
	text = RegEx.create_from_string("\\[([^\\]]+)\\]\\([^)]*\\)").sub(text, "$1", true)
	text = text.replace("[", "[lb]")
	text = RegEx.create_from_string("(?m)^#+ +(.+)$").sub(text, "[font_size=18]$1[/font_size]", true)
	text = RegEx.create_from_string("(?m)^[-*] +").sub(text, "• ", true)
	text = RegEx.create_from_string("\\*\\*(.+?)\\*\\*").sub(text, "[color=#36ecc7]$1[/color]", true)
	return text.replace("`", "")


func _show_release(release: Dictionary) -> void:
	if dialog != null:
		dialog.queue_free()
	dialog = ConfirmationDialog.new()
	dialog.title = tr("Update available")
	dialog.ok_button_text = tr("Open download page")
	dialog.cancel_button_text = tr("Later")
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	dialog.add_child(column)
	var heading := Shell.label(tr("RayLiminal %s is available.") % release["version"], &"CardTitle")
	column.add_child(heading)
	column.add_child(Shell.label(tr("You have version %s.") % version, &"QuietLabel"))
	var notes := RichTextLabel.new()
	notes.bbcode_enabled = true
	notes.text = format_notes(release["notes"])
	notes.auto_translate_mode = Node.AUTO_TRANSLATE_MODE_DISABLED
	notes.size_flags_vertical = Control.SIZE_EXPAND_FILL
	notes.visible = not notes.text.is_empty()
	column.add_child(notes)
	dialog.confirmed.connect(OS.shell_open.bind(release["page"]))
	add_child(dialog)
	var size := Vector2i(520, 420 if notes.visible else 160)
	dialog.popup_centered_clamped(size, 0.9)
