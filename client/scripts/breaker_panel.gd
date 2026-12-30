extends "res://scripts/sheet.gd"
## Окно рубильника: показывает цель, сервер, пользователя, состояние, свежесть,
## затрагиваемые объекты и предупреждения до действия, затем подтверждение удержанием 0,8 с.
## Ничего не отправляет на сервер: получает словари, наружу отдаёт только confirmed и refused.

signal confirmed(action: String)
signal refused()

const Kit := preload("res://scripts/widgets/kit.gd")

const HOLD_SEC := 0.8
const HOLD_USEC := 800000

const STAGE_CLOSED := "closed"
const STAGE_PLAN := "plan"
const STAGE_SENDING := "sending"
const STAGE_PROGRESS := "progress"
const STAGE_RESULT := "result"

const CARD_BG := Color(0.062, 0.078, 0.100)
const CARD_ACTIVE_BG := Color(0.118, 0.156, 0.204)
const CARD_BORDER := Color(0.175, 0.222, 0.278)
const DANGER_RED := Color(0.98, 0.34, 0.28)
const DANGER_BG := Color(0.17, 0.07, 0.07)
const WARN_BG := Color(0.16, 0.115, 0.055)
const RESTART_GOLD := Color(1.0, 0.78, 0.28)
const START_GREEN := Color(0.36, 0.92, 0.64)

const KIND_NAMES := {
	"unit": "Служба systemd",
	"container": "Контейнер Docker",
	"compose": "Сервис Compose",
	"process": "Процесс",
	"app": "Приложение",
}

const ACTION_INFO := {
	"start": {
		"title": "Запустить",
		"badge": "▲  ПУСК",
		"subtitle": "Включит объект и выведет его в работу",
		"progress": "Запускаем на сервере…",
		"hold": "Удерживайте 0,8 с · Запустить",
		"tone": START_GREEN,
		"danger": 1,
	},
	"restart": {
		"title": "Перезапустить",
		"badge": "↻  ПЕРЕЗАПУСК",
		"subtitle": "Остановит и сразу запустит снова",
		"progress": "Перезапускаем на сервере…",
		"hold": "Удерживайте 0,8 с · Перезапустить",
		"tone": RESTART_GOLD,
		"danger": 2,
	},
	"stop": {
		"title": "Остановить",
		"badge": "■  ОСТАНОВКА",
		"subtitle": "Выключит на сервере, рычаг уйдёт вниз",
		"progress": "Останавливаем на сервере…",
		"hold": "Удерживайте 0,8 с · Остановить",
		"tone": DANGER_RED,
		"danger": 3,
	},
}

const RESULT_INFO := {
	"done": {
		"title": "Выполнено",
		"body": "Действие завершено на сервере.",
		"next": "Проверьте состояние объекта на стойке или экране.",
		"tone": DONE,
	},
	"failed": {
		"title": "Не удалось выполнить",
		"body": "Сервер вернул отказ при выполнении команды.",
		"next": "Посмотрите подробности ниже и журнал службы, затем решите, нужен ли повтор.",
		"tone": DANGER_RED,
	},
	"denied": {
		"title": "Нет доступа",
		"body": "Этому пользователю запрещено управлять этим объектом.",
		"next": "Проверьте права редактора или войдите под учётной записью с нужными правами.",
		"tone": AMBER,
	},
	"needs_root": {
		"title": "Нужны права администратора",
		"body": "Для этого действия требуются права root или sudo без пароля.",
		"next": "Войдите под root или попросите администратора выдать права этому пользователю.",
		"tone": AMBER,
	},
	"protected": {
		"title": "Объект защищён",
		"body": "Системный или защищённый объект нельзя переключать через рубильник.",
		"next": "Действие заблокировано ради безопасности сервера. Управляйте им вручную в терминале.",
		"tone": STOP,
	},
	"changed": {
		"title": "Объект уже изменился",
		"body": "Пока окно было открыто, состояние или состав цели на сервере обновились.",
		"next": "Закройте окно, откройте рубильник заново и сверьте обновлённые сведения.",
		"tone": AMBER,
	},
	"missing": {
		"title": "Объект не найден",
		"body": "На сервере больше нет этой службы или контейнера.",
		"next": "Проверьте, не был ли объект удалён или переименован, и обновите привязку предмета.",
		"tone": SOFT,
	},
	"timeout": {
		"title": "Сервер не ответил вовремя",
		"body": "Время ожидания вышло, но команда могла продолжить работу на сервере.",
		"next": "Не повторяйте сразу — сначала проверьте текущее состояние объекта.",
		"tone": AMBER,
	},
	"unknown": {
		"title": "Итог неизвестен",
		"body": "Связь оборвалась, действие могло выполниться. Проверьте состояние.",
		"next": "Дождитесь восстановления связи и проверьте состояние перед повторным действием.",
		"tone": AMBER,
	},
	"unsent": {
		"title": "Не отправлено",
		"body": "Команда на сервер не ушла, там ничего не изменилось.",
		"next": "Откройте рубильник ещё раз, когда связь с сервером восстановится.",
		"tone": SOFT,
	},
}


## Маленький геометрический значок состояния или свежести (смысл не зависит от цвета).
class MiniBadge extends Control:
	var mode := "state" # "state" или "fresh"
	var code := "unknown"
	var tone := Color(0.72, 0.78, 0.84)

	func _init() -> void:
		custom_minimum_size = Vector2(18, 18)
		mouse_filter = MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := Kit.ctx(self, Rect2(Vector2.ZERO, size))
		var center := size * 0.5
		var r := minf(size.x, size.y) * 0.44
		if mode == "fresh":
			Kit.fresh_icon(c, center, r, code, tone)
		else:
			Kit.state_icon(c, center, r, code, tone)


