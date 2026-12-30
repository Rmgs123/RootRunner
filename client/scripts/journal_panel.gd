extends "res://scripts/sheet.gd"
## Окно журнала источника (служба systemd, контейнер Docker или сервис Compose).
## Подойти к экрану с журналом, нажать E и спокойно прочитать, что случилось с приложением.
## Окно само ничего не читает и никуда не отправляет: наружу отдаёт только сигнал more_wanted().

signal more_wanted()

const Kit := preload("res://scripts/widgets/kit.gd")

const MAX_LINES := 5000
const MAX_UNIX := 253402300799
const INITIAL_SEQ := 1000000000
const COMPACT_THRESHOLD := 2048

const KIND_LABELS := {
	"unit": "Служба",
	"container": "Контейнер",
	"compose": "Compose",
	"app": "Приложение",
	"process": "Процесс",
}

const VALID_STATUSES := ["waiting", "ok", "denied", "missing", "absent", "unavailable", "lost"]

const MONTHS_RU := [
	"января", "февраля", "марта", "апреля", "мая", "июня",
	"июля", "августа", "сентября", "октября", "ноября", "декабря",
]

const DIGITS_2 := [
	"00", "01", "02", "03", "04", "05", "06", "07", "08", "09",
	"10", "11", "12", "13", "14", "15", "16", "17", "18", "19",
	"20", "21", "22", "23", "24", "25", "26", "27", "28", "29",
	"30", "31", "32", "33", "34", "35", "36", "37", "38", "39",
	"40", "41", "42", "43", "44", "45", "46", "47", "48", "49",
	"50", "51", "52", "53", "54", "55", "56", "57", "58", "59",
]

const CARD_BG := Color(0.062, 0.078, 0.100)
const CARD_BORDER := Color(0.168, 0.216, 0.270)
const INSPECTOR_BG := Color(0.050, 0.064, 0.084)
const LIST_BG := Color(0.032, 0.042, 0.055)
const WARN_BG := Color(0.165, 0.115, 0.055)
const ERR_BG := Color(0.175, 0.070, 0.070)
const INFO_BG := Color(0.055, 0.095, 0.130)
const MARKER_SKIP_BG := Color(0.145, 0.105, 0.050)
const MARKER_REPL_BG := Color(0.065, 0.120, 0.165)
const DANGER_RED := Color(0.98, 0.36, 0.30)
const SEL_BG := Color(0.18, 0.43, 0.64, 0.72)
const MATCH_BG := Color(0.68, 0.48, 0.12, 0.52)
const MATCH_ACTIVE_BG := Color(0.98, 0.78, 0.28, 0.96)
const MATCH_ACTIVE_INK := Color(0.04, 0.05, 0.07)
const CURSOR_ROW_BG := Color(0.095, 0.130, 0.172, 0.60)
const ERR_ROW_BG := Color(0.98, 0.32, 0.28, 0.10)
const WARN_ROW_BG := Color(1.0, 0.68, 0.26, 0.09)

const REPLICA_PALETTE := [
	Color(0.36, 0.86, 0.96),
	Color(0.45, 0.92, 0.68),
	Color(0.98, 0.74, 0.36),
	Color(0.76, 0.64, 0.98),
	Color(0.98, 0.58, 0.70),
	Color(0.62, 0.84, 1.00),
]

const FONT_PX := 14
const LINE_H := 21.0
const ROW_PAD_Y := 3.0
const H_DATE := 30.0
const H_MARKER := 32.0
const H_EVICT := 28.0

# Типы строк ленты (числа быстрее строковых сравнений в циклах).
const ROW_LINE := 0
const ROW_DATE := 1
const ROW_MARKER := 2
const ROW_EVICTED := 3

static var _dirty_re: RegEx
static var _sev_err_re: RegEx
static var _sev_warn_re: RegEx
static var _small_clean_cache: Dictionary = {}


## Типизированная запись журнала, разделителя или маркера: без хэш-таблицы и без дублирующего ViewRow.
class LogEntry extends RefCounted:
	var type: int = 0 # ROW_LINE | ROW_DATE | ROW_MARKER | ROW_EVICTED
	var seq: int = 0
	var is_line: bool = true
	var y: float = 0.0
	var h: float = 0.0
	var zebra: int = 0
	var marker_kind: String = ""
	var date_key: String = ""
	var date_label: String = ""
	var time_str: String = "—"
	var stream_label: String = ""
	var sev: int = 0
	var from: String = ""
	var replica_tone: Color = Color(0.72, 0.78, 0.84)
	var text: String = ""
	var text_fold: String = ""
	var cut: bool = false
	var wrap_cols: int = -1
	var wrap_chunks: PackedStringArray
	var wrap_starts: PackedInt32Array


## Маленький значок свежести / предупреждения (форма + цвет, как в source_picker.gd).
class MiniBadge extends Control:
	var mode := "fresh" # "fresh" | "warn"
	var code := "waiting"
	var tone := Color(0.72, 0.78, 0.84)

	func _init() -> void:
		custom_minimum_size = Vector2(18, 18)
		mouse_filter = MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := Kit.ctx(self, Rect2(Vector2.ZERO, size))
		var center := size * 0.5
		var r := minf(size.x, size.y) * 0.44
		if mode == "warn":
			Kit.warn_icon(c, center, r, tone)
		else:
			Kit.fresh_icon(c, center, r, code, tone)


