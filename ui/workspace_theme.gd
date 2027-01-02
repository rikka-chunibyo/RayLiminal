extends RefCounted

const TEXT := Color("#e8edf2")
const SECONDARY := Color("#9fb0c0")
const MINT := Color("#36ecc7")
const ON_MINT := Color("#071914")
const BACKGROUND := Color("#0a1119")
const CHROME := Color("#0d151e")
const CARD := Color("#131e29")
const LINE := Color("#223140")
const AMBER := Color("#ffc46b")


static func make() -> Theme:
	var theme := Theme.new()
	theme.default_font_size = 15
	for type in [&"Label", &"Button", &"OptionButton", &"CheckButton", &"LineEdit", &"ItemList", &"PopupMenu"]:
		theme.set_color(&"font_color", type, TEXT)
	theme.set_color(&"title_color", &"Window", TEXT)

	theme.set_type_variation(&"QuietLabel", &"Label")
	theme.set_color(&"font_color", &"QuietLabel", SECONDARY)
	theme.set_font_size(&"font_size", &"QuietLabel", 13)
	theme.set_type_variation(&"PageTitle", &"Label")
	theme.set_font_size(&"font_size", &"PageTitle", 24)
	theme.set_type_variation(&"CardTitle", &"Label")
	theme.set_font_size(&"font_size", &"CardTitle", 17)

	var states := {
		&"normal": Color("#1e2c39"),
		&"hover": Color("#29404f"),
		&"pressed": Color("#24443f"),
		&"disabled": Color("#17222d"),
	}
	for type in [&"Button", &"OptionButton"]:
		for state in states:
			theme.set_stylebox(state, type, control_box(states[state]))
		theme.set_stylebox(&"focus", type, focus_box(6))
		theme.set_color(&"font_disabled_color", type, SECONDARY.darkened(0.35))
		theme.set_color(&"icon_disabled_color", type, SECONDARY.darkened(0.35))
		theme.set_constant(&"h_separation", type, 8)

	theme.set_type_variation(&"PrimaryButton", &"Button")
	for state in [&"normal", &"hover", &"pressed"]:
		theme.set_stylebox(state, &"PrimaryButton", control_box(MINT if state == &"normal" else MINT.lightened(0.25)))
	for color_name in [&"font_color", &"font_hover_color", &"font_focus_color", &"font_pressed_color", &"font_hover_pressed_color",
			&"icon_normal_color", &"icon_hover_color", &"icon_focus_color", &"icon_pressed_color"]:
		theme.set_color(color_name, &"PrimaryButton", ON_MINT)

	theme.set_type_variation(&"SmallButton", &"Button")
	theme.set_font_size(&"font_size", &"SmallButton", 13)
	for state in states:
		var box := control_box(states[state])
		box.content_margin_top = 5
		box.content_margin_bottom = 5
		theme.set_stylebox(state, &"SmallButton", box)

	theme.set_type_variation(&"NavButton", &"Button")
	for state in [&"normal", &"hover", &"pressed", &"hover_pressed"]:
		var box := control_box({&"normal": Color.TRANSPARENT, &"hover": Color("#172430")}.get(state, Color("#1a3338")))
		box.content_margin_top = 10
		box.content_margin_bottom = 10
		theme.set_stylebox(state, &"NavButton", box)
	theme.set_constant(&"h_separation", &"NavButton", 12)
	for color_name in [&"font_color", &"font_focus_color", &"icon_normal_color", &"icon_focus_color"]:
		theme.set_color(color_name, &"NavButton", SECONDARY)
	for color_name in [&"font_pressed_color", &"font_hover_pressed_color", &"icon_pressed_color", &"icon_hover_pressed_color"]:
		theme.set_color(color_name, &"NavButton", MINT)

	# A switch needs no box of its own.
	for state in [&"normal", &"hover", &"pressed", &"hover_pressed", &"disabled"]:
		theme.set_stylebox(state, &"CheckButton", StyleBoxEmpty.new())
	theme.set_stylebox(&"focus", &"CheckButton", focus_box(6))
	theme.set_color(&"font_pressed_color", &"CheckButton", TEXT)
	theme.set_color(&"font_hover_pressed_color", &"CheckButton", TEXT)
	for state in ["checked", "unchecked"]:
		theme.set_icon(state, &"CheckButton", switch_icon(state == "checked"))
		theme.set_icon(state + "_disabled", &"CheckButton", switch_icon(false))

	theme.set_type_variation(&"Card", &"PanelContainer")
	theme.set_stylebox(&"panel", &"Card", panel_box(CARD, 12, 18))
	theme.set_type_variation(&"Notice", &"PanelContainer")
	var notice := panel_box(Color("#2a2415"), 12, 16)
	notice.border_color = AMBER.darkened(0.45)
	theme.set_stylebox(&"panel", &"Notice", notice)

	var well := panel_box(Color("#0e1721"), 8, 4)
	theme.set_stylebox(&"panel", &"ItemList", well)
	theme.set_stylebox(&"focus", &"ItemList", focus_box(8))
	for state in [&"selected", &"selected_focus", &"hovered_selected", &"hovered_selected_focus"]:
		theme.set_stylebox(state, &"ItemList", control_box(Color("#1f4744")))
	theme.set_stylebox(&"hovered", &"ItemList", control_box(Color("#172430")))
	for state in [&"cursor", &"cursor_unfocused"]:
		theme.set_stylebox(state, &"ItemList", StyleBoxEmpty.new())
	theme.set_color(&"font_selected_color", &"ItemList", TEXT)
	theme.set_color(&"font_hovered_selected_color", &"ItemList", TEXT)
	theme.set_color(&"guide_color", &"ItemList", Color.TRANSPARENT)
	theme.set_constant(&"v_separation", &"ItemList", 14)
	theme.set_constant(&"icon_margin", &"ItemList", 10)

	theme.set_stylebox(&"normal", &"LineEdit", panel_box(Color("#0e1721"), 6, 8))
	theme.set_stylebox(&"focus", &"LineEdit", focus_box(6))
	var bar := control_box(MINT.darkened(0.45))
	var track := control_box(Color("#0e1721"))
	for box: StyleBoxFlat in [bar, track]:
		box.content_margin_top = 2
		box.content_margin_bottom = 2
	theme.set_stylebox(&"fill", &"ProgressBar", bar)
	theme.set_stylebox(&"background", &"ProgressBar", track)
	theme.set_stylebox(&"panel", &"PopupMenu", panel_box(CARD, 8, 6))
	theme.set_stylebox(&"hover", &"PopupMenu", control_box(Color("#29404f")))
	theme.set_constant(&"v_separation", &"PopupMenu", 8)
	theme.set_stylebox(&"panel", &"AcceptDialog", panel_box(CARD, 0, 18))
	theme.set_constant(&"buttons_separation", &"AcceptDialog", 10)
	var border := panel_box(CARD, 10, 0)
	border.expand_margin_top = 34
	for side in [SIDE_LEFT, SIDE_RIGHT, SIDE_BOTTOM]:
		border.set_expand_margin(side, 2)
	theme.set_stylebox(&"embedded_border", &"Window", border)
	theme.set_stylebox(&"embedded_unfocused_border", &"Window", border)
	return theme


static func control_box(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(6)
	box.content_margin_left = 12
	box.content_margin_right = 12
	box.content_margin_top = 8
	box.content_margin_bottom = 8
	return box


static func panel_box(color: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.border_color = LINE
	box.set_border_width_all(1)
	box.set_corner_radius_all(radius)
	box.set_content_margin_all(margin)
	return box


static func focus_box(radius: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.draw_center = false
	box.border_color = MINT
	box.set_border_width_all(2)
	box.set_corner_radius_all(radius)
	return box


static func switch_icon(on: bool) -> Texture2D:
	return DPITexture.create_from_string('<svg xmlns="http://www.w3.org/2000/svg" width="40" height="22"><rect width="40" height="22" rx="11" fill="#%s"/><circle cx="%d" cy="11" r="8" fill="#%s"/></svg>'
		% [(MINT if on else Color("#33475a")).to_html(false), 29 if on else 11, (ON_MINT if on else TEXT).to_html(false)])