## Механический узел рубильника в окне:
## - для stop/start: тяжёлый рычаг с прорезью, упорами ВКЛ/СТОП и штриховкой опасности для stop;
## - для restart: защитная откидная крышка над круглой кнопкой с круговой стрелкой.
class LeverConsole extends Control:
	signal hold_started
	signal hold_released

	var action := ""
	var progress := 0.0
	var holding := false
	var locked := false
	var disabled := false
	var hovered := false

	func _init() -> void:
		custom_minimum_size = Vector2(276, 300)
		mouse_filter = MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_ENTER:
			hovered = true
			queue_redraw()
		elif what == NOTIFICATION_MOUSE_EXIT:
			hovered = false
			queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if disabled or locked:
			return
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				hold_started.emit()
				accept_event()
			else:
				hold_released.emit()
				accept_event()

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		var font := ThemeDB.fallback_font
		var is_stop := action == "stop"
		var is_restart := action == "restart"
		var is_start := action == "start"
		var accent: Color = DANGER_RED if is_stop else (RESTART_GOLD if is_restart else (START_GREEN if is_start else DIM))

		# Стальной корпус щитка.
		var bg := Color(0.052, 0.064, 0.082)
		var border := accent if (holding or locked) else (CHOSEN if (hovered and not disabled) else CARD_BORDER)
		draw_rect(r, bg, true)
		draw_rect(r.grow(-1.0), border, false, 2.5 if (holding or locked or hovered) else 1.5)

		# Четыре винта по углам (с зазором от внутренней таблички).
		var bolt_c := Color(0.28, 0.34, 0.42)
		for bx: float in [10.0, size.x - 10.0]:
			for by: float in [10.0, size.y - 10.0]:
				draw_circle(Vector2(bx, by), 3.0, bolt_c, true, -1.0, true)

		# Верхняя табличка типа механизма (различает форму и смысл без цвета).
		var head_rect := Rect2(24.0, 14.0, size.x - 48.0, 30.0)
		draw_rect(head_rect, Color(0.085, 0.105, 0.132), true)
		draw_rect(head_rect, accent.darkened(0.35), false, 1.0)
		var top_txt := "РЫЧАГ · ОСТАНОВКА" if is_stop else ("КНОПКА ПОД КРЫШКОЙ" if is_restart else ("РЫЧАГ · ЗАПУСК" if is_start else "НЕТ ДЕЙСТВИЙ"))
		_center_text(font, top_txt, Vector2(size.x * 0.5, 34.0), 14, accent if not disabled else DIM)

		# Центральная механическая зона.
		var mech := Rect2(18.0, 56.0, size.x - 36.0, size.y - 134.0)
		if is_restart:
			_draw_restart_button(mech, font, accent)
		else:
			_draw_throw_lever(mech, font, accent, is_stop, is_start)

		# Нижняя шкала удержания (0..0,8 с).
		var bar_y := size.y - 66.0
		var bar := Rect2(18.0, bar_y, size.x - 36.0, 14.0)
		draw_rect(bar, Color(0.11, 0.14, 0.18), true)
		if progress > 0.005:
			var fill := Rect2(bar.position, Vector2(bar.size.x * clampf(progress, 0.0, 1.0), bar.size.y))
			draw_rect(fill, accent, true)
		draw_rect(bar, border.darkened(0.2), false, 1.0)

		var status_txt := ""
		var sub_txt := ""
		if disabled:
			status_txt = "Действий нет"
			sub_txt = ""
		elif locked:
			status_txt = "Подтверждено"
			sub_txt = "Отправляем команду…"
		elif holding:
			var held_sec := clampf(progress * HOLD_SEC, 0.0, HOLD_SEC)
			status_txt = "%s / 0,8 с  (%d %%)" % [("%.1f" % held_sec).replace(".", ","), roundi(progress * 100.0)]
			sub_txt = "Отпустите раньше — вернётся обратно"
		else:
			status_txt = "Удерживайте 0,8 с"
			sub_txt = "Мышью здесь, Пробел или Enter"
		_center_text(font, status_txt, Vector2(size.x * 0.5, bar_y + 33.0), 15, INK if (holding or locked) else accent)
		if not sub_txt.is_empty():
			_center_text(font, sub_txt, Vector2(size.x * 0.5, bar_y + 52.0), 12, SOFT)

	func _draw_throw_lever(mech: Rect2, font: Font, accent: Color, is_stop: bool, is_start: bool) -> void:
		var cx := mech.position.x + mech.size.x * 0.5
		var zone_h := 24.0
		var top_zone := Rect2(mech.position.x + 4.0, mech.position.y + 2.0, mech.size.x - 8.0, zone_h)
		var bot_zone := Rect2(mech.position.x + 4.0, mech.end.y - zone_h - 2.0, mech.size.x - 8.0, zone_h)

		# Верхняя зона «ВКЛ ▲» и нижняя зона «СТОП ■» (для остановки — с диагональной штриховкой опасности).
		if is_start:
			draw_rect(top_zone, Color(0.06, 0.17, 0.12, 0.90), true)
			draw_rect(top_zone, START_GREEN.darkened(0.15), false, 1.5)
		else:
			draw_rect(top_zone, Color(0.075, 0.095, 0.120, 0.80), true)
			draw_rect(top_zone, CARD_BORDER, false, 1.0)

		if is_stop:
			draw_rect(bot_zone, Color(0.20, 0.06, 0.06, 0.92), true)
			var stripe_x := bot_zone.position.x - zone_h
			while stripe_x < bot_zone.end.x + zone_h:
				var x0 := clampf(stripe_x, bot_zone.position.x, bot_zone.end.x)
				var x1 := clampf(stripe_x + zone_h * 0.85, bot_zone.position.x, bot_zone.end.x)
				draw_line(Vector2(x0, bot_zone.end.y), Vector2(x1, bot_zone.position.y), Color(0.98, 0.36, 0.28, 0.32), 5.0, true)
				stripe_x += 16.0
			draw_rect(bot_zone, DANGER_RED.darkened(0.10), false, 1.5)
		else:
			draw_rect(bot_zone, Color(0.075, 0.095, 0.120, 0.80), true)
			draw_rect(bot_zone, CARD_BORDER, false, 1.0)

		_center_text(font, "▲  ВКЛ" + ("  (цель)" if is_start else ""), Vector2(cx, top_zone.position.y + 17.0), 13, START_GREEN if is_start else SOFT)
		_center_text(font, "■  СТОП" + ("  (вниз)" if is_stop else ""), Vector2(cx, bot_zone.position.y + 17.0), 13, DANGER_RED if is_stop else SOFT)

		# Прорезь хода рычага строго между верхней и нижней зонами (без накладок).
		var slot_top := top_zone.end.y + 8.0
		var slot_bot := bot_zone.position.y - 8.0
		var slot_h := maxf(slot_bot - slot_top, 44.0)
		var slot := Rect2(cx - 16.0, slot_top, 32.0, slot_h)
		draw_rect(slot, Color(0.018, 0.024, 0.032), true)
		draw_rect(slot.grow(3.0), Color(0.28, 0.34, 0.42), false, 2.0)

		# Направляющие шевроны движения внутри прорези.
		var dir_sign := 1.0 if is_stop else -1.0
		var mid_y := (slot_top + slot_bot) * 0.5
		var step_y := minf(18.0, slot_h * 0.22)
		for k: int in [-1, 0, 1]:
			var cy := mid_y + float(k) * step_y
			var col := accent.lerp(Color(0.25, 0.30, 0.36), 0.42)
			draw_polyline(PackedVector2Array([
				Vector2(cx - 7.0, cy - 4.0 * dir_sign),
				Vector2(cx, cy + 4.0 * dir_sign),
				Vector2(cx + 7.0, cy - 4.0 * dir_sign),
			]), col, 2.0, true)

		# Положение Т-образной рукоятки (с порогом в середине хода).
		var eased := progress * progress * (3.0 - 2.0 * progress)
		var pad_y := minf(15.0, slot_h * 0.24)
		var start_y := slot_top + pad_y if is_stop else (slot_bot - pad_y if is_start else mid_y)
		var end_y := slot_bot - pad_y if is_stop else (slot_top + pad_y if is_start else mid_y)
		var handle_y := lerpf(start_y, end_y, eased)

		# Стальные тяги от оси до рукоятки.
		for sx: float in [-11.0, 11.0]:
			draw_line(Vector2(cx + sx, mid_y), Vector2(cx + sx, handle_y), Color(0.56, 0.62, 0.69), 4.5, true)

		# Массивная Т-образная рукоятка с латунными торцами и рифлением.
		var grip_w := clampf(mech.size.x * 0.48, 92.0, 122.0)
		var grip_h := 26.0
		var grip := Rect2(cx - grip_w * 0.5, handle_y - grip_h * 0.5, grip_w, grip_h)
		var grip_color := Color(0.76, 0.19, 0.16) if is_stop else (Color(0.18, 0.64, 0.44) if is_start else Color(0.32, 0.38, 0.45))
		if holding or locked:
			grip_color = grip_color.lightened(0.14)
		draw_rect(grip, grip_color, true)
		draw_rect(grip, Color(0.95, 0.96, 0.98, 0.45), false, 1.5)
		var brass := Color(0.78, 0.56, 0.28)
		draw_rect(Rect2(grip.position.x - 8.0, grip.position.y + 2.0, 8.0, grip.size.y - 4.0), brass, true)
		draw_rect(Rect2(grip.end.x, grip.position.y + 2.0, 8.0, grip.size.y - 4.0), brass, true)
		for frac: float in [-0.28, -0.14, 0.14, 0.28]:
			var gx := cx + grip_w * frac
			draw_line(Vector2(gx, grip.position.y + 3.0), Vector2(gx, grip.end.y - 3.0), Color(0.08, 0.10, 0.12, 0.65), 3.0, true)

	func _draw_restart_button(mech: Rect2, font: Font, accent: Color) -> void:
		var usable_h := maxf(mech.size.y - 22.0, 80.0)
		var center := Vector2(mech.position.x + mech.size.x * 0.5, mech.position.y + usable_h * 0.5 + 2.0)
		var outer_r := clampf(minf(mech.size.x * 0.30, usable_h * 0.34), 28.0, 56.0)

		# Круглый защитный колодец вокруг кнопки.
		draw_circle(center, outer_r + 10.0, Color(0.15, 0.18, 0.23), true, -1.0, true)
		draw_circle(center, outer_r + 10.0, Color(0.36, 0.42, 0.50), false, 2.0, true)
		draw_circle(center, outer_r + 3.0, Color(0.025, 0.032, 0.042), true, -1.0, true)

		# Дуга прогресса вокруг колодца.
		if progress > 0.005:
			draw_arc(center, outer_r + 13.0, -PI * 0.5, -PI * 0.5 + TAU * clampf(progress, 0.0, 1.0), 40, accent, 4.0, true)

		# Сама круглая кнопка перезапуска (вдавливается во второй половине удержания).
		var btn_t := clampf((progress - 0.42) / 0.58, 0.0, 1.0)
		var btn_r := lerpf(outer_r - 2.0, outer_r - 6.0, btn_t)
		var btn_col := Color(0.76, 0.46, 0.12).lerp(Color(1.0, 0.78, 0.24), clampf(progress, 0.0, 1.0))
		draw_circle(center, btn_r, btn_col, true, -1.0, true)
		draw_circle(center, btn_r, Color(1.0, 0.92, 0.72, 0.65), false, 2.0, true)

		# Геометрическая круговая стрелка ↻ внутри кнопки.
		var icon_r := btn_r * 0.46
		draw_arc(center, icon_r, -PI * 0.72, PI * 0.85, 24, Color(0.08, 0.06, 0.04), 3.4, true)
		var tip := center + Vector2.from_angle(-PI * 0.72) * icon_r
		draw_colored_polygon(PackedVector2Array([
			tip + Vector2(-7.0, -3.0),
			tip + Vector2(6.0, -7.0),
			tip + Vector2(3.0, 6.0),
		]), Color(0.08, 0.06, 0.04))

		# Откидная прозрачная защитная крышка (открывается вверх при 0..0.45 удержания).
		var cover_t := clampf(progress / 0.45, 0.0, 1.0)
		var eased := cover_t * cover_t * (3.0 - 2.0 * cover_t)
		var hinge_y := center.y - outer_r - 12.0
		var full_h := (outer_r + 12.0) * 2.0
		var cover_h := lerpf(full_h, 12.0, eased)
		var cover_w := (outer_r + 15.0) * 2.0
		var cover := Rect2(center.x - cover_w * 0.5, hinge_y, cover_w, cover_h)

		# Петля сверху.
		draw_rect(Rect2(center.x - 28.0, hinge_y - 4.0, 56.0, 7.0), Color(0.46, 0.52, 0.60), true)
		# Прозрачное стекло крышки и рамка.
		draw_rect(cover, Color(0.68, 0.82, 0.94, lerpf(0.24, 0.14, eased)), true)
		draw_rect(cover, Color(0.84, 0.64, 0.24, 0.85), false, 2.0)
		# Язычок подъёма крышки.
		draw_rect(Rect2(center.x - 22.0, cover.end.y - 5.0, 44.0, 8.0), accent, true)

		var phase_txt := "Крышка открыта — жмём…" if cover_t >= 0.95 else ("Поднимаем крышку…" if progress > 0.02 else "Под защитной крышкой")
		_center_text(font, phase_txt, Vector2(center.x, mech.end.y - 3.0), 12, SOFT)

	func _center_text(font: Font, text: String, pt: Vector2, px: int, color: Color) -> void:
		if text.is_empty():
			return
		var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, px).x
		draw_string(font, Vector2(pt.x - w * 0.5, pt.y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, px, color)


## Крупный геометрический значок итога или хода работы (для 9 исходов + спиннер).
class OutcomeEmblem extends Control:
	var kind := "unknown"
	var tone := Color(1.0, 0.70, 0.32)
	var spin := 0.0

	func _init() -> void:
		custom_minimum_size = Vector2(56, 56)
		mouse_filter = MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := size * 0.5
		var r := minf(size.x, size.y) * 0.42
		var w := 3.4
		match kind:
			"progress":
				draw_arc(c, r, 0.0, TAU, 36, Color(0.16, 0.22, 0.28), w, true)
				draw_arc(c, r, spin, spin + PI * 1.15, 28, tone, w + 0.6, true)
			"done":
				draw_circle(c, r, tone, false, w, true)
				draw_polyline(PackedVector2Array([
					c + Vector2(-r * 0.42, r * 0.04),
					c + Vector2(-r * 0.08, r * 0.36),
					c + Vector2(r * 0.46, -r * 0.34),
				]), tone, w + 0.6, true)
			"failed":
				draw_circle(c, r, tone, false, w, true)
				var d := r * 0.42
				draw_line(c + Vector2(-d, -d), c + Vector2(d, d), tone, w + 0.4, true)
				draw_line(c + Vector2(d, -d), c + Vector2(-d, d), tone, w + 0.4, true)
			"denied":
				var ctx := Kit.ctx(self, Rect2(Vector2.ZERO, size))
				Kit.fresh_icon(ctx, c, r * 0.92, "denied", tone)
			"needs_root":
				# Щит с ключом / замком.
				var shield := PackedVector2Array([
					c + Vector2(0.0, -r),
					c + Vector2(r * 0.82, -r * 0.58),
					c + Vector2(r * 0.72, r * 0.28),
					c + Vector2(0.0, r),
					c + Vector2(-r * 0.72, r * 0.28),
					c + Vector2(-r * 0.82, -r * 0.58),
					c + Vector2(0.0, -r),
				])
				draw_polyline(shield, tone, w, true)
				draw_circle(c + Vector2(0.0, -r * 0.14), r * 0.22, tone, false, w * 0.8, true)
				draw_line(c + Vector2(0.0, r * 0.08), c + Vector2(0.0, r * 0.48), tone, w * 0.8, true)
			"protected":
				# Щит с диагональной полосой запрета.
				var shield := PackedVector2Array([
					c + Vector2(0.0, -r),
					c + Vector2(r * 0.82, -r * 0.58),
					c + Vector2(r * 0.72, r * 0.28),
					c + Vector2(0.0, r),
					c + Vector2(-r * 0.72, r * 0.28),
					c + Vector2(-r * 0.82, -r * 0.58),
					c + Vector2(0.0, -r),
				])
				draw_polyline(shield, tone, w, true)
				draw_line(c + Vector2(-r * 0.36, r * 0.32), c + Vector2(r * 0.36, -r * 0.36), tone, w, true)
			"changed":
				# Две дуги обновления + восклицание.
				draw_arc(c, r * 0.88, -PI * 0.8, -PI * 0.1, 18, tone, w, true)
				draw_arc(c, r * 0.88, PI * 0.2, PI * 0.9, 18, tone, w, true)
				draw_line(c + Vector2(0.0, -r * 0.30), c + Vector2(0.0, r * 0.12), tone, w, true)
				draw_circle(c + Vector2(0.0, r * 0.34), 2.4, tone, true)
			"missing":
				# Пустой контур с вопросительным знаком.
				var s := r * 1.56
				draw_rect(Rect2(c - Vector2(s, s) * 0.5, Vector2(s, s)), tone, false, w)
				var font := ThemeDB.fallback_font
				var q := "?"
				var qw := font.get_string_size(q, HORIZONTAL_ALIGNMENT_LEFT, -1, 26).x
				draw_string(font, Vector2(c.x - qw * 0.5, c.y + 9.0), q, HORIZONTAL_ALIGNMENT_LEFT, -1, 26, tone)
			"timeout":
				# Циферблат часов.
				draw_circle(c, r, tone, false, w, true)
				draw_line(c, c + Vector2(0.0, -r * 0.55), tone, w, true)
				draw_line(c, c + Vector2(r * 0.44, r * 0.16), tone, w, true)
			_:
				# unknown: треугольник с вопросом (ни галочка успеха, ни крест ошибки).
				var tri := PackedVector2Array([
					c + Vector2(0.0, -r * 0.94),
					c + Vector2(r * 0.94, r * 0.78),
					c + Vector2(-r * 0.94, r * 0.78),
					c + Vector2(0.0, -r * 0.94),
				])
				draw_polyline(tri, tone, w, true)
				var font := ThemeDB.fallback_font
				var q := "?"
				var qw := font.get_string_size(q, HORIZONTAL_ALIGNMENT_LEFT, -1, 24).x
				draw_string(font, Vector2(c.x - qw * 0.5, c.y + 12.0), q, HORIZONTAL_ALIGNMENT_LEFT, -1, 24, tone)


var _stage := STAGE_CLOSED
var _plan: Dictionary = {}
var _actions: Array[String] = []
var _selected_action := ""
var _active_action := ""

var _holding := false
var _hold_source := "" # "mouse" или "key"
var _hold_key := 0
var _hold_start_usec := 0
var _hold_part := 0.0
var _visual_part := 0.0
var _dispatched := false
var _blocked_keys: Dictionary = {}
var _blocked_mouse := false
var _action_cards: Array[PanelContainer] = []

## Общая шапка контекста (видна во всех стадиях).
var _kind_badge: Label
var _state_icon: MiniBadge
var _state_label: Label
var _fresh_icon: MiniBadge
var _fresh_label: Label
var _target_title: Label
var _target_full_box: PanelContainer
var _target_full_label: Label
var _context_label: Label
var _root_badge: Label

## Стадия 1: план и удержание.
var _plan_view: HBoxContainer
var _actions_box: VBoxContainer
var _details_scroll: ScrollContainer
var _details_col: VBoxContainer
var _touches_card: PanelContainer
var _touches_list: VBoxContainer
var _warnings_card: PanelContainer
var _warnings_list: VBoxContainer
var _lever: LeverConsole

## Стадия 2: выполнение.
var _progress_view: PanelContainer
var _progress_emblem: OutcomeEmblem
var _progress_title: Label
var _progress_note: Label

## Стадия 3: итог.
var _result_view: PanelContainer
var _result_emblem: OutcomeEmblem
var _result_title: Label
var _result_body: Label
var _result_next: Label
var _result_detail_box: PanelContainer
var _result_detail_label: Label

## Нижняя строка.
var _foot_hint: Label
var _close_btn: Button


func setup(who: Node) -> void:
	_frame(who)
	column.add_theme_constant_override("separation", 12)

	# 1. Шапка: тип, состояние, свежесть + крупное имя цели + сервер и пользователь.
	var meta_row := row(column, 10)
	meta_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_kind_badge = _text("", 13, GO)
	_kind_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.07, 0.14, 0.19), GO))
	meta_row.add_child(_kind_badge)

	var state_pill := _pill_row(meta_row)
	_state_icon = MiniBadge.new()
	_state_icon.mode = "state"
	state_pill.add_child(_state_icon)
	_state_label = _text("", 14, INK)
	state_pill.add_child(_state_label)

	var fresh_pill := _pill_row(meta_row)
	_fresh_icon = MiniBadge.new()
	_fresh_icon.mode = "fresh"
	fresh_pill.add_child(_fresh_icon)
	_fresh_label = _text("", 14, SOFT)
	fresh_pill.add_child(_fresh_label)

	_target_title = _text("", 26, INK)
	_target_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_target_title.clip_text = true
	_target_title.mouse_filter = MOUSE_FILTER_PASS
	column.add_child(_target_title)

	# Полное имя цели, если заголовок был обрезан многоточием (доступно для чтения без наведения мыши).
	_target_full_box = PanelContainer.new()
	_target_full_box.add_theme_stylebox_override("panel", _card_style(Color(0.045, 0.058, 0.076), CARD_BORDER, 5, 7))
	_target_full_box.visible = false
	var full_scroll := ScrollContainer.new()
	full_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	full_scroll.custom_minimum_size = Vector2(0, 42)
	var full_inner := VBoxContainer.new()
	full_inner.size_flags_horizontal = SIZE_EXPAND_FILL
	_target_full_label = line(full_inner, 14, SOFT, "")
	_target_full_label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	_target_full_label.size_flags_horizontal = SIZE_EXPAND_FILL
	full_scroll.add_child(full_inner)
	_target_full_box.add_child(full_scroll)
	column.add_child(_target_full_box)

	var who_row := row(column, 10)
	who_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_context_label = _text("", 16, SOFT)
	_context_label.size_flags_horizontal = SIZE_EXPAND_FILL
	_context_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_context_label.clip_text = true
	_context_label.mouse_filter = MOUSE_FILTER_PASS
	who_row.add_child(_context_label)
	_root_badge = _text("", 13, AMBER)
	_root_badge.add_theme_stylebox_override("normal", _pill_style(WARN_BG, AMBER))
	who_row.add_child(_root_badge)

	column.add_child(HSeparator.new())

	# 2. Основная область плана (левая колонка: выбор действия, touches, warnings; правая: рычаг).
	_plan_view = row(column, 18)
	_plan_view.size_flags_horizontal = SIZE_EXPAND_FILL
	_plan_view.size_flags_vertical = SIZE_EXPAND_FILL

	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = SIZE_EXPAND_FILL
	left_col.size_flags_vertical = SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.45
	left_col.add_theme_constant_override("separation", 8)
	_plan_view.add_child(left_col)

	left_col.add_child(_text("Выберите действие", 15, SOFT))
	_actions_box = VBoxContainer.new()
	_actions_box.add_theme_constant_override("separation", 6)
	left_col.add_child(_actions_box)

	_details_scroll = ScrollContainer.new()
	_details_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_details_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	_details_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	left_col.add_child(_details_scroll)

	var details_pad := MarginContainer.new()
	details_pad.size_flags_horizontal = SIZE_EXPAND_FILL
	details_pad.add_theme_constant_override("margin_right", 8)
	_details_scroll.add_child(details_pad)

	_details_col = VBoxContainer.new()
	_details_col.size_flags_horizontal = SIZE_EXPAND_FILL
	_details_col.add_theme_constant_override("separation", 8)
	details_pad.add_child(_details_col)

	_touches_card = PanelContainer.new()
	_touches_card.add_theme_stylebox_override("panel", _card_style(CARD_BG, CARD_BORDER, 7, 10))
	_touches_card.size_flags_horizontal = SIZE_EXPAND_FILL
	var t_col := VBoxContainer.new()
	t_col.add_theme_constant_override("separation", 4)
	t_col.add_child(_text("Что будет затронуто", 15, INK))
	_touches_list = VBoxContainer.new()
	_touches_list.add_theme_constant_override("separation", 2)
	t_col.add_child(_touches_list)
	_touches_card.add_child(t_col)
	_details_col.add_child(_touches_card)

	_warnings_card = PanelContainer.new()
	_warnings_card.add_theme_stylebox_override("panel", _card_style(WARN_BG, AMBER.darkened(0.15), 7, 10))
	_warnings_card.size_flags_horizontal = SIZE_EXPAND_FILL
	var w_col := VBoxContainer.new()
	w_col.add_theme_constant_override("separation", 4)
	w_col.add_child(_text("⚠  Предупреждения", 15, AMBER))
	_warnings_list = VBoxContainer.new()
	_warnings_list.add_theme_constant_override("separation", 3)
	w_col.add_child(_warnings_list)
	_warnings_card.add_child(w_col)
	_details_col.add_child(_warnings_card)

	# Правая колонка: интерактивный рычаг/кнопка удержания.
	var right_col := VBoxContainer.new()
	right_col.size_flags_horizontal = SIZE_EXPAND_FILL
	right_col.size_flags_vertical = SIZE_EXPAND_FILL
	right_col.size_flags_stretch_ratio = 1.0
	right_col.alignment = BoxContainer.ALIGNMENT_CENTER
	_plan_view.add_child(right_col)

	_lever = LeverConsole.new()
	_lever.size_flags_horizontal = SIZE_EXPAND_FILL
	_lever.size_flags_vertical = SIZE_EXPAND_FILL
	_lever.hold_started.connect(_on_mouse_hold_start)
	_lever.hold_released.connect(_on_mouse_hold_release)
	right_col.add_child(_lever)

	# 3. Экран выполнения (show_progress).
	_progress_view = PanelContainer.new()
	_progress_view.add_theme_stylebox_override("panel", _card_style(CARD_BG, CARD_BORDER, 8, 26))
	_progress_view.size_flags_horizontal = SIZE_EXPAND_FILL
	_progress_view.size_flags_vertical = SIZE_EXPAND_FILL
	_progress_view.visible = false
	var prog_center := CenterContainer.new()
	prog_center.size_flags_horizontal = SIZE_EXPAND_FILL
	prog_center.size_flags_vertical = SIZE_EXPAND_FILL
	var prog_col := VBoxContainer.new()
	prog_col.custom_minimum_size.x = 560
	prog_col.alignment = BoxContainer.ALIGNMENT_CENTER
	prog_col.add_theme_constant_override("separation", 12)
	_progress_emblem = OutcomeEmblem.new()
	_progress_emblem.kind = "progress"
	_progress_emblem.size_flags_horizontal = SIZE_SHRINK_CENTER
	prog_col.add_child(_progress_emblem)
	_progress_title = line(prog_col, 22, INK, "")
	_progress_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_progress_note = line(prog_col, 16, SOFT, "Окно можно закрыть — действие на сервере продолжится и не отменится.")
	_progress_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	prog_center.add_child(prog_col)
	_progress_view.add_child(prog_center)
	column.add_child(_progress_view)

	# 4. Экран итога (show_result).
	_result_view = PanelContainer.new()
	_result_view.add_theme_stylebox_override("panel", _card_style(CARD_BG, CARD_BORDER, 8, 22))
	_result_view.size_flags_horizontal = SIZE_EXPAND_FILL
	_result_view.size_flags_vertical = SIZE_EXPAND_FILL
	_result_view.visible = false
	var res_col := VBoxContainer.new()
	res_col.size_flags_horizontal = SIZE_EXPAND_FILL
	res_col.size_flags_vertical = SIZE_EXPAND_FILL
	res_col.add_theme_constant_override("separation", 12)
	var res_head := row(res_col, 16)
	res_head.alignment = BoxContainer.ALIGNMENT_CENTER
	_result_emblem = OutcomeEmblem.new()
	_result_emblem.size_flags_vertical = SIZE_SHRINK_CENTER
	res_head.add_child(_result_emblem)
	var res_titles := VBoxContainer.new()
	res_titles.size_flags_horizontal = SIZE_EXPAND_FILL
	res_titles.add_theme_constant_override("separation", 4)
	_result_title = line(res_titles, 23, INK, "")
	_result_body = line(res_titles, 17, INK, "")
	res_head.add_child(res_titles)

	var next_card := PanelContainer.new()
	next_card.add_theme_stylebox_override("panel", _card_style(Color(0.048, 0.062, 0.082), CARD_BORDER, 6, 12))
	var next_col := VBoxContainer.new()
	next_col.add_theme_constant_override("separation", 4)
	next_col.add_child(_text("Что делать дальше", 14, SOFT))
	_result_next = line(next_col, 16, INK, "")
	next_card.add_child(next_col)
	res_col.add_child(next_card)

	_result_detail_box = PanelContainer.new()
	_result_detail_box.add_theme_stylebox_override("panel", _card_style(Color(0.036, 0.046, 0.060), CARD_BORDER, 6, 10))
	_result_detail_box.size_flags_vertical = SIZE_EXPAND_FILL
	_result_detail_box.visible = false
	var det_wrap := VBoxContainer.new()
	det_wrap.add_theme_constant_override("separation", 4)
	det_wrap.add_child(_text("Подробности", 14, SOFT))
	var det_scroll := ScrollContainer.new()
	det_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	det_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	det_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	var det_inner := VBoxContainer.new()
	det_inner.size_flags_horizontal = SIZE_EXPAND_FILL
	_result_detail_label = line(det_inner, 14, SOFT, "")
	_result_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	det_scroll.add_child(det_inner)
	det_wrap.add_child(det_scroll)
	_result_detail_box.add_child(det_wrap)
	res_col.add_child(_result_detail_box)
	_result_view.add_child(res_col)
	column.add_child(_result_view)

	# 5. Нижняя полоса.
	var foot := row(column, 12)
	foot.alignment = BoxContainer.ALIGNMENT_CENTER
	_foot_hint = line(foot, 14, SOFT, "")
	_foot_hint.size_flags_horizontal = SIZE_EXPAND_FILL
	_close_btn = button(foot, "Отмена   Esc", _back, false)
	set_process(false)


