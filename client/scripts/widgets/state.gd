extends RefCounted
## Виджет состояния службы, контейнера или процесса (view = "state").

const Kit := preload("res://scripts/widgets/kit.gd")


static func paint(c: Dictionary, widget: Dictionary, extra: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var title := Kit.clean(widget.get("title", ""))
	if title.is_empty():
		title = "Состояние"

	if fresh == "denied":
		var body := Kit.frame(c, title, "Состояние", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return

	var has_state := widget.get("state") is String and not Kit.clean(widget.get("state")).is_empty()
	var st := Kit.state_of(widget.get("state", "unknown"))
	var detail := Kit.clean(widget.get("detail", ""))
	var restarts_f := Kit.nonneg(widget.get("restarts"))
	var has_restarts := not is_nan(restarts_f)
	var restarts := int(roundf(restarts_f)) if has_restarts else -1
	var stamp := Kit.stamp_of(widget, extra, t == Kit.TIER_TILE)

	var st_tone: Color = Kit.STATE_TONE.get(st, Kit.SLATE)
	var shown_tone := Kit.muted(st_tone, fresh)
	var accent := Kit.LOST if fresh == "lost" else (Kit.AMBER if fresh == "stale" else (Kit.SLATE if fresh == "waiting" else st_tone))
	var body := Kit.frame(c, title, "Состояние", fresh, accent, stamp, t, "middle")

	if fresh == "waiting" and not has_state and detail.is_empty() and not has_restarts:
		Kit.draw_notice(c, body, t, "waiting", "Ожидание состояния", Kit.DASH, Kit.SLATE)
		return
	if fresh == "lost" and not has_state and detail.is_empty() and not has_restarts:
		Kit.draw_notice(c, body, t, "lost", "Нет связи" if t == Kit.TIER_TILE else "Связь потеряна", Kit.DASH, Kit.LOST)
		return

	if t == Kit.TIER_TILE:
		_tile(c, body, fresh, st, shown_tone, detail, restarts)
	else:
		_full(c, body, t, fresh, st, shown_tone, detail, restarts, widget, extra)


static func _tile(c: Dictionary, body: Rect2, fresh: String, st: String, tone: Color, detail: String, restarts: int) -> void:
	var u := Kit.unit(c.area, Kit.TIER_TILE)
	var pad := u * 0.65
	var wash := Kit.CARD.lerp(tone, 0.10 if fresh == "fresh" else 0.04)
	Kit.rect(c, body, wash)
	Kit.rect(c, Rect2(body.position.x, body.position.y, maxf(u * 0.28, 5.0), body.size.y), tone)

	var ix := body.position.x + pad + u * 0.22
	var iw := body.size.x - pad * 2.0 - u * 0.22
	var hero_h := body.size.y * 0.56
	var ic_r := minf(u * 1.18, hero_h * 0.34)
	var ic_c := Vector2(ix + ic_r + u * 0.15, body.position.y + u * 0.35 + hero_h * 0.5)
	Kit.state_icon(c, ic_c, ic_r, st, tone)

	var word_x := ic_c.x + ic_r + u * 0.70
	var word_w := ix + iw - word_x
	var word: String = Kit.STATES.get(st, "Нет данных").to_upper()
	Kit.say(c, word, Rect2(word_x, body.position.y + u * 0.35, word_w, hero_h), u * 1.85, tone)

	var sub_y := body.position.y + u * 0.45 + hero_h
	var sub_h := body.position.y + body.size.y - sub_y - pad * 0.65
	var sub_parts: Array[String] = []
	if not detail.is_empty():
		sub_parts.append(detail)
	if restarts > 0:
		sub_parts.append("Перезапусков: %d" % restarts)
	elif restarts == 0 and detail.is_empty():
		sub_parts.append("Перезапусков: 0")
	var sub := " · ".join(sub_parts) if not sub_parts.is_empty() else Kit.DASH
	Kit.say(c, sub, Rect2(ix, sub_y, iw, sub_h), u * 0.96, Kit.ink_for(fresh) if not sub_parts.is_empty() else Kit.DIM)


static func _full(c: Dictionary, body: Rect2, t: int, fresh: String, st: String, tone: Color, detail: String, restarts: int, widget: Dictionary, extra: Dictionary) -> void:
	var u := Kit.unit(c.area, t)
	var gap := u * 0.85
	var hero_h := body.size.y * 0.54
	var foot_h := u * 1.25
	var cards_h := body.size.y - hero_h - foot_h - gap * 1.6

	# Главная карточка состояния
	var hero := Rect2(body.position.x, body.position.y, body.size.x, hero_h)
	var wash := Kit.CARD.lerp(tone, 0.12 if fresh == "fresh" else 0.05)
	Kit.rect(c, hero, wash)
	Kit.rect(c, hero, tone * Color(1, 1, 1, 0.45), false, maxf(u * 0.06, 1.5))
	Kit.rect(c, Rect2(hero.position.x, hero.position.y, maxf(u * 0.28, 6.0), hero.size.y), tone)

	var pad := u * 1.30
	var ic_r := minf(u * 2.20, hero.size.y * 0.29)
	var ic_c := Vector2(hero.position.x + pad + ic_r + u * 0.30, hero.position.y + hero.size.y * 0.5)
	Kit.state_icon(c, ic_c, ic_r, st, tone)

	var wx := ic_c.x + ic_r + u * 1.35
	var ww := hero.position.x + hero.size.x - wx - pad
	var word: String = Kit.STATES.get(st, "Нет данных").to_upper()
	var word_h := hero.size.y * 0.56
	var word_y := hero.position.y + (hero.size.y - word_h) * 0.5
	Kit.say(c, word, Rect2(wx, word_y, ww, word_h), u * 3.35, tone)

	# Нижние две карточки: подробности + перезапуски
	var row_y := hero.position.y + hero.size.y + gap
	var det_w := body.size.x * 0.64 - gap * 0.5
	var rst_x := body.position.x + det_w + gap
	var rst_w := body.size.x - det_w - gap

	var det_card := Rect2(body.position.x, row_y, det_w, cards_h)
	Kit.rect(c, det_card, Kit.CARD)
	Kit.rect(c, det_card, Kit.BORDER, false, 1.0)
	var cpad := u * 0.85
	Kit.say(c, "ПОДРОБНОСТИ", Rect2(det_card.position.x + cpad, det_card.position.y + u * 0.55, det_card.size.x - cpad * 2.0, u * 1.0), u * 0.72, Kit.SOFT)
	Kit.say(c, detail if not detail.is_empty() else Kit.DASH, Rect2(det_card.position.x + cpad, det_card.position.y + u * 1.75, det_card.size.x - cpad * 2.0, maxf(det_card.size.y - u * 2.35, u * 1.0)), u * 1.50, Kit.ink_for(fresh) if not detail.is_empty() else Kit.DIM)

	var rst_card := Rect2(rst_x, row_y, rst_w, cards_h)
	var rst_tone := Kit.DIM
	if restarts >= 3:
		rst_tone = Kit.muted(Kit.RED, fresh)
	elif restarts >= 1:
		rst_tone = Kit.muted(Kit.AMBER, fresh)
	elif restarts == 0:
		rst_tone = Kit.ink_for(fresh)
	Kit.rect(c, rst_card, Kit.CARD)
	Kit.rect(c, rst_card, Kit.BORDER, false, 1.0)
	if restarts > 0:
		Kit.rect(c, Rect2(rst_card.position.x, rst_card.position.y, maxf(u * 0.16, 4.0), rst_card.size.y), rst_tone)
	Kit.say(c, "ПЕРЕЗАПУСКИ", Rect2(rst_card.position.x + cpad, rst_card.position.y + u * 0.55, rst_card.size.x - cpad * 2.0, u * 1.0), u * 0.72, Kit.SOFT)
	Kit.say(c, str(restarts) if restarts >= 0 else Kit.DASH, Rect2(rst_card.position.x + cpad, rst_card.position.y + u * 1.65, rst_card.size.x - cpad * 2.0, maxf(rst_card.size.y - u * 2.25, u * 1.0)), u * 2.15, rst_tone)

	# Строка метаданных внизу
	var foot_y := row_y + cards_h + gap * 0.6
	var meta: Array[String] = []
	var kind := Kit.clean(widget.get("kind", extra.get("kind", "")))
	if not kind.is_empty():
		meta.append(kind)
	var user := Kit.clean(widget.get("user", extra.get("user", "")))
	if not user.is_empty():
		meta.append("пользователь: " + user)
	var path := Kit.clean(widget.get("path", extra.get("path", "")))
	if not path.is_empty():
		meta.append(path)
	if not meta.is_empty():
		Kit.say(c, " · ".join(meta), Rect2(body.position.x, foot_y, body.size.x * 0.72, foot_h), u * 0.74, Kit.SOFT, HORIZONTAL_ALIGNMENT_LEFT, "middle")
	var full_stamp := Kit.stamp_of(widget, extra, false)
	if not full_stamp.is_empty():
		Kit.say(c, "Замер " + full_stamp, Rect2(body.position.x + body.size.x * 0.73, foot_y, body.size.x * 0.27, foot_h), u * 0.72, Kit.DIM, HORIZONTAL_ALIGNMENT_RIGHT)
