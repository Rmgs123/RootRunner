extends RefCounted
## Виджет последних строк журнала (view = "log").
## Строки — чужие данные: управляющие знаки и ANSI удаляются, BBCode не используется, при denied содержимое не читается.

const Kit := preload("res://scripts/widgets/kit.gd")

const ERR_WORDS := ["error", "fatal", "panic", "refused", "exception", "failed", "ошибка", "сбой", "отказ"]
const WARN_WORDS := ["warn", "timeout", "retry", "slow", "предупрежд", "таймаут"]


static func paint(c: Dictionary, widget: Dictionary, extra: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var title := Kit.clean(widget.get("title", ""))
	if title.is_empty():
		title = "Журнал"

	if fresh == "denied":
		var body := Kit.frame(c, title, "Журнал", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return

	var lines := _collect_lines(widget.get("lines"))
	var stamp := Kit.stamp_of(widget, extra, t == Kit.TIER_TILE)
	var sevs := PackedByteArray()
	sevs.resize(lines.size())
	var has_err := false
	var has_warn := false
	for i in lines.size():
		var sv := _severity(lines[i])
		sevs[i] = sv
		if sv == 2:
			has_err = true
		elif sv == 1:
			has_warn = true
	var accent := _accent(fresh, has_err, has_warn)
	var body := Kit.frame(c, title, "Журнал", fresh, accent, stamp, t, "middle")

	if lines.is_empty():
		if fresh == "waiting":
			Kit.draw_notice(c, body, t, "waiting", "Ожидание журнала", Kit.DASH, Kit.SLATE)
		elif fresh == "lost":
			Kit.draw_notice(c, body, t, "lost", "Нет связи" if t == Kit.TIER_TILE else "Связь потеряна", Kit.DASH, Kit.LOST)
		else:
			Kit.draw_notice(c, body, t, "unknown", "Записей пока нет", Kit.DASH, Kit.DIM)
		return

	if t == Kit.TIER_TILE:
		_tile(c, body, fresh, lines, sevs)
	else:
		_full(c, body, t, fresh, lines, sevs, stamp)


static func _collect_lines(raw: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	if not raw is Array:
		return out
	for item: Variant in raw:
		if item is String:
			var s := Kit.clean(item, true).strip_edges(false, true)
			out.append(s)
	return out


static func _severity(text: String) -> int:
	var low := text.to_lower()
	for w: String in ERR_WORDS:
		if low.contains(w):
			return 2
	for w: String in WARN_WORDS:
		if low.contains(w):
			return 1
	return 0


static func _accent(fresh: String, has_err: bool, has_warn: bool) -> Color:
	if fresh == "lost":
		return Kit.LOST
	if fresh == "stale":
		return Kit.AMBER
	if fresh == "waiting":
		return Kit.SLATE
	if has_err:
		return Kit.RED
	if has_warn:
		return Kit.AMBER
	return Kit.CYAN


static func _line_tone(sev: int, fresh: String) -> Color:
	if sev == 2:
		return Kit.muted(Color(1.0, 0.72, 0.68), fresh)
	if sev == 1:
		return Kit.muted(Color(1.0, 0.85, 0.58), fresh)
	return Kit.ink_for(fresh)


static func _tick_tone(sev: int, fresh: String) -> Color:
	if sev == 2:
		return Kit.muted(Kit.RED, fresh)
	if sev == 1:
		return Kit.muted(Kit.AMBER, fresh)
	return Color(0, 0, 0, 0)


static func _tile(c: Dictionary, body: Rect2, fresh: String, lines: PackedStringArray, sevs: PackedByteArray) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	Kit.rect(c, body, Kit.CARD)
	Kit.rect(c, body, Kit.BORDER, false, 1.0)
	var pad := u * 0.45
	var inner := Rect2(body.position.x + pad, body.position.y + pad, body.size.x - pad * 2.0, body.size.y - pad * 2.0)
	var max_rows := clampi(int(inner.size.y / (u * 1.48)), 2, 4)
	var shown := mini(lines.size(), max_rows)
	var start := lines.size() - shown
	var row_h := inner.size.y / float(maxi(max_rows, 1))
	var px := u * 0.92
	var tick_w := maxf(u * 0.16, 3.0)

	for k in shown:
		var idx := start + k
		var text := lines[idx]
		var sev: int = sevs[idx]
		var ry := inner.position.y + float(k) * row_h
		if sev > 0:
			Kit.rect(c, Rect2(inner.position.x, ry + 2.0, inner.size.x, row_h - 4.0), _tick_tone(sev, fresh) * Color(1, 1, 1, 0.12))
			Kit.rect(c, Rect2(inner.position.x, ry + 2.0, tick_w, row_h - 4.0), _tick_tone(sev, fresh))
		var tx := inner.position.x + (tick_w + u * 0.30 if sev > 0 else u * 0.12)
		var shown_txt := text if not text.is_empty() else " "
		Kit.say(c, shown_txt, Rect2(tx, ry + 1.0, inner.position.x + inner.size.x - tx - 2.0, row_h - 2.0), px, _line_tone(sev, fresh), HORIZONTAL_ALIGNMENT_LEFT, "end", true, 0.85)


static func _full(c: Dictionary, body: Rect2, t: int, fresh: String, lines: PackedStringArray, sevs: PackedByteArray, stamp: String) -> void:
	var u := Kit.unit(c.area, t)
	var foot_h := u * 1.25
	var gap := u * 0.45
	var panel := Rect2(body.position.x, body.position.y, body.size.x, body.size.y - foot_h - gap)
	Kit.rect(c, panel, Kit.CARD)
	Kit.rect(c, panel, Kit.BORDER, false, 1.0)

	var pad := u * 0.65
	var inner := Rect2(panel.position.x + pad, panel.position.y + pad * 0.75, panel.size.x - pad * 2.0, panel.size.y - pad * 1.50)
	var px := u * (0.84 if t == Kit.TIER_LARGE else 0.88)
	var row_h := maxf(px * 1.50, 18.0)
	var fits := maxi(int(floorf(inner.size.y / row_h)), 1)
	var shown := mini(lines.size(), fits)
	var start := lines.size() - shown
	var tick_w := maxf(u * 0.12, 3.0)
	var gutter_w := u * 1.60

	for k in shown:
		var idx := start + k
		var text := lines[idx]
		var sev: int = sevs[idx]
		var ry := inner.position.y + float(k) * row_h
		if sev > 0:
			Kit.rect(c, Rect2(inner.position.x, ry + 1.0, inner.size.x, row_h - 2.0), _tick_tone(sev, fresh) * Color(1, 1, 1, 0.11))
			Kit.rect(c, Rect2(inner.position.x, ry + 1.0, tick_w, row_h - 2.0), _tick_tone(sev, fresh))
		elif k % 2 == 1:
			Kit.rect(c, Rect2(inner.position.x, ry + 1.0, inner.size.x, row_h - 2.0), Color(0.08, 0.11, 0.14, 0.35))
		Kit.say(c, str(idx + 1), Rect2(inner.position.x + tick_w + 4.0, ry + 1.0, gutter_w - tick_w - 8.0, row_h - 2.0), px * 0.86, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT, "end", true, 0.80)
		var tx := inner.position.x + gutter_w + u * 0.35
		var tw := inner.position.x + inner.size.x - tx - 4.0
		if not text.is_empty():
			Kit.say(c, text, Rect2(tx, ry + 1.0, tw, row_h - 2.0), px, _line_tone(sev, fresh), HORIZONTAL_ALIGNMENT_LEFT, "end", true, 0.86)

	var foot_y := panel.position.y + panel.size.y + gap
	var count_txt := ("Показаны последние %d из %d строк" % [shown, lines.size()]) if shown < lines.size() else ("Строк: %d" % lines.size())
	Kit.say(c, count_txt, Rect2(body.position.x, foot_y, body.size.x * 0.65, foot_h), u * 0.70, Kit.SOFT)
	if not stamp.is_empty():
		Kit.say(c, "Замер " + stamp, Rect2(body.position.x + body.size.x * 0.66, foot_y, body.size.x * 0.34, foot_h), u * 0.68, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)