func _ready() -> void:
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	var win := get_window()
	if win != null and not win.focus_exited.is_connected(_on_window_focus_lost):
		win.focus_exited.connect(_on_window_focus_lost)
	_fit()


func _on_window_focus_lost() -> void:
	_cancel_hold(true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		_cancel_hold(true)
	elif what == NOTIFICATION_VISIBILITY_CHANGED and not visible:
		_cancel_hold(true)


## Показывает план действия до его запуска и ждёт удержания 0,8 с.
func show_plan(plan: Dictionary) -> void:
	_plan = plan.duplicate(true)
	_dispatched = false
	_stage = STAGE_PLAN
	_cancel_hold()
	_visual_part = 0.0
	_dispatched = false
	_active_action = ""
	_stage = STAGE_PLAN
	_capture_held_at_open()

	_apply_header(_plan)
	_rebuild_actions(_plan.get("actions", []))
	_tell_action()

	_sync_stage_ui()
	_fit()
	open(true)
	set_process(true)


## Переводит окно в режим выполнения. Повторная отправка невозможна; окно можно закрыть без отмены действия.
func show_progress(action: String) -> void:
	_cancel_hold()
	_dispatched = true
	_stage = STAGE_PROGRESS
	_active_action = _norm_action(action)
	var info: Dictionary = ACTION_INFO.get(_active_action, {})
	_progress_title.text = info.get("progress", "Выполняем действие на сервере…")
	_progress_emblem.tone = info.get("tone", GO)
	_progress_emblem.spin = 0.0
	_progress_emblem.queue_redraw()
	_sync_stage_ui()
	_fit()
	open(true)
	set_process(true)


## Показывает итог операции с понятной фразой и следующим шагом. about — шапка с целью и новым состоянием.
func show_result(result: Dictionary, about := {}) -> void:
	if about:
		_plan = about.duplicate(true)
		_apply_header(_plan)
	_cancel_hold()
	_dispatched = true
	_stage = STAGE_RESULT
	var kind := Kit.clean(result.get("kind", "")).to_lower()
	if not RESULT_INFO.has(kind):
		kind = "unknown"
	var info: Dictionary = RESULT_INFO[kind]
	var tone: Color = info.tone

	_result_emblem.kind = kind
	_result_emblem.tone = tone
	_result_emblem.queue_redraw()
	_result_title.text = info.title
	_result_title.add_theme_color_override("font_color", tone)
	_result_body.text = info.body
	_result_next.text = info.next
	_result_view.add_theme_stylebox_override("panel", _card_style(CARD_BG, tone.darkened(0.28), 8, 22))

	var detail := Kit.clean(result.get("detail", ""))
	_result_detail_box.visible = not detail.is_empty()
	_result_detail_label.text = detail

	_sync_stage_ui()
	_fit()
	open(true)
	set_process(false)


func current_stage() -> String:
	return _stage if visible else STAGE_CLOSED


func selected_action() -> String:
	return _selected_action


func is_holding() -> bool:
	return _holding


func hold_progress() -> float:
	return _hold_part


func lever_position() -> float:
	return _lever.progress if _lever != null else 0.0


func _opened() -> void:
	set_process(_stage in [STAGE_PLAN, STAGE_SENDING, STAGE_PROGRESS])


func _leaving() -> void:
	_cancel_hold()
	_blocked_keys.clear()
	_blocked_mouse = false
	set_process(false)


func _back() -> void:
	var was_plan := _stage == STAGE_PLAN and not _dispatched
	_cancel_hold()
	open(false)
	if was_plan:
		refused.emit()


func _fit() -> void:
	var win := get_viewport_rect().size
	if win.x <= 0.0 or win.y <= 0.0:
		win = Vector2(1600.0, 900.0)
	var wide := clampf(win.x - 72.0, 740.0, 960.0)
	var tall := clampf(win.y - 56.0, 560.0, 720.0)
	panel.custom_minimum_size = Vector2(wide, tall)
	column.custom_minimum_size = Vector2(wide - 44.0, tall - 44.0)
	_lever.custom_minimum_size = Vector2(clampf(wide * 0.34, 260.0, 340.0), clampf(tall * 0.50, 270.0, 360.0))
	_update_target_overflow(wide - 48.0)


func _apply_header(plan: Dictionary) -> void:
	var raw_kind := Kit.clean(plan.get("kind", "")).to_lower()
	_kind_badge.text = KIND_NAMES.get(raw_kind, raw_kind if not raw_kind.is_empty() else "Объект")

	var st := Kit.state_of(plan.get("state", "unknown"))
	var st_tone: Color = Kit.STATE_TONE.get(st, SOFT)
	_state_icon.code = st
	_state_icon.tone = st_tone
	_state_icon.queue_redraw()
	_state_label.text = Kit.STATES.get(st, "Нет данных")
	_state_label.add_theme_color_override("font_color", st_tone)

	var fresh_parsed := _parse_fresh(plan.get("fresh", null))
	var f_code: String = fresh_parsed.code
	var f_text: String = fresh_parsed.text
	var f_tone: Color = Kit.FRESH_TONE.get(f_code, SOFT)
	_fresh_icon.code = f_code
	_fresh_icon.tone = f_tone
	_fresh_icon.queue_redraw()
	_fresh_label.text = f_text
	_fresh_label.add_theme_color_override("font_color", f_tone)

	var target := Kit.clean(plan.get("target", ""))
	if target.is_empty():
		target = "Неизвестная цель"
	_target_title.text = target
	_target_title.tooltip_text = target
	_target_full_label.text = target

	var server := Kit.clean(plan.get("server", ""))
	var user := Kit.clean(plan.get("user", ""))
	var parts: PackedStringArray = []
	if not server.is_empty():
		parts.append("Сервер: " + server)
	if not user.is_empty():
		parts.append("Пользователь: " + user)
	_context_label.text = "   ·   ".join(parts) if not parts.is_empty() else "Сервер и пользователь не указаны"
	_context_label.tooltip_text = _context_label.text

	if plan.has("root"):
		var is_root := bool(plan.get("root", false))
		_root_badge.visible = true
		if is_root:
			_root_badge.text = "С правами root"
			_root_badge.add_theme_color_override("font_color", AMBER)
			_root_badge.add_theme_stylebox_override("normal", _pill_style(WARN_BG, AMBER))
		else:
			_root_badge.text = "Без прав root"
			_root_badge.add_theme_color_override("font_color", SOFT)
			_root_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.08, 0.10, 0.13), CARD_BORDER))
	else:
		_root_badge.visible = false


