extends RefCounted
## Виджет приложения целиком (view = "app"): сводка и части с приоритетом сбоев.

const Kit := preload("res://scripts/widgets/kit.gd")

const KIND_LABELS := {
	"compose": "compose",
	"container": "docker",
	"unit": "unit",
	"process": "process",
	"folder": "папка",
}
const STATE_PRIO := {
	"failed": 0,
	"restarting": 1,
	"changing": 2,
	"stopped": 3,
	"unknown": 4,
	"completed": 5,
	"running": 6,
}


static func paint(c: Dictionary, widget: Dictionary, extra: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var title := Kit.clean(widget.get("title", ""))

	if fresh == "denied":
		var safe_title := title if not title.is_empty() else "Приложение"
		var body := Kit.frame(c, safe_title, "Приложение", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return

	var app_name := Kit.clean(extra.get("name", ""))
	if title.is_empty():
		title = app_name if not app_name.is_empty() else "Приложение"
	var app_path := Kit.clean(extra.get("path", ""))
	var inside := Kit.clean(extra.get("inside", ""))
	var sources := _collect_sources(extra.get("sources"))
	var summary := _summarize(sources)
	var stamp := Kit.stamp_of(widget, extra, t == Kit.TIER_TILE)

	var accent := _accent(fresh, summary)
	var body := Kit.frame(c, title, "Приложение", fresh, accent, stamp, t, "middle")

	if sources.is_empty():
		if fresh == "waiting":
			Kit.draw_notice(c, body, t, "waiting", "Ожидание состава", Kit.DASH, Kit.SLATE)
		elif fresh == "lost":
			Kit.draw_notice(c, body, t, "lost", "Нет связи" if t == Kit.TIER_TILE else "Связь потеряна", Kit.DASH, Kit.LOST)
		else:
			Kit.draw_notice(c, body, t, "unknown", "Частей нет", app_path if not app_path.is_empty() else Kit.DASH, Kit.SLATE)
		return

	if t == Kit.TIER_TILE:
		_tile(c, body, fresh, sources, summary)
	else:
		_full(c, body, t, fresh, sources, summary, app_path, inside)


static func _collect_sources(raw: Variant) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not raw is Array:
		return out
	# Группировка по приоритету 0..6 за один проход без sort_custom и лишних копий.
	var b0: Array = []
	var b1: Array = []
	var b2: Array = []
	var b3: Array = []
	var b4: Array = []
	var b5: Array = []
	var b6: Array = []
	var buckets: Array = [b0, b1, b2, b3, b4, b5, b6]
	for item: Variant in raw:
		if not item is Dictionary:
			continue
		var d: Dictionary = item
		var st := Kit.state_of(d.get("state", "unknown"))
		var prio: int = STATE_PRIO.get(st, 4)
		buckets[prio].append(d)
	for prio in 7:
		var st: String = Kit.STATE_ORDER[prio]
		var bucket: Array = buckets[prio]
		for d: Dictionary in bucket:
			out.append({"raw": d, "state": st})
	return out


static func _source_name(d: Dictionary) -> String:
	var s_name := Kit.clean(d.get("name", ""))
	if s_name.is_empty():
		s_name = Kit.clean(d.get("ref", ""))
	return s_name if not s_name.is_empty() else Kit.DASH


static func _summarize(sources: Array[Dictionary]) -> Dictionary:
	var counts := {
		"failed": 0, "restarting": 0, "changing": 0,
		"running": 0, "completed": 0, "stopped": 0, "unknown": 0,
	}
	var broken_names: Array[String] = []
	for s: Dictionary in sources:
		var st: String = s.state
		counts[st] = int(counts[st]) + 1
		if st == "failed" or st == "restarting":
			broken_names.append(_source_name(s.raw))
	var total := sources.size()
	var headline := "Нет данных"
	var overall_state := "unknown"
	var tone := Kit.SLATE
	if total == 0:
		headline = "Частей нет"
	elif counts.failed > 0:
		overall_state = "failed"
		headline = "Сбой"
		tone = Kit.RED
	elif counts.restarting > 0:
		overall_state = "restarting"
		headline = "Перезапуск"
		tone = Kit.GOLD
	elif counts.changing > 0:
		overall_state = "changing"
		headline = "Переход"
		tone = Kit.STATE_TONE.changing
	elif counts.running == total:
		overall_state = "running"
		headline = "Работает"
		tone = Kit.GREEN
	elif counts.running > 0 and counts.stopped > 0:
		overall_state = "stopped"
		headline = "Частично"
		tone = Kit.AMBER
	elif counts.stopped == total:
		overall_state = "stopped"
		headline = "Остановлено"
		tone = Kit.AMBER
	elif counts.completed == total:
		overall_state = "completed"
		headline = "Завершено"
		tone = Kit.TEAL
	elif counts.running > 0:
		overall_state = "running"
		headline = "Работает"
		tone = Kit.GREEN
	return {
		"total": total,
		"counts": counts,
		"broken_names": broken_names,
		"state": overall_state,
		"headline": headline,
		"tone": tone,
	}


static func _accent(fresh: String, summary: Dictionary) -> Color:
	if fresh == "lost":
		return Kit.LOST
	if fresh == "stale":
		return Kit.AMBER
	if fresh == "waiting":
		return Kit.SLATE
	return summary.tone


static func _tile(c: Dictionary, body: Rect2, fresh: String, sources: Array[Dictionary], summary: Dictionary) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	var tone := Kit.muted(summary.tone, fresh)
	var wash := Kit.CARD.lerp(tone, 0.10 if fresh == "fresh" else 0.04)
	Kit.rect(c, body, wash)
	Kit.rect(c, Rect2(body.position.x, body.position.y, maxf(u * 0.28, 5.0), body.size.y), tone)

	var pad := u * 0.65
	var ix := body.position.x + pad + u * 0.22
	var iw := body.size.x - pad * 2.0 - u * 0.22

	var top_h := body.size.y * 0.36
	var ic_r := minf(u * 0.90, top_h * 0.38)
	var ic_c := Vector2(ix + ic_r + u * 0.10, body.position.y + u * 0.30 + top_h * 0.5)
	Kit.state_icon(c, ic_c, ic_r, summary.state, tone)
	var hx := ic_c.x + ic_r + u * 0.55
	Kit.say(c, summary.headline.to_upper(), Rect2(hx, body.position.y + u * 0.30, ix + iw - hx, top_h), u * 1.48, tone)

	var mid_y := body.position.y + u * 0.36 + top_h
	var mid_h := body.size.y * 0.30
	var frac_txt := "Работает %d из %d" % [summary.counts.running, summary.total]
	Kit.say(c, frac_txt, Rect2(ix, mid_y, iw, mid_h), u * 1.18, Kit.ink_for(fresh))

	var bot_y := mid_y + mid_h + u * 0.12
	var bot_h := body.position.y + body.size.y - bot_y - u * 0.35
	var broken: Array = summary.broken_names
	var detail_txt := ""
	var detail_tone := Kit.SOFT
	if broken.size() == 1:
		detail_txt = "%s: %s" % [Kit.STATES.get(sources[0].state, "Сбой"), broken[0]]
		detail_tone = tone
	elif broken.size() > 1:
		detail_txt = "Проблемы: %s и ещё %d" % [broken[0], broken.size() - 1]
		detail_tone = tone
	elif summary.counts.stopped > 0:
		detail_txt = "Остановлено: %d" % summary.counts.stopped
		detail_tone = Kit.muted(Kit.AMBER, fresh)
	else:
		detail_txt = "Все части в норме"
		detail_tone = Kit.muted(Kit.GREEN, fresh)
	Kit.say(c, detail_txt, Rect2(ix, bot_y, iw, bot_h), u * 0.90, detail_tone, HORIZONTAL_ALIGNMENT_LEFT, "middle")


static func _full(c: Dictionary, body: Rect2, t: int, fresh: String, sources: Array[Dictionary], summary: Dictionary, app_path: String, inside: String) -> void:
	var u := Kit.unit(c.area, t)
	var gap := u * 0.75
	var tone := Kit.muted(summary.tone, fresh)

	# Верхняя сводная панель
	var top_h := u * 3.60
	var top := Rect2(body.position.x, body.position.y, body.size.x, top_h)
	var wash := Kit.CARD.lerp(tone, 0.11 if fresh == "fresh" else 0.04)
	Kit.rect(c, top, wash)
	Kit.rect(c, top, tone * Color(1, 1, 1, 0.42), false, 1.5)
	Kit.rect(c, Rect2(top.position.x, top.position.y, maxf(u * 0.24, 5.0), top.size.y), tone)

	var pad := u * 0.95
	var ic_r := u * 0.95
	var ic_c := Vector2(top.position.x + pad + ic_r + u * 0.15, top.position.y + top.size.y * 0.5)
	Kit.state_icon(c, ic_c, ic_r, summary.state, tone)

	var sx := ic_c.x + ic_r + u * 0.90
	var right_w := top.size.x * 0.34 if not app_path.is_empty() else 0.0
	var sw := top.position.x + top.size.x - sx - right_w - pad
	var stat_parts: Array[String] = ["Работает %d из %d" % [summary.counts.running, summary.total]]
	if summary.counts.failed > 0:
		stat_parts.append("сбоев: %d" % summary.counts.failed)
	if summary.counts.restarting > 0:
		stat_parts.append("перезапуск: %d" % summary.counts.restarting)
	if summary.counts.stopped > 0:
		stat_parts.append("остановлено: %d" % summary.counts.stopped)

	Kit.say(c, summary.headline.to_upper(), Rect2(sx, top.position.y + u * 0.35, sw, u * 1.65), u * 1.40, tone)
	Kit.say(c, " · ".join(stat_parts), Rect2(sx, top.position.y + u * 2.05, sw, u * 1.15), u * 0.88, Kit.ink_for(fresh))

	if not app_path.is_empty():
		var px := top.position.x + top.size.x - right_w - pad * 0.5
		var pw := right_w - pad * 0.5
		Kit.say(c, app_path, Rect2(px, top.position.y + u * 0.55, pw, u * 1.25), u * 0.86, Kit.SOFT, HORIZONTAL_ALIGNMENT_RIGHT, "middle")
		if not inside.is_empty():
			Kit.say(c, "внутри " + inside, Rect2(px, top.position.y + u * 1.95, pw, u * 1.05), u * 0.72, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT, "middle")

	# Список частей (1 колонка, если частей мало, 2 колонки, если много)
	var list_y := top.position.y + top.size.y + gap
	var list_h := body.position.y + body.size.y - list_y
	var cols := 2 if sources.size() > 6 else 1
	var col_gap := u * 0.65
	var col_w := (body.size.x - col_gap * float(cols - 1)) / float(cols)

	var min_row_h := u * (2.25 if cols == 1 else 2.05)
	var rows_per_col := maxi(int(floorf(list_h / min_row_h)), 1)
	var capacity := rows_per_col * cols
	var overflow := sources.size() > capacity
	var shown := (capacity - 1) if overflow else sources.size()
	var row_h := minf(list_h / float(rows_per_col), u * 3.10)
	var row_gap := u * 0.28

	for i in shown:
		var col := i % cols
		var row := i / cols
		var cell := Rect2(body.position.x + float(col) * (col_w + col_gap), list_y + float(row) * row_h, col_w, row_h - row_gap)
		_source_row(c, cell, u, fresh, sources[i], cols == 2)

	if overflow:
		var rem := sources.size() - shown
		var rem_run := 0
		var rem_bad := 0
		for i in range(shown, sources.size()):
			var st: String = sources[i].state
			if st == "running":
				rem_run += 1
			elif st == "failed" or st == "restarting":
				rem_bad += 1
		var col := shown % cols
		var row := shown / cols
		var cell := Rect2(body.position.x + float(col) * (col_w + col_gap), list_y + float(row) * row_h, col_w, row_h - row_gap)
		Kit.rect(c, cell, Kit.CARD_ALT)
		Kit.rect(c, cell, Kit.BORDER, false, 1.0)
		var more_txt := "и ещё %d" % rem
		if rem_bad > 0:
			more_txt += " · проблемных: %d" % rem_bad
		elif rem_run > 0:
			more_txt += " · работают: %d" % rem_run
		Kit.say(c, more_txt, Rect2(cell.position.x + u * 0.70, cell.position.y + 2.0, cell.size.x - u * 1.40, cell.size.y - 4.0), u * 0.86, Kit.SOFT)


static func _source_row(c: Dictionary, cell: Rect2, u: float, fresh: String, src: Dictionary, compact_col: bool) -> void:
	var st: String = src.state
	var st_tone := Kit.muted(Kit.STATE_TONE.get(st, Kit.SLATE), fresh)
	var hot := st == "failed" or st == "restarting"
	var bg := Kit.CARD.lerp(st_tone, 0.11 if fresh == "fresh" else 0.04) if hot else Kit.CARD
	Kit.rect(c, cell, bg)
	Kit.rect(c, cell, st_tone * Color(1, 1, 1, 0.40) if hot else Kit.BORDER, false, 1.0)
	Kit.rect(c, Rect2(cell.position.x, cell.position.y, maxf(u * 0.14, 3.0), cell.size.y), st_tone)

	var pad := u * 0.55
	var ic_r := minf(u * 0.42, cell.size.y * 0.24)
	var ic_c := Vector2(cell.position.x + pad + ic_r + u * 0.10, cell.position.y + cell.size.y * 0.5)
	Kit.state_icon(c, ic_c, ic_r, st, st_tone)

	var st_word: String = Kit.STATES.get(st, "Нет данных")
	var st_w := cell.size.x * (0.30 if compact_col else 0.20)
	var right_x := cell.position.x + cell.size.x - pad - st_w
	Kit.say(c, st_word, Rect2(right_x, cell.position.y + 2.0, st_w, cell.size.y - 4.0), u * (0.76 if compact_col else 0.86), st_tone, HORIZONTAL_ALIGNMENT_RIGHT)

	var nx := ic_c.x + ic_r + u * 0.50
	var nw := maxf(right_x - nx - u * 0.40, 0.0)
	var raw_d: Dictionary = src.raw
	var src_name := _source_name(raw_d)
	var kind_clean := Kit.clean(raw_d.get("kind", ""))
	var kind_lbl: String = KIND_LABELS.get(kind_clean, kind_clean)
	var det_clean := Kit.clean(raw_d.get("detail", ""))
	var sub_parts: Array[String] = []
	if not kind_lbl.is_empty():
		sub_parts.append(kind_lbl)
	if not det_clean.is_empty():
		sub_parts.append(det_clean)
	var sub := " · ".join(sub_parts)

	if sub.is_empty() or cell.size.y < u * 1.95:
		Kit.say(c, src_name, Rect2(nx, cell.position.y + 2.0, nw, cell.size.y - 4.0), u * (0.86 if compact_col else 0.98), Kit.ink_for(fresh), HORIZONTAL_ALIGNMENT_LEFT, "middle")
	else:
		var top_h := cell.size.y * 0.54
		Kit.say(c, src_name, Rect2(nx, cell.position.y + 2.0, nw, top_h - 2.0), u * (0.84 if compact_col else 0.98), Kit.ink_for(fresh), HORIZONTAL_ALIGNMENT_LEFT, "middle")
		Kit.say(c, sub, Rect2(nx, cell.position.y + top_h, nw, cell.size.y - top_h - 3.0), u * (0.64 if compact_col else 0.74), Kit.SOFT, HORIZONTAL_ALIGNMENT_LEFT, "end")
