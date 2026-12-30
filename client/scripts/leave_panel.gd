extends "res://scripts/sheet.gd"
## Вопрос при сворачивании в трей.
## Показывается только когда есть что терять: идёт копирование файлов или открыты личные терминалы.
## Если терять нечего, ask() не открывает окно и сразу отдаёт chosen("tray").
## Опасные действия (прервать копирование/терминалы или полностью выйти) никогда не стоят под Enter по умолчанию.

## Ответ пользователя: "wait", "tray", "quit" или "stay".
signal chosen(what: String)

const Kit := preload("res://scripts/widgets/kit.gd")

const FIRST_HINT := "RootRunner свернулся в значок рядом с часами. Нажмите на него, чтобы открыть окно снова."

const CARD_BG := Color(0.058, 0.072, 0.092)
const CARD_BORDER := Color(0.17, 0.22, 0.28)
const WARN_BORDER := Color(0.86, 0.56, 0.24)
const DONE_BG := Color(0.055, 0.125, 0.095)
const DONE_BORDER := Color(0.32, 0.78, 0.56)
const INFO_BG := Color(0.048, 0.082, 0.106)
const INFO_BORDER := Color(0.22, 0.54, 0.64)
const TRACK_BG := Color(0.11, 0.15, 0.19)
const DANGER_RED := Color(0.96, 0.40, 0.34)
const PANEL_W := 680.0

var _ready_done := false
var _about := {"copies": [], "terminals": 0, "servers": 0, "sessions": 0}
var _had_copies := false
var _copies_finished := false
var _emitted := false

var _title: Label
var _subtitle: Label
var _done_banner: PanelContainer
var _done_label: Label
var _loss_card: PanelContainer
var _copies_box: VBoxContainer
var _copies_head: Label
var _copies_scroll: ScrollContainer
var _copies_list: VBoxContainer
var _copies_note: Label
var _terms_row: VBoxContainer
var _terms_label: Label
var _terms_note: Label
var _ai_banner: PanelContainer
var _ai_label: Label
var _btn_stay: Button
var _btn_wait: Button
var _btn_tray: Button
var _btn_quit: Button
var _foot: Label

## Пул строк копирования: переиспользуются при обновлениях и повторных открытиях без роста числа узлов.
var _copy_rows: Array[Dictionary] = []


## Простая полоса хода копирования с плавным краем.
class ProgressBarFlat extends Control:
	var ratio := 0.0:
		set(value):
			var next := clampf(value, 0.0, 1.0)
			if not is_equal_approx(ratio, next):
				ratio = next
				queue_redraw()
	var indeterminate := false:
		set(value):
			if indeterminate != value:
				indeterminate = value
				queue_redraw()
	var fill_color := GO

	func _init() -> void:
		custom_minimum_size = Vector2(0, 7)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		if r.size.x <= 1.0 or r.size.y <= 1.0:
			return
		var bg := StyleBoxFlat.new()
		bg.bg_color = TRACK_BG
		bg.set_corner_radius_all(3)
		draw_style_box(bg, r)
		var w := r.size.x * (0.35 if indeterminate else ratio)
		if w >= 2.0:
			var fg := StyleBoxFlat.new()
			fg.bg_color = fill_color
			fg.set_corner_radius_all(3)
			draw_style_box(fg, Rect2(Vector2.ZERO, Vector2(w, r.size.y)))