func _update_target_overflow(avail_w: float) -> void:
	var full := _target_title.text
	var wide := ThemeDB.fallback_font.get_string_size(full, HORIZONTAL_ALIGNMENT_LEFT, -1, 26).x
	_target_full_box.visible = not full.is_empty() and wide > maxf(avail_w - 8.0, 200.0)


func _rebuild_actions(raw_actions: Variant) -> void:
	for child in _actions_box.get_children():
		_actions_box.remove_child(child)
		child.free()
	_action_cards.clear()
	_actions.clear()

	if raw_actions is Array:
		for item: Variant in raw_actions:
			var act := _norm_action(str(item))
			if not act.is_empty() and not (act in _actions):
				_actions.append(act)

	# По умолчанию выбираем наименее опасный вариант (start < restart < stop).
	_selected_action = ""
	var best_danger := 999
	for act: String in _actions:
		var d: int = int(ACTION_INFO.get(act, {}).get("danger", 50))
		if d < best_danger:
			best_danger = d
			_selected_action = act

	if _actions.is_empty():
		var empty_lbl := line(_actions_box, 15, SOFT, "Для этого объекта сейчас нет доступных действий.")
		empty_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	else:
		for i in _actions.size():
			var act := _actions[i]
			var card := _build_action_card(act)
			_actions_box.add_child(card)
			_action_cards.append(card)
	_mark_actions()


