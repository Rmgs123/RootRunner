extends RefCounted
## Чёткие надписи в мире и длинные имена на них.
## Длинные имена и адреса на табличках: сначала мельче, затем с пропуском в середине.
## У адреса важны оба конца — пользователь и порт.

const SMALLEST := 0.55

static var _font: Font


## Буквы хранятся полем расстояний: край чёткий и вплотную, и издали, а вдали буквы не рвутся на куски.
static func font() -> Font:
	if _font == null:
		_font = ThemeDB.fallback_font.duplicate()
		if _font is FontFile:
			_font.multichannel_signed_distance_field = true
			_font.msdf_size = 48
			_font.msdf_pixel_range = 12
	return _font


static func sharp(label: Label3D) -> void:
	label.font = font()
	label.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR


## Одна строка в пределах ширины в метрах.
static func line(label: Label3D, text: String, width: float, smallest := SMALLEST) -> void:
	var room := width / label.pixel_size
	var size := int(label.get_meta("size", label.font_size))
	label.set_meta("size", size)
	var least := int(size * smallest)
	var need := measure(text, size)
	label.font_size = clampi(int(size * room / maxf(need, 1.0)), least, size)
	label.text = middle(text, label.font_size, room)


static func measure(text: String, size: int) -> float:
	return font().get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


static func middle(text: String, size: int, room: float) -> String:
	var keep := text.length()
	var out := text
	while keep > 4 and measure(out, size) > room:
		keep -= 1
		out = text.left(ceili(keep * 0.5)) + "…" + text.right(keep / 2)
	return out