func setup(who: Node) -> void:
	if _ready_done:
		player = who
		return
	_ready_done = true
	_frame(who, PANEL_W)
	column.add_theme_constant_override("separation", 12)

	var head := VBoxContainer.new()
	head.add_theme_constant_override("separation", 4)
	column.add_child(head)
	_title = line(head, 24, INK, "Свернуть RootRunner в трей?")
	_subtitle = line(head, 15, SOFT, "3D-сцена выгрузится и перестанет нагружать видеокарту, а личные подключения закроются.")

	# Честный баннер, если копирование завершилось, пока окно было открыто.
	_done_banner = _card_box(DONE_BG, DONE_BORDER, 4, 12.0)
	_done_banner.visible = false
	column.add_child(_done_banner)
	_done_label = line(_done_banner, 15, DONE, "")

	# Блок «Что прервётся».
	_loss_card = _card_box(CARD_BG, WARN_BORDER, 4, 14.0)
	column.add_child(_loss_card)
	var loss_col := VBoxContainer.new()
	loss_col.add_theme_constant_override("separation", 10)
	_loss_card.add_child(loss_col)

	_copies_box = VBoxContainer.new()
	_copies_box.add_theme_constant_override("separation", 6)
	loss_col.add_child(_copies_box)
	_copies_head = line(_copies_box, 16, AMBER, "")
	_copies_list = VBoxContainer.new()
	_copies_list.add_theme_constant_override("separation", 6)
	_copies_scroll = scroll(_copies_box, _copies_list, 170.0, 28.0)
	_copies_note = line(_copies_box, 14, DIM, "Если прервать, недописанные файлы не останутся под настоящим именем.")

	_terms_row = VBoxContainer.new()
	_terms_row.add_theme_constant_override("separation", 2)
	loss_col.add_child(_terms_row)
	_terms_label = line(_terms_row, 16, INK, "")
	_terms_note = line(_terms_row, 14, SOFT, "Оболочки и запущенные в них интерактивные задачи будут прерваны.")

	# Блок «Что продолжит работать в трее».
	_ai_banner = _card_box(INFO_BG, INFO_BORDER, 4, 11.0)
	column.add_child(_ai_banner)
	_ai_label = line(_ai_banner, 14, SOFT, "")

	# Кнопки действий: безопасная «Вернуться» — первая и под фокусом по умолчанию.
	var actions := row(column, 8)
	_btn_stay = button(actions, "Вернуться", _choose.bind("stay"))
	_style_button(_btn_stay, Color(0.14, 0.24, 0.30), Color(0.32, 0.72, 0.84), INK)

	_btn_wait = button(actions, "Дождаться и свернуть", _choose.bind("wait"))
	_style_button(_btn_wait, Color(0.10, 0.16, 0.20), Color(0.28, 0.56, 0.66), INK)

	_btn_tray = button(actions, "Прервать и свернуть", _choose.bind("tray"))
	_style_button(_btn_tray, Color(0.19, 0.13, 0.08), WARN_BORDER, Color(1.0, 0.86, 0.68))

	var spacer := Control.new()
	spacer.size_flags_horizontal = SIZE_EXPAND_FILL
	spacer.mouse_filter = MOUSE_FILTER_IGNORE
	actions.add_child(spacer)

	_btn_quit = button(actions, "Полностью выйти", _choose.bind("quit"))
	_style_button(_btn_quit, Color(0.18, 0.08, 0.08), DANGER_RED, Color(1.0, 0.76, 0.72))

	_foot = line(column, 13, DIM, "← → / Tab  выбрать    Enter  подтвердить    Esc  вернуться")


## Нужно ли спрашивать пользователя перед сворачиванием в трей.
static func needs_ask(about: Dictionary) -> bool:
	var copies := _parse_copies(about.get("copies", []))
	var terminals := maxi(int(about.get("terminals", 0)), 0)
	return not copies.is_empty() or terminals > 0


## Короткая подсказка при первом молчаливом сворачивании в трей.
static func first_tray_hint() -> String:
	return FIRST_HINT


## Открывает вопрос при сворачивании. Если терять нечего — не открывает окно и сразу отдаёт chosen("tray").
## about: {copies: [{name, server, done, total}], terminals, servers, sessions}
func ask(about: Dictionary) -> void:
	var parsed := _parse(about)
	if not visible and not needs_ask(about) and not about.get("failed", false):
		_about = parsed
		chosen.emit("tray")
		return
	if visible:
		update(about)
		return
	_about = parsed
	_had_copies = not parsed.copies.is_empty()
	_copies_finished = false
	_emitted = false
	_apply_view()
	_fit_to_viewport()
	open(true)
	# Опасный ответ никогда не стоит под Enter: фокус всегда на безопасной «Вернуться».
	_btn_stay.grab_focus()