func _build_action_card(act: String) -> PanelContainer:
	var info: Dictionary = ACTION_INFO.get(act, {
		"title": act,
		"badge": "•  " + act.to_upper(),
		"subtitle": "Выполнить действие на сервере",
		"tone": GO,
	})
	var card := PanelContainer.new()
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var col := VBoxContainer.new()
	col.mouse_filter = MOUSE_FILTER_IGNORE
	col.add_theme_constant_override("separation", 3)
	var top := row(col, 10)
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	var title := _text(info.title, 18, INK)
	title.size_flags_horizontal = SIZE_EXPAND_FILL
	top.add_child(title)
	var tag := _text(info.badge, 12, info.tone)
	tag.add_theme_stylebox_override("normal", _pill_style(DANGER_BG if act == "stop" else (WARN_BG if act == "restart" else Color(0.06, 0.14, 0.11)), info.tone))
	top.add_child(tag)
	var sub := line(col, 14, SOFT, info.subtitle)
	sub.mouse_filter = MOUSE_FILTER_IGNORE
	card.add_child(col)
	card.gui_input.connect(func(event: InputEvent) -> void:
		if _stage != STAGE_PLAN or _dispatched:
			return
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_select_action(act))
	return card


func _select_action(act: String) -> void:
	if _stage != STAGE_PLAN or _dispatched or not (act in _actions):
		return
	if act == _selected_action:
		return
	_cancel_hold()
	_visual_part = 0.0
	_selected_action = act
	_mark_actions()
	_tell_action()
	_sync_lever()


