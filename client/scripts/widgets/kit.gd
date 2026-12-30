extends RefCounted
## Общие цвета, шрифты, очистка чужого текста и примитивы рисования для виджетов экрана.
## Чистые функции: ничего не хранят о виджетах, узлов не создают, входные словари не меняют.

const BACK := Color(0.040, 0.058, 0.078)
const HEAD := Color(0.085, 0.118, 0.152)
const CARD := Color(0.062, 0.088, 0.116)
const CARD_ALT := Color(0.074, 0.104, 0.136)
const TRACK := Color(0.130, 0.170, 0.210)
const BORDER := Color(0.175, 0.228, 0.282)
const INK := Color(0.930, 0.950, 0.980)
const SOFT := Color(0.660, 0.730, 0.800)
const DIM := Color(0.500, 0.570, 0.650)
const CYAN := Color(0.360, 0.860, 0.940)
const AMBER := Color(1.000, 0.660, 0.300)
const GREEN := Color(0.350, 0.960, 0.660)
const RED := Color(1.000, 0.320, 0.300)
const GOLD := Color(1.000, 0.790, 0.300)
const TEAL := Color(0.580, 0.900, 0.860)
const SLATE := Color(0.720, 0.790, 0.920)
const LOST := Color(0.950, 0.440, 0.340)
const DENIED := Color(0.640, 0.720, 0.820)

const TIER_TILE := 0
const TIER_MEDIUM := 1
const TIER_LARGE := 2

const DASH := "—"
const UNITS := ["Б", "КиБ", "МиБ", "ГиБ", "ТиБ", "ПиБ", "ЭиБ"]

const STATES := {
	"failed": "Сбой",
	"restarting": "Перезапуск",
	"changing": "Переход",
	"running": "Работает",
	"completed": "Завершено",
	"stopped": "Остановлено",
	"unknown": "Нет данных",
}
const STATE_ORDER := ["failed", "restarting", "changing", "stopped", "unknown", "completed", "running"]
const STATE_TONE := {
	"running": GREEN,
	"failed": RED,
	"restarting": GOLD,
	"changing": Color(0.38, 0.82, 1.0),
	"completed": TEAL,
	"stopped": AMBER,
	"unknown": SLATE,
}
const FRESH_WORDS := {
	"fresh": "Актуально",
	"stale": "Устарело",
	"waiting": "Ожидание",
	"denied": "Доступ закрыт",
	"lost": "Связь потеряна",
	"unknown": "Нет данных",
}
const FRESH_SHORT := {
	"fresh": "Свежо",
	"stale": "Устарело",
	"waiting": "Ожидание",
	"denied": "Закрыто",
	"lost": "Нет связи",
	"unknown": "Нет данных",
}
const FRESH_TONE := {
	"fresh": CYAN,
	"stale": AMBER,
	"waiting": SLATE,
	"denied": DENIED,
	"lost": LOST,
	"unknown": SLATE,
}

static var _ui: Font
static var _mono: SystemFont
static var _dirty_re: RegEx
static var _clean_s := {}
static var _clean_t := {}
static var _measure_cache := {}
static var _metrics_cache := {}
static var _tz_bias_sec := 0
static var _tz_ready := false
static var _today_str := ""
static var _today_ms := -1000000
static var _time_cache := {}


static func _get_dirty_re() -> RegEx:
	if _dirty_re == null:
		_dirty_re = RegEx.new()
		_dirty_re.compile("[\\x00-\\x1f\\x7f-\\x9f\\x{200b}-\\x{200f}\\x{2028}-\\x{202e}\\x{2060}-\\x{206f}\\x{feff}]")
	return _dirty_re


static func ui_font() -> Font:
	if _ui == null:
		_ui = ThemeDB.fallback_font
	return _ui