## Живое обновление хода копирования и счётчиков без сброса фокуса (если кнопка не скрылась).
func update(about: Dictionary) -> void:
	var parsed := _parse(about)
	var prev_had_copies: bool = not _about.copies.is_empty()
	_about = parsed
	if _had_copies and parsed.copies.is_empty():
		_copies_finished = true
	elif not parsed.copies.is_empty():
		_had_copies = true
		_copies_finished = false
	if not visible:
		return
	var wait_had_focus := _btn_wait.has_focus()
	_apply_view()
	if wait_had_focus and not _btn_wait.visible:
		# Копирование закончилось и кнопка «Дождаться» пропала: переводим фокус на безопасную «Вернуться».
		_btn_stay.grab_focus()
	elif prev_had_copies and parsed.copies.is_empty() and _btn_tray.has_focus():
		# Не меняем осознанный выбор пользователя, но обновляем подпись кнопки на месте.
		pass


func _apply_view() -> void:
	var copies: Array = _about.copies
	var has_copies := not copies.is_empty()
	var terms: int = _about.terminals
	var servers: int = _about.servers
	var sessions: int = _about.sessions
	var failed: bool = _about.failed
	var waiting: bool = _about.waiting and not failed

	if _copies_finished and not has_copies and terms <= 0:
		_title.text = "Копирование завершено — свернуть в трей?"
	elif has_copies and terms > 0:
		_title.text = "Идёт копирование и открыты терминалы"
	elif has_copies:
		_title.text = "Идёт копирование файлов"
	else:
		_title.text = "Открыты личные терминалы"

	_done_banner.visible = _copies_finished and not has_copies
	if _done_banner.visible:
		if terms > 0:
			_done_label.text = "Копирование файлов успешно завершено. При сворачивании закроются только открытые терминалы."
		else:
			_done_label.text = "Копирование файлов завершено — теперь можно свернуть RootRunner в трей без потерь."

	_loss_card.visible = has_copies or terms > 0
	_copies_box.visible = has_copies
	if has_copies:
		_copies_head.text = "Прервётся копирование (%d %s):" % [copies.size(), _plural_copy(copies.size())]
		_sync_copy_rows(copies)
		_copies_scroll.custom_minimum_size.y = clampf(float(copies.size()) * 44.0, 44.0, 170.0)

	_terms_row.visible = terms > 0
	if terms > 0:
		var srv_part := (" на %d %s" % [servers, _plural_srv_prep(servers)]) if servers > 0 else ""
		_terms_label.text = "Закроются личные терминалы: %d %s%s" % [terms, _plural_term(terms), srv_part]
		_terms_note.text = "Личные SSH-сеансы (включая оставленные в HOME) завершатся. Запущенные на сервере фоновые службы продолжат работу."

	if sessions > 0:
		_ai_label.text = "Подключения ИИ (%d) продолжат работать в трее. Кнопка «Полностью выйти» остановит и их." % sessions
	else:
		_ai_label.text = "В трее 3D-сцена выгружается, а RootRunner остаётся готов принимать подключения ИИ. «Полностью выйти» закрывает программу целиком."

	if not _about.running:
		_ai_label.text = "Шлюз ИИ не запущен. При сворачивании личные подключения закроются."
	if failed:
		_title.text = "Копирование не подтверждено"
		_done_banner.visible = false
		_ai_label.text = "Скопировано не всё или требуется решение. Вернитесь в «Файлы» и проверьте итог."
	elif waiting:
		_title.text = "Свернётся после подтверждения копирования"
	elif _about.quitting:
		_title.text = "Полностью выйти из RootRunner?"
	_btn_wait.visible = has_copies and not failed and not waiting
	if has_copies:
		_btn_tray.text = "Прервать и свернуть"
	elif terms > 0:
		_btn_tray.text = "Закрыть и свернуть"
	else:
		_btn_tray.text = "Свернуть в трей"

	_btn_quit.tooltip_text = ("Закроет программу и %d %s ИИ" % [sessions, _plural_conn(sessions)]) if sessions > 0 else "Полностью завершить RootRunner"