## У каждого действия свой состав и свои предупреждения: plan.by = {действие: {touches, warnings}}.
func _tell_action() -> void:
	var own: Dictionary = _plan.get("by", {}).get(_selected_action, _plan)
	_rebuild_touches(own.get("touches", []))
	_rebuild_warnings(own.get("warnings", []))


func _mark_actions() -> void:
	for i in _action_cards.size():
		var act := _actions[i]
		var on := act == _selected_action
		var info: Dictionary = ACTION_INFO.get(act, {})
		var tone: Color = info.get("tone", CHOSEN)
		var bg := (DANGER_BG.lightened(0.05) if act == "stop" else CARD_ACTIVE_BG) if on else CARD_BG
		var box := _box(bg, 7, 8)
		box.content_margin_left = 11
		box.content_margin_right = 11
		box.set_border_width_all(2 if on else 1)
		box.border_color = tone if on else CARD_BORDER
		box.border_width_left = 6 if on else 2
		_action_cards[i].add_theme_stylebox_override("panel", box)


func _rebuild_touches(raw_touches: Variant) -> void:
	for child in _touches_list.get_children():
		_touches_list.remove_child(child)
		child.free()
	var count := 0
	if raw_touches is Array:
		for item: Variant in raw_touches:
			var cleaned := Kit.clean(item)
			if cleaned.is_empty():
				continue
			count += 1
			var row_lbl := line(_touches_list, 14, SOFT, "•  " + cleaned)
			row_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	if count == 0:
		line(_touches_list, 14, DIM, "Затронет только выбранный объект.")