## Виртуализированная лента журнала: рисует только видимые строки (~20–40 штук),
## поддерживает перенос длинных строк, выделение мышью/клавиатурой, подсветку поиска,
## смены суток и отметки пропусков/пересоздания без BBCode.
class JournalView extends Control:
	signal user_scrolled(new_y: float, direction: int)
	signal selection_changed()
	signal hit_top_request()

	var owner_panel: Control
	var rows: Array[LogEntry] = []
	var rows_head := 0
	var y_origin := 0.0
	var next_y := 0.0
	var scroll_y := 0.0

	var status := "waiting"
	var total_lines := 0
	var hidden_lines := 0
	var has_replicas := false
	var of_file := false
	var replica_col_w := 0.0

	var cursor_seq := -1
	var sel_active := false
	var sel_anchor_seq := -1
	var sel_anchor_col := 0
	var sel_focus_seq := -1
	var sel_focus_col := 0

	var search_fold := ""
	var active_match_seq := -1
	var active_match_start := -1
	var active_match_len := 0

	var _dragging := false
	var _mono: Font
	var _char_w := 8.4
	var _ascent := 12.0
	var _time_w := 74.0
	var _sev_w := 56.0
	var _text_x := 146.0
	var _text_cols := 80
	var _last_click_ms := 0
	var _last_click_seq := -1
	var _click_streak := 0

	func _init() -> void:
		clip_contents = true
		mouse_filter = MOUSE_FILTER_STOP
		focus_mode = FOCUS_NONE
		mouse_default_cursor_shape = Control.CURSOR_IBEAM

	func row_count() -> int:
		return rows.size() - rows_head

	func ensure_metrics() -> void:
		if _mono == null:
			_mono = Kit.mono_font()
			var sample_w := _mono.get_string_size("0".repeat(100), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
			_char_w = maxf(sample_w / 100.0, 5.0)
			_ascent = _mono.get_ascent(FONT_PX)
		_recalc_columns()

	func _recalc_columns() -> void:
		var w := size.x if size.x >= 200.0 else 1080.0
		_time_w = ceilf(_char_w * 8.0) + 14.0
		replica_col_w = clampf(w * 0.14, 96.0, 152.0) if has_replicas else 0.0
		_sev_w = 56.0
		_text_x = 12.0 + _time_w + (replica_col_w + 8.0 if has_replicas else 0.0) + _sev_w + 8.0
		var text_w := maxf(w - _text_x - 24.0, 160.0)
		_text_cols = maxi(int(floorf(text_w / maxf(_char_w, 1.0))), 20)

	func text_cols() -> int:
		ensure_metrics()
		return _text_cols

	func total_height() -> float:
		return maxf(next_y - y_origin, 0.0)

	func max_scroll() -> float:
		return maxf(0.0, total_height() - size.y)

	func clamp_scroll() -> void:
		scroll_y = clampf(scroll_y, 0.0, max_scroll())

	func row_at_y(local_y: float) -> int:
		if rows_head >= rows.size():
			return -1
		var target := local_y + scroll_y + y_origin
		var lo := rows_head
		var hi := rows.size() - 1
		while lo <= hi:
			var mid := (lo + hi) >> 1
			var r := rows[mid]
			if target < r.y:
				hi = mid - 1
			elif target >= r.y + r.h:
				lo = mid + 1
			else:
				return mid
		return -1

	func first_visible_row() -> int:
		if rows_head >= rows.size():
			return -1
		var top_abs := scroll_y + y_origin
		var lo := rows_head
		var hi := rows.size() - 1
		var first := rows.size()
		while lo <= hi:
			var mid := (lo + hi) >> 1
			var r := rows[mid]
			if r.y + r.h >= top_abs:
				first = mid
				hi = mid - 1
			else:
				lo = mid + 1
		return first if first < rows.size() else -1

	func reveal_row(idx: int, margin := 16.0) -> void:
		if idx < rows_head or idx >= rows.size() or size.y <= 0.0:
			return
		var r := rows[idx]
		var top := r.y - y_origin
		var bot := top + r.h
		if top - margin < scroll_y:
			scroll_y = clampf(top - margin, 0.0, max_scroll())
			queue_redraw()
		elif bot + margin > scroll_y + size.y:
			scroll_y = clampf(bot + margin - size.y, 0.0, max_scroll())
			queue_redraw()

	func pos_to_hit(local_pos: Vector2) -> Dictionary:
		if rows_head >= rows.size() or status == "denied":
			return {}
		ensure_metrics()
		var idx := row_at_y(local_pos.y)
		if idx < 0:
			var target := local_pos.y + scroll_y + y_origin
			if target <= y_origin:
				for i in range(rows_head, rows.size()):
					if rows[i].type == ROW_LINE:
						return {"idx": i, "seq": rows[i].seq, "col": 0}
				return {}
			for i in range(rows.size() - 1, rows_head - 1, -1):
				if rows[i].type == ROW_LINE:
					return {"idx": i, "seq": rows[i].seq, "col": rows[i].text.length()}
			return {}
		var r := rows[idx]
		if r.type != ROW_LINE:
			for j in range(idx + 1, rows.size()):
				if rows[j].type == ROW_LINE:
					return {"idx": j, "seq": rows[j].seq, "col": 0}
			for j in range(idx - 1, rows_head - 1, -1):
				if rows[j].type == ROW_LINE:
					return {"idx": j, "seq": rows[j].seq, "col": rows[j].text.length()}
			return {}
		var full_text := r.text
		var chunks := r.wrap_chunks
		var starts := r.wrap_starts
		var ry := r.y - y_origin - scroll_y
		var rel_y := clampf(local_pos.y - ry - ROW_PAD_Y, 0.0, maxf(r.h - ROW_PAD_Y * 2.0 - 0.1, 0.0))
		var chunk_str := full_text
		var chunk_start := 0
		if not chunks.is_empty():
			var sub_line := clampi(int(floorf(rel_y / LINE_H)), 0, chunks.size() - 1)
			chunk_str = chunks[sub_line]
			chunk_start = int(starts[sub_line]) if sub_line < starts.size() else 0
		var rel_x := local_pos.x - _text_x
		var local_col := 0
		if rel_x > 0.0 and not chunk_str.is_empty():
			local_col = _x_to_col(chunk_str, rel_x)
		return {"idx": idx, "seq": r.seq, "col": clampi(chunk_start + local_col, 0, full_text.length())}

	func _x_to_col(s: String, rel_x: float) -> int:
		var n := s.length()
		var guess := clampi(int(roundf(rel_x / maxf(_char_w, 1.0))), 0, n)
		var w_g := _mono.get_string_size(s.left(guess), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
		if absf(w_g - rel_x) <= _char_w * 0.55:
			return guess
		var lo := 0
		var hi := n
		while lo < hi:
			var mid := (lo + hi) >> 1
			var wm := _mono.get_string_size(s.left(mid), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
			if wm < rel_x:
				lo = mid + 1
			else:
				hi = mid
		if lo > 0:
			var w_prev := _mono.get_string_size(s.left(lo - 1), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
			var w_cur := _mono.get_string_size(s.left(lo), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
			if absf(rel_x - w_prev) < absf(w_cur - rel_x):
				return lo - 1
		return lo

	func _gui_input(event: InputEvent) -> void:
		if status == "denied":
			return
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				var before := scroll_y
				scroll_y = clampf(scroll_y - LINE_H * 4.0, 0.0, max_scroll())
				user_scrolled.emit(scroll_y, -1)
				if before <= 0.5 or scroll_y <= 0.5:
					hit_top_request.emit()
				queue_redraw()
				accept_event()
				return
			if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				scroll_y = clampf(scroll_y + LINE_H * 4.0, 0.0, max_scroll())
				user_scrolled.emit(scroll_y, 1)
				queue_redraw()
				accept_event()
				return
			if mb.button_index == MOUSE_BUTTON_LEFT:
				if mb.pressed:
					if owner_panel != null and owner_panel.has_method(&"_release_text_focus"):
						owner_panel.call(&"_release_text_focus")
					var hit := pos_to_hit(mb.position)
					if hit.is_empty():
						return
					var seq: int = hit.seq
					var col: int = hit.col
					var now_ms := Time.get_ticks_msec()
					if seq == _last_click_seq and now_ms - _last_click_ms < 420:
						_click_streak += 1
					else:
						_click_streak = 1
					_last_click_ms = now_ms
					_last_click_seq = seq
					cursor_seq = seq
					var txt := rows[int(hit.idx)].text
					if _click_streak >= 3:
						sel_active = true
						sel_anchor_seq = seq
						sel_anchor_col = 0
						sel_focus_seq = seq
						sel_focus_col = txt.length()
						_dragging = false
					elif _click_streak == 2:
						var bounds := _word_bounds(txt, col)
						sel_active = bounds[1] > bounds[0]
						sel_anchor_seq = seq
						sel_anchor_col = bounds[0]
						sel_focus_seq = seq
						sel_focus_col = bounds[1]
						_dragging = false
					elif mb.shift_pressed and sel_anchor_seq >= 0:
						sel_active = true
						sel_focus_seq = seq
						sel_focus_col = col
						_dragging = true
					else:
						sel_active = true
						sel_anchor_seq = seq
						sel_anchor_col = col
						sel_focus_seq = seq
						sel_focus_col = col
						_dragging = true
					selection_changed.emit()
					queue_redraw()
					accept_event()
				else:
					if _dragging:
						_dragging = false
						if sel_anchor_seq == sel_focus_seq and sel_anchor_col == sel_focus_col:
							sel_active = false
						selection_changed.emit()
						queue_redraw()
						accept_event()
		elif event is InputEventMouseMotion and _dragging:
			var mm := event as InputEventMouseMotion
			var hit := pos_to_hit(mm.position)
			if not hit.is_empty():
				cursor_seq = int(hit.seq)
				sel_focus_seq = int(hit.seq)
				sel_focus_col = int(hit.col)
				sel_active = true
				selection_changed.emit()
				queue_redraw()
				accept_event()

	static func _word_bounds(text: String, col: int) -> Array[int]:
		var n := text.length()
		if n == 0:
			return [0, 0]
		var i := clampi(col, 0, n - 1)
		var is_sep := func(ch: String) -> bool:
			return ch == " " or ch == "\t" or ch == "," or ch == ";" or ch == "(" or ch == ")" or ch == "[" or ch == "]" or ch == "{" or ch == "}" or ch == "\"" or ch == "'"
		if is_sep.call(text[i]) and i > 0 and not is_sep.call(text[i - 1]):
			i -= 1
		if is_sep.call(text[i]):
			return [i, mini(i + 1, n)]
		var a := i
		while a > 0 and not is_sep.call(text[a - 1]):
			a -= 1
		var b := i + 1
		while b < n and not is_sep.call(text[b]):
			b += 1
		return [a, b]

	func _draw() -> void:
		ensure_metrics()
		var rect_all := Rect2(Vector2.ZERO, size)
		draw_rect(rect_all, LIST_BG, true)

		if status == "denied":
			_draw_denied_state(rect_all)
			return

		if rows_head >= rows.size():
			_draw_empty_state(rect_all)
			return

		var ui_font := ThemeDB.fallback_font
		var first := first_visible_row()
		if first < 0:
			return

		var has_sel := sel_active and (sel_anchor_seq != sel_focus_seq or sel_anchor_col != sel_focus_col)
		var s0_seq := sel_anchor_seq
		var s0_col := sel_anchor_col
		var s1_seq := sel_focus_seq
		var s1_col := sel_focus_col
		if has_sel and (s1_seq < s0_seq or (s1_seq == s0_seq and s1_col < s0_col)):
			var ts := s0_seq
			var tc := s0_col
			s0_seq = s1_seq
			s0_col = s1_col
			s1_seq = ts
			s1_col = tc

		var w := size.x
		var q_len := search_fold.length()

		for i in range(first, rows.size()):
			var r := rows[i]
			var y := r.y - y_origin - scroll_y
			var h := r.h
			if y > size.y:
				break
			if r.type == ROW_LINE:
				_draw_line_row(ui_font, r, y, h, w, has_sel, s0_seq, s0_col, s1_seq, s1_col, q_len)
			elif r.type == ROW_DATE:
				_draw_date_row(ui_font, r, y, h, w)
			elif r.type == ROW_MARKER:
				_draw_marker_row(ui_font, r, y, h, w)
			else:
				_draw_evicted_row(ui_font, r, y, h, w)

	func _draw_denied_state(rect_all: Rect2) -> void:
		var c := Kit.ctx(self, rect_all)
		var ui_font := ThemeDB.fallback_font
		var fracs := [0.64, 0.82, 0.52, 0.74, 0.58, 0.69, 0.48]
		var step := maxf((rect_all.size.y - 40.0) / float(fracs.size()), 36.0)
		for k in fracs.size():
			var by := 24.0 + float(k) * step
			var bw := (rect_all.size.x - 64.0) * float(fracs[k])
			draw_rect(Rect2(32.0, by, bw, 14.0), Color(0.095, 0.125, 0.165, 0.42), true)
			draw_rect(Rect2(32.0 + bw * 0.04, by + 3.0, bw * 0.82, 8.0), Color(0.13, 0.17, 0.22, 0.28), true)

		var cw := minf(rect_all.size.x - 48.0, 560.0)
		var ch := 196.0
		var card := Rect2((rect_all.size.x - cw) * 0.5, (rect_all.size.y - ch) * 0.5, cw, ch)
		draw_rect(card, Color(0.048, 0.062, 0.082, 0.96), true)
		draw_rect(card, Kit.DENIED.darkened(0.18), false, 1.5)
		Kit.fresh_icon(c, Vector2(card.position.x + card.size.x * 0.5, card.position.y + 44.0), 22.0, "denied", Kit.DENIED)

		var head := "Доступ к журналу закрыт"
		var hw := ui_font.get_string_size(head, HORIZONTAL_ALIGNMENT_LEFT, -1, 20).x
		draw_string(ui_font, Vector2(card.position.x + (card.size.x - hw) * 0.5, card.position.y + 100.0), head, HORIZONTAL_ALIGNMENT_LEFT, -1, 20, INK)

		var sub1 := "У вашей учётной записи на сервере нет прав на чтение этого журнала."
		var s1 := Kit.fit_end(ui_font, sub1, 14, card.size.x - 36.0)
		var s1w := ui_font.get_string_size(s1, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
		draw_string(ui_font, Vector2(card.position.x + (card.size.x - s1w) * 0.5, card.position.y + 132.0), s1, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, SOFT)

		var sub2 := "Обычно нужны права группы adm, systemd-journal или доступ к Docker."
		var s2 := Kit.fit_end(ui_font, sub2, 13, card.size.x - 36.0)
		var s2w := ui_font.get_string_size(s2, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		draw_string(ui_font, Vector2(card.position.x + (card.size.x - s2w) * 0.5, card.position.y + 158.0), s2, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, DIM)

	func _draw_empty_state(rect_all: Rect2) -> void:
		var c := Kit.ctx(self, rect_all)
		var ui_font := ThemeDB.fallback_font
		var icon_mode := "fresh"
		var icon_code := "unknown"
		var tone := SOFT
		var head := "Записей пока нет"
		var sub := "Журнал пуст — новые строки появятся здесь автоматически."

		if total_lines > 0 and hidden_lines > 0:
			icon_mode = "fresh"
			icon_code = "fresh"
			tone = GO
			head = "По фильтру ничего не найдено"
			sub = "Скрыто строк журнала: %d. Сбросьте фильтры, чтобы увидеть весь журнал." % hidden_lines
		elif status == "waiting":
			icon_mode = "fresh"
			icon_code = "waiting"
			tone = Kit.SLATE
			head = "Загрузка журнала…"
			sub = "Ждём ответ от сервера. Это окно ничего не запускает и не меняет."
		elif status == "lost":
			icon_mode = "fresh"
			icon_code = "lost"
			tone = Kit.LOST
			head = "Связь с сервером потеряна"
			sub = "Строки не успели загрузиться до обрыва связи."
		elif status == "missing":
			icon_mode = "warn"
			tone = AMBER
			head = "Источник не найден на сервере"
			sub = "Программа с этим именем сейчас не запущена." if of_file else "Служба или контейнер сейчас отсутствуют — возможно, объект удалён или переименован."
		elif status == "absent":
			icon_mode = "warn"
			tone = AMBER
			head = "Программа не пишет в файл журнала" if of_file else "Нет инструмента чтения на сервере"
			sub = "Подходит файл её вывода или файл .log в её папке." if of_file else "На сервере отсутствует journalctl или Docker для чтения этого журнала."
		elif status == "unavailable":
			icon_mode = "warn"
			tone = AMBER
			head = "Чтение журнала временно недоступно"
			sub = "Сервер не ответил вовремя или чтение не удалось. Попробуйте позже."
		else:
			icon_mode = "fresh"
			icon_code = "unknown"
			tone = Color(0.56, 0.72, 0.82)
			head = "Записей пока нет"
			sub = "Журнал пуст — новые записи появятся здесь автоматически."

		var cw := minf(rect_all.size.x - 48.0, 560.0)
		var ch := 168.0
		var card := Rect2((rect_all.size.x - cw) * 0.5, (rect_all.size.y - ch) * 0.5, cw, ch)
		draw_rect(card, CARD_BG, true)
		draw_rect(card, tone.darkened(0.32) if status in ["lost", "missing", "absent", "unavailable"] else CARD_BORDER, false, 1.2)
		var ic := Vector2(card.position.x + card.size.x * 0.5, card.position.y + 42.0)
		if icon_mode == "warn":
			Kit.warn_icon(c, ic, 18.0, tone)
		else:
			Kit.fresh_icon(c, ic, 18.0, icon_code, tone)
		var hw := ui_font.get_string_size(head, HORIZONTAL_ALIGNMENT_LEFT, -1, 19).x
		draw_string(ui_font, Vector2(card.position.x + (card.size.x - hw) * 0.5, card.position.y + 96.0), head, HORIZONTAL_ALIGNMENT_LEFT, -1, 19, INK)
		var sf := Kit.fit_end(ui_font, sub, 14, card.size.x - 36.0)
		var sw := ui_font.get_string_size(sf, HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
		draw_string(ui_font, Vector2(card.position.x + (card.size.x - sw) * 0.5, card.position.y + 128.0), sf, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, SOFT)

	func _draw_date_row(ui_font: Font, r: LogEntry, y: float, h: float, w: float) -> void:
		var mid_y := y + h * 0.5
		var lbl := r.date_label
		var tw := ui_font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		var pill_w := tw + 22.0
		var pill_x := (w - pill_w) * 0.5
		draw_line(Vector2(14.0, mid_y), Vector2(maxf(pill_x - 10.0, 14.0), mid_y), Color(0.16, 0.21, 0.27), 1.0)
		draw_line(Vector2(minf(pill_x + pill_w + 10.0, w - 14.0), mid_y), Vector2(w - 14.0, mid_y), Color(0.16, 0.21, 0.27), 1.0)
		var pill := Rect2(pill_x, mid_y - 10.0, pill_w, 20.0)
		draw_rect(pill, Color(0.070, 0.092, 0.118), true)
		draw_rect(pill, Color(0.19, 0.25, 0.32), false, 1.0)
		draw_string(ui_font, Vector2(pill_x + 11.0, mid_y + 4.5), lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.76, 0.85, 0.94))

	func _draw_marker_row(ui_font: Font, r: LogEntry, y: float, h: float, w: float) -> void:
		var is_repl := r.marker_kind == "replaced"
		var bg := MARKER_REPL_BG if is_repl else MARKER_SKIP_BG
		var tone := GO if is_repl else AMBER
		var box := Rect2(10.0, y + 3.0, w - 20.0, h - 6.0)
		draw_rect(box, bg, true)
		draw_rect(box, tone.darkened(0.28), false, 1.0)
		draw_rect(Rect2(box.position.x, box.position.y, 4.0, box.size.y), tone, true)
		var c := Kit.ctx(self, box)
		var ic := Vector2(box.position.x + 18.0, box.position.y + box.size.y * 0.5)
		if is_repl:
			Kit.state_icon(c, ic, 6.5, "restarting", tone)
		else:
			Kit.warn_icon(c, ic, 6.5, tone)
		var txt := Kit.fit_end(ui_font, r.text, 13, box.size.x - 42.0)
		draw_string(ui_font, Vector2(box.position.x + 32.0, box.position.y + box.size.y * 0.5 + 4.5), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, INK)

	func _draw_evicted_row(ui_font: Font, r: LogEntry, y: float, h: float, w: float) -> void:
		var box := Rect2(10.0, y + 2.0, w - 20.0, h - 4.0)
		draw_rect(box, Color(0.055, 0.072, 0.092), true)
		draw_rect(box, Color(0.18, 0.24, 0.30), false, 1.0)
		var txt := Kit.fit_end(ui_font, r.text, 12, box.size.x - 24.0)
		var tw := ui_font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		draw_string(ui_font, Vector2(box.position.x + (box.size.x - tw) * 0.5, box.position.y + box.size.y * 0.5 + 4.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, SOFT)

	func _draw_line_row(ui_font: Font, entry: LogEntry, y: float, h: float, w: float, has_sel: bool, s0_seq: int, s0_col: int, s1_seq: int, s1_col: int, q_len: int) -> void:
		var seq := entry.seq
		var sev := entry.sev
		var is_cursor := seq == cursor_seq

		if is_cursor:
			draw_rect(Rect2(0.0, y, w, h), CURSOR_ROW_BG, true)
		elif sev == 2:
			draw_rect(Rect2(0.0, y, w, h), ERR_ROW_BG, true)
		elif sev == 1:
			draw_rect(Rect2(0.0, y, w, h), WARN_ROW_BG, true)
		elif entry.zebra == 1:
			draw_rect(Rect2(0.0, y, w, h), Color(0.052, 0.068, 0.088, 0.45), true)

		if sev == 2:
			draw_rect(Rect2(0.0, y + 1.0, 3.5, h - 2.0), DANGER_RED, true)
		elif sev == 1:
			draw_rect(Rect2(0.0, y + 1.0, 3.5, h - 2.0), AMBER, true)
		if is_cursor:
			draw_rect(Rect2(0.0, y, 3.5, h), CHOSEN, true)

		var first_baseline := y + ROW_PAD_Y + _ascent + 2.0

		var cur_x := 12.0
		draw_string(_mono, Vector2(cur_x, first_baseline), entry.time_str, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX, DIM)
		cur_x += _time_w

		if has_replicas:
			var from_name := entry.from
			if not from_name.is_empty():
				var rtone := entry.replica_tone
				var badge := Rect2(cur_x, y + ROW_PAD_Y + 1.0, replica_col_w, LINE_H - 2.0)
				draw_rect(badge, Color(rtone.r * 0.16, rtone.g * 0.16, rtone.b * 0.16, 0.85), true)
				draw_rect(badge, rtone.darkened(0.28), false, 1.0)
				draw_rect(Rect2(badge.position.x, badge.position.y, 3.0, badge.size.y), rtone, true)
				var rtxt := Kit.fit_end(ui_font, from_name, 12, badge.size.x - 11.0)
				draw_string(ui_font, Vector2(badge.position.x + 7.0, badge.position.y + 14.0), rtxt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, rtone.lightened(0.20))
			cur_x += replica_col_w + 8.0

		var slbl := entry.stream_label
		if not slbl.is_empty():
			var pill := Rect2(cur_x, y + ROW_PAD_Y + 1.5, _sev_w, LINE_H - 3.0)
			if sev == 2:
				draw_rect(pill, Color(0.32, 0.08, 0.08, 0.90), true)
				draw_rect(pill, DANGER_RED.darkened(0.15), false, 1.0)
				draw_string(ui_font, Vector2(pill.position.x + 6.0, pill.position.y + 13.5), slbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1.0, 0.78, 0.74))
			elif sev == 1:
				draw_rect(pill, Color(0.28, 0.18, 0.05, 0.90), true)
				draw_rect(pill, AMBER.darkened(0.15), false, 1.0)
				draw_string(ui_font, Vector2(pill.position.x + 6.0, pill.position.y + 13.5), slbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(1.0, 0.88, 0.62))
			else:
				draw_rect(pill, Color(0.08, 0.11, 0.145, 0.75), true)
				draw_string(ui_font, Vector2(pill.position.x + 6.0, pill.position.y + 13.5), slbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, DIM)

		var chunks := entry.wrap_chunks
		var starts := entry.wrap_starts
		var full_text := entry.text
		var text_len := full_text.length()
		var sub_count := chunks.size() if not chunks.is_empty() else 1

		var sel_a := -1
		var sel_b := -1
		if has_sel and seq >= s0_seq and seq <= s1_seq:
			sel_a = s0_col if seq == s0_seq else 0
			sel_b = s1_col if seq == s1_seq else text_len
			if sel_b < sel_a:
				sel_a = -1
				sel_b = -1

		var hit_ranges: Array[Vector2i] = []
		if q_len > 0 and not full_text.is_empty():
			var has_yo := full_text.contains("ё") or full_text.contains("Ё")
			var hay := full_text.to_lower().replace("ё", "е") if has_yo else full_text
			var pos := 0
			while true:
				var found := hay.find(search_fold, pos) if has_yo else hay.findn(search_fold, pos)
				if found < 0:
					break
				hit_ranges.append(Vector2i(found, found + q_len))
				pos = found + maxi(q_len, 1)

		var text_tone := Color(1.0, 0.76, 0.72) if sev == 2 else (Color(1.0, 0.87, 0.62) if sev == 1 else INK)

		for li in sub_count:
			var ch_str := full_text if chunks.is_empty() else chunks[li]
			var ch_start := 0 if chunks.is_empty() else int(starts[li])
			var ch_end := ch_start + ch_str.length()
			var ly := y + ROW_PAD_Y + float(li) * LINE_H
			var baseline := ly + _ascent + 2.0

			if sel_a >= 0:
				var ov_a := maxi(sel_a, ch_start)
				var ov_b := mini(sel_b, ch_end)
				if ov_b > ov_a or (seq > s0_seq and seq < s1_seq and ch_str.is_empty()):
					var sx0 := _text_x + (_mono.get_string_size(ch_str.left(ov_a - ch_start), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x if ov_a > ch_start else 0.0)
					var sx1 := _text_x + (_mono.get_string_size(ch_str.left(ov_b - ch_start), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x if ov_b > ch_start else _char_w)
					draw_rect(Rect2(sx0, ly, maxf(sx1 - sx0, 4.0), LINE_H), SEL_BG, true)

			var active_overlays: Array[Array] = []
			for hr: Vector2i in hit_ranges:
				var ov_a := maxi(hr.x, ch_start)
				var ov_b := mini(hr.y, ch_end)
				if ov_b > ov_a:
					var mx0 := _text_x + (_mono.get_string_size(ch_str.left(ov_a - ch_start), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x if ov_a > ch_start else 0.0)
					var mx1 := _text_x + _mono.get_string_size(ch_str.left(ov_b - ch_start), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x
					var is_active_hit := seq == active_match_seq and hr.x == active_match_start
					var mrect := Rect2(mx0, ly + 1.0, maxf(mx1 - mx0, 4.0), LINE_H - 2.0)
					draw_rect(mrect, MATCH_ACTIVE_BG if is_active_hit else MATCH_BG, true)
					if is_active_hit:
						draw_rect(mrect, Color(1.0, 0.94, 0.72), false, 1.5)
						active_overlays.append([mx0, ch_str.substr(ov_a - ch_start, ov_b - ov_a)])

			if not ch_str.is_empty():
				draw_string(_mono, Vector2(_text_x, baseline), ch_str, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX, text_tone)
			for ov: Array in active_overlays:
				draw_string(_mono, Vector2(float(ov[0]), baseline), str(ov[1]), HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX, MATCH_ACTIVE_INK)

		if entry.cut:
			var cut_lbl := "строка обрезана"
			var cw := ui_font.get_string_size(cut_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 14.0
			var last_li := sub_count - 1
			var last_str := full_text if chunks.is_empty() else chunks[last_li]
			var last_w := _mono.get_string_size(last_str, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_PX).x if not last_str.is_empty() else 0.0
			var cut_x := _text_x + last_w + 10.0
			var cut_y := y + ROW_PAD_Y + float(last_li) * LINE_H + 1.5
			if cut_x + cw > w - 12.0:
				cut_x = _text_x
				cut_y = y + ROW_PAD_Y + float(sub_count) * LINE_H + 1.5
			var cpill := Rect2(cut_x, cut_y, cw, LINE_H - 3.0)
			draw_rect(cpill, Color(0.24, 0.15, 0.05, 0.92), true)
			draw_rect(cpill, AMBER.darkened(0.15), false, 1.0)
			draw_string(ui_font, Vector2(cpill.position.x + 7.0, cpill.position.y + 13.5), cut_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, AMBER)


# --- Состояние окна ---

var _about: Dictionary = {}
var _status := "waiting"
var _partial := false
var _fresh := true

var _entries: Array[LogEntry] = []
var _entries_head := 0
var _line_total := 0
var _next_seq := INITIAL_SEQ
var _evicted_count := 0

var _replicas: Array[String] = []
var _replica_counts: Dictionary = {}
var _replica_colors: Dictionary = {}
var _replica_filter := ""
var _errors_only := false

var _search_query := ""
var _search_fold := ""
var _m_seq := PackedInt32Array()
var _m_start := PackedInt32Array()
var _m_head := 0
var _active_match := -1 # индекс относительно _m_head (0 .. match_count()-1)

var _following := true
var _unread_new := 0
var _last_copied := ""
var _last_date_key := ""
var _visible_log_count := 0

var _tz_bias_sec := 0
var _day_cache: Dictionary = {}
var _last_sec_cached := -1
var _last_time_str_cached := "—"
var _last_day_id_cached := -1
var _last_day_key_cached := ""
var _last_day_lbl_cached := ""
var _last_wrap_cols := 80
var _suppress_scroll := false
var _suppress_search := false
var _blocked_open_keys: Dictionary = {}
var _top_emitted_for_seq := -1
var _copy_flash_until_ms := 0
var _last_chrome_sig := ""
var _last_err_style := -1
var _last_jump_style := -1

# --- Узлы интерфейса ---

var _kind_badge: Label
var _title_label: Label
var _host_label: Label
var _status_pill: PanelContainer
var _status_icon: MiniBadge
var _status_label: Label

var _toolbar: HBoxContainer
var _search: LineEdit
var _match_label: Label
var _prev_btn: Button
var _next_btn: Button
var _err_btn: Button
var _copy_btn: Button
var _older_btn: Button

var _replica_bar: HBoxContainer
var _replica_flow: HFlowContainer
var _replica_pool: Array[Button] = []

var _partial_banner: PanelContainer
var _status_banner: PanelContainer
var _status_banner_icon: MiniBadge
var _status_banner_label: Label
var _filter_banner: PanelContainer
var _filter_banner_label: Label
var _clear_filter_btn: Button

var _view_frame: PanelContainer
var _view: JournalView
var _vscroll: VScrollBar
var _jump_bar: PanelContainer
var _jump_btn: Button

var _foot: Label
var _stats_label: Label
var _close_btn: Button


func setup(who: Node) -> void:
	_frame(who)
	column.add_theme_constant_override("separation", 9)

	# 1. Шапка: вид, название, сервер и пользователь, статус/свежесть.
	var head := row(column, 10)
	head.alignment = BoxContainer.ALIGNMENT_CENTER

	_kind_badge = _text("", 12, GO)
	_kind_badge.size_flags_vertical = SIZE_SHRINK_CENTER
	_kind_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.07, 0.14, 0.19), GO))
	_kind_badge.visible = false
	head.add_child(_kind_badge)

	_title_label = _text("Журнал", 22, INK)
	_title_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_title_label.clip_text = true
	_title_label.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(_title_label)

	_host_label = _text("", 13, SOFT)
	_host_label.size_flags_vertical = SIZE_SHRINK_CENTER
	_host_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_host_label.clip_text = true
	_host_label.add_theme_stylebox_override("normal", _pill_style(Color(0.055, 0.072, 0.095), CARD_BORDER))
	_host_label.visible = false
	head.add_child(_host_label)

	_status_pill = PanelContainer.new()
	_status_pill.size_flags_vertical = SIZE_SHRINK_CENTER
	_status_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.065, 0.082, 0.105), CARD_BORDER))
	var sp_row := row(_status_pill, 6)
	sp_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_status_icon = MiniBadge.new()
	sp_row.add_child(_status_icon)
	_status_label = _text("Загрузка…", 13, SOFT)
	sp_row.add_child(_status_label)
	head.add_child(_status_pill)

	# 2. Панель инструментов.
	_toolbar = row(column, 8)
	_toolbar.alignment = BoxContainer.ALIGNMENT_CENTER

	_search = edit(_toolbar, "Поиск по журналу (Ctrl+F)…")
	_search.add_theme_font_size_override("font_size", 15)
	_search.custom_minimum_size = Vector2(260, 34)
	_search.select_all_on_focus = false
	_search.clear_button_enabled = true
	_search.keep_editing_on_text_submit = true
	_search.text_changed.connect(_on_search_changed)

	_match_label = _text("", 13, SOFT)
	_match_label.custom_minimum_size.x = 76
	_match_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_match_label.visible = false
	_toolbar.add_child(_match_label)

	_prev_btn = _make_tool_btn(_toolbar, "↑", prev_match, "Предыдущее совпадение (Shift+F3)")
	_prev_btn.custom_minimum_size = Vector2(36, 34)
	_prev_btn.disabled = true
	_next_btn = _make_tool_btn(_toolbar, "↓", next_match, "Следующее совпадение (F3)")
	_next_btn.custom_minimum_size = Vector2(36, 34)
	_next_btn.disabled = true

	_err_btn = _make_tool_btn(_toolbar, "Ошибки и предупреждения", func() -> void: set_errors_only(not _errors_only), "Показать только ошибки и предупреждения (Alt+E)")
	_err_btn.custom_minimum_size.y = 34

	_copy_btn = _make_tool_btn(_toolbar, "Копировать", func() -> void: copy_selection(), "Скопировать выделенный текст (Ctrl+C)")
	_copy_btn.custom_minimum_size.y = 34
	_copy_btn.disabled = true

	_older_btn = _make_tool_btn(_toolbar, "Загрузить раньше", _request_more, "Запросить более ранние записи журнала")
	_older_btn.custom_minimum_size.y = 34

	# 3. Полоса фильтра по репликам (видна только если реплик > 1).
	_replica_bar = row(column, 8)
	_replica_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	_replica_bar.visible = false
	var rep_lbl := _text("Реплика:", 13, SOFT)
	rep_lbl.size_flags_vertical = SIZE_SHRINK_CENTER
	_replica_bar.add_child(rep_lbl)
	_replica_flow = HFlowContainer.new()
	_replica_flow.size_flags_horizontal = SIZE_EXPAND_FILL
	_replica_flow.add_theme_constant_override("h_separation", 6)
	_replica_flow.add_theme_constant_override("v_separation", 5)
	_replica_bar.add_child(_replica_flow)

	# 4. Полосы предупреждений (partial / lost-status / фильтр).
	_partial_banner = PanelContainer.new()
	_partial_banner.add_theme_stylebox_override("panel", _card_style(WARN_BG, AMBER.darkened(0.15), 6, 8))
	_partial_banner.visible = false
	var pb_row := row(_partial_banner, 8)
	pb_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var pb_ic := MiniBadge.new()
	pb_ic.mode = "warn"
	pb_ic.tone = AMBER
	pb_row.add_child(pb_ic)
	var pb_txt := line(pb_row, 13, INK, "Показаны не все записи, у пользователя нет доступа к полному журналу.")
	pb_txt.size_flags_horizontal = SIZE_EXPAND_FILL
	column.add_child(_partial_banner)

	_status_banner = PanelContainer.new()
	_status_banner.add_theme_stylebox_override("panel", _card_style(ERR_BG, Kit.LOST.darkened(0.15), 6, 8))
	_status_banner.visible = false
	var sb_row := row(_status_banner, 8)
	sb_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_status_banner_icon = MiniBadge.new()
	sb_row.add_child(_status_banner_icon)
	_status_banner_label = line(sb_row, 13, INK, "")
	_status_banner_label.size_flags_horizontal = SIZE_EXPAND_FILL
	column.add_child(_status_banner)

	_filter_banner = PanelContainer.new()
	_filter_banner.add_theme_stylebox_override("panel", _card_style(INFO_BG, GO.darkened(0.28), 6, 7))
	_filter_banner.visible = false
	var fb_row := row(_filter_banner, 10)
	fb_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_filter_banner_label = line(fb_row, 13, INK, "")
	_filter_banner_label.size_flags_horizontal = SIZE_EXPAND_FILL
	_clear_filter_btn = _make_tool_btn(fb_row, "Сбросить фильтры", _clear_filters)
	_clear_filter_btn.custom_minimum_size.y = 28
	column.add_child(_filter_banner)

	# 5. Основная лента журнала + полоса прокрутки + плавающая плашка «Новых строк: N».
	_view_frame = PanelContainer.new()
	_view_frame.size_flags_horizontal = SIZE_EXPAND_FILL
	_view_frame.size_flags_vertical = SIZE_EXPAND_FILL
	_view_frame.add_theme_stylebox_override("panel", _card_style(LIST_BG, CARD_BORDER, 7, 2))
	column.add_child(_view_frame)

	var view_stack := Control.new()
	view_stack.size_flags_horizontal = SIZE_EXPAND_FILL
	view_stack.size_flags_vertical = SIZE_EXPAND_FILL
	_view_frame.add_child(view_stack)

	var split := HBoxContainer.new()
	split.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	split.add_theme_constant_override("separation", 2)
	view_stack.add_child(split)

	_view = JournalView.new()
	_view.owner_panel = self
	_view.size_flags_horizontal = SIZE_EXPAND_FILL
	_view.size_flags_vertical = SIZE_EXPAND_FILL
	_view.user_scrolled.connect(_on_user_scrolled)
	_view.selection_changed.connect(_on_selection_changed)
	_view.hit_top_request.connect(_on_hit_top)
	_view.resized.connect(_on_view_resized)
	split.add_child(_view)

	_vscroll = VScrollBar.new()
	_vscroll.size_flags_vertical = SIZE_EXPAND_FILL
	_vscroll.custom_minimum_size.x = 13
	_vscroll.value_changed.connect(_on_scrollbar_changed)
	split.add_child(_vscroll)

	_jump_bar = PanelContainer.new()
	_jump_bar.anchor_left = 1.0
	_jump_bar.anchor_right = 1.0
	_jump_bar.anchor_top = 1.0
	_jump_bar.anchor_bottom = 1.0
	_jump_bar.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_jump_bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_jump_bar.offset_right = -24.0
	_jump_bar.offset_bottom = -12.0
	_jump_bar.add_theme_stylebox_override("panel", _pill_style(Color(0.065, 0.145, 0.200, 0.96), GO))
	_jump_bar.visible = false
	_jump_btn = Button.new()
	_jump_btn.flat = true
	_jump_btn.focus_mode = FOCUS_NONE
	_jump_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_jump_btn.add_theme_font_size_override("font_size", 13)
	_jump_btn.add_theme_color_override("font_color", INK)
	_jump_btn.add_theme_color_override("font_hover_color", CHOSEN)
	_jump_btn.pressed.connect(scroll_to_bottom)
	_jump_bar.add_child(_jump_btn)
	view_stack.add_child(_jump_bar)

	# 6. Нижняя строка.
	var footer := row(column, 12)
	footer.alignment = BoxContainer.ALIGNMENT_CENTER
	_foot = line(footer, 12, SOFT, "↑ ↓ / PgUp·PgDn  прокрутка      Shift+↑↓  выделить      Ctrl+C  копировать      Ctrl+F  поиск      F3  далее      End  вниз      Esc  закрыть")
	_foot.size_flags_horizontal = SIZE_EXPAND_FILL
	_stats_label = _text("", 13, DIM)
	_stats_label.size_flags_vertical = SIZE_SHRINK_CENTER
	footer.add_child(_stats_label)
	_close_btn = button(footer, "Закрыть   Esc", _back, true)
	_close_btn.custom_minimum_size = Vector2(124, 32)


func _ready() -> void:
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	_fit()


## Журнал обычной программы — файл, у него свои причины отсутствовать.
func _of_file() -> bool:
	return _about.get("kind") == "process"


## Открывает окно журнала для указанного источника: about = {title, kind, server, user}.
func show_journal(about: Dictionary) -> void:
	_about = about.duplicate()
	_view.of_file = _of_file()
	_tz_bias_sec = int(Time.get_time_zone_from_system().bias) * 60
	_day_cache.clear()
	_last_sec_cached = -1
	_last_day_id_cached = -1
	_capture_open_keys()

	var title := _clean_meta(about.get("title", ""))
	if title.is_empty():
		title = "Журнал"
	_title_label.text = title
	_title_label.tooltip_text = title

	var kind := _clean_meta(about.get("kind", "")).to_lower()
	var kind_txt: String = KIND_LABELS.get(kind, _clean_meta(about.get("kind", "")))
	_kind_badge.visible = not kind_txt.is_empty()
	_kind_badge.text = kind_txt

	var server := _clean_meta(about.get("server", ""))
	var user := _clean_meta(about.get("user", ""))
	var host_parts: PackedStringArray = []
	if not user.is_empty() and not server.is_empty():
		host_parts.append("%s@%s" % [user, server])
	elif not server.is_empty():
		host_parts.append(server)
	elif not user.is_empty():
		host_parts.append("пользователь: " + user)
	var host_txt := " · ".join(host_parts)
	_host_label.visible = not host_txt.is_empty()
	_host_label.text = host_txt
	_host_label.tooltip_text = host_txt
	var host_w := ThemeDB.fallback_font.get_string_size(host_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x + 20.0
	_host_label.custom_minimum_size.x = minf(host_w, 320.0) if not host_txt.is_empty() else 0.0

	_status = "waiting"
	_partial = false
	_fresh = true
	_reset_buffer()
	_replica_filter = ""
	_errors_only = false
	_search_query = ""
	_search_fold = ""
	_clear_matches()
	_suppress_search = true
	_search.text = ""
	_suppress_search = false
	_last_copied = ""
	_copy_flash_until_ms = 0
	_last_chrome_sig = ""
	_last_err_style = -1
	_last_jump_style = -1

	_fit()
	_view.ensure_metrics()
	_last_wrap_cols = _view.text_cols()
	_refresh_chrome()
	_sync_scrollbar()
	open(true)
	_release_text_focus()


## Добавляет пачку строк: {lines: [{at, stream, from, text, cut}], skipped, replaced, older}.
func add_lines(batch: Dictionary) -> void:
	if _status == "denied":
		return
	var raw_lines_v: Variant = batch.get("lines", [])
	var raw_lines: Array = raw_lines_v if raw_lines_v is Array else []
	var skipped := bool(batch.get("skipped", false))
	var replaced := bool(batch.get("replaced", false))
	var older := bool(batch.get("older", false))

	if raw_lines.is_empty() and not skipped and not replaced:
		return

	_view.ensure_metrics()
	var cols := _view.text_cols()
	_last_wrap_cols = cols
	var prev_replica_count := _replicas.size()

	if older:
		_prepend_batch(raw_lines, skipped, replaced, cols)
	else:
		_append_batch(raw_lines, skipped, replaced, cols)

	var now_has_replicas := _replicas.size() > 0
	if now_has_replicas != _view.has_replicas:
		_view.has_replicas = now_has_replicas
		_view._recalc_columns()
		_last_wrap_cols = _view.text_cols()
		_rebuild_rows_preserving_view()

	if _replicas.size() != prev_replica_count or _replicas.size() > 1:
		_refresh_replica_bar()

	_refresh_chrome()
	_sync_scrollbar()
	_view.queue_redraw()


## Обновляет состояние чтения: {status, partial, fresh}.
func set_state(state: Dictionary) -> void:
	var st := _clean_meta(state.get("status", _status)).to_lower()
	if not (st in VALID_STATUSES):
		st = "unavailable"
	_status = st
	_partial = bool(state.get("partial", false))
	_fresh = bool(state.get("fresh", true))

	if _status == "denied":
		_reset_buffer()
		_replica_filter = ""
		_errors_only = false
		_search_query = ""
		_search_fold = ""
		_clear_matches()
		_last_copied = ""
		_suppress_search = true
		_search.text = ""
		_suppress_search = false

	_view.status = _status
	_refresh_replica_bar()
	_refresh_chrome()
	_sync_scrollbar()
	_view.queue_redraw()


## --- Инкрементальное добавление и вытеснение (O(batch_size) при 5000 строках) ---

func _append_batch(raw_lines: Array, skipped: bool, replaced: bool, cols: int) -> void:
	var filter_active := _errors_only or not _replica_filter.is_empty()
	var search_active := not _search_fold.is_empty()
	var added_log_lines := 0

	if replaced:
		var mr := _make_marker("replaced", "Контейнер пересоздан — журнал начат заново")
		_entries.append(mr)
		_append_visible_entry(mr)
	if skipped:
		var ms := _make_marker("skipped", "Пропущена часть строк (поток шёл быстрее опроса или сдвинулась граница)")
		_entries.append(ms)
		_append_visible_entry(ms)

	# Быстрая групповая проверка чистоты всех текстов пачки за ОДИН вызов PCRE2.
	var batch_clean := _batch_texts_clean(raw_lines)

	for raw: Variant in raw_lines:
		if not (raw is Dictionary):
			continue
		var e := _parse_line(raw as Dictionary, cols, batch_clean)
		_entries.append(e)
		_line_total += 1
		added_log_lines += 1
		if not e.from.is_empty():
			_register_replica(e.from)
		if not filter_active or _passes_filter(e):
			_append_visible_entry(e)
			if search_active:
				_scan_entry_matches(e)

	if added_log_lines == 0 and not skipped and not replaced:
		return

	var evicted_h := 0.0
	if _line_total > MAX_LINES:
		var drop_need := _line_total - MAX_LINES
		var evicted_now := 0
		var e_size := _entries.size()
		while _entries_head < e_size and drop_need > 0:
			var old_e := _entries[_entries_head]
			if old_e.is_line:
				drop_need -= 1
				evicted_now += 1
				_line_total -= 1
				if not old_e.from.is_empty():
					_unregister_replica(old_e.from)
			_entries[_entries_head] = null
			_entries_head += 1
		while _entries_head < e_size and not _entries[_entries_head].is_line:
			_entries[_entries_head] = null
			_entries_head += 1

		_evicted_count += evicted_now
		var min_surviving_seq := _entries[_entries_head].seq if _entries_head < e_size else _next_seq

		evicted_h = _prune_front_rows(min_surviving_seq)
		_prune_front_matches(min_surviving_seq)
		_clamp_selection_after_evict(min_surviving_seq)
		_ensure_evicted_header_row()
		_maybe_compact_buffers()

	_view.total_lines = _line_total
	_view.hidden_lines = maxi(_line_total - _visible_log_count, 0)

	if _following:
		_unread_new = 0
		_view.scroll_y = _view.max_scroll()
	else:
		if evicted_h > 0.0:
			_view.scroll_y = clampf(_view.scroll_y - evicted_h, 0.0, _view.max_scroll())
		_unread_new += added_log_lines

	if _view.y_origin > 1.0e7:
		_rebase_row_y()


func _maybe_compact_buffers() -> void:
	if _entries_head >= COMPACT_THRESHOLD:
		_entries = _entries.slice(_entries_head)
		_entries_head = 0
	if _view.rows_head >= COMPACT_THRESHOLD:
		_view.rows = _view.rows.slice(_view.rows_head)
		_view.rows_head = 0
	if _m_head >= COMPACT_THRESHOLD:
		_m_seq = _m_seq.slice(_m_head)
		_m_start = _m_start.slice(_m_head)
		_m_head = 0


func _prepend_batch(raw_lines: Array, skipped: bool, replaced: bool, cols: int) -> void:
	var anchor_seq := -1
	var anchor_rel_y := 0.0
	var first_idx := _view.first_visible_row()
	if first_idx >= 0 and first_idx < _view.rows.size():
		for j in range(first_idx, _view.rows.size()):
			if _view.rows[j].type == ROW_LINE:
				anchor_seq = _view.rows[j].seq
				anchor_rel_y = (_view.rows[j].y - _view.y_origin) - _view.scroll_y
				break

	var room := maxi(MAX_LINES - _line_total, 0)
	var valid_raw: Array[Dictionary] = []
	for raw: Variant in raw_lines:
		if raw is Dictionary:
			valid_raw.append(raw as Dictionary)

	var take_start := 0
	if valid_raw.size() > room:
		_evicted_count += valid_raw.size() - room
		take_start = valid_raw.size() - room

	var prepended: Array[LogEntry] = []
	var old_count := valid_raw.size() - take_start
	if skipped and old_count > 0:
		prepended.append(_make_marker("skipped", "Пропущена часть строк (более ранние записи)"))
	for i in range(take_start, valid_raw.size()):
		var entry := _parse_line(valid_raw[i], cols)
		prepended.append(entry)
		_line_total += 1
		if not entry.from.is_empty():
			_register_replica(entry.from)
	if replaced:
		prepended.append(_make_marker("replaced", "Контейнер пересоздан — записи ниже от нового экземпляра"))
	elif skipped and old_count == 0:
		prepended.append(_make_marker("skipped", "Пропущена часть строк"))

	if prepended.is_empty():
		return

	var base_old := _entries[_entries_head].seq if _entries_head < _entries.size() else _next_seq
	var min_new := base_old - prepended.size()
	for k in prepended.size():
		prepended[k].seq = min_new + k

	if _entries_head > 0:
		_entries = _entries.slice(_entries_head)
		_entries_head = 0
	prepended.append_array(_entries)
	_entries = prepended

	_rebuild_rows_and_matches()

	if anchor_seq != -1 and not _following:
		for i in range(_view.rows_head, _view.rows.size()):
			var r := _view.rows[i]
			if r.type == ROW_LINE and r.seq == anchor_seq:
				_view.scroll_y = clampf((r.y - _view.y_origin) - anchor_rel_y, 0.0, _view.max_scroll())
				break
	elif _following:
		_view.scroll_y = _view.max_scroll()
	_top_emitted_for_seq = -1


func _append_visible_entry(e: LogEntry) -> void:
	if e.is_line:
		var dkey := e.date_key
		if not dkey.is_empty() and dkey != _last_date_key:
			var dr := LogEntry.new()
			dr.type = ROW_DATE
			dr.is_line = false
			dr.seq = e.seq
			dr.date_label = e.date_label
			dr.h = H_DATE
			dr.y = _view.next_y
			_view.next_y += H_DATE
			_view.rows.append(dr)
			_last_date_key = dkey
		var rh := _line_row_height(e)
		_visible_log_count += 1
		e.type = ROW_LINE
		e.h = rh
		e.zebra = _visible_log_count & 1
		e.y = _view.next_y
		_view.next_y += rh
		_view.rows.append(e)
	else:
		e.type = ROW_MARKER
		e.h = H_MARKER
		e.y = _view.next_y
		_view.next_y += H_MARKER
		_view.rows.append(e)


func _prune_front_rows(min_seq: int) -> float:
	var r_size := _view.rows.size()
	if _view.rows_head >= r_size:
		return 0.0
	var old_origin := _view.y_origin
	var had_evict_row := _view.rows[_view.rows_head].type == ROW_EVICTED
	var ev_row: LogEntry = _view.rows[_view.rows_head] if had_evict_row else null
	var cursor := _view.rows_head + (1 if had_evict_row else 0)
	var dropped_lines := 0

	while cursor < r_size and _view.rows[cursor].seq < min_seq:
		if _view.rows[cursor].type == ROW_LINE:
			dropped_lines += 1
		_view.rows[cursor] = null
		cursor += 1

	if cursor == _view.rows_head + (1 if had_evict_row else 0):
		return 0.0

	_visible_log_count = maxi(_visible_log_count - dropped_lines, 0)
	if had_evict_row:
		_view.rows[_view.rows_head] = null
		var new_head := cursor - 1
		var new_first_y := _view.rows[cursor].y if cursor < r_size else _view.next_y
		ev_row.y = new_first_y - ev_row.h
		_view.rows[new_head] = ev_row
		_view.rows_head = new_head
		_view.y_origin = ev_row.y
	else:
		_view.rows_head = cursor
		_view.y_origin = _view.rows[cursor].y if cursor < r_size else _view.next_y

	if _view.rows_head >= r_size:
		_last_date_key = ""
	return maxf(_view.y_origin - old_origin, 0.0)


func _ensure_evicted_header_row() -> void:
	if _evicted_count <= 0:
		return
	var msg := "Старые строки вытеснены из памяти: %d (хранятся последние %d)" % [_evicted_count, MAX_LINES]
	if _view.rows_head < _view.rows.size() and _view.rows[_view.rows_head].type == ROW_EVICTED:
		_view.rows[_view.rows_head].text = msg
		return
	var ev_row := LogEntry.new()
	ev_row.type = ROW_EVICTED
	ev_row.is_line = false
	ev_row.seq = -2147483647
	ev_row.text = msg
	ev_row.h = H_EVICT
	var first_y := _view.rows[_view.rows_head].y if _view.rows_head < _view.rows.size() else _view.next_y
	ev_row.y = first_y - H_EVICT
	if _view.rows_head > 0:
		_view.rows_head -= 1
		_view.rows[_view.rows_head] = ev_row
	else:
		_view.rows.push_front(ev_row)
	_view.y_origin = ev_row.y
	if not _following:
		_view.scroll_y += H_EVICT


func _clear_matches() -> void:
	_m_seq.clear()
	_m_start.clear()
	_m_head = 0
	_active_match = -1


func _prune_front_matches(min_seq: int) -> void:
	var m_size := _m_seq.size()
	if _m_head >= m_size:
		return
	var old_head := _m_head
	while _m_head < m_size and _m_seq[_m_head] < min_seq:
		_m_head += 1
	var drop := _m_head - old_head
	if drop == 0:
		return
	var rem := m_size - _m_head
	if _active_match >= 0:
		_active_match -= drop
		if _active_match < 0:
			_active_match = 0 if rem > 0 else -1
	_sync_active_match_view()


func _clamp_selection_after_evict(min_seq: int) -> void:
	if not _view.sel_active:
		return
	if _view.sel_anchor_seq < min_seq and _view.sel_focus_seq < min_seq:
		_view.sel_active = false
		_on_selection_changed()
		return
	if _view.sel_anchor_seq < min_seq:
		_view.sel_anchor_seq = min_seq
		_view.sel_anchor_col = 0
	if _view.sel_focus_seq < min_seq:
		_view.sel_focus_seq = min_seq
		_view.sel_focus_col = 0


func _rebase_row_y() -> void:
	var shift := _view.y_origin
	if shift == 0.0:
		return
	for i in range(_view.rows_head, _view.rows.size()):
		_view.rows[i].y -= shift
	_view.y_origin = 0.0
	_view.next_y -= shift


func _rebuild_rows_and_matches() -> void:
	_view.rows.clear()
	_view.rows_head = 0
	_view.y_origin = 0.0
	_view.next_y = 0.0
	_last_date_key = ""
	_visible_log_count = 0

	var cols := _view.text_cols()
	_last_wrap_cols = cols
	var filter_active := _errors_only or not _replica_filter.is_empty()
	var search_active := not _search_fold.is_empty()

	var prev_match_seq := _view.active_match_seq
	var prev_match_start := _view.active_match_start
	_clear_matches()

	if _evicted_count > 0:
		var ev := LogEntry.new()
		ev.type = ROW_EVICTED
		ev.is_line = false
		ev.seq = -2147483647
		ev.text = "Старые строки вытеснены из памяти: %d (хранятся последние %d)" % [_evicted_count, MAX_LINES]
		ev.h = H_EVICT
		ev.y = _view.next_y
		_view.next_y += H_EVICT
		_view.rows.append(ev)

	for i in range(_entries_head, _entries.size()):
		var e := _entries[i]
		if e.is_line:
			if e.wrap_cols != cols:
				_compute_wrap(e, cols)
			if not filter_active or _passes_filter(e):
				_append_visible_entry(e)
				if search_active:
					_scan_entry_matches(e)
		else:
			_append_visible_entry(e)

	_view.total_lines = _line_total
	_view.hidden_lines = maxi(_line_total - _visible_log_count, 0)

	var m_cnt := _m_seq.size() - _m_head
	_active_match = -1
	if m_cnt > 0:
		if prev_match_seq >= 0:
			for k in m_cnt:
				var idx := _m_head + k
				if _m_seq[idx] == prev_match_seq and _m_start[idx] == prev_match_start:
					_active_match = k
					break
		if _active_match < 0:
			_active_match = 0
	_sync_active_match_view()


func _rebuild_rows_preserving_view() -> void:
	var anchor_seq := top_visible_seq()
	var anchor_offset := 0.0
	if anchor_seq != -1 and not _following:
		for i in range(_view.rows_head, _view.rows.size()):
			var r := _view.rows[i]
			if r.type == ROW_LINE and r.seq == anchor_seq:
				anchor_offset = (r.y - _view.y_origin) - _view.scroll_y
				break
	_rebuild_rows_and_matches()
	if _following:
		_view.scroll_y = _view.max_scroll()
	elif anchor_seq != -1:
		for i in range(_view.rows_head, _view.rows.size()):
			var r := _view.rows[i]
			if r.type == ROW_LINE and r.seq == anchor_seq:
				_view.scroll_y = clampf((r.y - _view.y_origin) - anchor_offset, 0.0, _view.max_scroll())
				break
	_view.clamp_scroll()


func _reset_buffer() -> void:
	_entries.clear()
	_entries_head = 0
	_line_total = 0
	_next_seq = INITIAL_SEQ
	_evicted_count = 0
	_replicas.clear()
	_replica_counts.clear()
	_replica_colors.clear()
	_following = true
	_unread_new = 0
	_last_date_key = ""
	_visible_log_count = 0
	_top_emitted_for_seq = -1
	_view.rows.clear()
	_view.rows_head = 0
	_view.y_origin = 0.0
	_view.next_y = 0.0
	_view.scroll_y = 0.0
	_view.total_lines = 0
	_view.hidden_lines = 0
	_view.has_replicas = false
	_view.cursor_seq = -1
	_view.sel_active = false
	_view.sel_anchor_seq = -1
	_view.sel_focus_seq = -1
	_view.search_fold = ""
	_view.active_match_seq = -1
	_view.active_match_start = -1
	_view.active_match_len = 0


## --- Разбор и очистка чужих строк ---

func _make_marker(mkind: String, text: String) -> LogEntry:
	var e := LogEntry.new()
	e.seq = _next_seq
	_next_seq += 1
	e.is_line = false
	e.marker_kind = mkind
	e.text = text
	return e


static func _batch_texts_clean(raw_lines: Array) -> bool:
	if raw_lines.size() < 4:
		return false
	var buf := PackedStringArray()
	buf.resize(raw_lines.size())
	for i in raw_lines.size():
		var item: Variant = raw_lines[i]
		if item is Dictionary:
			var tv: Variant = (item as Dictionary).get("text", "")
			if tv is String:
				buf[i] = tv as String
	_ensure_regexes()
	return _dirty_re.search(" ".join(buf)) == null


func _parse_line(raw: Dictionary, cols: int, text_preverified_clean := false) -> LogEntry:
	var e := LogEntry.new()
	e.seq = _next_seq
	_next_seq += 1

	var at_val: Variant = raw.get("at", null)
	if at_val is int or at_val is float:
		var af := float(at_val)
		if is_finite(af) and af > 0.0 and af <= float(MAX_UNIX):
			var local_sec: int = int(af) + _tz_bias_sec
			if local_sec >= 0:
				if local_sec == _last_sec_cached:
					e.time_str = _last_time_str_cached
					e.date_key = _last_day_key_cached
					e.date_label = _last_day_lbl_cached
				else:
					var day_id: int = local_sec / 86400
					var tod: int = local_sec % 86400
					var hh: int = tod / 3600
					var mm: int = (tod % 3600) / 60
					var ss: int = tod % 60
					var tstr: String = DIGITS_2[hh] + ":" + DIGITS_2[mm] + ":" + DIGITS_2[ss]
					e.time_str = tstr
					_last_sec_cached = local_sec
					_last_time_str_cached = tstr
					if day_id != _last_day_id_cached:
						var dinfo := _day_info(day_id)
						_last_day_id_cached = day_id
						_last_day_key_cached = dinfo.key
						_last_day_lbl_cached = dinfo.label
					e.date_key = _last_day_key_cached
					e.date_label = _last_day_lbl_cached

	var raw_t: Variant = raw.get("text", "")
	var text := (raw_t as String) if (text_preverified_clean and raw_t is String) else _clean_log_text(raw_t, true)
	var from_v: Variant = raw.get("from", "")
	var from := _clean_small(from_v) if (from_v is String and not (from_v as String).is_empty()) else ""
	var stream_v: Variant = raw.get("stream", "")
	var stream_raw := _clean_small(stream_v).to_lower() if (stream_v is String and not (stream_v as String).is_empty()) else ""

	e.text = text
	e.from = from
	if not from.is_empty():
		e.replica_tone = _color_for_replica(from)
	e.cut = bool(raw.get("cut", false))
	_assign_stream_severity(e, stream_raw, text)
	if text.length() <= cols:
		e.wrap_cols = cols
	else:
		_compute_wrap(e, cols)
	return e


func _day_info(day_id: int) -> Dictionary:
	var hit: Variant = _day_cache.get(day_id, null)
	if hit != null:
		return hit as Dictionary
	var dt := Time.get_datetime_dict_from_unix_time(day_id * 86400)
	var key := "%04d-%02d-%02d" % [int(dt.year), int(dt.month), int(dt.day)]
	var m_idx := clampi(int(dt.month) - 1, 0, 11)
	var lbl := "%d %s %04d" % [int(dt.day), MONTHS_RU[m_idx], int(dt.year)]
	var info := {"key": key, "label": lbl}
	_day_cache[day_id] = info
	return info


static func _assign_stream_severity(e: LogEntry, stream_low: String, clean_text: String) -> void:
	match stream_low:
		"emerg", "emergency", "0":
			e.sev = 2
			e.stream_label = "EMERG"
		"alert", "1":
			e.sev = 2
			e.stream_label = "ALERT"
		"crit", "critical", "2":
			e.sev = 2
			e.stream_label = "CRIT"
		"err", "error", "stderr", "3":
			e.sev = 2
			e.stream_label = "ERR"
		"warning", "warn", "4":
			e.sev = 1
			e.stream_label = "WARN"
		"notice", "5":
			e.sev = 0
			e.stream_label = "NOTE"
		"info", "6":
			e.sev = 0
			e.stream_label = "INFO"
		"debug", "7":
			e.sev = 0
			e.stream_label = "DBG"
		"out", "stdout", "":
			var inferred := _infer_text_severity(clean_text)
			if inferred == 2:
				e.sev = 2
				e.stream_label = "ERR"
			elif inferred == 1:
				e.sev = 1
				e.stream_label = "WARN"
			else:
				e.sev = 0
				e.stream_label = "OUT" if not stream_low.is_empty() else ""
		_:
			e.sev = 0
			e.stream_label = stream_low.left(5).to_upper()


static func _infer_text_severity(text: String) -> int:
	if text.is_empty():
		return 0
	var head := text.left(64)
	if not (head.contains(":") or head.contains("[")):
		return 0
	var may_err := head.containsn("err") or head.containsn("fatal") or head.containsn("panic") or head.containsn("crit") or head.containsn("ошиб")
	var may_warn := head.containsn("warn") or head.containsn("предуп")
	if not may_err and not may_warn:
		return 0
	_ensure_regexes()
	if may_err and _sev_err_re.search(head) != null:
		return 2
	if may_warn and _sev_warn_re.search(head) != null:
		return 1
	return 0


static func _ensure_regexes() -> void:
	if _dirty_re != null:
		return
	_dirty_re = RegEx.new()
	_dirty_re.compile("[\\x00-\\x1f\\x7f-\\x9f\\x{061c}\\x{200b}-\\x{200f}\\x{2028}-\\x{202e}\\x{2060}-\\x{206f}\\x{feff}]")
	_sev_err_re = RegEx.new()
	_sev_err_re.compile("(?i)(?:^|[\\s\\]:|])(?:\\[(?:error|err|fatal|panic|crit)\\]|(?:error|fatal|panic|ошибка):)")
	_sev_warn_re = RegEx.new()
	_sev_warn_re.compile("(?i)(?:^|[\\s\\]:|])(?:\\[(?:warn|warning)\\]|(?:warn|warning|предупреждение):)")


static func _clean_small(value: Variant) -> String:
	if not (value is String):
		return ""
	var src: String = value
	if src.is_empty():
		return ""
	var hit: Variant = _small_clean_cache.get(src, null)
	if hit != null:
		return hit as String
	if _small_clean_cache.size() >= 1024:
		_small_clean_cache.clear()
	var cleaned := _clean_log_text(src, false)
	_small_clean_cache[src] = cleaned
	return cleaned


static func _compute_wrap(entry: LogEntry, cols: int) -> void:
	var text := entry.text
	var n := text.length()
	entry.wrap_cols = cols
	if n <= cols:
		if not entry.wrap_chunks.is_empty():
			entry.wrap_chunks = PackedStringArray()
			entry.wrap_starts = PackedInt32Array()
		return
	var chunks := PackedStringArray()
	var starts := PackedInt32Array()
	var pos := 0
	while pos < n:
		var rem := n - pos
		if rem <= cols:
			chunks.append(text.substr(pos, rem))
			starts.append(pos)
			break
		var cut_at := pos + cols
		var min_break := pos + maxi(cols - (cols / 3), 1)
		var sp := -1
		for k in range(cut_at, min_break - 1, -1):
			if text[k] == " ":
				sp = k
				break
		if sp > pos:
			chunks.append(text.substr(pos, sp - pos))
			starts.append(pos)
			pos = sp + 1
		else:
			chunks.append(text.substr(pos, cols))
			starts.append(pos)
			pos += cols
	if chunks.is_empty():
		chunks.append("")
		starts.append(0)
	entry.wrap_chunks = chunks
	entry.wrap_starts = starts


func _line_row_height(entry: LogEntry) -> float:
	if entry.wrap_chunks.is_empty():
		var extra := 1 if (entry.cut and entry.text.length() + 18 > _last_wrap_cols) else 0
		return float(1 + extra) * LINE_H + ROW_PAD_Y * 2.0
	var chunks := entry.wrap_chunks
	var extra_cut := 1 if (entry.cut and chunks[chunks.size() - 1].length() + 18 > _last_wrap_cols) else 0
	return float(chunks.size() + extra_cut) * LINE_H + ROW_PAD_Y * 2.0


func _passes_filter(e: LogEntry) -> bool:
	if _errors_only and e.sev < 1:
		return false
	if not _replica_filter.is_empty() and e.from != _replica_filter:
		return false
	return true


func _scan_entry_matches(e: LogEntry) -> void:
	var text := e.text
	if text.is_empty():
		return
	var pos := 0
	var seq := e.seq
	var q_len := maxi(_search_fold.length(), 1)
	if text.contains("ё") or text.contains("Ё"):
		if e.text_fold.is_empty():
			e.text_fold = text.to_lower().replace("ё", "е")
		var folded := e.text_fold
		while true:
			var found := folded.find(_search_fold, pos)
			if found < 0:
				break
			_m_seq.append(seq)
			_m_start.append(found)
			pos = found + q_len
	else:
		while true:
			var found := text.findn(_search_fold, pos)
			if found < 0:
				break
			_m_seq.append(seq)
			_m_start.append(found)
			pos = found + q_len


## Очищает чужую строку от ANSI (CSI/OSC/DCS/C1), управляющих символов, BOM и BiDi-знаков.
static func _clean_log_text(value: Variant, keep_spaces := true) -> String:
	if not (value is String):
		return ""
	var src: String = value
	var n := src.length()
	if n == 0:
		return ""
	_ensure_regexes()
	if _dirty_re.search(src) == null:
		return src if keep_spaces else src.strip_edges()

	var parts := PackedStringArray()
	var seg_start := 0
	var i := 0
	while i < n:
		var c := src.unicode_at(i)
		var is_bad := c < 0x20 or (c >= 0x7f and c <= 0x9f) or c == 0x061c or (c >= 0x200b and c <= 0x200f) or (c >= 0x2028 and c <= 0x202e) or (c >= 0x2060 and c <= 0x206f) or c == 0xfeff
		if not is_bad:
			i += 1
			continue
		if i > seg_start:
			parts.append(src.substr(seg_start, i - seg_start))
		if c == 0x1b:
			i += 1
			if i < n:
				var nxt := src.unicode_at(i)
				if nxt == 0x5b:
					i += 1
					while i < n:
						var cc := src.unicode_at(i)
						i += 1
						if cc >= 0x40 and cc <= 0x7e:
							break
				elif nxt == 0x5d or nxt == 0x50 or nxt == 0x5e or nxt == 0x5f or nxt == 0x58:
					i += 1
					while i < n:
						var cc := src.unicode_at(i)
						i += 1
						if cc == 0x07 or cc == 0x9c:
							break
						if cc == 0x1b and i < n and src.unicode_at(i) == 0x5c:
							i += 1
							break
				else:
					i += 1
		elif c == 0x9b:
			i += 1
			while i < n:
				var cc := src.unicode_at(i)
				i += 1
				if cc >= 0x40 and cc <= 0x7e:
					break
		elif c == 0x90 or c == 0x98 or (c >= 0x9d and c <= 0x9f):
			i += 1
			while i < n:
				var cc := src.unicode_at(i)
				i += 1
				if cc == 0x07 or cc == 0x9c:
					break
				if cc == 0x1b and i < n and src.unicode_at(i) == 0x5c:
					i += 1
					break
		elif c == 0x09:
			parts.append("    " if keep_spaces else " ")
			i += 1
		elif c == 0x0a or c == 0x0d:
			parts.append(" ")
			i += 1
		else:
			i += 1
		seg_start = i
	if seg_start < n:
		parts.append(src.substr(seg_start, n - seg_start))
	var out := "".join(parts)
	return out if keep_spaces else out.strip_edges()


static func _clean_meta(value: Variant) -> String:
	return _clean_log_text(value, false)


## --- Реплики ---

func _register_replica(rname: String) -> void:
	if not _replica_counts.has(rname):
		_replica_counts[rname] = 1
		_replicas.append(rname)
		_color_for_replica(rname)
	else:
		_replica_counts[rname] = int(_replica_counts[rname]) + 1


func _unregister_replica(rname: String) -> void:
	if not _replica_counts.has(rname):
		return
	var next_c := int(_replica_counts[rname]) - 1
	if next_c <= 0:
		if _replica_filter == rname:
			_replica_counts[rname] = 0
		else:
			_replica_counts.erase(rname)
			_replicas.erase(rname)
	else:
		_replica_counts[rname] = next_c


func _color_for_replica(rname: String) -> Color:
	var hit: Variant = _replica_colors.get(rname, null)
	if hit != null:
		return hit as Color
	var col: Color = REPLICA_PALETTE[_replica_colors.size() % REPLICA_PALETTE.size()]
	_replica_colors[rname] = col
	return col


func _refresh_replica_bar() -> void:
	var show_bar := _status != "denied" and (_replicas.size() > 1 or not _replica_filter.is_empty())
	_replica_bar.visible = show_bar
	if not show_bar:
		return

	var needed := 1 + _replicas.size()
	while _replica_pool.size() < needed:
		var chip := Button.new()
		chip.focus_mode = FOCUS_ALL
		chip.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		chip.add_theme_font_size_override("font_size", 12)
		chip.custom_minimum_size.y = 26
		var pool_idx := _replica_pool.size()
		chip.pressed.connect(func() -> void: _on_replica_chip_pressed(pool_idx))
		_replica_flow.add_child(chip)
		_replica_pool.append(chip)

	for i in _replica_pool.size():
		var chip := _replica_pool[i]
		if i >= needed:
			chip.visible = false
			continue
		chip.visible = true
		if i == 0:
			var on := _replica_filter.is_empty()
			var txt := "Все (%d)" % _line_total
			if chip.text != txt:
				chip.text = txt
			var sig := "all:%d" % (1 if on else 0)
			if str(chip.get_meta("style_sig", "")) != sig:
				chip.set_meta("replica", "")
				chip.set_meta("style_sig", sig)
				_style_chip(chip, on, GO)
		else:
			var rname := _replicas[i - 1]
			var cnt := int(_replica_counts.get(rname, 0))
			var on := _replica_filter == rname
			var txt := "● %s (%d)" % [rname, cnt]
			if chip.text != txt:
				chip.text = txt
			var sig := "%s:%d" % [rname, 1 if on else 0]
			if str(chip.get_meta("style_sig", "")) != sig:
				var rtone := _color_for_replica(rname)
				chip.set_meta("replica", rname)
				chip.set_meta("style_sig", sig)
				_style_chip(chip, on, rtone)


func _on_replica_chip_pressed(pool_idx: int) -> void:
	if pool_idx < 0 or pool_idx >= _replica_pool.size():
		return
	var rname := str(_replica_pool[pool_idx].get_meta("replica", ""))
	set_replica_filter(rname)


## --- Обновление шапки, баннеров и кнопок ---

func _refresh_chrome() -> void:
	var is_denied := _status == "denied"
	_toolbar.visible = not is_denied

	var chrome_sig := "%s|%d|%d|%d" % [_status, 1 if _partial else 0, 1 if _fresh else 0, 1 if _line_total > 0 else 0]
	if chrome_sig != _last_chrome_sig:
		_last_chrome_sig = chrome_sig
		var st_text := "Загрузка…"
		var st_tone := Kit.SLATE
		var st_mode := "fresh"
		var st_code := "waiting"
		match _status:
			"waiting":
				st_text = "Загрузка…"
				st_tone = Kit.SLATE
				st_code = "waiting"
			"ok":
				if _fresh:
					st_text = "Обновляется"
					st_tone = GO
					st_code = "fresh"
				else:
					st_text = "Устарело"
					st_tone = AMBER
					st_code = "stale"
			"denied":
				st_text = "Доступ закрыт"
				st_tone = Kit.DENIED
				st_code = "denied"
			"lost":
				st_text = "Нет связи"
				st_tone = Kit.LOST
				st_code = "lost"
			"missing":
				st_text = "Не найден"
				st_tone = AMBER
				st_mode = "warn"
			"absent":
				st_text = "Нет файла" if _of_file() else "Нет инструмента"
				st_tone = AMBER
				st_mode = "warn"
			"unavailable":
				st_text = "Недоступно"
				st_tone = AMBER
				st_mode = "warn"
		_status_icon.mode = st_mode
		_status_icon.code = st_code
		_status_icon.tone = st_tone
		_status_icon.queue_redraw()
		_status_label.text = st_text
		_status_label.add_theme_color_override("font_color", st_tone)
		_status_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.065, 0.082, 0.105), st_tone))

		_partial_banner.visible = not is_denied and _partial

		var show_sbanner := false
		var sb_text := ""
		var sb_tone := AMBER
		var sb_mode := "warn"
		var sb_code := "lost"
		var sb_bg := WARN_BG
		if not is_denied and _line_total > 0:
			if _status == "lost":
				show_sbanner = true
				sb_text = "Связь с сервером потеряна — показаны ранее полученные строки, обновления остановлены."
				sb_tone = Kit.LOST
				sb_mode = "fresh"
				sb_code = "lost"
				sb_bg = ERR_BG
			elif _status == "missing":
				show_sbanner = true
				sb_text = "Источник не найден на сервере — показаны прежние строки."
			elif _status == "absent":
				show_sbanner = true
				sb_text = "Файл журнала не найден — показаны прежние строки." if _of_file() else "На сервере отсутствует инструмент чтения — показаны прежние строки."
			elif _status == "unavailable":
				show_sbanner = true
				sb_text = "Чтение журнала временно недоступно — показаны прежние строки."
			elif _status == "ok" and not _fresh:
				show_sbanner = true
				sb_text = "Данные журнала устарели — показаны последние полученные строки."
				sb_mode = "fresh"
				sb_code = "stale"
		_status_banner.visible = show_sbanner
		if show_sbanner:
			_status_banner.add_theme_stylebox_override("panel", _card_style(sb_bg, sb_tone.darkened(0.18), 6, 7))
			_status_banner_icon.mode = sb_mode
			_status_banner_icon.code = sb_code
			_status_banner_icon.tone = sb_tone
			_status_banner_icon.queue_redraw()
			_status_banner_label.text = sb_text

	var err_st := 1 if _errors_only else 0
	if err_st != _last_err_style:
		_last_err_style = err_st
		_style_chip(_err_btn, _errors_only, AMBER if _errors_only else SOFT)

	var filter_active := not is_denied and (_errors_only or not _replica_filter.is_empty())
	var hidden := maxi(_line_total - _visible_log_count, 0)
	_filter_banner.visible = filter_active
	if filter_active:
		var desc_parts: PackedStringArray = []
		if _errors_only:
			desc_parts.append("только ошибки и предупреждения")
		if not _replica_filter.is_empty():
			desc_parts.append("реплика «%s»" % _replica_filter)
		_filter_banner_label.text = "Фильтр (%s): показано %d из %d · скрыто строк: %d" % [", ".join(desc_parts), _visible_log_count, _line_total, hidden]

	var has_q := not _search_fold.is_empty()
	var m_cnt := match_count()
	_match_label.visible = has_q and not is_denied
	if has_q:
		if m_cnt == 0:
			_match_label.text = "0 / 0"
			_match_label.add_theme_color_override("font_color", AMBER)
		else:
			_match_label.text = "%d / %d" % [_active_match + 1, m_cnt]
			_match_label.add_theme_color_override("font_color", CHOSEN)
	_prev_btn.disabled = is_denied or m_cnt == 0
	_next_btn.disabled = is_denied or m_cnt == 0
	_older_btn.disabled = is_denied or _status == "lost"

	var has_sel := not is_denied and _view.sel_active and (_view.sel_anchor_seq != _view.sel_focus_seq or _view.sel_anchor_col != _view.sel_focus_col)
	_copy_btn.disabled = not has_sel
	if _copy_flash_until_ms > 0 and Time.get_ticks_msec() < _copy_flash_until_ms:
		_copy_btn.text = "Скопировано"
	else:
		_copy_btn.text = "Копировать"

	var show_jump := not is_denied and not _following and _view.max_scroll() > 4.0
	_jump_bar.visible = show_jump
	if show_jump:
		var jst := 1 if _unread_new > 0 else 0
		if jst != _last_jump_style:
			_last_jump_style = jst
			if _unread_new > 0:
				_jump_bar.add_theme_stylebox_override("panel", _pill_style(Color(0.085, 0.200, 0.265, 0.97), GO))
			else:
				_jump_bar.add_theme_stylebox_override("panel", _pill_style(Color(0.060, 0.082, 0.110, 0.94), CARD_BORDER))
		if _unread_new > 0:
			_jump_btn.text = "↓  Новых строк: %d   ·   End" % _unread_new
		else:
			_jump_btn.text = "↓  К последним строкам   ·   End"

	if is_denied:
		_stats_label.visible = false
		_stats_label.text = ""
		_foot.text = "Esc  закрыть"
	else:
		_stats_label.visible = true
		_foot.text = "↑ ↓ / PgUp·PgDn  прокрутка      Shift+↑↓  выделить      Ctrl+C  копировать      Ctrl+F  поиск      F3  далее      End  вниз      Esc  закрыть"
		var stat := "Строк: %d" % _line_total
		if _evicted_count > 0:
			stat += " (вытеснено %d)" % _evicted_count
		if _stats_label.text != stat:
			_stats_label.text = stat


## --- Публичные действия и программное управление ---

func set_search(query: String) -> void:
	if _status == "denied":
		return
	_suppress_search = true
	_search.text = query
	_suppress_search = false
	_on_search_changed(query)


func _on_search_changed(text: String) -> void:
	if _suppress_search or _status == "denied":
		return
	_search_query = text
	_search_fold = _clean_log_text(text, true).to_lower().replace("ё", "е")
	_view.search_fold = _search_fold
	_clear_matches()

	if not _search_fold.is_empty():
		for i in range(_view.rows_head, _view.rows.size()):
			var r := _view.rows[i]
			if r.type == ROW_LINE:
				_scan_entry_matches(r)
		var m_cnt := _m_seq.size() - _m_head
		if m_cnt > 0:
			if _following:
				_active_match = m_cnt - 1
			else:
				var top_seq := top_visible_seq()
				_active_match = 0
				for k in m_cnt:
					if _m_seq[_m_head + k] >= top_seq:
						_active_match = k
						break
	_sync_active_match_view()
	if _active_match >= 0:
		_reveal_active_match()
	_refresh_chrome()
	_view.queue_redraw()


func next_match() -> void:
	var m_cnt := match_count()
	if _status == "denied" or m_cnt == 0:
		return
	_active_match = (_active_match + 1) % m_cnt
	_sync_active_match_view()
	_reveal_active_match()
	_refresh_chrome()
	_view.queue_redraw()


func prev_match() -> void:
	var m_cnt := match_count()
	if _status == "denied" or m_cnt == 0:
		return
	_active_match = (_active_match - 1 + m_cnt) % m_cnt
	_sync_active_match_view()
	_reveal_active_match()
	_refresh_chrome()
	_view.queue_redraw()


func _sync_active_match_view() -> void:
	var m_cnt := _m_seq.size() - _m_head
	if _active_match >= 0 and _active_match < m_cnt:
		var idx := _m_head + _active_match
		_view.active_match_seq = _m_seq[idx]
		_view.active_match_start = _m_start[idx]
		_view.active_match_len = _search_fold.length()
	else:
		_view.active_match_seq = -1
		_view.active_match_start = -1
		_view.active_match_len = 0


func _reveal_active_match() -> void:
	var m_cnt := _m_seq.size() - _m_head
	if _active_match < 0 or _active_match >= m_cnt:
		return
	var target_seq := _m_seq[_m_head + _active_match]
	for i in range(_view.rows_head, _view.rows.size()):
		if _view.rows[i].type == ROW_LINE and _view.rows[i].seq == target_seq:
			_view.cursor_seq = target_seq
			_view.reveal_row(i, 42.0)
			_update_following_from_scroll()
			_sync_scrollbar()
			break


func set_errors_only(on: bool) -> void:
	if _status == "denied" or _errors_only == on:
		return
	_errors_only = on
	_rebuild_rows_preserving_view()
	_refresh_chrome()
	_sync_scrollbar()
	_view.queue_redraw()


func set_replica_filter(replica: String) -> void:
	if _status == "denied":
		return
	var clean_r := _clean_meta(replica)
	if _replica_filter == clean_r:
		return
	_replica_filter = clean_r
	_rebuild_rows_preserving_view()
	_refresh_replica_bar()
	_refresh_chrome()
	_sync_scrollbar()
	_view.queue_redraw()


func _clear_filters() -> void:
	_errors_only = false
	_replica_filter = ""
	_rebuild_rows_preserving_view()
	_refresh_replica_bar()
	_refresh_chrome()
	_sync_scrollbar()
	_view.queue_redraw()


func scroll_to_bottom() -> void:
	if _status == "denied":
		return
	_following = true
	_unread_new = 0
	_view.scroll_y = _view.max_scroll()
	for i in range(_view.rows.size() - 1, _view.rows_head - 1, -1):
		if _view.rows[i].type == ROW_LINE:
			_view.cursor_seq = _view.rows[i].seq
			break
	_sync_scrollbar()
	_refresh_chrome()
	_view.queue_redraw()


func scroll_to_top() -> void:
	if _status == "denied":
		return
	var was_top := _view.scroll_y <= 0.5
	_view.scroll_y = 0.0
	if _view.max_scroll() > 4.0:
		_following = false
	for i in range(_view.rows_head, _view.rows.size()):
		if _view.rows[i].type == ROW_LINE:
			_view.cursor_seq = _view.rows[i].seq
			break
	_sync_scrollbar()
	_refresh_chrome()
	_view.queue_redraw()
	if was_top or _view.scroll_y <= 0.5:
		_request_more()


func scroll_by(dy: float) -> void:
	if _status == "denied":
		return
	var before := _view.scroll_y
	_view.scroll_y = clampf(_view.scroll_y + dy, 0.0, _view.max_scroll())
	_on_user_scrolled(_view.scroll_y, -1 if dy < 0.0 else 1)
	if dy < 0.0 and (before <= 0.5 or _view.scroll_y <= 0.5):
		_on_hit_top()
	_view.queue_redraw()


func copy_selection() -> String:
	if _status == "denied":
		return ""
	var txt := selected_text()
	if txt.is_empty():
		return ""
	_last_copied = txt
	if DisplayServer.get_name() != "headless":
		DisplayServer.clipboard_set(txt)
	_copy_flash_until_ms = Time.get_ticks_msec() + 1400
	_refresh_chrome()
	return txt


func selected_text() -> String:
	if _status == "denied" or not _view.sel_active:
		return ""
	var s0_seq := _view.sel_anchor_seq
	var s0_col := _view.sel_anchor_col
	var s1_seq := _view.sel_focus_seq
	var s1_col := _view.sel_focus_col
	if s0_seq == s1_seq and s0_col == s1_col:
		return ""
	if s1_seq < s0_seq or (s1_seq == s0_seq and s1_col < s0_col):
		var ts := s0_seq
		var tc := s0_col
		s0_seq = s1_seq
		s0_col = s1_col
		s1_seq = ts
		s1_col = tc

	var out := PackedStringArray()
	for i in range(_view.rows_head, _view.rows.size()):
		var r := _view.rows[i]
		if r.type != ROW_LINE:
			continue
		var seq := r.seq
		if seq < s0_seq:
			continue
		if seq > s1_seq:
			break
		var text := r.text
		var a := clampi(s0_col if seq == s0_seq else 0, 0, text.length())
		var b := clampi(s1_col if seq == s1_seq else text.length(), 0, text.length())
		if b >= a:
			out.append(text.substr(a, b - a))
	return "\n".join(out)


func select_all() -> void:
	if _status == "denied" or _view.rows_head >= _view.rows.size():
		return
	var first_seq := -1
	var last_seq := -1
	var last_len := 0
	for i in range(_view.rows_head, _view.rows.size()):
		var r := _view.rows[i]
		if r.type == ROW_LINE:
			if first_seq == -1:
				first_seq = r.seq
			last_seq = r.seq
			last_len = r.text.length()
	if first_seq == -1:
		return
	_view.sel_active = true
	_view.sel_anchor_seq = first_seq
	_view.sel_anchor_col = 0
	_view.sel_focus_seq = last_seq
	_view.sel_focus_col = last_len
	_view.cursor_seq = last_seq
	_on_selection_changed()
	_view.queue_redraw()


## --- Вспомогательные геттеры для интеграции и проверок ---

func line_count() -> int:
	return 0 if _status == "denied" else _line_total


func visible_line_count() -> int:
	return 0 if _status == "denied" else _visible_log_count


func hidden_line_count() -> int:
	return 0 if _status == "denied" else maxi(_line_total - _visible_log_count, 0)


func evicted_count() -> int:
	return 0 if _status == "denied" else _evicted_count


func unread_count() -> int:
	return 0 if _status == "denied" else _unread_new


func is_following() -> bool:
	return _following


func current_status() -> String:
	return _status


func is_partial() -> bool:
	return _partial


func is_fresh() -> bool:
	return _fresh


func replicas() -> PackedStringArray:
	return PackedStringArray() if _status == "denied" else PackedStringArray(_replicas)


func selected_replica() -> String:
	return _replica_filter


func is_errors_only() -> bool:
	return _errors_only


func search_query() -> String:
	return _search_query


func match_count() -> int:
	return 0 if _status == "denied" else maxi(_m_seq.size() - _m_head, 0)


func active_match_index() -> int:
	return _active_match


func last_copied_text() -> String:
	return _last_copied


func scroll_position() -> float:
	return _view.scroll_y if _view != null else 0.0


func max_scroll_position() -> float:
	return _view.max_scroll() if _view != null else 0.0


func top_visible_seq() -> int:
	if _status == "denied" or _view == null:
		return -1
	var first := _view.first_visible_row()
	if first < 0:
		return -1
	for i in range(first, _view.rows.size()):
		if _view.rows[i].type == ROW_LINE:
			return _view.rows[i].seq
	return -1


func visible_rows_snapshot() -> Array[Dictionary]:
	if _status == "denied":
		return []
	var out: Array[Dictionary] = []
	for i in range(_view.rows_head, _view.rows.size()):
		var r := _view.rows[i]
		if r.type == ROW_LINE:
			out.append({
				"type": "line",
				"seq": r.seq,
				"time": r.time_str,
				"date_key": r.date_key,
				"stream": r.stream_label,
				"sev": r.sev,
				"from": r.from,
				"text": r.text,
				"cut": r.cut,
				"wrapped_lines": maxi(r.wrap_chunks.size(), 1),
			})
		elif r.type == ROW_DATE:
			out.append({"type": "date", "seq": r.seq, "label": r.date_label})
		elif r.type == ROW_MARKER:
			out.append({"type": "marker", "seq": r.seq, "marker_kind": r.marker_kind, "text": r.text})
		else:
			out.append({"type": "evicted", "seq": r.seq, "text": r.text})
	return out


func row_screen_rect(seq: int) -> Rect2:
	if _status == "denied" or _view == null:
		return Rect2()
	for i in range(_view.rows_head, _view.rows.size()):
		var r := _view.rows[i]
		if r.type == ROW_LINE and r.seq == seq:
			return Rect2(0.0, r.y - _view.y_origin - _view.scroll_y, _view.size.x, r.h)
	return Rect2()


## --- Прокрутка, сигналы, клавиатура ---

func _request_more() -> void:
	if _status == "denied" or _status == "lost":
		return
	more_wanted.emit()


func _on_hit_top() -> void:
	if _status == "denied" or _status == "lost":
		return
	_top_emitted_for_seq = _entries[_entries_head].seq if _entries_head < _entries.size() else 0
	more_wanted.emit()


func _on_user_scrolled(new_y: float, direction: int) -> void:
	if direction < 0 and new_y < _view.max_scroll() - 4.0:
		_following = false
	elif new_y >= _view.max_scroll() - 4.0:
		_following = true
		_unread_new = 0
	_sync_scrollbar()
	_refresh_chrome()


func _update_following_from_scroll() -> void:
	if _view.max_scroll() <= 4.0 or _view.scroll_y >= _view.max_scroll() - 4.0:
		_following = true
		_unread_new = 0
	else:
		_following = false


func _on_scrollbar_changed(val: float) -> void:
	if _suppress_scroll or _status == "denied":
		return
	var prev := _view.scroll_y
	_view.scroll_y = clampf(val, 0.0, _view.max_scroll())
	_update_following_from_scroll()
	if _view.scroll_y <= 0.5 and prev > 0.5:
		_on_hit_top()
	_refresh_chrome()
	_view.queue_redraw()


func _sync_scrollbar() -> void:
	if _view == null or _vscroll == null:
		return
	_view.clamp_scroll()
	var total := maxf(_view.total_height(), 1.0)
	var page := maxf(_view.size.y, 1.0)
	_suppress_scroll = true
	_vscroll.min_value = 0.0
	_vscroll.max_value = total
	_vscroll.page = minf(page, total)
	_vscroll.value = _view.scroll_y
	_vscroll.visible = _status != "denied" and total > page + 1.0
	_suppress_scroll = false


func _on_selection_changed() -> void:
	_refresh_chrome()


func _on_view_resized() -> void:
	if _view == null:
		return
	_view.ensure_metrics()
	var new_cols := _view.text_cols()
	if new_cols != _last_wrap_cols and _entries_head < _entries.size():
		_rebuild_rows_preserving_view()
	_sync_scrollbar()
	_view.queue_redraw()


func _release_text_focus() -> void:
	if get_viewport() == null:
		return
	var foc := get_viewport().gui_get_focus_owner()
	if foc == _search:
		foc.release_focus()


func _move_cursor_line(delta: int, extend_selection: bool) -> void:
	if _status == "denied" or _view.rows_head >= _view.rows.size():
		return
	var line_indices := PackedInt32Array()
	for i in range(_view.rows_head, _view.rows.size()):
		if _view.rows[i].type == ROW_LINE:
			line_indices.append(i)
	if line_indices.is_empty():
		return

	var cur_pos := -1
	if _view.cursor_seq != -1:
		for k in line_indices.size():
			if _view.rows[line_indices[k]].seq == _view.cursor_seq:
				cur_pos = k
				break
	if cur_pos < 0:
		cur_pos = line_indices.size() - 1 if _following else 0
		if not _following:
			var top_seq := top_visible_seq()
			for k in line_indices.size():
				if _view.rows[line_indices[k]].seq >= top_seq:
					cur_pos = k
					break

	var cur_row := _view.rows[line_indices[cur_pos]]
	var cur_seq := cur_row.seq
	var cur_len := cur_row.text.length()

	var nxt_pos := clampi(cur_pos + delta, 0, line_indices.size() - 1)
	var hit_top := delta < 0 and cur_pos == 0 and nxt_pos == 0

	var nxt_row := _view.rows[line_indices[nxt_pos]]
	var nxt_seq := nxt_row.seq
	var nxt_len := nxt_row.text.length()

	if extend_selection:
		if not _view.sel_active or _view.sel_anchor_seq == -1:
			_view.sel_active = true
			_view.sel_anchor_seq = cur_seq
			_view.sel_anchor_col = 0 if delta >= 0 else cur_len
		else:
			var anchor_len := cur_len
			if _view.sel_anchor_seq != cur_seq:
				for i in range(_view.rows_head, _view.rows.size()):
					var ra := _view.rows[i]
					if ra.type == ROW_LINE and ra.seq == _view.sel_anchor_seq:
						anchor_len = ra.text.length()
						break
			if nxt_seq < _view.sel_anchor_seq and _view.sel_anchor_col == 0:
				_view.sel_anchor_col = anchor_len
			elif nxt_seq > _view.sel_anchor_seq and _view.sel_anchor_col == anchor_len:
				_view.sel_anchor_col = 0
		_view.sel_focus_seq = nxt_seq
		_view.sel_focus_col = nxt_len if nxt_seq >= _view.sel_anchor_seq else 0
		_on_selection_changed()

	_view.cursor_seq = nxt_seq
	_view.reveal_row(line_indices[nxt_pos], 24.0)
	if delta < 0 and _view.scroll_y < _view.max_scroll() - 4.0:
		_following = false
	elif nxt_pos == line_indices.size() - 1 and _view.scroll_y >= _view.max_scroll() - 4.0:
		_following = true
		_unread_new = 0
	_sync_scrollbar()
	_refresh_chrome()
	_view.queue_redraw()
	if hit_top:
		_on_hit_top()


func _move_cursor_char(delta: int) -> void:
	if _status == "denied" or _view.rows_head >= _view.rows.size():
		return
	var target_row: LogEntry = null
	for i in range(_view.rows_head, _view.rows.size()):
		var r := _view.rows[i]
		if r.type == ROW_LINE and r.seq == _view.cursor_seq:
			target_row = r
			break
	if target_row == null:
		for i in range(_view.rows.size() - 1, _view.rows_head - 1, -1):
			if _view.rows[i].type == ROW_LINE:
				target_row = _view.rows[i]
				_view.cursor_seq = target_row.seq
				break
	if target_row == null:
		return
	var seq := target_row.seq
	var tlen := target_row.text.length()
	if not _view.sel_active or _view.sel_anchor_seq == -1:
		_view.sel_active = true
		_view.sel_anchor_seq = seq
		_view.sel_anchor_col = 0 if delta > 0 else tlen
		_view.sel_focus_seq = seq
		_view.sel_focus_col = _view.sel_anchor_col
	_view.sel_focus_seq = seq
	_view.sel_focus_col = clampi(_view.sel_focus_col + delta, 0, tlen)
	_on_selection_changed()
	_view.queue_redraw()


func _cycle_replica_filter() -> void:
	if _status == "denied" or _replicas.size() <= 1:
		return
	if _replica_filter.is_empty():
		set_replica_filter(_replicas[0])
		return
	var idx := _replicas.find(_replica_filter)
	if idx < 0 or idx + 1 >= _replicas.size():
		set_replica_filter("")
	else:
		set_replica_filter(_replicas[idx + 1])


func _capture_open_keys() -> void:
	_blocked_open_keys.clear()
	for k: int in [KEY_E, KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		if Input.is_key_pressed(k) or Input.is_physical_key_pressed(k):
			_blocked_open_keys[k] = true
	if Input.is_action_pressed("interact"):
		_blocked_open_keys[KEY_E] = true
	if Input.is_action_pressed("ui_accept"):
		_blocked_open_keys[KEY_ENTER] = true
		_blocked_open_keys[KEY_KP_ENTER] = true


func _leaving() -> void:
	_blocked_open_keys.clear()


func _input(event: InputEvent) -> void:
	if not visible or not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.is_action("cycle_graphics"):
		return

	var is_e := key.physical_keycode == KEY_E or key.keycode == KEY_E or key.is_action("interact")
	var is_enter := key.keycode == KEY_ENTER or key.physical_keycode == KEY_ENTER or key.keycode == KEY_KP_ENTER or key.physical_keycode == KEY_KP_ENTER
	if not key.pressed:
		if is_e:
			_blocked_open_keys.erase(KEY_E)
		if is_enter:
			_blocked_open_keys.erase(KEY_ENTER)
			_blocked_open_keys.erase(KEY_KP_ENTER)
		if key.keycode == KEY_SPACE or key.physical_keycode == KEY_SPACE:
			_blocked_open_keys.erase(KEY_SPACE)
		return

	if is_e and not key.alt_pressed and not key.ctrl_pressed:
		var foc0 := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
		if _blocked_open_keys.has(KEY_E) or foc0 != _search:
			get_viewport().set_input_as_handled()
			return

	if key.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()
		return

	if _status == "denied":
		if is_enter and not key.echo and not _blocked_open_keys.has(KEY_ENTER) and not _blocked_open_keys.has(KEY_KP_ENTER):
			var foc_d := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
			if foc_d == _close_btn:
				get_viewport().set_input_as_handled()
				_back()
		return

	var foc := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	var in_search := foc == _search

	if key.ctrl_pressed and (key.physical_keycode == KEY_F or key.keycode == KEY_F):
		get_viewport().set_input_as_handled()
		_search.grab_focus()
		_search.select_all()
		return

	if key.ctrl_pressed and (key.physical_keycode == KEY_C or key.keycode == KEY_C):
		if in_search and _search.has_selection():
			return
		if not selected_text().is_empty():
			get_viewport().set_input_as_handled()
			copy_selection()
		return

	if key.ctrl_pressed and (key.physical_keycode == KEY_A or key.keycode == KEY_A):
		if in_search:
			return
		get_viewport().set_input_as_handled()
		select_all()
		return

	if key.keycode == KEY_F3 or key.physical_keycode == KEY_F3:
		get_viewport().set_input_as_handled()
		if key.shift_pressed:
			prev_match()
		else:
			next_match()
		return

	if key.alt_pressed and not key.ctrl_pressed:
		if key.physical_keycode == KEY_E or key.keycode == KEY_E:
			get_viewport().set_input_as_handled()
			if not key.echo:
				set_errors_only(not _errors_only)
			return
		if key.physical_keycode == KEY_R or key.keycode == KEY_R:
			get_viewport().set_input_as_handled()
			if not key.echo:
				_cycle_replica_filter()
			return

	if in_search:
		if is_enter:
			get_viewport().set_input_as_handled()
			if key.shift_pressed:
				prev_match()
			else:
				next_match()
			return
		if key.keycode == KEY_PAGEUP:
			get_viewport().set_input_as_handled()
			scroll_by(-maxf(_view.size.y * 0.85, LINE_H * 6.0))
			return
		if key.keycode == KEY_PAGEDOWN:
			get_viewport().set_input_as_handled()
			scroll_by(maxf(_view.size.y * 0.85, LINE_H * 6.0))
			return
		return

	if not key.ctrl_pressed and not key.alt_pressed and key.unicode == 47:
		get_viewport().set_input_as_handled()
		_search.grab_focus()
		_search.select_all()
		return

	var page_lines := maxi(int(floorf(maxf(_view.size.y, 240.0) / LINE_H)) - 2, 6)
	if key.keycode == KEY_UP or key.physical_keycode == KEY_UP:
		get_viewport().set_input_as_handled()
		_move_cursor_line(-1, key.shift_pressed)
		return
	if key.keycode == KEY_DOWN or key.physical_keycode == KEY_DOWN:
		get_viewport().set_input_as_handled()
		_move_cursor_line(1, key.shift_pressed)
		return
	if key.keycode == KEY_PAGEUP or key.physical_keycode == KEY_PAGEUP:
		get_viewport().set_input_as_handled()
		if key.shift_pressed:
			_move_cursor_line(-page_lines, true)
		else:
			scroll_by(-maxf(_view.size.y * 0.85, LINE_H * 6.0))
		return
	if key.keycode == KEY_PAGEDOWN or key.physical_keycode == KEY_PAGEDOWN:
		get_viewport().set_input_as_handled()
		if key.shift_pressed:
			_move_cursor_line(page_lines, true)
		else:
			scroll_by(maxf(_view.size.y * 0.85, LINE_H * 6.0))
		return
	if key.keycode == KEY_HOME or key.physical_keycode == KEY_HOME:
		get_viewport().set_input_as_handled()
		if key.shift_pressed:
			_move_cursor_line(-100000, true)
		else:
			scroll_to_top()
		return
	if key.keycode == KEY_END or key.physical_keycode == KEY_END:
		get_viewport().set_input_as_handled()
		if key.shift_pressed:
			_move_cursor_line(100000, true)
		else:
			scroll_to_bottom()
		return
	if key.shift_pressed and (key.keycode == KEY_LEFT or key.physical_keycode == KEY_LEFT):
		get_viewport().set_input_as_handled()
		_move_cursor_char(-1)
		return
	if key.shift_pressed and (key.keycode == KEY_RIGHT or key.physical_keycode == KEY_RIGHT):
		get_viewport().set_input_as_handled()
		_move_cursor_char(1)
		return

	if is_enter and (_blocked_open_keys.has(KEY_ENTER) or _blocked_open_keys.has(KEY_KP_ENTER)):
		get_viewport().set_input_as_handled()
		return
	if (key.keycode == KEY_SPACE or key.physical_keycode == KEY_SPACE) and _blocked_open_keys.has(KEY_SPACE):
		get_viewport().set_input_as_handled()
		return


func _fit() -> void:
	var win := get_viewport_rect().size
	if win.x <= 0.0 or win.y <= 0.0:
		win = Vector2(1600.0, 900.0)
	var wide := clampf(win.x - 56.0, 960.0, 1680.0)
	if win.x <= 1680.0:
		wide = minf(wide, win.x - 56.0)
	var tall := clampf(win.y - 48.0, 580.0, 980.0)
	panel.custom_minimum_size = Vector2(wide, tall)
	column.custom_minimum_size = Vector2(wide - 44.0, tall - 44.0)
	panel.reset_size()
	_search.custom_minimum_size = Vector2(clampf(wide * 0.25, 220.0, 380.0), 34.0)
	_sync_scrollbar.call_deferred()


## --- Утилиты оформления (единый стиль с source_picker.gd) ---

static func _make_tool_btn(parent: Control, label_txt: String, action: Callable, tip := "") -> Button:
	var out := Button.new()
	out.text = label_txt
	out.focus_mode = FOCUS_ALL
	out.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	out.add_theme_font_size_override("font_size", 13)
	out.tooltip_text = tip
	out.pressed.connect(action)
	parent.add_child(out)
	return out


static func _style_chip(btn: Button, active: bool, accent: Color) -> void:
	var bg := Color(accent.r * 0.22, accent.g * 0.22, accent.b * 0.22, 0.96) if active else Color(0.075, 0.095, 0.122)
	var hover := Color(accent.r * 0.28, accent.g * 0.28, accent.b * 0.28, 0.98) if active else Color(0.115, 0.145, 0.185)
	var border := accent if active else CARD_BORDER
	var nbox := _pill_style(bg, border)
	nbox.set_content_margin_all(5)
	nbox.content_margin_left = 10
	nbox.content_margin_right = 10
	var hbox := _pill_style(hover, border)
	hbox.set_content_margin_all(5)
	hbox.content_margin_left = 10
	hbox.content_margin_right = 10
	btn.add_theme_stylebox_override("normal", nbox)
	btn.add_theme_stylebox_override("hover", hbox)
	btn.add_theme_stylebox_override("pressed", hbox)
	btn.add_theme_color_override("font_color", INK if active else SOFT)
	btn.add_theme_color_override("font_hover_color", INK)


static func _card_style(bg: Color, border: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := _box(bg, radius, margin)
	box.set_border_width_all(1)
	box.border_color = border
	return box


static func _pill_style(bg: Color, border: Color) -> StyleBoxFlat:
	var box := _box(bg, 5, 3)
	box.content_margin_left = 8
	box.content_margin_right = 8
	box.set_border_width_all(1)
	box.border_color = border.darkened(0.25)
	return box