func _sync_copy_rows(copies: Array) -> void:
	while _copy_rows.size() < copies.size():
		_copy_rows.append(_make_copy_row())
	for i in _copy_rows.size():
		var row_rec: Dictionary = _copy_rows[i]
		var box: VBoxContainer = row_rec.box
		if i >= copies.size():
			box.visible = false
			continue
		box.visible = true
		var item: Dictionary = copies[i]
		var name_lbl: Label = row_rec.name
		var stat_lbl: Label = row_rec.stat
		var bar: ProgressBarFlat = row_rec.bar
		var title: String = item.name if item.name else "Файл"
		if item.server:
			title += "  ·  " + item.server
		name_lbl.text = title
		var done_v: int = item.done
		var total_v: int = item.total
		if total_v > 0:
			var pct := clampi(int(round(100.0 * float(done_v) / float(total_v))), 0, 100)
			stat_lbl.text = "%s / %s · %d%%" % [Kit.fmt_bytes(done_v), Kit.fmt_bytes(total_v), pct]
			bar.indeterminate = false
			bar.ratio = clampf(float(done_v) / float(total_v), 0.0, 1.0)
			bar.fill_color = DONE if pct >= 100 else GO
		else:
			stat_lbl.text = Kit.fmt_bytes(done_v) if done_v > 0 else "подготовка…"
			bar.indeterminate = true
			bar.fill_color = AMBER


func _make_copy_row() -> Dictionary:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 3)
	box.size_flags_horizontal = SIZE_EXPAND_FILL
	_copies_list.add_child(box)

	var top := row(box, 10)
	var name_lbl := _text("", 14, INK)
	name_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	name_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_lbl.clip_text = true
	top.add_child(name_lbl)

	var stat_lbl := _text("", 13, SOFT)
	stat_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	top.add_child(stat_lbl)

	var bar := ProgressBarFlat.new()
	box.add_child(bar)
	return {"box": box, "name": name_lbl, "stat": stat_lbl, "bar": bar}


func _fit_to_viewport() -> void:
	var vp := get_viewport()
	if vp == null:
		return
	var sz := vp.get_visible_rect().size
	if sz.x > 0.0:
		column.custom_minimum_size.x = minf(PANEL_W, maxf(520.0, sz.x - 100.0))


func _choose(what: String) -> void:
	if _emitted:
		return
	_emitted = true
	open(false)
	chosen.emit(what)


func _back() -> void:
	_choose("stay")


func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()
		return
	if event.is_action_pressed("ui_left") or event.is_action_pressed("ui_right"):
		var btns := _visible_buttons()
		if btns.size() > 1:
			var cur := btns.find(get_viewport().gui_get_focus_owner())
			if cur < 0:
				btns[0].grab_focus()
			else:
				var delta := 1 if event.is_action_pressed("ui_right") else -1
				btns[posmod(cur + delta, btns.size())].grab_focus()
			get_viewport().set_input_as_handled()
		return


func _visible_buttons() -> Array[Button]:
	var out: Array[Button] = []
	for b: Button in [_btn_stay, _btn_wait, _btn_tray, _btn_quit]:
		if b != null and b.visible and not b.disabled:
			out.append(b)
	return out


## Снимок состояния окна для проверок.
func state_snapshot() -> Dictionary:
	var focused := ""
	var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if owner == _btn_stay:
		focused = "stay"
	elif owner == _btn_wait:
		focused = "wait"
	elif owner == _btn_tray:
		focused = "tray"
	elif owner == _btn_quit:
		focused = "quit"
	return {
		"visible": visible,
		"title": _title.text if _title else "",
		"done_banner": _done_banner.visible if _done_banner else false,
		"done_text": _done_label.text if _done_label else "",
		"wait_visible": _btn_wait.visible if _btn_wait else false,
		"tray_text": _btn_tray.text if _btn_tray else "",
		"focused": focused,
		"copies_count": _about.copies.size(),
		"terminals": _about.terminals,
		"servers": _about.servers,
		"sessions": _about.sessions,
		"ai_text": _ai_label.text if _ai_label else "",
		"terms_text": _terms_label.text if _terms_label else "",
	}


