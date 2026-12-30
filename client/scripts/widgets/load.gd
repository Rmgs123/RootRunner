extends RefCounted
## Виджет нагрузки CPU и памяти с короткой историей (view = "load").
## Отсутствующие значения рисуются прочерком, а null в истории разрывает линию графика.

const Kit := preload("res://scripts/widgets/kit.gd")

const CPU_WARN := 80.0
const CPU_CRIT := 95.0


static func paint(c: Dictionary, widget: Dictionary, extra: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var title := Kit.clean(widget.get("title", ""))
	if title.is_empty():
		title = "Нагрузка"

	if fresh == "denied":
		var body := Kit.frame(c, title, "Нагрузка", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return

	var cpu := Kit.nonneg(widget.get("cpu_pct"))
	var mem := Kit.nonneg(widget.get("memory"))
	var cpu_hist := _series(widget.get("cpu_history"))
	var mem_hist := _series(widget.get("memory_history"))
	var stamp := Kit.stamp_of(widget, extra, t == Kit.TIER_TILE)

	var accent := _accent(fresh, cpu)
	var body := Kit.frame(c, title, "Нагрузка", fresh, accent, stamp, t, "middle")

	var has_any := not is_nan(cpu) or not is_nan(mem) or _has_valid(cpu_hist) or _has_valid(mem_hist)
	if fresh == "waiting" and not has_any:
		if t == Kit.TIER_TILE:
			_tile(c, body, fresh, cpu, mem, cpu_hist, mem_hist)
		else:
			Kit.draw_notice(c, body, t, "waiting", "Ожидание замеров", "CPU: %s   ·   Память: %s" % [Kit.DASH, Kit.DASH], Kit.SLATE)
		return
	if fresh == "lost" and not has_any:
		Kit.draw_notice(c, body, t, "lost", "Нет связи" if t == Kit.TIER_TILE else "Связь потеряна", "CPU: %s   ·   Память: %s" % [Kit.DASH, Kit.DASH], Kit.LOST)
		return

	if t == Kit.TIER_TILE:
		_tile(c, body, fresh, cpu, mem, cpu_hist, mem_hist)
	else:
		_full(c, body, t, fresh, cpu, mem, cpu_hist, mem_hist)


static func _accent(fresh: String, cpu: float) -> Color:
	if fresh == "lost":
		return Kit.LOST
	if fresh == "stale":
		return Kit.AMBER
	if fresh == "waiting":
		return Kit.SLATE
	if not is_nan(cpu):
		if cpu >= CPU_CRIT:
			return Kit.RED
		if cpu >= CPU_WARN:
			return Kit.AMBER
	return Kit.CYAN


static func _series(raw: Variant) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	if not raw is Array:
		return out
	for item: Variant in raw:
		out.append(Kit.nonneg(item))
	return out


static func _has_valid(vals: PackedFloat64Array) -> bool:
	for v: float in vals:
		if not is_nan(v):
			return true
	return false


static func _peak(vals: PackedFloat64Array, cur: float) -> float:
	var hi := cur if not is_nan(cur) else NAN
	for v: float in vals:
		if not is_nan(v):
			hi = v if is_nan(hi) else maxf(hi, v)
	return hi


static func _cpu_tone(cpu: float, fresh: String) -> Color:
	var base := Kit.CYAN
	if not is_nan(cpu):
		if cpu >= CPU_CRIT:
			base = Kit.RED
		elif cpu >= CPU_WARN:
			base = Kit.AMBER
	return Kit.muted(base, fresh)


static func _tile(c: Dictionary, body: Rect2, fresh: String, cpu: float, mem: float, cpu_hist: PackedFloat64Array, mem_hist: PackedFloat64Array) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	var gap := u * 0.50
	var half_w := (body.size.x - gap) * 0.5
	var cpu_tone := _cpu_tone(cpu, fresh)
	var mem_tone := Kit.muted(Kit.GREEN, fresh)

	_tile_metric(c, Rect2(body.position.x, body.position.y, half_w, body.size.y), u, fresh, "CPU", Kit.fmt_pct(cpu), not is_nan(cpu), cpu_hist, cpu_tone, 100.0, "cpu")
	_tile_metric(c, Rect2(body.position.x + half_w + gap, body.position.y, half_w, body.size.y), u, fresh, "Память", Kit.fmt_bytes(mem), not is_nan(mem), mem_hist, mem_tone, 0.0, "mem")


static func _tile_metric(c: Dictionary, card: Rect2, u: float, fresh: String, label: String, value: String, valid: bool, hist: PackedFloat64Array, tone: Color, min_ceil: float, tag: String) -> void:
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	Kit.rect(c, Rect2(card.position.x, card.position.y, card.size.x, maxf(u * 0.16, 3.0)), tone)
	var pad := u * 0.55
	var ix := card.position.x + pad
	var iw := card.size.x - pad * 2.0
	var y := card.position.y + pad + u * 0.10
	Kit.say(c, label, Rect2(ix, y, iw, u * 1.15), u * 0.86, Kit.SOFT)
	y += u * 1.25
	Kit.say(c, value, Rect2(ix, y, iw, u * 2.40), u * 1.70, Kit.ink_for(fresh) if valid else Kit.DIM)
	y += u * 2.65
	var chart_h := card.position.y + card.size.y - y - pad
	if chart_h >= u * 1.4:
		var chart := Rect2(ix, y, iw, chart_h)
		Kit.rect(c, chart, Kit.BACK)
		if _has_valid(hist):
			_draw_chart(c, chart, hist, tone, min_ceil, false, false, u, tag)
		else:
			var empty_msg := "Ожидание" if fresh == "waiting" else Kit.DASH
			Kit.say(c, empty_msg, chart, u * 0.78, Kit.DIM, HORIZONTAL_ALIGNMENT_CENTER)


static func _full(c: Dictionary, body: Rect2, t: int, fresh: String, cpu: float, mem: float, cpu_hist: PackedFloat64Array, mem_hist: PackedFloat64Array) -> void:
	var u := Kit.unit(c.area, t)
	var gap := u * 0.90
	var band_h := (body.size.y - gap) * 0.5
	var cpu_tone := _cpu_tone(cpu, fresh)
	var mem_tone := Kit.muted(Kit.GREEN, fresh)

	var cpu_badge := ""
	if not is_nan(cpu) and cpu >= CPU_CRIT:
		cpu_badge = "Предельная"
	elif not is_nan(cpu) and cpu >= CPU_WARN:
		cpu_badge = "Высокая"

	_band(c, Rect2(body.position.x, body.position.y, body.size.x, band_h), u, fresh, "ПРОЦЕССОР (CPU)", Kit.fmt_pct(cpu), not is_nan(cpu), cpu_badge, _peak(cpu_hist, cpu), true, cpu_hist, cpu_tone, 100.0, "cpu")
	_band(c, Rect2(body.position.x, body.position.y + band_h + gap, body.size.x, band_h), u, fresh, "ПАМЯТЬ", Kit.fmt_bytes(mem), not is_nan(mem), "", _peak(mem_hist, mem), false, mem_hist, mem_tone, 0.0, "mem")


static func _band(c: Dictionary, card: Rect2, u: float, fresh: String, label: String, value: String, valid: bool, warn_text: String, peak: float, is_pct: bool, hist: PackedFloat64Array, tone: Color, min_ceil: float, tag: String) -> void:
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	Kit.rect(c, Rect2(card.position.x, card.position.y, maxf(u * 0.18, 4.0), card.size.y), tone)

	var pad := u * 0.90
	var left_w := card.size.x * 0.30
	var ix := card.position.x + pad + u * 0.12
	var iw := left_w - pad * 1.4
	var y := card.position.y + u * 0.75

	Kit.say(c, label, Rect2(ix, y, iw, u * 1.10), u * 0.74, Kit.SOFT)
	y += u * 1.35
	Kit.say(c, value, Rect2(ix, y, iw, u * 2.80), u * 2.25, Kit.ink_for(fresh) if valid else Kit.DIM)
	y += u * 3.05

	if not warn_text.is_empty():
		var ic_r := u * 0.32
		Kit.warn_icon(c, Vector2(ix + ic_r, y + u * 0.55), ic_r, tone)
		Kit.say(c, warn_text, Rect2(ix + ic_r * 3.0, y, iw - ic_r * 3.0, u * 1.10), u * 0.80, tone)
		y += u * 1.30

	var peak_y := card.position.y + card.size.y - u * 1.65
	if peak_y > y - 2.0:
		var peak_txt := "Пик: %s" % (Kit.fmt_pct(peak) if is_pct else Kit.fmt_bytes(peak))
		Kit.say(c, peak_txt, Rect2(ix, peak_y, iw, u * 1.05), u * 0.74, Kit.SOFT if not is_nan(peak) else Kit.DIM)

	# Правая часть: график истории
	var cx := card.position.x + left_w + u * 0.45
	var cw := card.position.x + card.size.x - cx - pad
	var cy := card.position.y + u * 0.75
	var ch := card.size.y - u * 1.50
	var chart := Rect2(cx, cy, cw, ch)
	Kit.rect(c, chart, Kit.BACK)
	Kit.rect(c, chart, Kit.TRACK, false, 1.0)
	if _has_valid(hist):
		_draw_chart(c, chart, hist, tone, min_ceil, true, is_pct, u, tag)
	else:
		var msg := "Ожидание замеров…" if fresh == "waiting" else "Нет точек истории"
		Kit.say(c, msg, chart, u * 0.90, Kit.DIM, HORIZONTAL_ALIGNMENT_CENTER)


static func _draw_chart(c: Dictionary, box: Rect2, vals: PackedFloat64Array, tone: Color, min_ceil: float, show_axes: bool, is_pct: bool, u: float, tag: String) -> void:
	var n := vals.size()
	if n == 0:
		return
	var hi := min_ceil
	for v: float in vals:
		if not is_nan(v):
			hi = maxf(hi, v)
	if hi <= 0.0:
		hi = 1.0
	else:
		hi = hi * 1.10 if min_ceil <= 0.0 or hi > min_ceil else min_ceil

	var axis_w := u * 3.60 if show_axes else 0.0
	var pad_x := u * 0.38 if show_axes else 5.0
	var pad_y := u * 0.42 if show_axes else 5.0
	var plot := Rect2(box.position.x + axis_w + pad_x, box.position.y + pad_y, maxf(box.size.x - axis_w - pad_x * 2.0, 6.0), maxf(box.size.y - pad_y * 2.0, 6.0))

	# Сетка и подписи шкалы Y
	var levels := [0.0, 0.5, 1.0] if show_axes else [0.5]
	for frac: float in levels:
		var gy := plot.position.y + plot.size.y * (1.0 - frac)
		Kit.line(c, Vector2(plot.position.x, gy), Vector2(plot.position.x + plot.size.x, gy), Kit.TRACK, 1.0)
		if show_axes:
			var tick_v := hi * frac
			var tick_txt := Kit.fmt_pct(tick_v) if is_pct else Kit.fmt_bytes(tick_v)
			var lh := u * 0.85
			var ly := clampf(gy - lh * 0.5, box.position.y + 2.0, box.position.y + box.size.y - lh - 2.0)
			Kit.say(c, tick_txt, Rect2(box.position.x + 4.0, ly, axis_w - 6.0, lh), u * 0.62, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)

	# Строим независимые непрерывные сегменты — любой null гарантированно разрывает линию!
	var step_x := plot.size.x / float(maxi(n - 1, 1))
	var bottom_y := plot.position.y + plot.size.y
	var seg := PackedVector2Array()
	var last_pt := Vector2(NAN, NAN)
	var line_w := maxf(u * 0.11, 2.2)
	var fill_tone := Color(tone.r, tone.g, tone.b, 0.18)

	for i in n:
		var v := vals[i]
		if is_nan(v):
			_flush_segment(c, seg, bottom_y, tone, fill_tone, line_w, tag)
			seg = PackedVector2Array()
			continue
		var px := plot.position.x + (plot.size.x * 0.5 if n == 1 else float(i) * step_x)
		var py := plot.position.y + plot.size.y * (1.0 - clampf(v / hi, 0.0, 1.0))
		var pt := Vector2(px, py)
		seg.append(pt)
		last_pt = pt
	_flush_segment(c, seg, bottom_y, tone, fill_tone, line_w, tag)

	if not is_nan(last_pt.x):
		Kit.circle(c, last_pt, maxf(line_w * 1.45, 3.5), tone, true)


static func _flush_segment(c: Dictionary, seg: PackedVector2Array, bottom_y: float, tone: Color, fill_tone: Color, line_w: float, tag: String) -> void:
	if seg.is_empty():
		return
	if seg.size() == 1:
		Kit.circle(c, seg[0], maxf(line_w * 1.35, 3.2), tone, true)
		return
	var poly := seg.duplicate()
	poly.append(Vector2(seg[seg.size() - 1].x, bottom_y))
	poly.append(Vector2(seg[0].x, bottom_y))
	Kit.polygon(c, poly, fill_tone)
	Kit.polyline(c, seg, tone, line_w, tag)
