extends RefCounted
## Виджет места в папке (view = "space").
## Два образа на выбор владельца:
## - "bars" (по умолчанию): две раздельные карточки с горизонтальными шкалами + список крупных подпапок;
## - "tank": вертикальная ёмкость со слоями подпапок и линией предела + отдельный круговой указатель остатка на диске.

const Kit := preload("res://scripts/widgets/kit.gd")

const STYLE_BARS := "bars"
const STYLE_TANK := "tank"
const LIMIT_WARN := 0.80
const DISK_LOW := 0.15
const DISK_CRIT := 0.05
const LAYER_TONES := [
	Color(0.24, 0.72, 0.84),
	Color(0.30, 0.58, 0.88),
	Color(0.38, 0.80, 0.66),
	Color(0.66, 0.56, 0.86),
	Color(0.84, 0.62, 0.36),
	Color(0.46, 0.68, 0.76),
]


static func paint(c: Dictionary, widget: Dictionary, extra: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var folder_status := Kit.clean(extra.get("status", ""))
	if fresh == "denied" or folder_status == "denied":
		var safe_title := Kit.clean(widget.get("title", ""))
		if safe_title.is_empty():
			safe_title = "Папка"
		var body := Kit.frame(c, safe_title, "Папка", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return

	var path := Kit.clean(extra.get("path", ""))
	var title := Kit.clean(widget.get("title", ""))
	if title.is_empty():
		title = path if not path.is_empty() else "Папка"
	var stamp := Kit.stamp_of(widget, extra, t == Kit.TIER_TILE)

	var used := Kit.nonneg(extra.get("used"))
	var partial: bool = extra.get("partial") is bool and extra.partial
	var limit := Kit.nonneg(extra.get("limit"))
	if is_nan(limit) or limit <= 0.0:
		limit = NAN
	var disk_raw: Variant = extra.get("disk")
	var disk: Dictionary = disk_raw if disk_raw is Dictionary else {}
	var disk_mount := Kit.clean(disk.get("mount", ""))
	var disk_total := Kit.nonneg(disk.get("total"))
	if is_nan(disk_total) or disk_total <= 0.0:
		disk_total = NAN
	var disk_free := Kit.nonneg(disk.get("free"))

	var limit_state := _limit_state(used, limit)
	var disk_state := _disk_state(disk_free, disk_total)
	var accent := _accent(fresh, folder_status, limit_state, disk_state)
	var body := Kit.frame(c, title, "Папка", fresh, accent, stamp, t, "middle")

	if fresh == "waiting" and is_nan(used) and is_nan(disk_free):
		Kit.draw_notice(c, body, t, "waiting", "Ожидание замера", Kit.DASH, Kit.SLATE)
		return
	if fresh == "lost" and is_nan(used) and is_nan(disk_free):
		Kit.draw_notice(c, body, t, "lost", "Нет связи" if t == Kit.TIER_TILE else "Связь потеряна", Kit.DASH, Kit.LOST)
		return
	if folder_status == "absent" and is_nan(used) and is_nan(disk_free):
		Kit.draw_notice(c, body, t, "warn", "Папка не найдена", Kit.DASH, Kit.AMBER)
		return
	if folder_status == "unavailable" and is_nan(used) and is_nan(disk_free):
		Kit.draw_notice(c, body, t, "warn", "Нет ответа", Kit.DASH, Kit.AMBER)
		return

	var info := {
		"fresh": fresh,
		"status": folder_status,
		"used": used,
		"partial": partial,
		"limit": limit,
		"limit_state": limit_state,
		"disk_mount": disk_mount,
		"disk_total": disk_total,
		"disk_free": disk_free,
		"disk_state": disk_state,
		"stamp": stamp if t != Kit.TIER_TILE else Kit.stamp_of(widget, extra, false),
		"top": _top_items(extra.get("top")),
	}
	var style := Kit.clean(widget.get("style", ""))
	if style.is_empty():
		style = Kit.clean(extra.get("style", ""))
	if style == STYLE_TANK:
		_paint_tank(c, body, t, info)
	else:
		_paint_bars(c, body, t, info)


static func _limit_state(used: float, limit: float) -> String:
	if is_nan(used) or is_nan(limit) or limit <= 0.0:
		return "none"
	var ratio := used / limit
	if ratio >= 1.0:
		return "over"
	if ratio >= LIMIT_WARN:
		return "warn"
	return "ok"


static func _disk_state(free_b: float, total_b: float) -> String:
	if is_nan(free_b) or is_nan(total_b) or total_b <= 0.0:
		return "unknown"
	var ratio := free_b / total_b
	if ratio <= DISK_CRIT:
		return "crit"
	if ratio <= DISK_LOW:
		return "low"
	return "ok"


static func _accent(fresh: String, status: String, limit_state: String, disk_state: String) -> Color:
	if fresh == "lost":
		return Kit.LOST
	if fresh == "waiting":
		return Kit.SLATE
	if fresh == "stale":
		return Kit.AMBER
	if status == "absent" or status == "unavailable":
		return Kit.AMBER
	if limit_state == "over" or disk_state == "crit":
		return Kit.RED
	if limit_state == "warn" or disk_state == "low":
		return Kit.AMBER
	return Kit.CYAN


static func _top_items(raw: Variant) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not raw is Array:
		return out
	for item: Variant in raw:
		if not item is Dictionary:
			continue
		var label := Kit.clean(item.get("name", ""))
		var b := Kit.nonneg(item.get("bytes"))
		if label.is_empty() and is_nan(b):
			continue
		out.append({"name": label if not label.is_empty() else Kit.DASH, "bytes": b})
		if out.size() >= 8:
			break
	return out


static func _used_text(info: Dictionary) -> String:
	if is_nan(info.used):
		return Kit.DASH
	var text := Kit.fmt_bytes(info.used)
	return ("не меньше " + text) if info.partial else text


static func _folder_tone(info: Dictionary) -> Color:
	var base := Kit.CYAN
	if info.limit_state == "over":
		base = Kit.RED
	elif info.limit_state == "warn":
		base = Kit.AMBER
	return Kit.muted(base, info.fresh)


static func _disk_tone(info: Dictionary) -> Color:
	var base := Kit.GREEN
	if info.disk_state == "crit":
		base = Kit.RED
	elif info.disk_state == "low":
		base = Kit.AMBER
	elif info.disk_state == "unknown":
		base = Kit.DIM
	return Kit.muted(base, info.fresh)


static func _disk_label(info: Dictionary, compact: bool, upper_prefix := false) -> String:
	if info.disk_mount.is_empty():
		return "СВОБОДНО НА ДИСКЕ" if upper_prefix else "Свободно на диске"
	if compact:
		return "Свободно на %s" % info.disk_mount
	return ("СВОБОДНО НА РАЗДЕЛЕ %s" if upper_prefix else "Свободно на разделе %s") % info.disk_mount


# ---------------------------------------------------------------------------
# ОБРАЗ A: «bars» — две отдельные карточки со шкалами и список подпапок
# ---------------------------------------------------------------------------
static func _paint_bars(c: Dictionary, body: Rect2, t: int, info: Dictionary) -> void:
	if t == Kit.TIER_TILE:
		_bars_tile(c, body, info)
		return
	var u := Kit.unit(c.area, t)
	var gap := u * 0.85
	var left_w := body.size.x * 0.56
	var right_x := body.position.x + left_w + gap
	var right_w := body.size.x - left_w - gap
	var top_h := body.size.y * 0.50 - gap * 0.5
	var bot_y := body.position.y + top_h + gap
	var bot_h := body.size.y - top_h - gap

	_bars_folder_card(c, Rect2(body.position.x, body.position.y, left_w, top_h), u, info)
	_bars_disk_card(c, Rect2(body.position.x, bot_y, left_w, bot_h), u, info)
	_bars_top_card(c, Rect2(right_x, body.position.y, right_w, body.size.y), u, t, info)


static func _bars_tile(c: Dictionary, body: Rect2, info: Dictionary) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	var gap := u * 0.48
	var top_h := body.size.y * 0.52 - gap * 0.5
	var bot_y := body.position.y + top_h + gap
	var bot_h := body.size.y - top_h - gap
	var pad := u * 0.55

	# Верх: размер папки + предел
	var f_card := Rect2(body.position.x, body.position.y, body.size.x, top_h)
	var f_tone := _folder_tone(info)
	Kit.rect(c, f_card, Kit.CARD)
	Kit.rect(c, Rect2(f_card.position.x, f_card.position.y, maxf(u * 0.18, 3.0), f_card.size.y), f_tone)

	var inner_x := f_card.position.x + pad + u * 0.12
	var inner_w := f_card.size.x - pad * 2.0 - u * 0.12
	var cap_h := f_card.size.y * 0.28
	var has_warn: bool = info.limit_state == "warn" or info.limit_state == "over"
	Kit.say(c, "Папка", Rect2(inner_x, f_card.position.y + u * 0.22, inner_w * 0.42, cap_h), u * 0.80, Kit.SOFT)
	if has_warn:
		var w_text := "Превышен предел" if info.limit_state == "over" else "Близко к пределу"
		var w_w := inner_w * 0.58
		var ic_r := u * 0.28
		var w_drawn := Kit.say(c, w_text, Rect2(inner_x + inner_w - w_w + ic_r * 2.8, f_card.position.y + u * 0.22, w_w - ic_r * 2.8, cap_h), u * 0.72, f_tone, HORIZONTAL_ALIGNMENT_RIGHT)
		Kit.warn_icon(c, Vector2(inner_x + inner_w - w_drawn - ic_r * 1.85, f_card.position.y + u * 0.22 + cap_h * 0.5), ic_r, f_tone)
	elif not is_nan(info.limit):
		Kit.say(c, "Предел " + Kit.fmt_bytes(info.limit), Rect2(inner_x + inner_w * 0.44, f_card.position.y + u * 0.22, inner_w * 0.56, cap_h), u * 0.74, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)

	var val_y := f_card.position.y + u * 0.24 + cap_h
	var val_h := f_card.size.y * 0.44
	Kit.say(c, _used_text(info), Rect2(inner_x, val_y, inner_w, val_h), u * 1.55, Kit.ink_for(info.fresh) if not is_nan(info.used) else Kit.DIM)

	var bar_h := maxf(u * 0.34, 6.0)
	var bar_y := f_card.position.y + f_card.size.y - bar_h - u * 0.32
	_draw_folder_bar(c, Rect2(inner_x, bar_y, inner_w, bar_h), info, f_tone)

	# Низ: остаток на разделе диска (отдельная карточка)
	var d_card := Rect2(body.position.x, bot_y, body.size.x, bot_h)
	var d_tone := _disk_tone(info)
	Kit.rect(c, d_card, Kit.CARD)
	Kit.rect(c, Rect2(d_card.position.x, d_card.position.y, maxf(u * 0.18, 3.0), d_card.size.y), d_tone)

	var d_cap_h := d_card.size.y * 0.32
	Kit.say(c, _disk_label(info, true), Rect2(inner_x, d_card.position.y + u * 0.22, inner_w * 0.65, d_cap_h), u * 0.78, Kit.SOFT, HORIZONTAL_ALIGNMENT_LEFT, "middle")
	if info.disk_state == "crit" or info.disk_state == "low":
		var d_warn := "Мало места" if info.disk_state == "crit" else "Кончается"
		var ic_r := u * 0.26
		var dw := Kit.say(c, d_warn, Rect2(inner_x + inner_w * 0.62 + ic_r * 2.8, d_card.position.y + u * 0.22, inner_w * 0.38 - ic_r * 2.8, d_cap_h), u * 0.70, d_tone, HORIZONTAL_ALIGNMENT_RIGHT)
		Kit.warn_icon(c, Vector2(inner_x + inner_w - dw - ic_r * 1.85, d_card.position.y + u * 0.22 + d_cap_h * 0.5), ic_r, d_tone)
	var d_val_y := d_card.position.y + u * 0.24 + d_cap_h
	var d_val_h := d_card.size.y - d_cap_h - u * 0.44
	var free_str := Kit.fmt_bytes(info.disk_free)
	if not is_nan(info.disk_free) and not is_nan(info.disk_total):
		free_str += " из " + Kit.fmt_bytes(info.disk_total)
	Kit.say(c, free_str, Rect2(inner_x, d_val_y, inner_w, d_val_h), u * 1.38, d_tone if not is_nan(info.disk_free) else Kit.DIM)


static func _bars_folder_card(c: Dictionary, card: Rect2, u: float, info: Dictionary) -> void:
	var f_tone := _folder_tone(info)
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	Kit.rect(c, Rect2(card.position.x, card.position.y, maxf(u * 0.16, 4.0), card.size.y), f_tone)

	var pad := u * 0.85
	var ix := card.position.x + pad + u * 0.12
	var iw := card.size.x - pad * 2.0 - u * 0.12
	var y := card.position.y + u * 0.65

	# Заголовок блока + бейдж предела/неполноты
	var cap_h := u * 1.10
	Kit.say(c, "РАЗМЕР ПАПКИ", Rect2(ix, y, iw * 0.46, cap_h), u * 0.72, Kit.SOFT)
	var right_note := ""
	var right_tone := Kit.SOFT
	var show_warn := false
	if info.limit_state == "over":
		right_note = "Превышен предел · %s" % Kit.fmt_bytes(info.limit)
		right_tone = f_tone
		show_warn = true
	elif info.limit_state == "warn":
		right_note = "Близко к пределу · %s" % Kit.fmt_bytes(info.limit)
		right_tone = f_tone
		show_warn = true
	elif not is_nan(info.limit):
		right_note = "Предел: %s" % Kit.fmt_bytes(info.limit)
		right_tone = Kit.SOFT
	elif info.partial:
		right_note = "Часть подпапок закрыта"
		right_tone = Kit.muted(Kit.AMBER, info.fresh)
		show_warn = true
	if not right_note.is_empty():
		var ic_r := u * 0.30
		var r_off := ic_r * 3.1 if show_warn else 0.0
		var drawn := Kit.say(c, right_note, Rect2(ix + iw * 0.44 + r_off, y, iw * 0.56 - r_off, cap_h), u * 0.72, right_tone, HORIZONTAL_ALIGNMENT_RIGHT)
		if show_warn:
			Kit.warn_icon(c, Vector2(ix + iw - drawn - ic_r * 1.95, y + cap_h * 0.5), ic_r, right_tone)

	# Главное число
	y += cap_h + u * 0.25
	var hero_h := u * 2.65
	Kit.say(c, _used_text(info), Rect2(ix, y, iw, hero_h), u * 2.05, Kit.ink_for(info.fresh) if not is_nan(info.used) else Kit.DIM)

	# Полоса с отметкой предела
	y += hero_h + u * 0.55
	var bar_h := u * 1.05
	_draw_folder_bar(c, Rect2(ix, y, iw, bar_h), info, f_tone)

	# Пояснение под полосой
	var foot_y := y + bar_h + u * 0.45
	var foot_h := card.position.y + card.size.y - foot_y - u * 0.40
	if foot_h >= u * 0.8:
		var left_foot := ""
		if not is_nan(info.limit) and not is_nan(info.used):
			left_foot = "%s от предела (%s)" % [Kit.fmt_pct(info.used / info.limit * 100.0), Kit.fmt_bytes(info.limit)]
		elif not is_nan(info.used) and not is_nan(info.disk_total):
			left_foot = "%s от всего раздела" % Kit.fmt_pct(info.used / info.disk_total * 100.0)
		elif info.partial:
			left_foot = "Настоящий размер больше указанного"
		if not left_foot.is_empty():
			Kit.say(c, left_foot, Rect2(ix, foot_y, iw * 0.64, minf(foot_h, u * 1.05)), u * 0.68, Kit.SOFT)
		if not info.stamp.is_empty():
			Kit.say(c, "Замер " + info.stamp, Rect2(ix + iw * 0.65, foot_y, iw * 0.35, minf(foot_h, u * 1.05)), u * 0.66, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)


static func _draw_folder_bar(c: Dictionary, r: Rect2, info: Dictionary, tone: Color) -> void:
	Kit.rect(c, r, Kit.TRACK)
	if is_nan(info.used):
		return
	var fill_frac := 0.0
	var mark_frac := -1.0
	if not is_nan(info.limit) and info.limit > 0.0:
		var scale_max := maxf(info.limit * 1.15, info.used * 1.06)
		fill_frac = clampf(info.used / scale_max, 0.0, 1.0)
		mark_frac = clampf(info.limit / scale_max, 0.05, 0.96)
	elif not is_nan(info.disk_total) and info.disk_total > 0.0:
		fill_frac = clampf(info.used / info.disk_total, 0.0, 1.0)
	else:
		fill_frac = 0.0 if info.used <= 0.0 else 0.50

	var fill_w := r.size.x * fill_frac
	if fill_w > 0.0:
		Kit.rect(c, Rect2(r.position.x, r.position.y, fill_w, r.size.y), tone)
	if info.partial and fill_w < r.size.x - 4.0:
		var ext_w := minf(r.size.x * 0.10, r.size.x - fill_w)
		var step := maxf(r.size.y * 0.55, 6.0)
		var x := r.position.x + fill_w + 2.0
		while x < r.position.x + fill_w + ext_w:
			var x2 := minf(x + step * 0.45, r.position.x + r.size.x)
			Kit.rect(c, Rect2(x, r.position.y, x2 - x, r.size.y), tone * Color(1, 1, 1, 0.42))
			x += step
	if mark_frac > 0.0:
		var mx := r.position.x + r.size.x * mark_frac
		var mark_tone := Kit.INK if info.limit_state == "ok" else tone
		Kit.line(c, Vector2(mx, r.position.y - 3.0), Vector2(mx, r.position.y + r.size.y + 3.0), mark_tone, maxf(r.size.y * 0.12, 2.5))


static func _bars_disk_card(c: Dictionary, card: Rect2, u: float, info: Dictionary) -> void:
	var d_tone := _disk_tone(info)
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	Kit.rect(c, Rect2(card.position.x, card.position.y, maxf(u * 0.16, 4.0), card.size.y), d_tone)

	var pad := u * 0.85
	var ix := card.position.x + pad + u * 0.12
	var iw := card.size.x - pad * 2.0 - u * 0.12
	var y := card.position.y + u * 0.65

	var cap_h := u * 1.10
	Kit.say(c, _disk_label(info, false, true), Rect2(ix, y, iw * 0.62, cap_h), u * 0.72, Kit.SOFT, HORIZONTAL_ALIGNMENT_LEFT, "middle")
	if info.disk_state == "crit" or info.disk_state == "low":
		var w_txt := "Критически мало" if info.disk_state == "crit" else "Мало места"
		var ic_r := u * 0.30
		var dw := Kit.say(c, w_txt, Rect2(ix + iw * 0.62 + ic_r * 3.1, y, iw * 0.38 - ic_r * 3.1, cap_h), u * 0.72, d_tone, HORIZONTAL_ALIGNMENT_RIGHT)
		Kit.warn_icon(c, Vector2(ix + iw - dw - ic_r * 1.95, y + cap_h * 0.5), ic_r, d_tone)

	y += cap_h + u * 0.25
	var hero_h := u * 2.65
	var free_str := Kit.fmt_bytes(info.disk_free)
	var total_str := ("из %s" % Kit.fmt_bytes(info.disk_total)) if not is_nan(info.disk_total) else ""
	var free_w := Kit.say(c, free_str, Rect2(ix, y, iw * 0.62, hero_h), u * 2.05, d_tone if not is_nan(info.disk_free) else Kit.DIM)
	if not total_str.is_empty():
		Kit.say(c, total_str, Rect2(ix + free_w + u * 0.55, y + hero_h * 0.32, maxf(iw - free_w - u * 0.55, 0.0), hero_h * 0.56), u * 1.05, Kit.SOFT)

	y += hero_h + u * 0.55
	var bar_h := u * 1.05
	var bar := Rect2(ix, y, iw, bar_h)
	Kit.rect(c, bar, Kit.TRACK)
	if not is_nan(info.disk_free) and not is_nan(info.disk_total) and info.disk_total > 0.0:
		var free_frac := clampf(info.disk_free / info.disk_total, 0.0, 1.0)
		var used_frac := 1.0 - free_frac
		if used_frac > 0.0:
			Kit.rect(c, Rect2(bar.position.x, bar.position.y, bar.size.x * used_frac, bar.size.y), Color(0.24, 0.31, 0.38))
		if free_frac > 0.0:
			Kit.rect(c, Rect2(bar.position.x + bar.size.x * used_frac, bar.position.y, bar.size.x * free_frac, bar.size.y), d_tone)

	var foot_y := y + bar_h + u * 0.45
	var foot_h := card.position.y + card.size.y - foot_y - u * 0.40
	if foot_h >= u * 0.8:
		if not is_nan(info.disk_free) and not is_nan(info.disk_total) and info.disk_total > 0.0:
			var occ := maxf(info.disk_total - info.disk_free, 0.0)
			var pct: float = float(info.disk_free) / float(info.disk_total) * 100.0
			Kit.say(c, "Занято на разделе: %s" % Kit.fmt_bytes(occ), Rect2(ix, foot_y, iw * 0.64, minf(foot_h, u * 1.05)), u * 0.68, Kit.SOFT)
			Kit.say(c, "Свободно %s" % Kit.fmt_pct(pct), Rect2(ix + iw * 0.65, foot_y, iw * 0.35, minf(foot_h, u * 1.05)), u * 0.68, d_tone, HORIZONTAL_ALIGNMENT_RIGHT)
		else:
			Kit.say(c, "Сведений о разделе диска нет", Rect2(ix, foot_y, iw, minf(foot_h, u * 1.05)), u * 0.68, Kit.DIM)


static func _bars_top_card(c: Dictionary, card: Rect2, u: float, t: int, info: Dictionary) -> void:
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	var pad := u * 0.80
	var ix := card.position.x + pad
	var iw := card.size.x - pad * 2.0
	var y := card.position.y + u * 0.65
	var cap_h := u * 1.10
	Kit.say(c, "КРУПНЫЕ ПОДПАПКИ", Rect2(ix, y, iw, cap_h), u * 0.72, Kit.SOFT)
	y += cap_h + u * 0.40

	var items: Array[Dictionary] = info.top
	if items.is_empty():
		var msg := "Нет данных о подпапках" if is_nan(info.used) else "Крупных подпапок нет"
		Kit.say(c, msg, Rect2(ix, y + u * 1.0, iw, u * 1.4), u * 0.88, Kit.DIM)
		return

	var avail_h := card.position.y + card.size.y - y - pad
	var max_rows := mini(items.size(), 8 if t == Kit.TIER_LARGE else 6)
	var row_h := minf(avail_h / float(maxi(max_rows, 1)), u * 2.45)
	var ref_max: float = float(info.used) if not is_nan(info.used) and info.used > 0.0 else 0.0
	for item: Dictionary in items:
		if not is_nan(item.bytes):
			ref_max = maxf(ref_max, item.bytes)

	for i in max_rows:
		var item := items[i]
		var ry := y + float(i) * row_h
		var text_h := row_h * 0.56
		var val_w := iw * 0.34
		Kit.say(c, item.name, Rect2(ix, ry, iw - val_w - u * 0.3, text_h), u * 0.84, Kit.ink_for(info.fresh), HORIZONTAL_ALIGNMENT_LEFT, "middle")
		Kit.say(c, Kit.fmt_bytes(item.bytes), Rect2(ix + iw - val_w, ry, val_w, text_h), u * 0.82, Kit.SOFT, HORIZONTAL_ALIGNMENT_RIGHT)
		var bar_h := maxf(row_h * 0.18, 4.0)
		var bar_y := ry + text_h + row_h * 0.06
		Kit.rect(c, Rect2(ix, bar_y, iw, bar_h), Kit.TRACK)
		if not is_nan(item.bytes) and ref_max > 0.0:
			var frac := clampf(item.bytes / ref_max, 0.0, 1.0)
			var tone: Color = Kit.muted(LAYER_TONES[i % LAYER_TONES.size()], info.fresh)
			Kit.rect(c, Rect2(ix, bar_y, iw * frac, bar_h), tone)


# ---------------------------------------------------------------------------
# ОБРАЗ B: «tank» — вертикальная ёмкость (полки) для папки + круговой датчик диска
# ---------------------------------------------------------------------------
static func _paint_tank(c: Dictionary, body: Rect2, t: int, info: Dictionary) -> void:
	if t == Kit.TIER_TILE:
		_tank_tile(c, body, info)
		return
	var u := Kit.unit(c.area, t)
	var gap := u * 0.85
	var left_w := body.size.x * 0.58
	var right_x := body.position.x + left_w + gap
	var right_w := body.size.x - left_w - gap

	_tank_vessel_card(c, Rect2(body.position.x, body.position.y, left_w, body.size.y), u, t, info)
	_tank_disk_card(c, Rect2(right_x, body.position.y, right_w, body.size.y), u, info)


static func _tank_tile(c: Dictionary, body: Rect2, info: Dictionary) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	var gap := u * 0.50
	var left_w := body.size.x * 0.54 - gap * 0.5
	var right_x := body.position.x + left_w + gap
	var right_w := body.size.x - left_w - gap

	# Левая половина: вертикальный бак папки + главное число
	var f_card := Rect2(body.position.x, body.position.y, left_w, body.size.y)
	var f_tone := _folder_tone(info)
	Kit.rect(c, f_card, Kit.CARD)
	Kit.rect(c, f_card, Kit.BORDER, false, 1.0)
	var pad := u * 0.48
	var tank_w := u * 1.65
	var tank := Rect2(f_card.position.x + pad, f_card.position.y + pad, tank_w, f_card.size.y - pad * 2.0)
	_draw_vessel(c, tank, info, f_tone)

	var tx := tank.position.x + tank.size.x + u * 0.48
	var tw := f_card.position.x + f_card.size.x - tx - pad
	var y := f_card.position.y + pad
	Kit.say(c, "Папка", Rect2(tx, y, tw, u * 1.05), u * 0.80, Kit.SOFT)
	y += u * 1.15
	Kit.say(c, _used_text(info), Rect2(tx, y, tw, u * 2.15), u * 1.48, Kit.ink_for(info.fresh) if not is_nan(info.used) else Kit.DIM)
	y += u * 2.35
	var rem_h := f_card.position.y + f_card.size.y - y - pad
	if rem_h >= u * 0.9:
		if info.limit_state == "over" or info.limit_state == "warn":
			var w_txt := "Выше предела" if info.limit_state == "over" else "К пределу"
			var ic_r := u * 0.28
			Kit.warn_icon(c, Vector2(tx + ic_r, y + u * 0.55), ic_r, f_tone)
			Kit.say(c, w_txt, Rect2(tx + ic_r * 2.9, y, tw - ic_r * 2.9, u * 1.15), u * 0.72, f_tone)
		elif not is_nan(info.limit):
			Kit.say(c, "Предел " + Kit.fmt_bytes(info.limit), Rect2(tx, y, tw, u * 1.15), u * 0.72, Kit.DIM)
		elif info.partial:
			Kit.say(c, "Часть закрыта", Rect2(tx, y, tw, u * 1.15), u * 0.70, Kit.muted(Kit.AMBER, info.fresh))

	# Правая половина: отдельный датчик остатка диска
	var d_card := Rect2(right_x, body.position.y, right_w, body.size.y)
	var d_tone := _disk_tone(info)
	Kit.rect(c, d_card, Kit.CARD)
	Kit.rect(c, d_card, Kit.BORDER, false, 1.0)
	var dx := d_card.position.x + pad
	var dw := d_card.size.x - pad * 2.0
	Kit.say(c, _disk_label(info, true), Rect2(dx, d_card.position.y + pad, dw, u * 1.05), u * 0.76, Kit.SOFT, HORIZONTAL_ALIGNMENT_CENTER, "middle")
	var gauge_r := minf(dw * 0.34, d_card.size.y * 0.25)
	var gauge_c := Vector2(d_card.position.x + d_card.size.x * 0.5, d_card.position.y + d_card.size.y * 0.54)
	_draw_disk_arc(c, gauge_c, gauge_r, maxf(u * 0.38, 6.0), info, d_tone)
	var pct_txt := Kit.fmt_pct(info.disk_free / info.disk_total * 100.0) if not is_nan(info.disk_free) and not is_nan(info.disk_total) else Kit.DASH
	Kit.say(c, pct_txt, Rect2(gauge_c.x - gauge_r * 0.75, gauge_c.y - u * 0.55, gauge_r * 1.5, u * 1.1), u * 0.80, d_tone, HORIZONTAL_ALIGNMENT_CENTER)
	var bot_y := gauge_c.y + gauge_r * 0.58
	var bot_h := d_card.position.y + d_card.size.y - bot_y - pad * 0.6
	Kit.say(c, Kit.fmt_bytes(info.disk_free), Rect2(dx, bot_y, dw, bot_h), u * 1.25, d_tone if not is_nan(info.disk_free) else Kit.DIM, HORIZONTAL_ALIGNMENT_CENTER)


static func _tank_vessel_card(c: Dictionary, card: Rect2, u: float, t: int, info: Dictionary) -> void:
	var f_tone := _folder_tone(info)
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	var pad := u * 0.85
	var ix := card.position.x + pad
	var iw := card.size.x - pad * 2.0
	var top_y := card.position.y + u * 0.65

	# Заголовок блока
	var cap_h := u * 1.10
	Kit.say(c, "ПАПКА · НАПОЛНЕНИЕ И ПОЛКИ", Rect2(ix, top_y, iw * 0.66, cap_h), u * 0.72, Kit.SOFT)
	if not info.stamp.is_empty():
		Kit.say(c, "Замер " + info.stamp, Rect2(ix + iw * 0.67, top_y, iw * 0.33, cap_h), u * 0.66, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)

	# Слева — сам вертикальный бак (шкаф с полками), справа — число, предел и легенда полок
	var content_y := top_y + cap_h + u * 0.50
	var content_h := card.position.y + card.size.y - content_y - pad
	var tank_w := clampf(iw * 0.34, u * 4.5, u * 8.5)
	var tank := Rect2(ix, content_y, tank_w, content_h)
	_draw_vessel(c, tank, info, f_tone)

	var rx := tank.position.x + tank.size.x + u * 0.90
	var rw := card.position.x + card.size.x - rx - pad
	var y := content_y

	Kit.say(c, _used_text(info), Rect2(rx, y, rw, u * 2.45), u * 1.95, Kit.ink_for(info.fresh) if not is_nan(info.used) else Kit.DIM)
	y += u * 2.65

	# Строка предела или неполного подсчёта
	if info.limit_state == "over" or info.limit_state == "warn":
		var w_txt := ("Превышен предел (%s)" if info.limit_state == "over" else "Близко к пределу (%s)") % Kit.fmt_bytes(info.limit)
		var ic_r := u * 0.34
		Kit.warn_icon(c, Vector2(rx + ic_r, y + u * 0.55), ic_r, f_tone)
		Kit.say(c, w_txt, Rect2(rx + ic_r * 3.1, y, rw - ic_r * 3.1, u * 1.15), u * 0.80, f_tone)
		y += u * 1.35
	elif not is_nan(info.limit):
		Kit.say(c, "Предел: %s (%s)" % [Kit.fmt_bytes(info.limit), Kit.fmt_pct(info.used / info.limit * 100.0) if not is_nan(info.used) else Kit.DASH], Rect2(rx, y, rw, u * 1.10), u * 0.78, Kit.SOFT)
		y += u * 1.30
	elif not is_nan(info.used) and not is_nan(info.disk_total):
		Kit.say(c, "%s от всего раздела" % Kit.fmt_pct(info.used / info.disk_total * 100.0), Rect2(rx, y, rw, u * 1.05), u * 0.74, Kit.SOFT)
		y += u * 1.25
	if info.partial:
		Kit.say(c, "Часть подпапок закрыта · итог больше", Rect2(rx, y, rw, u * 1.00), u * 0.72, Kit.muted(Kit.AMBER, info.fresh))
		y += u * 1.25

	# Разделитель перед легендой полок
	Kit.line(c, Vector2(rx, y), Vector2(rx + rw, y), Kit.TRACK, 1.0)
	y += u * 0.45

	var items: Array[Dictionary] = info.top
	if items.is_empty():
		Kit.say(c, "Нет крупных подпапок" if not is_nan(info.used) else "Подпапки не посчитаны", Rect2(rx, y, rw, u * 1.2), u * 0.80, Kit.DIM)
		return

	var avail_h := card.position.y + card.size.y - y - pad
	var max_rows := mini(items.size(), 6 if t == Kit.TIER_LARGE else 5)
	var row_h := minf(avail_h / float(maxi(max_rows, 1)), u * 1.65)
	var swatch := u * 0.46
	for i in max_rows:
		var item := items[i]
		var ry := y + float(i) * row_h
		var tone: Color = Kit.muted(LAYER_TONES[i % LAYER_TONES.size()], info.fresh)
		Kit.rect(c, Rect2(rx, ry + (row_h - swatch) * 0.5, swatch, swatch), tone)
		var val_w := rw * 0.34
		Kit.say(c, item.name, Rect2(rx + swatch + u * 0.35, ry, rw - swatch - u * 0.55 - val_w, row_h), u * 0.82, Kit.ink_for(info.fresh), HORIZONTAL_ALIGNMENT_LEFT, "middle")
		Kit.say(c, Kit.fmt_bytes(item.bytes), Rect2(rx + rw - val_w, ry, val_w, row_h), u * 0.80, Kit.SOFT, HORIZONTAL_ALIGNMENT_RIGHT)


static func _draw_vessel(c: Dictionary, tank: Rect2, info: Dictionary, f_tone: Color) -> void:
	# Корпус шкафа/ёмкости
	Kit.rect(c, tank, Kit.BACK)
	var frame_tone := f_tone if info.limit_state == "over" else Kit.BORDER
	Kit.rect(c, tank, frame_tone, false, 2.5 if info.limit_state == "over" else 2.0)
	# Метки деления по правому краю внутри
	for step: float in [0.25, 0.50, 0.75]:
		var gy := tank.position.y + tank.size.y * step
		Kit.line(c, Vector2(tank.position.x + tank.size.x - 10.0, gy), Vector2(tank.position.x + tank.size.x - 2.0, gy), Kit.TRACK, 1.5)

	var inner := Rect2(tank.position.x + 4.0, tank.position.y + 4.0, maxf(tank.size.x - 8.0, 2.0), maxf(tank.size.y - 8.0, 2.0))
	if not is_nan(info.used):
		var scale_max: float = float(info.used)
		var mark_frac := -1.0
		if not is_nan(info.limit) and info.limit > 0.0:
			scale_max = maxf(info.limit * 1.18, info.used * 1.06)
			mark_frac = clampf(info.limit / scale_max, 0.08, 0.94)
		elif not is_nan(info.disk_total) and info.disk_total > 0.0:
			scale_max = maxf(info.disk_total, info.used)
		else:
			scale_max = maxf(info.used * 1.35, 1.0)

		var total_frac := clampf(info.used / maxf(scale_max, 1.0), 0.0, 1.0)
		var fill_h := inner.size.y * total_frac
		var bottom_y := inner.position.y + inner.size.y

		# Слои-полки снизу вверх по крупным подпапкам (цвета строго совпадают с легендой)
		var cursor_y := bottom_y
		var stacked := 0.0
		var items: Array[Dictionary] = info.top
		for i in mini(items.size(), 6):
			var b: float = items[i].bytes
			if is_nan(b) or b <= 0.0:
				continue
			var frac := clampf(b / maxf(scale_max, 1.0), 0.0, total_frac - stacked)
			if frac <= 0.0:
				break
			var sh := inner.size.y * frac
			if sh >= 2.0:
				var tone: Color = Kit.muted(LAYER_TONES[i % LAYER_TONES.size()], info.fresh)
				Kit.rect(c, Rect2(inner.position.x, cursor_y - sh, inner.size.x, maxf(sh - 1.5, 1.0)), tone)
				cursor_y -= sh
				stacked += frac

		var rest_h := fill_h - (bottom_y - cursor_y)
		if rest_h > 1.0:
			Kit.rect(c, Rect2(inner.position.x, bottom_y - fill_h, inner.size.x, rest_h), f_tone * Color(0.72, 0.78, 0.84, 0.85))

		# При превышении предела — красная полупрозрачная подсветка области выше линии предела
		if info.limit_state == "over" and mark_frac > 0.0:
			var ly_over := bottom_y - inner.size.y * mark_frac
			var top_fill := bottom_y - fill_h
			if ly_over > top_fill + 1.0:
				Kit.rect(c, Rect2(inner.position.x, top_fill, inner.size.x, ly_over - top_fill), Color(1.0, 0.24, 0.22, 0.42))

		# Штриховка сверху при partial («есть закрытые подпапки, объём больше»)
		if info.partial and fill_h < inner.size.y - 4.0:
			var top_fill := bottom_y - fill_h
			var cap_h := minf(maxf(inner.size.y * 0.14, 18.0), top_fill - inner.position.y)
			var sy := top_fill - cap_h
			while sy < top_fill - 1.0:
				Kit.rect(c, Rect2(inner.position.x, sy, inner.size.x, minf(4.0, top_fill - sy)), Kit.muted(Kit.AMBER, info.fresh) * Color(1, 1, 1, 0.68))
				sy += 8.0

		# Линия предела поперёк ёмкости
		if mark_frac > 0.0:
			var ly := bottom_y - inner.size.y * mark_frac
			var mark_tone := Kit.INK if info.limit_state == "ok" else f_tone
			Kit.line(c, Vector2(tank.position.x - 3.0, ly), Vector2(tank.position.x + tank.size.x + 3.0, ly), mark_tone, 3.2)


static func _tank_disk_card(c: Dictionary, card: Rect2, u: float, info: Dictionary) -> void:
	var d_tone := _disk_tone(info)
	Kit.rect(c, card, Kit.CARD)
	Kit.rect(c, card, Kit.BORDER, false, 1.0)
	var pad := u * 0.85
	var ix := card.position.x + pad
	var iw := card.size.x - pad * 2.0
	var y := card.position.y + u * 0.65

	var cap_h := u * 1.10
	Kit.say(c, _disk_label(info, false, true), Rect2(ix, y, iw, cap_h), u * 0.72, Kit.SOFT, HORIZONTAL_ALIGNMENT_CENTER, "middle")

	var gauge_r := minf(iw * 0.34, card.size.y * 0.23)
	var gauge_c := Vector2(card.position.x + card.size.x * 0.5, y + cap_h + gauge_r + u * 0.80)
	var thick := maxf(u * 0.62, 10.0)
	_draw_disk_arc(c, gauge_c, gauge_r, thick, info, d_tone)

	# Процент и слово внутри полукруга
	var pct_str := Kit.fmt_pct(info.disk_free / info.disk_total * 100.0) if not is_nan(info.disk_free) and not is_nan(info.disk_total) else Kit.DASH
	Kit.say(c, pct_str, Rect2(gauge_c.x - gauge_r * 0.80, gauge_c.y - u * 1.25, gauge_r * 1.60, u * 1.50), u * 1.25, d_tone, HORIZONTAL_ALIGNMENT_CENTER)
	Kit.say(c, "свободно", Rect2(gauge_c.x - gauge_r * 0.78, gauge_c.y + u * 0.42, gauge_r * 1.56, u * 0.90), u * 0.68, Kit.SOFT, HORIZONTAL_ALIGNMENT_CENTER)

	# Крупное значение остатка под шкалой
	var val_y := gauge_c.y + gauge_r * 0.62 + u * 0.55
	Kit.say(c, Kit.fmt_bytes(info.disk_free), Rect2(ix, val_y, iw, u * 2.25), u * 1.85, d_tone if not is_nan(info.disk_free) else Kit.DIM, HORIZONTAL_ALIGNMENT_CENTER)

	var sub_y := val_y + u * 2.35
	var sub_txt := ("из %s" % Kit.fmt_bytes(info.disk_total)) if not is_nan(info.disk_total) else "Нет данных о разделе"
	Kit.say(c, sub_txt, Rect2(ix, sub_y, iw, u * 1.15), u * 0.86, Kit.SOFT, HORIZONTAL_ALIGNMENT_CENTER)

	var warn_y := sub_y + u * 1.45
	var rem_h := card.position.y + card.size.y - warn_y - pad * 0.5
	if rem_h >= u * 1.0:
		if info.disk_state == "crit" or info.disk_state == "low":
			var w_txt := "Критически мало места" if info.disk_state == "crit" else "Место на разделе кончается"
			var ic_r := u * 0.32
			var pill_h := minf(rem_h, u * 1.45)
			var w_w := Kit.say(c, w_txt, Rect2(ix + ic_r * 3.2, warn_y, iw - ic_r * 3.2, pill_h), u * 0.78, d_tone, HORIZONTAL_ALIGNMENT_CENTER)
			var ic_x := card.position.x + card.size.x * 0.5 - w_w * 0.5 - ic_r * 1.65
			Kit.warn_icon(c, Vector2(maxf(ic_x, ix + ic_r), warn_y + pill_h * 0.5), ic_r, d_tone)
		elif info.disk_state == "ok":
			Kit.say(c, "Остаток на разделе в норме", Rect2(ix, warn_y, iw, minf(rem_h, u * 1.2)), u * 0.74, Kit.DIM, HORIZONTAL_ALIGNMENT_CENTER)


static func _draw_disk_arc(c: Dictionary, center: Vector2, radius: float, thick: float, info: Dictionary, tone: Color) -> void:
	var start_a := PI * 0.82
	var end_a := PI * 2.18
	Kit.arc(c, center, radius, start_a, end_a, 44, Kit.TRACK, thick)
	if is_nan(info.disk_free) or is_nan(info.disk_total) or info.disk_total <= 0.0:
		return
	var frac := clampf(info.disk_free / info.disk_total, 0.0, 1.0)
	if frac > 0.005:
		Kit.arc(c, center, radius, start_a, lerpf(start_a, end_a, frac), maxi(int(44.0 * frac), 6), tone, thick)