static func _parse(about: Dictionary) -> Dictionary:
	return {
		"failed": about.get("failed", false),
		"waiting": about.get("waiting", false),
		"running": about.get("running", true),
		"quitting": about.get("quitting", false),
		"copies": _parse_copies(about.get("copies", [])),
		"terminals": maxi(int(about.get("terminals", 0)), 0),
		"servers": maxi(int(about.get("servers", 0)), 0),
		"sessions": maxi(int(about.get("sessions", 0)), 0),
	}


static func _parse_copies(raw: Variant) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not raw is Array:
		return out
	for entry: Variant in raw:
		if not entry is Dictionary:
			continue
		var d: Dictionary = entry
		var name := _clean_cap(d.get("name", ""), 96)
		var srv := _clean_cap(d.get("server", ""), 64)
		var done := maxi(int(d.get("done", 0)), 0)
		var total := maxi(int(d.get("total", 0)), 0)
		out.append({"name": name, "server": srv, "done": done, "total": total})
	return out


static func _clean_cap(value: Variant, max_len: int) -> String:
	var s := Kit.clean(value)
	return s.left(max_len).strip_edges() if s.length() > max_len else s


static func _card_box(bg: Color, border: Color, left_w: int, pad: float) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := _box(bg, 6, pad)
	sb.border_width_left = left_w
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.border_color = border
	p.add_theme_stylebox_override("panel", sb)
	return p


static func _style_button(btn: Button, bg: Color, edge: Color, fg: Color) -> void:
	for st: String in ["normal", "hover", "pressed"]:
		var mul := 1.0 if st == "normal" else (1.28 if st == "hover" else 1.45)
		var sb := _box(Color(minf(bg.r * mul, 1.0), minf(bg.g * mul, 1.0), minf(bg.b * mul, 1.0), 1.0), 6, 9)
		sb.content_margin_left = 14
		sb.content_margin_right = 14
		sb.set_border_width_all(1)
		sb.border_color = edge
		btn.add_theme_stylebox_override(st, sb)
	btn.add_theme_color_override("font_color", fg)
	btn.add_theme_color_override("font_hover_color", INK)
	btn.add_theme_color_override("font_focus_color", INK)
	btn.add_theme_color_override("font_pressed_color", INK)
	btn.add_theme_font_size_override("font_size", 15)


static func _plural_copy(n: int) -> String:
	var m100 := absi(n) % 100
	var m10 := absi(n) % 10
	if m100 >= 11 and m100 <= 14:
		return "передач"
	if m10 == 1:
		return "передача"
	if m10 >= 2 and m10 <= 4:
		return "передачи"
	return "передач"


static func _plural_term(n: int) -> String:
	var m100 := absi(n) % 100
	var m10 := absi(n) % 10
	if m100 >= 11 and m100 <= 14:
		return "терминалов"
	if m10 == 1:
		return "терминал"
	if m10 >= 2 and m10 <= 4:
		return "терминала"
	return "терминалов"


static func _plural_srv_prep(n: int) -> String:
	var m100 := absi(n) % 100
	var m10 := absi(n) % 10
	if m100 >= 11 and m100 <= 14:
		return "серверах"
	if m10 == 1:
		return "сервере"
	return "серверах"


static func _plural_conn(n: int) -> String:
	var m100 := absi(n) % 100
	var m10 := absi(n) % 10
	if m100 >= 11 and m100 <= 14:
		return "подключений"
	if m10 == 1:
		return "подключение"
	if m10 >= 2 and m10 <= 4:
		return "подключения"
	return "подключений"