static func mono_font() -> Font:
	if _mono == null:
		_mono = SystemFont.new()
		_mono.font_names = PackedStringArray(["Cascadia Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	return _mono


static func tier(area: Rect2) -> int:
	if area.size.x < 760.0 or area.size.y < 420.0:
		return TIER_TILE
	if area.size.x < 1560.0 or area.size.y < 860.0:
		return TIER_MEDIUM
	return TIER_LARGE


static func unit(area: Rect2, t: int) -> float:
	if t == TIER_TILE:
		return minf(area.size.x / 24.0, area.size.y / 13.5)
	return minf(area.size.x / 48.0, area.size.y / 26.6)


static func ctx(canvas: CanvasItem, area: Rect2) -> Dictionary:
	return {
		"canvas": canvas,
		"area": area,
		"said": PackedStringArray(),
		"audit_text": canvas.has_method(&"_audit_text"),
		"audit_shape": canvas.has_method(&"_audit_shape"),
		"audit_poly": canvas.has_method(&"_audit_polyline"),
	}


## Очищает чужую строку от ANSI-последовательностей, управляющих и невидимых знаков направления текста.
static func clean(value: Variant, keep_tab := false) -> String:
	if not value is String:
		return ""
	var src: String = value
	if src.is_empty():
		return ""
	var use_cache := src.length() <= 160
	var cache: Dictionary = _clean_t if keep_tab else _clean_s
	if use_cache:
		var hit: Variant = cache.get(src)
		if hit != null:
			return hit
	var res: String
	if _get_dirty_re().search(src) == null:
		res = src if keep_tab else src.strip_edges()
	else:
		var out := ""
		var i := 0
		var n := src.length()
		while i < n:
			var code: int = src.unicode_at(i)
			if code == 0x1b:
				i += 1
				if i < n:
					var nxt: int = src.unicode_at(i)
					if nxt == 0x5b:
						i += 1
						while i < n:
							var c: int = src.unicode_at(i)
							i += 1
							if c >= 0x40 and c <= 0x7e:
								break
					elif nxt == 0x5d:
						i += 1
						while i < n:
							var c: int = src.unicode_at(i)
							i += 1
							if c == 0x07:
								break
							if c == 0x1b and i < n and src.unicode_at(i) == 0x5c:
								i += 1
								break
					else:
						i += 1
				continue
			if keep_tab and code == 9:
				out += "  "
				i += 1
				continue
			if code < 32 or (code >= 0x7f and code < 0xa0) or (code >= 0x200b and code <= 0x200f) or (code >= 0x2028 and code <= 0x202e) or (code >= 0x2060 and code <= 0x206f) or code == 0xfeff:
				if not keep_tab and (code == 9 or code == 10 or code == 13):
					out += " "
				i += 1
				continue
			out += src[i]
			i += 1
		res = out if keep_tab else out.strip_edges()
	if use_cache:
		if cache.size() >= 1024:
			cache.clear()
		cache[src] = res
	return res


static func num(value: Variant) -> float:
	if value is int or value is float:
		var f := float(value)
		if is_finite(f):
			return f
	return NAN


static func nonneg(value: Variant) -> float:
	var f := num(value)
	return f if not is_nan(f) and f >= 0.0 else NAN


static func freshness_of(widget: Dictionary) -> String:
	var f := clean(widget.get("freshness", ""))
	return f if FRESH_WORDS.has(f) else "unknown"


static func state_of(value: Variant) -> String:
	var s := clean(value)
	return s if STATES.has(s) else "unknown"


static func muted(color: Color, fresh: String) -> Color:
	if fresh == "fresh":
		return color
	if fresh == "stale":
		return color.lerp(SOFT, 0.34).darkened(0.08)
	if fresh == "lost":
		return color.lerp(DIM, 0.45).darkened(0.24)
	return color.darkened(0.24)


static func ink_for(fresh: String) -> Color:
	if fresh == "fresh":
		return INK
	if fresh == "stale":
		return INK.darkened(0.12)
	return SOFT.darkened(0.10)


static func fmt_number(value: float) -> String:
	if value < 100.0 and absf(value - roundf(value)) > 0.04:
		return ("%.1f" % value).replace(".", ",")
	return "%d" % roundi(value)


static func fmt_bytes(value: Variant) -> String:
	var f := nonneg(value)
	if is_nan(f):
		return DASH
	if f < 1024.0:
		return "%d %s" % [int(roundf(f)), UNITS[0]]
	var idx := 0
	var scaled := f
	while scaled >= 1024.0 and idx < UNITS.size() - 1:
		scaled /= 1024.0
		idx += 1
	return "%s %s" % [fmt_number(scaled), UNITS[idx]]


static func fmt_pct(value: Variant) -> String:
	var f := nonneg(value)
	if is_nan(f):
		return DASH
	return "%s %%" % fmt_number(f)


static func fmt_time(seconds: Variant, short_only := false) -> String:
	var f := num(seconds)
	if is_nan(f) or f <= 0.0 or f > 253402300799.0:
		return ""
	if not _tz_ready:
		_tz_bias_sec = int(Time.get_time_zone_from_system().bias) * 60
		_tz_ready = true
	var now_ms := Time.get_ticks_msec()
	if now_ms - _today_ms >= 30000:
		_today_str = Time.get_date_string_from_unix_time(int(Time.get_unix_time_from_system()) + _tz_bias_sec)
		_today_ms = now_ms
		_time_cache.clear()
	var sec_i := int(f)
	var tkey := (sec_i << 1) | (1 if short_only else 0)
	var hit: Variant = _time_cache.get(tkey)
	if hit != null:
		return hit
	var text := Time.get_datetime_string_from_unix_time(sec_i + _tz_bias_sec, true)
	if text.length() < 16:
		return ""
	var hm := text.substr(11, 5)
	var res := hm if (short_only or text.begins_with(_today_str)) else "%s.%s %s" % [text.substr(8, 2), text.substr(5, 2), hm]
	if _time_cache.size() >= 256:
		_time_cache.clear()
	_time_cache[tkey] = res
	return res


static func stamp_of(widget: Dictionary, extra: Dictionary, short_only := false) -> String:
	var s := fmt_time(widget.get("measured_at"), short_only)
	if s.is_empty():
		s = fmt_time(extra.get("measured_at"), short_only)
	return s


static func _font_metrics(font: Font, px: int) -> Vector2:
	var key := (font.get_instance_id() << 12) ^ px
	var hit: Variant = _metrics_cache.get(key)
	if hit != null:
		return hit
	var m := Vector2(font.get_ascent(px), font.get_descent(px))
	if _metrics_cache.size() >= 512:
		_metrics_cache.clear()
	_metrics_cache[key] = m
	return m


static func measure(font: Font, text: String, px: int) -> float:
	if text.is_empty():
		return 0.0
	var bkey := (font.get_instance_id() << 12) ^ px
	var bucket: Variant = _measure_cache.get(bkey)
	if bucket != null:
		var hit: Variant = (bucket as Dictionary).get(text)
		if hit != null:
			return hit
	else:
		if _measure_cache.size() >= 128:
			_measure_cache.clear()
		bucket = {}
		_measure_cache[bkey] = bucket
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
	if text.length() <= 160:
		var d: Dictionary = bucket
		if d.size() >= 512:
			d.clear()
		d[text] = w
	return w


static func fit_end(font: Font, text: String, px: int, room: float) -> String:
	if text.is_empty() or room <= 0.0:
		return ""
	if measure(font, text, px) <= room:
		return text
	var ell := "…"
	if measure(font, ell, px) > room:
		return ""
	var lo := 0
	var hi := text.length()
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		var cand := text.left(mid) + ell
		if measure(font, cand, px) <= room:
			lo = mid
		else:
			hi = mid - 1
	return text.left(lo) + ell if lo > 0 else ell


static func fit_middle(font: Font, text: String, px: int, room: float) -> String:
	if text.is_empty() or room <= 0.0:
		return ""
	if measure(font, text, px) <= room:
		return text
	var ell := "…"
	if measure(font, ell, px) > room:
		return ""
	var lo := 0
	var hi := text.length() - 1
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		var left_n := ceili(mid * 0.5)
		var right_n := mid - left_n
		var cand := text.left(left_n) + ell + (text.right(right_n) if right_n > 0 else "")
		if measure(font, cand, px) <= room:
			lo = mid
		else:
			hi = mid - 1
	if lo <= 0:
		return ell
	var l := ceili(lo * 0.5)
	var r := lo - l
	return text.left(l) + ell + (text.right(r) if r > 0 else "")


## Рисует строку строго внутри box (внутри area), сжимая и обрезая при необходимости, и записывает текст в said.
static func say(c: Dictionary, raw: String, box: Rect2, px: float, color: Color, align := HORIZONTAL_ALIGNMENT_LEFT, trim := "end", use_mono := false, min_scale := 0.62) -> float:
	if raw.is_empty() or box.size.x < 2.0 or box.size.y < 6.0:
		return 0.0
	var font := mono_font() if use_mono else ui_font()
	var px_i := maxi(int(roundf(px)), 6)
	var max_h := box.size.y
	var met := _font_metrics(font, px_i)
	var cur_h := met.x + met.y
	if cur_h > max_h and px_i > 6:
		px_i = clampi(int(floorf(float(px_i) * max_h / maxf(cur_h, 1.0))), 6, px_i)
		met = _font_metrics(font, px_i)
		while px_i > 6 and (met.x + met.y) > max_h:
			px_i -= 1
			met = _font_metrics(font, px_i)
	var text := raw
	var wide := measure(font, text, px_i)
	if wide > box.size.x:
		var floor_px := maxi(int(roundf(float(px_i) * min_scale)), 6)
		var scaled := int(floorf(float(px_i) * 0.98 * box.size.x / maxf(wide, 1.0)))
		px_i = clampi(scaled, floor_px, px_i)
		met = _font_metrics(font, px_i)
		while px_i > 6 and (met.x + met.y) > max_h:
			px_i -= 1
			met = _font_metrics(font, px_i)
		wide = measure(font, text, px_i)
		if wide > box.size.x:
			text = fit_middle(font, text, px_i, box.size.x) if trim == "middle" else fit_end(font, text, px_i, box.size.x)
			wide = measure(font, text, px_i)
	if text.is_empty():
		return 0.0
	var ascent := met.x
	var tall := met.x + met.y
	if tall > box.size.y + 0.5:
		return 0.0
	var x := box.position.x
	if align == HORIZONTAL_ALIGNMENT_CENTER:
		x += (box.size.x - wide) * 0.5
	elif align == HORIZONTAL_ALIGNMENT_RIGHT:
		x += box.size.x - wide
	x = clampf(x, box.position.x, maxf(box.position.x, box.position.x + box.size.x - wide))
	var top := box.position.y + (box.size.y - tall) * 0.5
	var canvas: CanvasItem = c.canvas
	canvas.draw_string(font, Vector2(x, top + ascent), text, HORIZONTAL_ALIGNMENT_LEFT, -1, px_i, color)
	c.said.append(text)
	if c.audit_text:
		canvas.call(&"_audit_text", Rect2(x, top, wide, tall), text, px_i)
	return wide


static func rect(c: Dictionary, r: Rect2, color: Color, filled := true, width := -1.0) -> void:
	if r.size.x <= 0.0 or r.size.y <= 0.0:
		return
	var canvas: CanvasItem = c.canvas
	if not filled and width > 0.0:
		var half := width * 0.5
		var inner := Rect2(r.position + Vector2(half, half), r.size - Vector2(width, width))
		if inner.size.x <= 0.0 or inner.size.y <= 0.0:
			return
		canvas.draw_rect(inner, color, false, width)
	else:
		canvas.draw_rect(r, color, filled, width)
	if c.audit_shape:
		canvas.call(&"_audit_shape", r)


static func line(c: Dictionary, a: Vector2, b: Vector2, color: Color, width := 1.0) -> void:
	var canvas: CanvasItem = c.canvas
	canvas.draw_line(a, b, color, width, a.x != b.x and a.y != b.y)
	if c.audit_shape:
		var p0 := Vector2(minf(a.x, b.x), minf(a.y, b.y))
		var p1 := Vector2(maxf(a.x, b.x), maxf(a.y, b.y))
		canvas.call(&"_audit_shape", Rect2(p0, p1 - p0))


static func circle(c: Dictionary, center: Vector2, radius: float, color: Color, filled := true, width := -1.0) -> void:
	if radius <= 0.0:
		return
	var canvas: CanvasItem = c.canvas
	canvas.draw_circle(center, radius, color, filled, width, true)
	if c.audit_shape:
		var pad := 0.0 if filled else maxf(width, 1.0) * 0.5
		var rr := radius + pad
		canvas.call(&"_audit_shape", Rect2(center - Vector2(rr, rr), Vector2(rr * 2.0, rr * 2.0)))


static func arc(c: Dictionary, center: Vector2, radius: float, from_a: float, to_a: float, pts: int, color: Color, width := 2.0) -> void:
	if radius <= 0.0:
		return
	var canvas: CanvasItem = c.canvas
	canvas.draw_arc(center, radius, from_a, to_a, pts, color, width, true)
	if c.audit_shape:
		var rr := radius + width * 0.5
		canvas.call(&"_audit_shape", Rect2(center - Vector2(rr, rr), Vector2(rr * 2.0, rr * 2.0)))


static func polyline(c: Dictionary, pts: PackedVector2Array, color: Color, width := 2.0, tag := "") -> void:
	if pts.size() < 2:
		return
	var canvas: CanvasItem = c.canvas
	canvas.draw_polyline(pts, color, width, true)
	if c.audit_poly:
		canvas.call(&"_audit_polyline", pts, tag)
	if c.audit_shape:
		var lo := pts[0]
		var hi := pts[0]
		for p: Vector2 in pts:
			lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
			hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
		canvas.call(&"_audit_shape", Rect2(lo, hi - lo))


static func polygon(c: Dictionary, pts: PackedVector2Array, color: Color) -> void:
	if pts.size() < 3:
		return
	var lo := pts[0]
	var hi := pts[0]
	for p: Vector2 in pts:
		lo = Vector2(minf(lo.x, p.x), minf(lo.y, p.y))
		hi = Vector2(maxf(hi.x, p.x), maxf(hi.y, p.y))
	if hi.x - lo.x < 0.25 or hi.y - lo.y < 0.25:
		return
	var canvas: CanvasItem = c.canvas
	canvas.draw_colored_polygon(pts, color)
	if c.audit_shape:
		canvas.call(&"_audit_shape", Rect2(lo, hi - lo))


## Значок свежести: круг (fresh), заштрихованный круг (stale), пустая рамка (waiting/unknown), замок (denied), перечёркнутый круг (lost).
static func fresh_icon(c: Dictionary, center: Vector2, r: float, fresh: String, tone: Color) -> void:
	var stroke := maxf(r * 0.24, 1.5)
	if fresh == "fresh":
		circle(c, center, r * 0.88, tone, true)
	elif fresh == "stale":
		circle(c, center, r * 0.84, tone, false, stroke)
		for k: float in [-0.45, 0.0, 0.45]:
			var d := r * 0.50
			line(c, center + Vector2(k - 0.52, k + 0.52) * d, center + Vector2(k + 0.52, k - 0.52) * d, tone, maxf(r * 0.18, 1.2))
	elif fresh == "denied":
		var bw := r * 1.48
		var bh := r * 1.12
		var top_y := center.y - r * 0.12
		arc(c, Vector2(center.x, top_y), r * 0.48, PI, TAU, 16, tone, stroke)
		rect(c, Rect2(center.x - bw * 0.5, top_y, bw, bh), tone, false, stroke)
		circle(c, Vector2(center.x, top_y + bh * 0.5), maxf(r * 0.18, 1.5), tone, true)
	elif fresh == "lost":
		circle(c, center, r * 0.84, tone, false, stroke)
		line(c, center + Vector2(-0.62, 0.62) * r, center + Vector2(0.62, -0.62) * r, tone, stroke * 1.05)
	else:
		var side := r * 1.62
		rect(c, Rect2(center - Vector2(side, side) * 0.5, Vector2(side, side)), tone, false, stroke)
		if fresh == "waiting":
			circle(c, center, maxf(r * 0.22, 1.5), tone, true)


## Значок состояния ресурса (согласован с живыми стойками): круг, крест, ромб, квадрат, галочка, рамка.
static func state_icon(c: Dictionary, center: Vector2, r: float, state: String, tone: Color) -> void:
	var stroke := maxf(r * 0.26, 1.8)
	if state == "running":
		circle(c, center, r * 0.88, tone, true)
	elif state == "failed":
		circle(c, center, r * 0.90, tone, false, stroke)
		var d := r * 0.48
		line(c, center + Vector2(-d, -d), center + Vector2(d, d), tone, stroke * 1.1)
		line(c, center + Vector2(d, -d), center + Vector2(-d, d), tone, stroke * 1.1)
	elif state == "restarting":
		var pts := PackedVector2Array([
			center + Vector2(0.0, -r * 0.92),
			center + Vector2(r * 0.92, 0.0),
			center + Vector2(0.0, r * 0.92),
			center + Vector2(-r * 0.92, 0.0),
		])
		polygon(c, pts, tone)
		circle(c, center, r * 0.28, BACK, true)
	elif state == "changing":
		var pts := PackedVector2Array([
			center + Vector2(0.0, -r * 0.88),
			center + Vector2(r * 0.88, 0.0),
			center + Vector2(0.0, r * 0.88),
			center + Vector2(-r * 0.88, 0.0),
			center + Vector2(0.0, -r * 0.88),
		])
		polyline(c, pts, tone, stroke)
	elif state == "completed":
		circle(c, center, r * 0.88, tone, false, stroke)
		var check := PackedVector2Array([
			center + Vector2(-0.42, 0.04) * r,
			center + Vector2(-0.08, 0.36) * r,
			center + Vector2(0.44, -0.32) * r,
		])
		polyline(c, check, tone, stroke)
	elif state == "stopped":
		var s := r * 1.56
		rect(c, Rect2(center - Vector2(s, s) * 0.5, Vector2(s, s)), tone, true)
	else:
		var s := r * 1.62
		rect(c, Rect2(center - Vector2(s, s) * 0.5, Vector2(s, s)), tone, false, stroke)


## Треугольник предупреждения с восклицательным знаком.
static func warn_icon(c: Dictionary, center: Vector2, r: float, tone: Color) -> void:
	var stroke := maxf(r * 0.22, 1.5)
	var pts := PackedVector2Array([
		center + Vector2(0.0, -r * 0.90),
		center + Vector2(r * 0.90, r * 0.78),
		center + Vector2(-r * 0.90, r * 0.78),
		center + Vector2(0.0, -r * 0.90),
	])
	polyline(c, pts, tone, stroke)
	line(c, center + Vector2(0.0, -r * 0.32), center + Vector2(0.0, r * 0.22), tone, stroke)
	circle(c, center + Vector2(0.0, r * 0.50), maxf(r * 0.12, 1.2), tone, true)


## Рисует фон, акцентную полосу и шапку. Возвращает свободную область содержимого.
static func frame(c: Dictionary, title: String, view_tag: String, fresh: String, accent: Color, stamp: String, t: int, trim_title := "middle") -> Rect2:
	var area: Rect2 = c.area
	var u := unit(area, t)
	var head_h := clampf(u * (2.30 if t == TIER_TILE else 2.35), 34.0, area.size.y * 0.28)
	var pad := u * (0.72 if t == TIER_TILE else 0.90)
	var bar_h := maxf(u * 0.12, 3.0)
	rect(c, area, BACK)
	rect(c, Rect2(area.position.x, area.position.y, area.size.x, head_h), HEAD)
	rect(c, Rect2(area.position.x, area.position.y, area.size.x, bar_h), accent)
	line(c, Vector2(area.position.x, area.position.y + head_h), Vector2(area.position.x + area.size.x, area.position.y + head_h), BORDER, maxf(u * 0.04, 1.0))

	var fresh_tone: Color = FRESH_TONE.get(fresh, SLATE)
	var badge_text: String = FRESH_SHORT.get(fresh, "Нет данных") if t == TIER_TILE else FRESH_WORDS.get(fresh, "Нет данных")
	if (fresh == "stale" or fresh == "lost") and not stamp.is_empty():
		badge_text += " · " + stamp
	elif fresh == "fresh" and t == TIER_TILE:
		badge_text = ""

	var badge_px := u * (0.78 if t == TIER_TILE else 0.72)
	var icon_r := u * (0.34 if t == TIER_TILE else 0.30)
	var right_limit := area.position.x + area.size.x - pad
	var left_edge := area.position.x + pad
	var mid_y := area.position.y + bar_h + (head_h - bar_h) * 0.5

	var badge_w := 0.0
	if not badge_text.is_empty():
		var max_badge_w := area.size.x * (0.48 if t == TIER_TILE else 0.42)
		var text_box_w := minf(measure(ui_font(), badge_text, maxi(int(badge_px), 6)) + 4.0, max_badge_w - icon_r * 2.8)
		var text_box := Rect2(right_limit - text_box_w, area.position.y + bar_h + 2.0, text_box_w, head_h - bar_h - 4.0)
		var drawn_w := say(c, badge_text, text_box, badge_px, fresh_tone, HORIZONTAL_ALIGNMENT_RIGHT, "end")
		var ic_x := right_limit - drawn_w - icon_r * 1.65
		fresh_icon(c, Vector2(ic_x, mid_y), icon_r, fresh, fresh_tone)
		badge_w = drawn_w + icon_r * 3.1
	else:
		var ic_x := right_limit - icon_r
		fresh_icon(c, Vector2(ic_x, mid_y), icon_r, fresh, fresh_tone)
		badge_w = icon_r * 2.6

	var title_x := left_edge
	if t != TIER_TILE and not view_tag.is_empty():
		var tag_px := u * 0.58
		var tag_w := measure(ui_font(), view_tag, maxi(int(tag_px), 6)) + u * 0.70
		var pill_h := head_h * 0.54
		var pill := Rect2(left_edge, mid_y - pill_h * 0.5, minf(tag_w, area.size.x * 0.22), pill_h)
		rect(c, pill, TRACK)
		rect(c, pill, BORDER, false, 1.0)
		say(c, view_tag, Rect2(pill.position.x + 4.0, pill.position.y + 1.0, pill.size.x - 8.0, pill.size.y - 2.0), tag_px, SOFT, HORIZONTAL_ALIGNMENT_CENTER, "end")
		title_x = pill.position.x + pill.size.x + u * 0.55

	var title_w := maxf(right_limit - badge_w - title_x - u * 0.45, 0.0)
	var title_box := Rect2(title_x, area.position.y + bar_h + 2.0, title_w, head_h - bar_h - 4.0)
	var title_px := u * (1.02 if t == TIER_TILE else 1.08)
	say(c, title, title_box, title_px, ink_for(fresh), HORIZONTAL_ALIGNMENT_LEFT, trim_title)

	return Rect2(area.position.x + pad, area.position.y + head_h + pad * 0.72, area.size.x - pad * 2.0, maxf(area.size.y - head_h - pad * 1.44, 0.0))


## Размытая заглушка для denied: ни одного байта или имени источника.
static func draw_denied(c: Dictionary, body: Rect2, t: int) -> void:
	var u := unit(c.area, t)
	var rows := 3 if t == TIER_TILE else 6
	var row_h := body.size.y / float(rows + 1)
	var fractions := [0.68, 0.86, 0.54, 0.78, 0.62, 0.72]
	for i in rows:
		var y := body.position.y + row_h * (0.45 + float(i))
		var bar_h := row_h * 0.44
		var bar_w := body.size.x * float(fractions[i % fractions.size()])
		rect(c, Rect2(body.position.x, y, bar_w, bar_h), Color(0.11, 0.15, 0.20, 0.55))
		rect(c, Rect2(body.position.x + bar_w * 0.04, y + bar_h * 0.22, bar_w * 0.86, bar_h * 0.56), Color(0.15, 0.20, 0.26, 0.35))

	var box_w := minf(body.size.x * (0.86 if t == TIER_TILE else 0.56), u * 22.0)
	var box_h := minf(body.size.y * (0.72 if t == TIER_TILE else 0.50), u * 10.5)
	var card := Rect2(body.position.x + (body.size.x - box_w) * 0.5, body.position.y + (body.size.y - box_h) * 0.5, box_w, box_h)
	rect(c, card, Color(0.055, 0.078, 0.105, 0.94))
	rect(c, card, BORDER, false, maxf(u * 0.07, 1.5))

	var ic_r := minf(u * (1.25 if t == TIER_TILE else 1.55), card.size.y * 0.20)
	var ic_c := Vector2(card.position.x + card.size.x * 0.5, card.position.y + card.size.y * (0.36 if t == TIER_TILE else 0.32))
	fresh_icon(c, ic_c, ic_r, "denied", DENIED)

	var head_y := ic_c.y + ic_r * 1.35
	var head_h := minf(u * (1.65 if t == TIER_TILE else 1.80), card.position.y + card.size.y - head_y - 4.0)
	say(c, "Закрыто" if t == TIER_TILE else "Доступ закрыт", Rect2(card.position.x + u * 0.6, head_y, card.size.x - u * 1.2, head_h), u * (1.35 if t == TIER_TILE else 1.45), INK, HORIZONTAL_ALIGNMENT_CENTER, "end")

	if t != TIER_TILE:
		var sub_y := head_y + head_h + u * 0.18
		var sub_h := card.position.y + card.size.y - sub_y - u * 0.45
		if sub_h > u * 0.8:
			say(c, "Содержимое скрыто: нет прав на просмотр", Rect2(card.position.x + u * 0.8, sub_y, card.size.x - u * 1.6, sub_h), u * 0.85, SOFT, HORIZONTAL_ALIGNMENT_CENTER, "end")


## Карточка-заглушка для ожидания, потери связи или недоступного источника без данных.
static func draw_notice(c: Dictionary, body: Rect2, t: int, icon_kind: String, headline: String, subtitle: String, tone: Color) -> void:
	var u := unit(c.area, t)
	rect(c, body, CARD)
	rect(c, body, BORDER, false, maxf(u * 0.05, 1.0))
	var cx := body.position.x + body.size.x * 0.5
	var ic_r := minf(u * (1.20 if t == TIER_TILE else 1.60), body.size.y * 0.16)
	var ic_y := body.position.y + body.size.y * (0.28 if t == TIER_TILE else 0.30)
	if icon_kind == "warn":
		warn_icon(c, Vector2(cx, ic_y), ic_r, tone)
	else:
		fresh_icon(c, Vector2(cx, ic_y), ic_r, icon_kind, tone)
	var h_y := ic_y + ic_r * 1.45
	var h_h := minf(u * (1.90 if t == TIER_TILE else 2.20), body.size.y * 0.28)
	say(c, headline, Rect2(body.position.x + u * 0.8, h_y, body.size.x - u * 1.6, h_h), u * (1.40 if t == TIER_TILE else 1.65), tone, HORIZONTAL_ALIGNMENT_CENTER, "end")
	var sub_y := h_y + h_h + u * 0.25
	var sub_h := body.position.y + body.size.y - sub_y - u * 0.5
	if not subtitle.is_empty() and sub_h >= u * 0.8:
		say(c, subtitle, Rect2(body.position.x + u * 0.8, sub_y, body.size.x - u * 1.6, minf(sub_h, u * 1.6)), u * (1.05 if t == TIER_TILE else 1.12), SOFT, HORIZONTAL_ALIGNMENT_CENTER, "end")