func _rebuild_warnings(raw_warnings: Variant) -> void:
	for child in _warnings_list.get_children():
		_warnings_list.remove_child(child)
		child.free()
	var count := 0
	if raw_warnings is Array:
		for item: Variant in raw_warnings:
			var cleaned := Kit.clean(item)
			if cleaned.is_empty():
				continue
			count += 1
			var row_lbl := line(_warnings_list, 14, INK, "•  " + cleaned)
			row_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	_warnings_card.visible = count > 0


func _sync_stage_ui() -> void:
	var is_plan := _stage in [STAGE_PLAN, STAGE_SENDING]
	_plan_view.visible = is_plan
	_progress_view.visible = _stage == STAGE_PROGRESS
	_result_view.visible = _stage == STAGE_RESULT

	if _stage == STAGE_PLAN:
		_close_btn.text = "Отмена   Esc"
		_foot_hint.text = "← → / ↑ ↓  выбрать действие      Удерживайте рычаг, Пробел или Enter 0,8 с      Esc  отмена" if _actions.size() > 1 else "Удерживайте рычаг, Пробел или Enter 0,8 с      Esc  отмена"
	elif _stage == STAGE_SENDING:
		_close_btn.text = "Закрыть   Esc"
		_foot_hint.text = "Команда отправляется — окно можно закрыть, действие не отменится."
	elif _stage == STAGE_PROGRESS:
		_close_btn.text = "Закрыть   Esc"
		_foot_hint.text = "Повторная отправка заблокирована, пока идёт выполнение."
	else:
		_close_btn.text = "Закрыть   Esc"
		_foot_hint.text = "Enter или Esc  закрыть окно"
	_sync_lever()


func _sync_lever() -> void:
	_lever.action = _selected_action
	_lever.disabled = _selected_action.is_empty() or _stage != STAGE_PLAN
	_lever.locked = _dispatched
	_lever.holding = _holding
	_lever.progress = 1.0 if _dispatched else (_hold_part if _holding else _visual_part)
	_lever.queue_redraw()


func _capture_held_at_open() -> void:
	_blocked_keys.clear()
	for k: int in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_E]:
		if Input.is_key_pressed(k) or Input.is_physical_key_pressed(k):
			_blocked_keys[k] = true
	if Input.is_action_pressed("ui_accept"):
		_blocked_keys[KEY_ENTER] = true
		_blocked_keys[KEY_KP_ENTER] = true
		_blocked_keys[KEY_SPACE] = true
	if Input.is_action_pressed("interact"):
		_blocked_keys[KEY_E] = true
	_blocked_mouse = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)


