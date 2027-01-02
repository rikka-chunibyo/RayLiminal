extends HBoxContainer
## The main window: navigation on the left, one scrolling page on the right, and a notice above it.

const Icons = preload("res://ui/icons.gd")
const WorkspaceTheme = preload("res://ui/workspace_theme.gd")
const NAV_WIDTH := 184

signal page_opened(id: String)

var current := ""
var pages: Dictionary[String, ScrollContainer] = {}
var nav_buttons: Dictionary[String, Button] = {}
var nav := VBoxContainer.new()
var content := VBoxContainer.new()
var notice := PanelContainer.new()
var notice_title := Label.new()
var notice_body := Label.new()
var notice_action := Button.new()
var notice_dismiss := Button.new()
var _group := ButtonGroup.new()


func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_theme_constant_override("separation", 0)
	var side := PanelContainer.new()
	var chrome := WorkspaceTheme.panel_box(WorkspaceTheme.CHROME, 0, 14)
	chrome.set_border_width_all(0)
	chrome.border_width_right = 1
	side.add_theme_stylebox_override("panel", chrome)
	side.custom_minimum_size.x = NAV_WIDTH
	add_child(side)
	nav.add_theme_constant_override("separation", 4)
	side.add_child(nav)

	var back := PanelContainer.new()
	back.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var fill := StyleBoxFlat.new()
	fill.bg_color = WorkspaceTheme.BACKGROUND
	back.add_theme_stylebox_override("panel", fill)
	add_child(back)
	content.add_theme_constant_override("separation", 0)
	back.add_child(content)
	_build_notice()


func add_brand(icon: Texture2D) -> void:
	var brand := HBoxContainer.new()
	brand.add_theme_constant_override("separation", 9)
	nav.add_child(brand)
	var mark := TextureRect.new()
	mark.texture = icon
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	mark.custom_minimum_size = Vector2(34, 34)
	brand.add_child(mark)
	var heading := Label.new()
	heading.text = "RayLiminal"
	heading.add_theme_font_size_override("font_size", 19)
	brand.add_child(heading)
	var gap := Control.new()
	gap.custom_minimum_size.y = 12
	nav.add_child(gap)


func add_page(id: String, title: String, icon: String) -> VBoxContainer:
	var button := Button.new()
	button.text = title
	button.icon = Icons.get_icon(icon, 20)
	button.theme_type_variation = &"NavButton"
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.toggle_mode = true
	button.button_group = _group
	button.pressed.connect(open_page.bind(id))
	nav.add_child(button)
	nav_buttons[id] = button

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	scroll.hide()
	content.add_child(scroll)
	pages[id] = scroll
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for edge in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + edge, 22)
	scroll.add_child(margin)
	var page := VBoxContainer.new()
	page.add_theme_constant_override("separation", 14)
	margin.add_child(page)
	page.add_child(label(title, &"PageTitle"))
	return page


func open_page(id: String) -> void:
	if not pages.has(id):
		return
	current = id
	for other in pages:
		pages[other].visible = other == id
	nav_buttons[id].button_pressed = true
	page_opened.emit(id)


func _build_notice() -> void:
	var margin := MarginContainer.new()
	for edge in ["left", "right", "top"]:
		margin.add_theme_constant_override("margin_" + edge, 22)
	content.add_child(margin)
	margin.add_child(notice)
	margin.hide()
	notice.theme_type_variation = &"Notice"
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	notice.add_child(row)
	var icon := picture("warning", 26, WorkspaceTheme.AMBER)
	icon.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	row.add_child(icon)
	var text := VBoxContainer.new()
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.add_theme_constant_override("separation", 8)
	row.add_child(text)
	notice_title.theme_type_variation = &"CardTitle"
	for line: Label in [notice_title, notice_body]:
		line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		line.custom_minimum_size.x = 200
		text.add_child(line)
	var buttons := button_row(text)
	for button: Button in [notice_action, notice_dismiss]:
		buttons.add_child(button)
	notice_action.theme_type_variation = &"PrimaryButton"
	notice_dismiss.text = "Later"
	notice_dismiss.pressed.connect(margin.hide)


func show_notice(title: String, body: String, action: String, icon: String) -> void:
	notice_title.text = title
	notice_body.text = body
	notice_action.text = action
	notice_action.icon = Icons.get_icon(icon)
	notice.get_parent().show()


func hide_notice() -> void:
	notice.get_parent().hide()


func is_notice_visible() -> bool:
	return notice.get_parent().visible


static func label(text: String, variation := &"") -> Label:
	var result := Label.new()
	result.text = text
	result.theme_type_variation = variation
	return result


## Text that wraps. Without a width it would ask for one line per word.
static func paragraph(text := "", variation := &"QuietLabel") -> Label:
	var result := label(text, variation)
	result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	result.custom_minimum_size.x = 160
	result.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return result


static func picture(name: String, size: int, color: Color) -> TextureRect:
	var result := TextureRect.new()
	result.texture = Icons.get_icon(name, size)
	result.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	result.modulate = color
	result.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return result


## A box with a heading. Put a switch or button in the heading row with row_of().
static func card(parent: Container, title: String, icon: String) -> VBoxContainer:
	var frame := PanelContainer.new()
	frame.theme_type_variation = &"Card"
	frame.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(frame)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 10)
	frame.add_child(body)
	var heading := HBoxContainer.new()
	heading.name = "Heading"
	heading.add_theme_constant_override("separation", 10)
	body.add_child(heading)
	heading.add_child(picture(icon, 20, WorkspaceTheme.MINT))
	var text := label(title, &"CardTitle")
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.clip_text = true
	heading.add_child(text)
	return body


static func row_of(body: VBoxContainer) -> HBoxContainer:
	return body.get_node("Heading")


## A setting: its name and an optional explanation on the left, its control on the right.
static func setting(body: VBoxContainer, title: String, detail: String, control: Control) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	body.add_child(row)
	var text := VBoxContainer.new()
	text.add_theme_constant_override("separation", 2)
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(text)
	text.add_child(paragraph(title, &"Label"))
	if not detail.is_empty():
		text.add_child(paragraph(detail))
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	if control.custom_minimum_size.x < 150 and not control is CheckButton:
		control.custom_minimum_size.x = 150
	row.add_child(control)


## A line of a checklist. The button, if there is one, does what is still missing. Without an action it has to wait.
static func check(body: VBoxContainer, done: bool, text: String, hint := "", caption := "", action := Callable()) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	body.add_child(row)
	row.add_child(picture("check" if done else "open", 18, WorkspaceTheme.MINT if done else WorkspaceTheme.AMBER))
	var words := VBoxContainer.new()
	words.add_theme_constant_override("separation", 0)
	words.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	words.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(words)
	words.add_child(paragraph(text, &"QuietLabel" if done else &"Label"))
	if not hint.is_empty():
		words.add_child(paragraph(hint))
	if caption.is_empty():
		return
	var button := Button.new()
	button.text = caption
	button.theme_type_variation = &"SmallButton"
	button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	button.disabled = not action.is_valid()
	if not button.disabled:
		button.pressed.connect(action)
	row.add_child(button)


static func button_row(body: Container) -> HFlowContainer:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 8)
	row.add_theme_constant_override("v_separation", 8)
	body.add_child(row)
	return row
