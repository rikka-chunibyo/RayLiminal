extends RefCounted
## Line icons for the main window and the glasses, drawn on a grid of 24 and sharp at every size.

const SHAPES := {
	"monitor": '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>',
	"screen_add": '<path d="M21 10V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h7M8 20h5M18 13.5v7M14.5 17h7"/>',
	"apps": '<rect x="4" y="4" width="6.5" height="6.5" rx="1.5"/><rect x="13.5" y="4" width="6.5" height="6.5" rx="1.5"/><rect x="4" y="13.5" width="6.5" height="6.5" rx="1.5"/><rect x="13.5" y="13.5" width="6.5" height="6.5" rx="1.5"/>',
	"pointer": '<path d="M5 4l6.2 16 2.5-6.300L20 11z"/>',
	"move": '<path d="M12 3v18M3 12h18M9.5 5.500L12 3l2.5 2.500M9.5 18.500L12 21l2.5-2.500M5.5 9.500L3 12l2.5 2.500M18.5 9.500L21 12l-2.5 2.5"/>',
	"recenter": '<circle cx="12" cy="12" r="6.5"/><circle cx="12" cy="12" r="1"/><path d="M12 2v3.500M12 18.500V22M2 12h3.500M18.5 12H22"/>',
	"tools": '<path d="M4 7h8M17 7h3M4 17h3M12 17h8"/><circle cx="14.5" cy="7" r="2.5"/><circle cx="9.5" cy="17" r="2.5"/>',
	"close": '<path d="M6 6l12 12M18 6L6 18"/>',
	"maximize": '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
	"eye": '<path d="M2 12s3.5-6.5 10-6.500S22 12 22 12s-3.5 6.5-10 6.500S2 12 2 12z"/><circle cx="12" cy="12" r="2.8"/>',
	"eye_off": '<path d="M9.5 5.800A10.500 10.5 0 0 1 12 5.500c6.5 0 10 6.5 10 6.500a17 17 0 0 1-3 3.800M6 7.700A16 16 0 0 0 2 12s3.5 6.5 10 6.500a10 10 0 0 0 4.500-1M4 4l16 16"/>',
	"clock": '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.500V12l3.5 2"/>',
	"battery": '<rect x="2" y="7" width="17" height="10" rx="2"/><path d="M22 11v2"/>',
	"open": '<circle cx="12" cy="12" r="7.5"/>',
	"portrait": '<rect x="7" y="3" width="10" height="18" rx="2"/><path d="M11 18h2"/>',
	"landscape": '<rect x="3" y="7" width="18" height="10" rx="2"/><path d="M18 11v2"/>',
	"keyboard": '<rect x="2" y="6" width="20" height="12" rx="2"/><path d="M6 10h.01M10 10h.01M14 10h.01M18 10h.01M8 14h8"/>',
	"resolution": '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 12V9h3M17 12v3h-3"/>',
	"refresh": '<path d="M20 4.500v5h-5M4 19.500v-5h5M19.5 9.500A8 8 0 0 0 5.5 7.500M4.5 14.500a8 8 0 0 0 14 2"/>',
	"switch": '<path d="M4 8h15l-3.5-3.500M20 16H5l3.5 3.5"/>',
	"layers": '<path d="M12 3l9 5-9 5-9-5zM3 12.500l9 5 9-5M3 17l9 5 9-5"/>',
	"folder": '<path d="M3 7a2 2 0 0 1 2-2h4l2 2.500h8a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
	"spread": '<path d="M12 4v16M8.5 12H2.500M5 9.500L2.5 12 5 14.500M15.5 12h6M19 9.500l2.5 2.5-2.5 2.5"/>',
	"narrow": '<path d="M12 4v16M2.5 12h6M6 9.500L8.5 12 6 14.500M21.5 12h-6M18 9.500L15.5 12l2.5 2.5"/>',
	"reset": '<path d="M4 4.500v5h5M4.6 9.500a8 8 0 1 1-.6 4"/>',
	"gauge": '<path d="M5 18.500a9 9 0 1 1 14 0M12 13.500l4-4.5"/>',
	"stop": '<rect x="6" y="6" width="12" height="12" rx="2"/>',
	"play": '<path d="M8 5l11 7-11 7z"/>',
	"wrench": '<path d="M16 4a5 5 0 0 0-5.3 7L4 17.7 6.3 20l6.7-6.700A5 5 0 0 0 20 8l-3 3-3-1-1-3z"/>',
	"pin": '<path d="M9 4h6M10 4v6l-3 4h10l-3-4V4M12 14v6"/>',
	"download": '<path d="M12 4v11M7.5 11l4.5 4.5 4.5-4.500M5 20h14"/>',
	"check": '<path d="M5 12.500l4.5 4.500L19 7.5"/>',
	"warning": '<path d="M12 4l9.5 16h-19zM12 10v4.500M12 17.200h.01"/>',
	"glasses": '<path d="M2.5 8.500h19M4 8.500V13a3 3 0 0 0 3 3h1.200a3 3 0 0 0 3-3V8.500M12.8 8.500V13a3 3 0 0 0 3 3H17a3 3 0 0 0 3-3V8.5"/>',
	"headset": '<path d="M4 7h16a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2h-3.500l-2.5-3h-4l-2.5 3H4a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2z"/>',
	"globe": '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c3.5 3.5 3.5 14.5 0 18M12 3c-3.5 3.5-3.5 14.5 0 18"/>',
	"logout": '<path d="M10 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h4M15.5 8l4 4-4 4M19 12H9"/>',
	"shield": '<path d="M12 3l8 3v5c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10V6z"/>',
	"trackpad": '<rect x="4" y="4" width="16" height="16" rx="2"/><path d="M4 15h16M12 15v5"/>',
}
const SVG := '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 24 24" fill="none" stroke="#ffffff" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round">%s</svg>'

static var _cache: Dictionary[String, Texture2D] = {}


## White, so that the theme or the drawing code can give it any color.
static func get_icon(name: String, size := 18) -> Texture2D:
	var key := "%s:%d" % [name, size]
	if not _cache.has(key):
		# Small icons need slightly thicker lines to stay readable in the glasses.
		_cache[key] = DPITexture.create_from_string(SVG % [size, size, "2.2" if size < 18 else "1.9", SHAPES[name]])
	return _cache[key]


static func draw(canvas: CanvasItem, name: String, center: Vector2, size: int, color: Color) -> void:
	canvas.draw_texture_rect(get_icon(name, size), Rect2(center - Vector2(size, size) / 2.0, Vector2(size, size)), false, color)