func _start_hold(source: String, key_code := 0) -> void:
	if not visible or _stage != STAGE_PLAN or _dispatched or _holding or _selected_action.is_empty():
		return
	_holding = true
	_hold_source = source
	_hold_key = key_code
	_hold_start_usec = Time.get_ticks_usec()
	_hold_part = 0.0
	_visual_part = 0.0
	_sync_lever()


func _cancel_hold(snap := false) -> void:
	var changed := _holding or (snap and _visual_part > 0.0)
	_holding = false
	_hold_source = ""
	_hold_key = 0
	_hold_part = 0.0
	if snap:
		_visual_part = 0.0
	if changed:
		_sync_lever()


func _complete_hold() -> void:
	if _dispatched or _stage != STAGE_PLAN or _selected_action.is_empty():
		return
	_holding = false
	_hold_source = ""
	_hold_key = 0
	_hold_part = 1.0
	_visual_part = 1.0
	_dispatched = true
	_stage = STAGE_SENDING
	var action_to_send := _selected_action
	_sync_stage_ui()
	confirmed.emit(action_to_send)


func _on_mouse_hold_start() -> void:
	if _blocked_mouse:
		return
	_start_hold("mouse")


func _on_mouse_hold_release() -> void:
	_blocked_mouse = false
	if _holding and _hold_source == "mouse":
		_cancel_hold()


func _process(dt: float) -> void:
	if not visible:
		return
	if _stage == STAGE_PROGRESS:
		_progress_emblem.spin = fposmod(_progress_emblem.spin + dt * 4.4, TAU)
		_progress_emblem.queue_redraw()
		return
	if _stage != STAGE_PLAN:
		return
	if _holding:
		var elapsed := Time.get_ticks_usec() - _hold_start_usec
		_hold_part = clampf(float(elapsed) / float(HOLD_USEC), 0.0, 1.0)
		_visual_part = _hold_part
		if elapsed >= HOLD_USEC:
			_complete_hold()
		else:
			_sync_lever()
	elif _visual_part > 0.0:
		_visual_part = maxf(0.0, _visual_part - dt * 4.8)
		_sync_lever()


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		_blocked_mouse = false
		if _holding and _hold_source == "mouse":
			_cancel_hold()
		return
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.is_action("cycle_graphics"):
		return

	var kc := _confirm_key_id(key)
	if not key.pressed:
		if kc != 0:
			_blocked_keys.erase(kc)
			if _holding and _hold_source == "key" and _hold_key == kc:
				_cancel_hold()
		if key.keycode == KEY_E or key.physical_keycode == KEY_E or key.is_action("interact"):
			_blocked_keys.erase(KEY_E)
		return

	if key.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()
		return

	if _stage == STAGE_RESULT:
		if key.is_action_pressed("ui_accept") and not key.echo:
			get_viewport().set_input_as_handled()
			open(false)
		return

	if _stage != STAGE_PLAN or _dispatched:
		get_viewport().set_input_as_handled()
		return

	# Переключение между действиями стрелками или Tab (сбрасывает удержание).
	if key.is_action_pressed("ui_left", true) or key.is_action_pressed("ui_up", true):
		get_viewport().set_input_as_handled()
		_step_action(-1)
		return
	if key.is_action_pressed("ui_right", true) or key.is_action_pressed("ui_down", true):
		get_viewport().set_input_as_handled()
		_step_action(1)
		return
	if key.keycode == KEY_TAB or key.physical_keycode == KEY_TAB:
		get_viewport().set_input_as_handled()
		if not key.echo:
			_step_action(-1 if key.shift_pressed else 1)
		return

	# Удержание клавишей подтверждения (Пробел или Enter):
	# зажатая при открытии клавиша и автоповтор (echo) удержание не запускают.
	if kc != 0:
		get_viewport().set_input_as_handled()
		if key.echo or _blocked_keys.has(kc):
			return
		_start_hold("key", kc)
		return


func _step_action(delta: int) -> void:
	if _actions.size() <= 1:
		return
	var cur := _actions.find(_selected_action)
	if cur < 0:
		cur = 0
	_select_action(_actions[posmod(cur + delta, _actions.size())])


static func _confirm_key_id(key: InputEventKey) -> int:
	if key.keycode == KEY_SPACE or key.physical_keycode == KEY_SPACE:
		return KEY_SPACE
	if key.keycode == KEY_ENTER or key.physical_keycode == KEY_ENTER:
		return KEY_ENTER
	if key.keycode == KEY_KP_ENTER or key.physical_keycode == KEY_KP_ENTER:
		return KEY_KP_ENTER
	return 0


static func _norm_action(raw: String) -> String:
	var s := Kit.clean(raw).to_lower()
	return s


static func _parse_fresh(raw: Variant) -> Dictionary:
	if raw is bool:
		return {"code": "fresh", "text": "Актуально"} if raw else {"code": "stale", "text": "Устарело"}
	if raw is int or raw is float:
		var sec := float(raw)
		if is_nan(sec) or is_inf(sec) or sec < 0.0:
			return {"code": "unknown", "text": "Свежесть неизвестна"}
		if sec < 5.0:
			return {"code": "fresh", "text": "Только что"}
		if sec < 60.0:
			return {"code": "fresh", "text": "%d с назад" % roundi(sec)}
		if sec < 3600.0:
			return {"code": "stale", "text": "%d мин назад" % int(sec / 60.0)}
		return {"code": "stale", "text": "%d ч назад" % int(sec / 3600.0)}
	var text := Kit.clean(raw)
	if text.is_empty():
		return {"code": "unknown", "text": "Свежесть неизвестна"}
	var low := text.to_lower()
	match low:
		"fresh": return {"code": "fresh", "text": "Актуально"}
		"stale": return {"code": "stale", "text": "Устарело"}
		"waiting": return {"code": "waiting", "text": "Обновляется"}
		"lost": return {"code": "lost", "text": "Связь потеряна"}
		"denied": return {"code": "denied", "text": "Доступ закрыт"}
		"unknown": return {"code": "unknown", "text": "Свежесть неизвестна"}
	if low.contains("устарел") or low.contains("мин") or low.contains("час") or low.contains("давн"):
		return {"code": "stale", "text": text}
	if low.contains("оборв") or low.contains("нет связи") or low.contains("потер"):
		return {"code": "lost", "text": text}
	return {"code": "fresh", "text": text}


static func _pill_row(parent: Control) -> HBoxContainer:
	var frame := PanelContainer.new()
	frame.add_theme_stylebox_override("panel", _pill_style(Color(0.068, 0.085, 0.108), CARD_BORDER))
	parent.add_child(frame)
	var r := row(frame, 6)
	r.alignment = BoxContainer.ALIGNMENT_CENTER
	return r


static func _card_style(bg: Color, border: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := _box(bg, radius, margin)
	box.set_border_width_all(1)
	box.border_color = border
	return box


static func _pill_style(bg: Color, border: Color) -> StyleBoxFlat:
	var box := _box(bg, 5, 3)
	box.content_margin_left = 9
	box.content_margin_right = 9
	box.set_border_width_all(1)
	box.border_color = border.darkened(0.25)
	return box
