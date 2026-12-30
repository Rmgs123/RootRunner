extends "res://scripts/sheet.gd"
## Окно выбора источника: к чему подключить предмет в комнате на сервере.
## Сначала приложения человека (карточка с папкой и частями, вложенные inside рядом с внешним),
## системные службы и всё из loose — отдельная свёрнутая группа со счётчиком (поиск ищет и в ней).
## Ничего не отправляет на сервер: получает словари room/options, наружу отдаёт picked или refused.

signal picked(source: Dictionary)
signal refused()

const Kit := preload("res://scripts/widgets/kit.gd")

const ALL_BINDS := ["app", "compose", "container", "unit", "process", "folder"]

const KIND_LABELS := {
	"app": "Приложение",
	"compose": "Контейнер Compose",
	"container": "Контейнер",
	"unit": "Служба",
	"process": "Процесс",
	"folder": "Папка",
}

const KIND_SHORT := {
	"app": "Приложение",
	"compose": "Compose",
	"container": "Контейнер",
	"unit": "Служба",
	"process": "Процесс",
	"folder": "Папка",
}

const STATE_PRIORITY := ["failed", "restarting", "changing", "unknown", "stopped", "running", "completed"]

## Системные каталоги Linux/Ubuntu: источники без папки, из корня «/» или внутри этих каталогов
## относятся к свёрнутой группе «Системные и прочие» (кроме явно указанной project_path).
## /var/www намеренно НЕ входит в этот список — там обычно лежат сайты и приложения человека.
const SYSTEM_PREFIXES := [
	"/usr", "/lib", "/lib64", "/bin", "/sbin",
	"/etc", "/proc", "/sys", "/dev", "/run", "/boot", "/snap",
	"/var/lib", "/var/run", "/var/log", "/var/cache", "/var/spool", "/var/tmp", "/var/backups", "/var/crash",
	"/tmp",
]

## Столько хранит агент, core/src/agent/items.rs.
const MAX_PATH_BYTES := 256
const MAX_PART_BYTES := 255

const CARD_BG := Color(0.062, 0.078, 0.100)
const CARD_ACTIVE_BG := Color(0.125, 0.168, 0.218)
const CARD_HOVER_BG := Color(0.092, 0.120, 0.154)
const CARD_BORDER := Color(0.168, 0.216, 0.270)
const INSPECTOR_BG := Color(0.050, 0.064, 0.084)
const LIST_BG := Color(0.036, 0.046, 0.060)
const WARN_BG := Color(0.165, 0.115, 0.055)
const ERR_BG := Color(0.175, 0.070, 0.070)
const CURRENT_BG := Color(0.070, 0.175, 0.215)
const USED_BG := Color(0.155, 0.115, 0.065)
const GROUP_BG := Color(0.075, 0.094, 0.118)
const DANGER_RED := Color(0.98, 0.36, 0.30)

const H_SECTION := 28.0
const H_GROUP := 46.0
const H_APP := 58.0
const H_PART := 52.0
const H_ROW := 54.0
const H_EMPTY := 156.0
const ROW_GAP := 4.0


## Маленький значок состояния или свежести (смысл передаётся формой, а не только цветом).
class MiniBadge extends Control:
	var mode := "state" # "state" | "fresh" | "warn"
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
		elif mode == "warn":
			Kit.warn_icon(c, center, r, tone)
		else:
			Kit.state_icon(c, center, r, code, tone)


## Виртуализированный список источников: рисует только видимые строки (~10–20 штук),
## поэтому update_room на 512+ записях не пересоздаёт узлы, не дёргает прокрутку и укладывается в ~1 мс.
class SourceListView extends Control:
	signal row_clicked(index: int, double_click: bool, toggle_only: bool)
	signal scrolled(new_y: float)

	var rows: Array[Dictionary] = []
	var selected_idx := -1
	var hover_idx := -1
	var scroll_y := 0.0
	var total_h := 0.0

	func _init() -> void:
		clip_contents = true
		mouse_filter = MOUSE_FILTER_STOP
		focus_mode = FOCUS_NONE

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			if hover_idx != -1:
				hover_idx = -1
				queue_redraw()

	func max_scroll() -> float:
		return maxf(0.0, total_h - size.y)

	func clamp_scroll() -> void:
		scroll_y = clampf(scroll_y, 0.0, max_scroll())

	func row_at_y(local_y: float) -> int:
		if rows.is_empty():
			return -1
		var target := local_y + scroll_y
		var lo := 0
		var hi := rows.size() - 1
		while lo <= hi:
			var mid := (lo + hi) >> 1
			var r := rows[mid]
			var ry: float = r.y
			var rh: float = r.h
			if target < ry:
				hi = mid - 1
			elif target >= ry + rh:
				lo = mid + 1
			else:
				return mid
		return -1

	func row_center(index: int) -> Vector2:
		if index < 0 or index >= rows.size():
			return Vector2(-1.0, -1.0)
		var r := rows[index]
		return Vector2(size.x * 0.5, float(r.y) - scroll_y + float(r.h) * 0.5)

	func reveal(index: int) -> void:
		if index < 0 or index >= rows.size() or size.y <= 0.0:
			return
		var r := rows[index]
		var top: float = r.y
		var bot: float = top + float(r.h)
		var pad := 10.0
		if top - pad < scroll_y:
			scroll_y = maxf(0.0, top - pad)
			scrolled.emit(scroll_y)
			queue_redraw()
		elif bot + pad > scroll_y + size.y:
			scroll_y = minf(max_scroll(), bot + pad - size.y)
			scrolled.emit(scroll_y)
			queue_redraw()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var idx := row_at_y((event as InputEventMouseMotion).position.y)
			if idx != hover_idx:
				hover_idx = idx
				var clickable := idx >= 0 and bool(rows[idx].get("focusable", false))
				mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if clickable else Control.CURSOR_ARROW
				queue_redraw()
		elif event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				scroll_y = clampf(scroll_y - 68.0, 0.0, max_scroll())
				scrolled.emit(scroll_y)
				queue_redraw()
				accept_event()
			elif mb.pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				scroll_y = clampf(scroll_y + 68.0, 0.0, max_scroll())
				scrolled.emit(scroll_y)
				queue_redraw()
				accept_event()
			elif mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
				var idx := row_at_y(mb.position.y)
				if idx >= 0 and bool(rows[idx].get("focusable", false)):
					var r := rows[idx]
					var toggle_zone := bool(r.get("has_children", false)) and mb.position.x <= float(r.get("toggle_x", 34.0))
					row_clicked.emit(idx, mb.double_click and not toggle_zone, toggle_zone)
					accept_event()

	func _draw() -> void:
		var rect_all := Rect2(Vector2.ZERO, size)
		draw_rect(rect_all, LIST_BG, true)
		if rows.is_empty():
			return

		# Бинарный поиск первой видимой строки.
		var lo := 0
		var hi := rows.size() - 1
		var first := rows.size()
		while lo <= hi:
			var mid := (lo + hi) >> 1
			var r := rows[mid]
			if float(r.y) + float(r.h) >= scroll_y:
				first = mid
				hi = mid - 1
			else:
				lo = mid + 1

		var font := ThemeDB.fallback_font
		var c := Kit.ctx(self, rect_all)
		var w := size.x

		for i in range(first, rows.size()):
			var r := rows[i]
			var y := float(r.y) - scroll_y
			var h := float(r.h)
			if y > size.y:
				break
			var rtype: String = r.type
			match rtype:
				"section":
					_draw_section(font, r, y, h, w)
				"group_toggle":
					_draw_group_toggle(c, font, r, y, h, w, i == selected_idx, i == hover_idx)
				"empty":
					_draw_empty_card(c, font, r, y, h, w)
				_:
					_draw_item_row(c, font, r, y, h, w, i == selected_idx, i == hover_idx)

	func _draw_section(font: Font, r: Dictionary, y: float, h: float, w: float) -> void:
		var tone: Color = r.get("tone", SOFT)
		var label_txt: String = r.get("title", "")
		var count_txt: String = r.get("count_text", "")
		draw_string(font, Vector2(10.0, y + h - 7.0), label_txt, HORIZONTAL_ALIGNMENT_LEFT, w - 120.0, 13, tone)
		if not count_txt.is_empty():
			var cw := font.get_string_size(count_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
			draw_string(font, Vector2(w - cw - 12.0, y + h - 7.0), count_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)
		draw_line(Vector2(10.0, y + h - 1.0), Vector2(w - 10.0, y + h - 1.0), Color(0.13, 0.17, 0.22), 1.0)

	func _draw_group_toggle(c: Dictionary, font: Font, r: Dictionary, y: float, h: float, w: float, active: bool, hovered: bool) -> void:
		var box := Rect2(8.0, y + 2.0, w - 16.0, h - 4.0)
		var bg := CARD_ACTIVE_BG if active else (CARD_HOVER_BG if hovered else GROUP_BG)
		draw_rect(box, bg, true)
		draw_rect(box, CHOSEN if active else CARD_BORDER, false, 2.0 if active else 1.0)
		if active:
			draw_rect(Rect2(box.position.x, box.position.y, 5.0, box.size.y), CHOSEN, true)

		var expanded: bool = r.get("expanded", false)
		var cx := box.position.x + 20.0
		var cy := box.position.y + box.size.y * 0.5
		_draw_chevron(cx, cy, expanded, CHOSEN if active else SOFT)

		var title_txt: String = r.get("title", "")
		var sub_txt: String = r.get("subtitle", "")
		var badge_txt: String = r.get("count_text", "")
		var right_x := box.end.x - 12.0

		if not badge_txt.is_empty():
			var bw := font.get_string_size(badge_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x + 16.0
			var pill := Rect2(right_x - bw, cy - 11.0, bw, 22.0)
			draw_rect(pill, Color(0.11, 0.145, 0.19), true)
			draw_rect(pill, CARD_BORDER, false, 1.0)
			draw_string(font, Vector2(pill.position.x + 8.0, cy + 5.0), badge_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, SOFT)
			right_x = pill.position.x - 10.0

		if bool(r.get("has_current_inside", false)) and not expanded:
			var cur_txt := "● внутри подключено"
			var cw := font.get_string_size(cur_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x + 12.0
			var cpill := Rect2(right_x - cw, cy - 10.0, cw, 20.0)
			draw_rect(cpill, CURRENT_BG, true)
			draw_rect(cpill, GO.darkened(0.25), false, 1.0)
			draw_string(font, Vector2(cpill.position.x + 6.0, cy + 4.0), cur_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, GO)
			right_x = cpill.position.x - 8.0

		var tx := box.position.x + 36.0
		var avail := maxf(right_x - tx, 40.0)
		var line_txt := Kit.fit_end(font, title_txt, 15, avail)
		draw_string(font, Vector2(tx, cy + (1.0 if not sub_txt.is_empty() else 5.0)), line_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, INK)
		if not sub_txt.is_empty():
			var sub_fit := Kit.fit_end(font, sub_txt, 12, avail)
			draw_string(font, Vector2(tx, cy + 15.0), sub_fit, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)
		# Используем c чтобы не было предупреждения об unused параметре в статических проверках.
		if c.is_empty():
			return

	func _draw_empty_card(c: Dictionary, font: Font, r: Dictionary, y: float, h: float, w: float) -> void:
		var box := Rect2(10.0, y + 8.0, w - 20.0, h - 16.0)
		var tone: Color = r.get("tone", SOFT)
		draw_rect(box, CARD_BG, true)
		draw_rect(box, tone.darkened(0.35), false, 1.5)
		var icon_mode: String = r.get("icon_mode", "fresh")
		var icon_code: String = r.get("icon_code", "waiting")
		var ic_c := Vector2(box.position.x + 34.0, box.position.y + 38.0)
		if icon_mode == "warn":
			Kit.warn_icon(c, ic_c, 15.0, tone)
		else:
			Kit.fresh_icon(c, ic_c, 15.0, icon_code, tone)
		var tx := box.position.x + 62.0
		var tw := maxf(box.size.x - 76.0, 80.0)
		var headline: String = r.get("title", "")
		draw_string(font, Vector2(tx, box.position.y + 34.0), Kit.fit_end(font, headline, 18, tw), HORIZONTAL_ALIGNMENT_LEFT, -1, 18, INK)
		var lines: Array = r.get("notes", [])
		var ly := box.position.y + 60.0
		for ln: Variant in lines:
			if ly > box.end.y - 10.0:
				break
			var txt := str(ln)
			draw_string(font, Vector2(tx, ly), Kit.fit_end(font, txt, 14, tw), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, SOFT)
			ly += 21.0

	func _draw_item_row(c: Dictionary, font: Font, r: Dictionary, y: float, h: float, w: float, active: bool, hovered: bool) -> void:
		var rtype: String = r.type
		var depth: int = clampi(int(r.get("depth", 0)), 0, 3)
		var is_part := rtype == "part"
		var is_app := rtype == "app"
		var is_sys := bool(r.get("in_system", false))
		var selectable: bool = r.get("selectable", false)

		var indent := float(depth) * 18.0 + (18.0 if is_part else 0.0) + (8.0 if is_sys else 0.0)
		var left := 8.0 + indent
		var box := Rect2(left, y + 1.5, maxf(w - left - 8.0, 120.0), h - 3.0)

		# Линия вложенности для inside-приложений и дочерних частей карточки приложения.
		if depth > 0:
			for d in depth:
				var lx := 16.0 + float(d) * 18.0
				draw_line(Vector2(lx, y), Vector2(lx, y + h), Color(0.18, 0.24, 0.30, 0.72), 1.5)
		if is_part:
			var px := left - 10.0
			draw_line(Vector2(px, y), Vector2(px, y + h), Color(0.22, 0.34, 0.44, 0.80), 2.0)
			draw_line(Vector2(px, y + h * 0.5), Vector2(left, y + h * 0.5), Color(0.22, 0.34, 0.44, 0.80), 1.5)

		var base_bg := Color(0.056, 0.070, 0.090) if is_part else (Color(0.072, 0.090, 0.114) if is_app else CARD_BG)
		if not selectable and is_app:
			base_bg = Color(0.058, 0.074, 0.094)
		var bg := CARD_ACTIVE_BG if active else (CARD_HOVER_BG if (hovered and bool(r.get("focusable", false))) else base_bg)
		draw_rect(box, bg, true)

		var border_c := CHOSEN if active else (GO.darkened(0.32) if bool(r.get("is_current", false)) else CARD_BORDER)
		draw_rect(box, border_c, false, 2.0 if active else 1.0)
		if active:
			draw_rect(Rect2(box.position.x, box.position.y, 5.0, box.size.y), CHOSEN, true)
		elif is_app:
			draw_rect(Rect2(box.position.x, box.position.y, 3.0, box.size.y), GO.darkened(0.22), true)

		var cur_x := box.position.x + 12.0
		var mid_y := box.position.y + box.size.y * 0.5

		# Стрелка сворачивания у карточки приложения с частями.
		if is_app and bool(r.get("has_children", false)):
			_draw_chevron(cur_x + 4.0, mid_y, bool(r.get("expanded", true)), CHOSEN if active else SOFT)
			r["toggle_x"] = cur_x + 18.0
			cur_x += 20.0

		# Значок состояния (или значок папки/предупреждения).
		var state: String = r.get("state", "unknown")
		var state_tone: Color = r.get("state_tone", SOFT)
		var ic_r := 7.0
		var ic_pos := Vector2(cur_x + ic_r, mid_y)
		if bool(r.get("ambiguous", false)):
			Kit.warn_icon(c, ic_pos, ic_r + 0.5, AMBER)
		elif str(r.get("kind", "")) == "folder":
			var fstat: String = r.get("folder_status", "")
			if fstat == "denied":
				Kit.fresh_icon(c, ic_pos, ic_r, "denied", Kit.DENIED)
			elif fstat == "absent" or fstat == "unavailable":
				Kit.warn_icon(c, ic_pos, ic_r, AMBER)
			elif fstat == "ok":
				Kit.state_icon(c, ic_pos, ic_r, "completed", GO)
			else:
				Kit.state_icon(c, ic_pos, ic_r, "unknown", GO)
		else:
			Kit.state_icon(c, ic_pos, ic_r, state, state_tone)
		cur_x += ic_r * 2.0 + 10.0

		# Правая колонка строки: состояние словом + бейджи (текущее, другая комната, вид).
		var right_x := box.end.x - 10.0
		var state_word: String = r.get("state_label", "")
		if not state_word.is_empty():
			var sw := font.get_string_size(state_word, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			draw_string(font, Vector2(right_x - sw, box.position.y + 18.0), state_word, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, state_tone)
			right_x -= sw + 10.0

		var kind_txt: String = r.get("kind_short", "")
		if not kind_txt.is_empty():
			var kw := font.get_string_size(kind_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 12.0
			var kpill := Rect2(right_x - kw, box.position.y + 5.0, kw, 18.0)
			draw_rect(kpill, Color(0.095, 0.125, 0.160), true)
			draw_rect(kpill, Color(0.20, 0.26, 0.33), false, 1.0)
			draw_string(font, Vector2(kpill.position.x + 6.0, kpill.position.y + 13.0), kind_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, SOFT)
			right_x = kpill.position.x - 8.0

		# Нижняя правая полоса: бейджи «Подключено сейчас» / «В комнате: ...» / пользователь.
		var right2_x := box.end.x - 10.0
		if bool(r.get("is_current", false)):
			var cur_lbl := "● Подключено"
			var cw := font.get_string_size(cur_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 12.0
			var cpill := Rect2(right2_x - cw, box.end.y - 22.0, cw, 18.0)
			draw_rect(cpill, CURRENT_BG, true)
			draw_rect(cpill, GO.darkened(0.2), false, 1.0)
			draw_string(font, Vector2(cpill.position.x + 6.0, cpill.position.y + 13.0), cur_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, GO)
			right2_x = cpill.position.x - 6.0

		var used_room: String = r.get("used_room", "")
		if not used_room.is_empty():
			var used_lbl := Kit.fit_end(font, "В комнате: " + used_room, 11, 165.0)
			var uw := font.get_string_size(used_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 12.0
			var upill := Rect2(right2_x - uw, box.end.y - 22.0, uw, 18.0)
			draw_rect(upill, USED_BG, true)
			draw_rect(upill, AMBER.darkened(0.25), false, 1.0)
			draw_string(font, Vector2(upill.position.x + 6.0, upill.position.y + 13.0), used_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, AMBER)
			right2_x = upill.position.x - 6.0

		var user_txt: String = r.get("user", "")
		if not user_txt.is_empty():
			var ulbl := Kit.fit_end(font, "польз. " + user_txt, 12, 145.0)
			var uw := font.get_string_size(ulbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
			draw_string(font, Vector2(right2_x - uw, box.end.y - 8.0), ulbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.66, 0.80, 0.90))
			right2_x -= uw + 10.0

		# Основная строка (имя) — обрезка посередине для длинных путей/имён.
		var title_avail := maxf(right_x - cur_x - 4.0, 50.0)
		var title_px := 16 if is_app else 15
		var name_raw: String = r.get("display_name", "")
		var name_fit := Kit.fit_middle(font, name_raw, title_px, title_avail)
		var name_color := INK if selectable else SOFT
		draw_string(font, Vector2(cur_x, box.position.y + 20.0), name_fit, HORIZONTAL_ALIGNMENT_LEFT, -1, title_px, name_color)

		# Подстрока (путь, детали состояния, реплики, предупреждение о совпадениях).
		var sub_avail := maxf(right2_x - cur_x - 4.0, 50.0)
		var sub_raw: String = r.get("subtitle", "")
		if not sub_raw.is_empty():
			var sub_color := AMBER if bool(r.get("ambiguous", false)) else (SOFT if is_app else DIM)
			var sub_fit := Kit.fit_middle(font, sub_raw, 12, sub_avail)
			draw_string(font, Vector2(cur_x, box.end.y - 8.0), sub_fit, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, sub_color)

	func _draw_chevron(cx: float, cy: float, expanded: bool, tone: Color) -> void:
		if expanded:
			draw_colored_polygon(PackedVector2Array([
				Vector2(cx - 5.0, cy - 3.0),
				Vector2(cx + 5.0, cy - 3.0),
				Vector2(cx, cy + 4.0),
			]), tone)
		else:
			draw_colored_polygon(PackedVector2Array([
				Vector2(cx - 3.0, cy - 5.0),
				Vector2(cx + 4.0, cy),
				Vector2(cx - 3.0, cy + 5.0),
			]), tone)


# --- Состояние окна ---

var _room: Dictionary = {}
var _title_text := "К чему подключить"
var _binds: Array[String] = []
var _binds_set: Dictionary = {}
var _current: Dictionary = {}
var _current_key := ""
var _used: Dictionary = {}
var _project_path := ""
var _fresh := true
var _catalog_loaded := false

var _sections: Dictionary = {} # section -> {status, cut}
var _user_apps: Array[Dictionary] = []
var _system_apps: Array[Dictionary] = []
var _loose_items: Array[Dictionary] = []
var _user_folders: Array[Dictionary] = []
var _system_folders: Array[Dictionary] = []
var _folders_by_path: Dictionary = {}

var _sys_expanded := false
var _collapsed_apps: Dictionary = {} # app.key -> true
var _display_rows: Array[Dictionary] = []
var _selected_idx := -1
var _selected_id := ""
var _selected_was_selectable := false
var _anchor_idx := 0
var _vanished_notice := ""

var _decided := false
var _suppress_search := false
var _suppress_scroll := false
var _blocked_open_keys: Dictionary = {}
var _last_notice_sig := ""
var _clean_cache: Dictionary = {}
var _fold_cache: Dictionary = {}
## Снимок структуры последнего каталога для быстрого обновления состояний на месте (update_room).
var _raw_sig_ready := false
var _raw_app_meta: Array[Dictionary] = []
var _raw_loose_meta: Array[Dictionary] = []
var _raw_folder_paths: PackedStringArray = []
var _items_by_key: Dictionary = {} # key -> parsed item dict
var _apps_by_key: Dictionary = {} # app.key -> parsed app dict
var _rows_by_id: Dictionary = {} # row.id -> display row dict

# --- Узлы интерфейса ---

var _title_label: Label
var _count_label: Label
var _fresh_pill: PanelContainer
var _fresh_icon: MiniBadge
var _fresh_label: Label
var _search: LineEdit
var _notices_box: HFlowContainer

var _body: HBoxContainer
var _list_frame: PanelContainer
var _list_view: SourceListView
var _vscroll: VScrollBar

var _custom_path_card: PanelContainer
var _path_edit: LineEdit
var _path_pick_btn: Button
var _path_status: Label

var _right_panel: PanelContainer
var _insp_title: Label
var _insp_kind_badge: Label
var _insp_state_pill: PanelContainer
var _insp_state_icon: MiniBadge
var _insp_state_label: Label
var _insp_tags_row: HFlowContainer
var _insp_cur_badge: Label
var _insp_used_badge: Label
var _insp_warn_box: PanelContainer
var _insp_warn_label: Label
var _insp_full_box: PanelContainer
var _insp_full_caption: Label
var _insp_full_label: Label
var _insp_meta_card: PanelContainer
var _insp_meta_grid: GridContainer
var _insp_kind_val: Label
var _insp_user_row_k: Label
var _insp_user_val: Label
var _insp_app_row_k: Label
var _insp_app_val: Label
var _insp_detail_row_k: Label
var _insp_detail_val: Label
var _insp_hint_label: Label
var _pick_btn: Button
var _cancel_btn: Button
var _clear_search_btn: Button
var _foot: Label


func setup(who: Node) -> void:
	_frame(who)
	column.add_theme_constant_override("separation", 10)

	# 1. Шапка: заголовок, счётчик, свежесть и поиск.
	var top := row(column, 12)
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	_title_label = _text("К чему подключить", 24, INK)
	top.add_child(_title_label)
	_count_label = _text("", 14, SOFT)
	_count_label.size_flags_vertical = SIZE_SHRINK_CENTER
	top.add_child(_count_label)

	_fresh_pill = PanelContainer.new()
	_fresh_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.065, 0.082, 0.105), CARD_BORDER))
	var fp_row := row(_fresh_pill, 6)
	fp_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_fresh_icon = MiniBadge.new()
	_fresh_icon.mode = "fresh"
	fp_row.add_child(_fresh_icon)
	_fresh_label = _text("", 13, SOFT)
	fp_row.add_child(_fresh_label)
	top.add_child(_fresh_pill)

	var spacer := Control.new()
	spacer.size_flags_horizontal = SIZE_EXPAND_FILL
	spacer.mouse_filter = MOUSE_FILTER_IGNORE
	top.add_child(spacer)

	_search = edit(top, "Поиск: имя, путь, пользователь…")
	_search.add_theme_font_size_override("font_size", 15)
	_search.size_flags_horizontal = SIZE_FILL
	_search.custom_minimum_size = Vector2(310, 36)
	_search.select_all_on_focus = false
	_search.clear_button_enabled = true
	_search.keep_editing_on_text_submit = false
	_search.text_changed.connect(_on_search_changed)
	_search.text_submitted.connect(func(_v: String) -> void: _activate_selected())

	# 2. Полоса уведомлений об отказах и урезании разделов (скрыта, когда всё ok).
	_notices_box = HFlowContainer.new()
	_notices_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_notices_box.add_theme_constant_override("h_separation", 8)
	_notices_box.add_theme_constant_override("v_separation", 6)
	_notices_box.visible = false
	column.add_child(_notices_box)

	# 3. Основная двухколоночная область.
	_body = row(column, 16)
	_body.size_flags_horizontal = SIZE_EXPAND_FILL
	_body.size_flags_vertical = SIZE_EXPAND_FILL

	# Левая колонка: виртуализированный список + (для папок) строка своего пути.
	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = SIZE_EXPAND_FILL
	left_col.size_flags_vertical = SIZE_EXPAND_FILL
	left_col.size_flags_stretch_ratio = 1.62
	left_col.add_theme_constant_override("separation", 8)
	_body.add_child(left_col)

	_list_frame = PanelContainer.new()
	_list_frame.size_flags_horizontal = SIZE_EXPAND_FILL
	_list_frame.size_flags_vertical = SIZE_EXPAND_FILL
	_list_frame.add_theme_stylebox_override("panel", _card_style(LIST_BG, CARD_BORDER, 7, 2))
	left_col.add_child(_list_frame)

	var list_split := HBoxContainer.new()
	list_split.size_flags_horizontal = SIZE_EXPAND_FILL
	list_split.size_flags_vertical = SIZE_EXPAND_FILL
	list_split.add_theme_constant_override("separation", 2)
	_list_frame.add_child(list_split)

	_list_view = SourceListView.new()
	_list_view.size_flags_horizontal = SIZE_EXPAND_FILL
	_list_view.size_flags_vertical = SIZE_EXPAND_FILL
	_list_view.row_clicked.connect(_on_row_clicked)
	_list_view.scrolled.connect(_on_list_scrolled)
	_list_view.resized.connect(_sync_scrollbar)
	list_split.add_child(_list_view)

	_vscroll = VScrollBar.new()
	_vscroll.size_flags_vertical = SIZE_EXPAND_FILL
	_vscroll.custom_minimum_size.x = 12
	_vscroll.value_changed.connect(_on_scrollbar_changed)
	list_split.add_child(_vscroll)

	# Блок ручного ввода полного пути папки (показывается, когда предмет принимает "folder").
	_custom_path_card = PanelContainer.new()
	_custom_path_card.size_flags_horizontal = SIZE_EXPAND_FILL
	_custom_path_card.add_theme_stylebox_override("panel", _card_style(INSPECTOR_BG, CARD_BORDER, 7, 10))
	_custom_path_card.visible = false
	var path_col := VBoxContainer.new()
	path_col.add_theme_constant_override("separation", 5)
	var path_head := row(path_col, 8)
	path_head.alignment = BoxContainer.ALIGNMENT_CENTER
	path_head.add_child(_text("Свой путь к папке", 14, INK))
	var path_honest := _text("Наличие папки на сервере не проверяется", 12, DIM)
	path_honest.size_flags_horizontal = SIZE_EXPAND_FILL
	path_honest.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	path_head.add_child(path_honest)
	var path_row := row(path_col, 8)
	_path_edit = edit(path_row, "/opt/app/data")
	_path_edit.custom_minimum_size.y = 34
	_path_edit.select_all_on_focus = false
	_path_edit.keep_editing_on_text_submit = false
	_path_edit.text_changed.connect(_on_custom_path_changed)
	_path_edit.text_submitted.connect(func(_v: String) -> void: _pick_custom_path())
	_path_pick_btn = button(path_row, "Выбрать путь", _pick_custom_path, true)
	_path_pick_btn.disabled = true
	_path_status = line(path_col, 12, DIM, "Введите полный путь от «/», без «..» и управляющих символов (до 256 байт).")
	_custom_path_card.add_child(path_col)
	left_col.add_child(_custom_path_card)

	# Правая колонка: инспектор выбранной строки (полный путь, статус, предупреждения, кнопки).
	_right_panel = PanelContainer.new()
	_right_panel.size_flags_horizontal = SIZE_EXPAND_FILL
	_right_panel.size_flags_vertical = SIZE_EXPAND_FILL
	_right_panel.size_flags_stretch_ratio = 1.0
	_right_panel.add_theme_stylebox_override("panel", _card_style(INSPECTOR_BG, CARD_BORDER, 7, 14))
	_body.add_child(_right_panel)

	var right_col := VBoxContainer.new()
	right_col.size_flags_horizontal = SIZE_EXPAND_FILL
	right_col.size_flags_vertical = SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 9)
	_right_panel.add_child(right_col)

	var insp_head := row(right_col, 8)
	insp_head.alignment = BoxContainer.ALIGNMENT_BEGIN
	_insp_kind_badge = _text("", 12, GO)
	_insp_kind_badge.size_flags_vertical = SIZE_SHRINK_CENTER
	_insp_kind_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.07, 0.14, 0.19), GO))
	insp_head.add_child(_insp_kind_badge)

	_insp_state_pill = PanelContainer.new()
	_insp_state_pill.size_flags_vertical = SIZE_SHRINK_CENTER
	_insp_state_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.068, 0.085, 0.108), CARD_BORDER))
	var sp_row := row(_insp_state_pill, 5)
	sp_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_insp_state_icon = MiniBadge.new()
	_insp_state_icon.size_flags_vertical = SIZE_SHRINK_CENTER
	sp_row.add_child(_insp_state_icon)
	_insp_state_label = _text("", 13, INK)
	_insp_state_label.size_flags_vertical = SIZE_SHRINK_CENTER
	sp_row.add_child(_insp_state_label)
	insp_head.add_child(_insp_state_pill)

	_insp_title = line(right_col, 20, INK, "")
	_insp_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	_insp_tags_row = HFlowContainer.new()
	_insp_tags_row.add_theme_constant_override("h_separation", 6)
	_insp_tags_row.add_theme_constant_override("v_separation", 6)
	_insp_cur_badge = _text("● Подключено сейчас", 12, GO)
	_insp_cur_badge.add_theme_stylebox_override("normal", _pill_style(CURRENT_BG, GO))
	_insp_tags_row.add_child(_insp_cur_badge)
	_insp_used_badge = _text("", 12, AMBER)
	_insp_used_badge.add_theme_stylebox_override("normal", _pill_style(USED_BG, AMBER))
	_insp_tags_row.add_child(_insp_used_badge)
	right_col.add_child(_insp_tags_row)

	# Предупреждение (например, несколько совпадений разных пользователей или пропавшая строка).
	_insp_warn_box = PanelContainer.new()
	_insp_warn_box.add_theme_stylebox_override("panel", _card_style(WARN_BG, AMBER.darkened(0.15), 6, 9))
	_insp_warn_box.visible = false
	_insp_warn_label = line(_insp_warn_box, 13, INK, "")
	right_col.add_child(_insp_warn_box)

	# Полное имя / полный путь выбранной строки без обрезки (с прокруткой для сверхдлинных путей).
	_insp_full_box = PanelContainer.new()
	_insp_full_box.add_theme_stylebox_override("panel", _card_style(Color(0.038, 0.048, 0.062), CARD_BORDER, 6, 9))
	_insp_full_box.size_flags_horizontal = SIZE_EXPAND_FILL
	var full_col := VBoxContainer.new()
	full_col.add_theme_constant_override("separation", 3)
	_insp_full_caption = _text("Полный путь", 12, DIM)
	full_col.add_child(_insp_full_caption)
	var full_scroll := ScrollContainer.new()
	full_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	full_scroll.custom_minimum_size = Vector2(0, 44)
	full_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	var full_inner := VBoxContainer.new()
	full_inner.size_flags_horizontal = SIZE_EXPAND_FILL
	_insp_full_label = line(full_inner, 13, SOFT, "")
	_insp_full_label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	_insp_full_label.size_flags_horizontal = SIZE_EXPAND_FILL
	full_scroll.add_child(full_inner)
	full_col.add_child(full_scroll)
	_insp_full_box.add_child(full_col)
	right_col.add_child(_insp_full_box)

	# Таблица характеристик выбранной строки.
	_insp_meta_card = PanelContainer.new()
	_insp_meta_card.add_theme_stylebox_override("panel", _card_style(Color(0.042, 0.054, 0.070), Color(0.13, 0.17, 0.22), 6, 10))
	_insp_meta_grid = GridContainer.new()
	_insp_meta_grid.columns = 2
	_insp_meta_grid.size_flags_horizontal = SIZE_EXPAND_FILL
	_insp_meta_grid.add_theme_constant_override("h_separation", 10)
	_insp_meta_grid.add_theme_constant_override("v_separation", 5)
	_insp_meta_card.add_child(_insp_meta_grid)
	right_col.add_child(_insp_meta_card)

	var kind_pair := _meta_row(_insp_meta_grid, "Вид")
	_insp_kind_val = kind_pair[1]
	var user_pair := _meta_row(_insp_meta_grid, "Пользователь")
	_insp_user_row_k = user_pair[0]
	_insp_user_val = user_pair[1]
	var app_pair := _meta_row(_insp_meta_grid, "Приложение")
	_insp_app_row_k = app_pair[0]
	_insp_app_val = app_pair[1]
	var det_pair := _meta_row(_insp_meta_grid, "Подробности")
	_insp_detail_row_k = det_pair[0]
	_insp_detail_val = det_pair[1]

	_insp_hint_label = line(right_col, 13, SOFT, "")
	_insp_hint_label.size_flags_vertical = SIZE_EXPAND_FILL

	_clear_search_btn = button(right_col, "Сбросить поиск", _clear_search, false)
	_clear_search_btn.visible = false

	var actions := row(right_col, 8)
	_pick_btn = button(actions, "Подключить   Enter", _activate_selected, false)
	_pick_btn.size_flags_horizontal = SIZE_EXPAND_FILL
	_cancel_btn = button(actions, "Отмена   Esc", _back, false)

	# 4. Подсказка клавиш.
	_foot = line(column, 13, SOFT, "")


func _ready() -> void:
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	_fit()


## Открывает окно выбора источника.
## room: {catalog, folders} (или {} до прихода каталога).
## options: {title, binds, current, used, project_path, fresh}.
func show_sources(room: Dictionary, options: Dictionary = {}) -> void:
	_decided = false
	_vanished_notice = ""
	_collapsed_apps.clear()
	_sys_expanded = false
	_last_notice_sig = ""
	_clean_cache.clear()
	_fold_cache.clear()
	_raw_sig_ready = false

	var raw_title := Kit.clean(options.get("title", ""))
	_title_text = raw_title if not raw_title.is_empty() else "К чему подключить"
	_title_label.text = _title_text

	_binds.clear()
	_binds_set.clear()
	if options.has("binds") and options.binds is Array:
		for b: Variant in options.binds:
			var cb := Kit.clean(b).to_lower()
			if not cb.is_empty() and not _binds_set.has(cb):
				_binds.append(cb)
				_binds_set[cb] = true
	else:
		for b: String in ALL_BINDS:
			_binds.append(b)
			_binds_set[b] = true

	var raw_cur: Variant = options.get("current", {})
	_current = raw_cur if raw_cur is Dictionary else {}
	_current_key = _source_key(_current)

	_used.clear()
	var raw_used: Variant = options.get("used", {})
	if raw_used is Dictionary:
		for k: Variant in (raw_used as Dictionary).keys():
			var ck := Kit.clean(k)
			if ck.is_empty():
				continue
			var v: Variant = (raw_used as Dictionary)[k]
			if v is Array:
				var names: PackedStringArray = []
				for rn: Variant in v:
					var crn := Kit.clean(rn)
					if not crn.is_empty():
						names.append(crn)
				if not names.is_empty():
					_used[ck] = ", ".join(names)
			else:
				var cv := Kit.clean(v)
				if not cv.is_empty():
					_used[ck] = cv

	_project_path = _normalize_path(Kit.clean(options.get("project_path", "")))
	_fresh = bool(options.get("fresh", true))

	_suppress_search = true
	_search.text = ""
	_suppress_search = false

	var accepts_folder := _binds_set.has("folder")
	_custom_path_card.visible = accepts_folder
	_path_edit.text = ""
	_on_custom_path_changed("")
	_foot.text = "↑ ↓  выбрать      ← → / Пробел  группа      Буквы  поиск      %sEnter  подключить      Esc  отмена" % ("Tab  свой путь      " if accepts_folder else "")

	_capture_open_keys()
	_parse_room(room)

	# Если текущий подключённый источник лежит в системной группе — раскроем её при открытии.
	if not _current_key.is_empty() and _key_in_system(_current_key):
		_sys_expanded = true

	_rebuild_rows(false)
	_select_initial()
	_list_view.scroll_y = 0.0
	_sync_scrollbar()
	if _selected_idx >= 0:
		_list_view.reveal(_selected_idx)
	_refresh_freshness()
	_refresh_notices()
	_refresh_inspector()
	_fit()
	open(true)
	if get_viewport() != null:
		var foc := get_viewport().gui_get_focus_owner()
		if foc == _search or foc == _path_edit:
			foc.release_focus()


## Обновляет каталог и папки, пока окно открыто (~раз в 10 с).
## Сохраняет выбор, точную позицию прокрутки и набранный поиск, не заставляя список прыгать.
func update_room(room: Dictionary, fresh := true) -> void:
	_fresh = fresh
	if _try_fast_update_room(room):
		_refresh_freshness()
		_refresh_inspector()
		_list_view.queue_redraw()
		return

	var prev_id := _selected_id
	var prev_idx := _selected_idx
	var prev_was_sel := _selected_was_selectable
	var prev_scroll := _list_view.scroll_y

	_parse_room(room)
	_rebuild_rows(true)
	_restore_selection_after_update(prev_id, prev_idx, prev_was_sel, prev_scroll)
	_refresh_freshness()
	_refresh_notices()
	_refresh_inspector()


func _restore_selection_after_update(prev_id: String, prev_idx: int, prev_was_sel: bool, prev_scroll: float) -> void:
	# Восстанавливаем выбор строго по стабильному id без перескока прокрутки.
	_selected_idx = -1
	if not prev_id.is_empty():
		var hit_row: Variant = _rows_by_id.get(prev_id, null)
		if hit_row != null:
			var hi: int = int((hit_row as Dictionary).get("_idx", -1))
			if hi >= 0 and hi < _display_rows.size() and str(_display_rows[hi].id) == prev_id and bool(_display_rows[hi].get("focusable", false)):
				_selected_idx = hi

	if _selected_idx >= 0:
		_selected_id = prev_id
		_selected_was_selectable = bool(_display_rows[_selected_idx].get("selectable", false))
		_anchor_idx = _selected_idx
		_vanished_notice = ""
	elif not prev_id.is_empty() and prev_was_sel:
		# Выбранная строка пропала при обновлении: снимаем выбор, чтобы Enter не выбрал соседа случайно,
		# но сохраняем _anchor_idx и _scroll_y на месте.
		_selected_id = ""
		_selected_was_selectable = false
		_anchor_idx = clampi(prev_idx, 0, maxi(_display_rows.size() - 1, 0))
		_vanished_notice = "Выбранный источник исчез из списка при обновлении. Выберите другой."
	elif prev_id.is_empty() and _vanished_notice.is_empty():
		# До этого список был пуст (например, «читаем сервер»): выбираем первую подходящую строку.
		_select_initial()

	# Прокрутка остаётся на месте (только поджимается в границы, если список стал короче).
	_list_view.selected_idx = _selected_idx
	_list_view.scroll_y = clampf(prev_scroll, 0.0, _list_view.max_scroll())
	_sync_scrollbar()
	_list_view.queue_redraw()


## Быстрый путь для штатного обновления (~10 с): если состав приложений/частей/loose/папок не менялся,
## обновляет изменившиеся состояния и детали на месте без перестройки массивов и словарей строк.
func _try_fast_update_room(room: Dictionary) -> bool:
	if not _raw_sig_ready or not _catalog_loaded:
		return false
	var cat_raw: Variant = room.get("catalog", null)
	if not (cat_raw is Dictionary):
		return false
	var cat: Dictionary = cat_raw
	var raw_apps: Variant = cat.get("apps", null)
	var raw_loose: Variant = cat.get("loose", null)
	if not (raw_apps is Array) or not (raw_loose is Array):
		return false
	var apps_arr: Array = raw_apps
	var loose_arr: Array = raw_loose
	if apps_arr.size() != _raw_app_meta.size() or loose_arr.size() != _raw_loose_meta.size():
		return false

	# Сверяем статусы разделов.
	for sec_name: String in ["docker", "units", "processes"]:
		var sd_raw: Variant = cat.get(sec_name, null)
		var sd: Dictionary = sd_raw if sd_raw is Dictionary else {}
		var prev_sd: Dictionary = _sections.get(sec_name, {})
		var st_raw: Variant = sd.get("status", "")
		var st := (st_raw as String) if (st_raw is String and st_raw in ["ok", "denied", "absent", "unavailable"]) else _clean_fast(st_raw).to_lower()
		if not (st in ["ok", "denied", "absent", "unavailable"]):
			return false
		if st != str(prev_sd.get("status", "")) or bool(sd.get("cut", false)) != bool(prev_sd.get("cut", false)):
			return false

	# Сверяем папки.
	var raw_folders: Variant = room.get("folders", [])
	if not (raw_folders is Array) or (raw_folders as Array).size() != _raw_folder_paths.size():
		return false
	var folders_arr: Array = raw_folders
	var folders_changed := false
	for fi in folders_arr.size():
		var f: Variant = folders_arr[fi]
		if not (f is Dictionary):
			return false
		var fd: Dictionary = f
		if str(fd.get("path", "")) != _raw_folder_paths[fi]:
			return false
		var existing: Dictionary = _folders_by_path.get(_normalize_path(_clean_fast(fd.get("path", ""))), {})
		if existing.is_empty():
			return false
		if str(fd.get("status", "")) != str(existing.get("status", "")) or fd.get("used", null) != existing.get("used", null) or bool(fd.get("partial", false)) != bool(existing.get("partial", false)):
			folders_changed = true
	if folders_changed:
		return false

	# Сверяем структуру приложений и собираем изменившиеся состояния.
	var changed_apps: Array[int] = []
	var changed_single: Array[Array] = [] # [item_dict, new_state, new_detail, raw_src_dict]
	var changed_dup_apps: Dictionary = {}

	for ai in apps_arr.size():
		var ra: Variant = apps_arr[ai]
		if not (ra is Dictionary):
			return false
		var ad: Dictionary = ra
		var meta: Dictionary = _raw_app_meta[ai]
		if ad.get("key", "") != meta.raw_key or ad.get("name", "") != meta.raw_name or ad.get("path", "") != meta.raw_path or ad.get("inside", null) != meta.raw_inside:
			return false
		var srcs_raw: Variant = ad.get("sources", [])
		if not (srcs_raw is Array):
			return false
		var srcs: Array = srcs_raw
		var smeta: Array = meta.sources
		if srcs.size() != smeta.size():
			return false
		var app_dirty := false
		for si in srcs.size():
			var rs: Variant = srcs[si]
			if not (rs is Dictionary):
				return false
			var sd: Dictionary = rs
			var sm: Dictionary = smeta[si]
			if sd.get("key", "") != sm.raw_key or sd.get("kind", "") != sm.raw_kind or sd.get("ref", "") != sm.raw_ref or sd.get("user", null) != sm.raw_user:
				return false
			if sd.get("state", "") != sm.raw_state or sd.get("detail", "") != sm.raw_detail:
				if bool(sm.is_dup):
					changed_dup_apps[ai] = true
					app_dirty = true
				else:
					changed_single.append([sm, sd])
					app_dirty = true
		if app_dirty:
			changed_apps.append(ai)

	# Сверяем структуру loose и собираем изменившиеся состояния.
	var changed_loose_dup := false
	for li in loose_arr.size():
		var rl: Variant = loose_arr[li]
		if not (rl is Dictionary):
			return false
		var ld: Dictionary = rl
		var lm: Dictionary = _raw_loose_meta[li]
		if ld.get("key", "") != lm.raw_key or ld.get("kind", "") != lm.raw_kind or ld.get("ref", "") != lm.raw_ref or ld.get("user", null) != lm.raw_user:
			return false
		if ld.get("state", "") != lm.raw_state or ld.get("detail", "") != lm.raw_detail:
			if bool(lm.is_dup):
				changed_loose_dup = true
			else:
				changed_single.append([lm, ld])

	# Если поменялось состояние внутри дубля ключа (реплики Compose) — безопаснее пересчитать полностью.
	if not changed_dup_apps.is_empty() or changed_loose_dup:
		return false

	# Применяем точечные изменения состояний/деталей (обычно 0–5 штук!).
	for pair: Array in changed_single:
		var m: Dictionary = pair[0]
		var raw_d: Dictionary = pair[1]
		var nst := _state_fast(raw_d.get("state", "unknown"))
		var ndet := _clean_fast(raw_d.get("detail", ""))
		m["raw_state"] = raw_d.get("state", "")
		m["raw_detail"] = raw_d.get("detail", "")
		var item_ref: Variant = m.get("item_ref", null)
		if item_ref is Dictionary:
			var it: Dictionary = item_ref
			it["state"] = nst
			it["detail"] = ndet
			it["search_blob"] = ""
			var row_ref: Variant = _rows_by_id.get(it.key, null)
			if row_ref is Dictionary:
				var rr: Dictionary = row_ref
				rr["state"] = nst
				rr["detail"] = ndet
				rr["state_label"] = "Несколько" if bool(rr.get("ambiguous", false)) else Kit.STATES.get(nst, "Нет данных")
				rr["state_tone"] = AMBER if bool(rr.get("ambiguous", false)) else Kit.STATE_TONE.get(nst, SOFT)
				var is_part := str(rr.type) == "part"
				var spath := str(it.path)
				var sub_bits: PackedStringArray = []
				if not ndet.is_empty():
					sub_bits.append(ndet)
				if not is_part and not spath.is_empty():
					sub_bits.append(spath)
				elif not is_part and spath.is_empty():
					sub_bits.append("без рабочей папки")
				rr["subtitle"] = " · ".join(sub_bits)
				rr["search_blob"] = ""

	for ai: int in changed_apps:
		var app_ref: Variant = _raw_app_meta[ai].get("app_ref", null)
		if app_ref is Dictionary:
			var app: Dictionary = app_ref
			_recompute_app_summary(app)
			var arow_ref: Variant = _rows_by_id.get(app.key, null)
			if arow_ref is Dictionary:
				var ar: Dictionary = arow_ref
				var ast := str(app.state)
				ar["state"] = ast
				ar["state_label"] = Kit.STATES.get(ast, "Нет данных")
				ar["state_tone"] = Kit.STATE_TONE.get(ast, SOFT)
				ar["detail"] = app.summary
				var sub_parts: PackedStringArray = []
				if not str(app.path).is_empty():
					sub_parts.append(str(app.path))
				if not str(app.inside).is_empty():
					sub_parts.append("внутри " + str(app.inside))
				if not str(app.summary).is_empty():
					sub_parts.append(str(app.summary))
				ar["subtitle"] = " · ".join(sub_parts)
				ar["search_blob"] = ""

	_room = room
	if not _search.text.strip_edges().is_empty() and (not changed_single.is_empty() or not changed_apps.is_empty()):
		var prev_id := _selected_id
		var prev_idx := _selected_idx
		var prev_was_sel := _selected_was_selectable
		var prev_scroll := _list_view.scroll_y
		_rebuild_rows(true)
		_restore_selection_after_update(prev_id, prev_idx, prev_was_sel, prev_scroll)
	return true


## --- Вспомогательные геттеры для проверок и интеграции ---

func selected_source() -> Dictionary:
	if _selected_idx >= 0 and _selected_idx < _display_rows.size():
		var r := _display_rows[_selected_idx]
		if bool(r.get("selectable", false)):
			return (r.source as Dictionary).duplicate()
	return {}


func selected_row_id() -> String:
	return _selected_id


func scroll_position() -> float:
	return _list_view.scroll_y if _list_view != null else 0.0


func set_scroll_position(y: float) -> void:
	if _list_view == null:
		return
	_list_view.scroll_y = clampf(y, 0.0, _list_view.max_scroll())
	_sync_scrollbar()
	_list_view.queue_redraw()


func set_search(query: String) -> void:
	_search.text = query
	_on_search_changed(query)


func search_text() -> String:
	return _search.text


func is_system_expanded() -> bool:
	return _sys_expanded


func visible_rows() -> Array[Dictionary]:
	return _display_rows


func row_screen_position(index: int) -> Vector2:
	return _list_view.row_center(index) if _list_view != null else Vector2(-1.0, -1.0)


func is_catalog_loaded() -> bool:
	return _catalog_loaded


## Проверяет правило отнесения пути к системным каталогам.
static func is_system_path(raw_path: String) -> bool:
	var p := _normalize_path(raw_path)
	if p.is_empty() or p == "/":
		return true
	for pref: String in SYSTEM_PREFIXES:
		if p == pref or p.begins_with(pref + "/"):
			return true
	return false


## Проверяет пользовательский путь папки: начинается с «/», без «..», без управляющих/скрытых символов, до 256 байт UTF-8.
static func validate_folder_path(raw: String) -> Dictionary:
	if raw.is_empty():
		return {"ok": false, "path": "", "error": ""}
	for i in raw.length():
		var code := raw.unicode_at(i)
		if code < 32 or (code >= 0x7f and code < 0xa0) or code == 0x061c or (code >= 0x200b and code <= 0x200f) or (code >= 0x2028 and code <= 0x202e) or (code >= 0x2060 and code <= 0x206f) or code == 0xfeff or code == 0xfffd:
			return {"ok": false, "path": "", "error": "Путь не должен содержать управляющие или скрытые символы"}
	if not raw.begins_with("/"):
		return {"ok": false, "path": "", "error": "Путь должен начинаться с «/»"}
	var bytes := raw.to_utf8_buffer().size()
	if bytes > MAX_PATH_BYTES:
		return {"ok": false, "path": "", "error": "Путь слишком длинный: %d из %d байт" % [bytes, MAX_PATH_BYTES]}
	var parts := raw.split("/")
	for part: String in parts:
		if part == "..":
			return {"ok": false, "path": "", "error": "Путь не должен содержать «..»"}
		if part.to_utf8_buffer().size() > MAX_PART_BYTES:
			return {"ok": false, "path": "", "error": "Имя одной папки не должно превышать %d байт" % MAX_PART_BYTES}
	var norm := _normalize_path(raw)
	if norm.is_empty():
		norm = "/"
	if norm.to_utf8_buffer().size() > MAX_PATH_BYTES:
		return {"ok": false, "path": "", "error": "Путь слишком длинный (до %d байт)" % MAX_PATH_BYTES}
	return {"ok": true, "path": norm, "error": ""}


## --- Внутренняя обработка каталога (O(N)) ---

func _parse_room(room: Dictionary) -> void:
	_room = room
	_sections.clear()
	_user_apps.clear()
	_system_apps.clear()
	_loose_items.clear()
	_user_folders.clear()
	_system_folders.clear()
	_folders_by_path.clear()
	_raw_sig_ready = false
	_raw_app_meta.clear()
	_raw_loose_meta.clear()
	_raw_folder_paths.clear()
	_items_by_key.clear()
	_apps_by_key.clear()

	# Индексируем папки из room.folders за O(N).
	var raw_folders: Variant = room.get("folders", [])
	if raw_folders is Array:
		for f: Variant in raw_folders:
			if not (f is Dictionary):
				continue
			var fd: Dictionary = f
			_raw_folder_paths.append(str(fd.get("path", "")))
			var fpath := _normalize_path(_clean_fast(fd.get("path", "")))
			if fpath.is_empty():
				continue
			var disk_raw: Variant = fd.get("disk", null)
			var disk_dict: Dictionary = disk_raw if disk_raw is Dictionary else {}
			var info := {
				"key": "folder:%s:" % fpath,
				"path": fpath,
				"status": _clean_fast(fd.get("status", "")).to_lower(),
				"used": fd.get("used", null),
				"partial": bool(fd.get("partial", false)),
				"limit": fd.get("limit", null),
				"disk_mount": _clean_fast(disk_dict.get("mount", "")),
				"disk_total": disk_dict.get("total", null),
				"disk_free": disk_dict.get("free", null),
			}
			_folders_by_path[fpath] = info
			if _is_system_dir(fpath):
				_system_folders.append(info)
			else:
				_user_folders.append(info)

	var cat_raw: Variant = room.get("catalog", null)
	if not (cat_raw is Dictionary) or (cat_raw as Dictionary).is_empty():
		_catalog_loaded = false
		return
	var cat: Dictionary = cat_raw
	var has_structure := cat.has("docker") or cat.has("units") or cat.has("processes") or cat.has("apps") or cat.has("loose") or cat.get("measured_at", null) != null
	_catalog_loaded = has_structure
	if not _catalog_loaded:
		return

	for sec_name: String in ["docker", "units", "processes"]:
		var sd_raw: Variant = cat.get(sec_name, null)
		var sd: Dictionary = sd_raw if sd_raw is Dictionary else {}
		var st := _clean_fast(sd.get("status", "")).to_lower()
		if not (st in ["ok", "denied", "absent", "unavailable"]):
			st = "ok" if sd.is_empty() and (cat.has("apps") or cat.has("loose")) else "unavailable"
		_sections[sec_name] = {
			"status": st,
			"cut": bool(sd.get("cut", false)),
		}

	# Парсим приложения и разделяем пользовательские / системные.
	var raw_apps: Variant = cat.get("apps", [])
	var user_raw: Array[Dictionary] = []
	var sys_raw: Array[Dictionary] = []
	var sig_ok := raw_apps is Array
	if raw_apps is Array:
		for a: Variant in raw_apps:
			if not (a is Dictionary):
				sig_ok = false
				continue
			var ad: Dictionary = a
			var src_meta: Array = []
			var app := _parse_app(ad, src_meta)
			if app.is_empty():
				sig_ok = false
				continue
			_apps_by_key[app.key] = app
			_raw_app_meta.append({
				"raw_key": ad.get("key", ""),
				"raw_name": ad.get("name", ""),
				"raw_path": ad.get("path", ""),
				"raw_inside": ad.get("inside", null),
				"sources": src_meta,
				"app_ref": app,
			})
			if _is_system_dir(app.path):
				sys_raw.append(app)
			else:
				user_raw.append(app)

	_user_apps = _order_nested_apps(user_raw)
	_system_apps = _order_nested_apps(sys_raw)

	# Парсим и схлопываем loose по ключу за O(N).
	var raw_loose: Variant = cat.get("loose", [])
	if raw_loose is Array:
		var loose_meta: Array = []
		_loose_items = _aggregate_sources(raw_loose, "", loose_meta)
		for lm: Dictionary in loose_meta:
			_raw_loose_meta.append(lm)
		if loose_meta.size() != (raw_loose as Array).size():
			sig_ok = false
	else:
		sig_ok = false
	_raw_sig_ready = sig_ok


func _clean_fast(value: Variant) -> String:
	if not (value is String):
		return ""
	var s: String = value
	if s.is_empty():
		return ""
	var hit: Variant = _clean_cache.get(s, null)
	if hit != null:
		return hit as String
	if _clean_cache.size() >= 4096:
		_clean_cache.clear()
	var cleaned := Kit.clean(s)
	_clean_cache[s] = cleaned
	return cleaned


func _fold_fast(text: String) -> String:
	if text.is_empty():
		return ""
	var hit: Variant = _fold_cache.get(text, null)
	if hit != null:
		return hit as String
	if _fold_cache.size() >= 4096:
		_fold_cache.clear()
	var out := text.to_lower().replace("ё", "е")
	_fold_cache[text] = out
	return out


func _state_fast(value: Variant) -> String:
	if value is String:
		var s: String = value
		if Kit.STATES.has(s):
			return s
	var c := _clean_fast(value)
	return c if Kit.STATES.has(c) else "unknown"


func _parse_app(raw: Dictionary, out_src_meta: Array = []) -> Dictionary:
	var aname := _clean_fast(raw.get("name", ""))
	var apath := _normalize_path(_clean_fast(raw.get("path", "")))
	if aname.is_empty() and apath.is_empty():
		return {}
	if aname.is_empty():
		aname = apath.get_file()
		if aname.is_empty():
			aname = apath
	var inside := _normalize_path(_clean_fast(raw.get("inside", "")))
	var key := _clean_fast(raw.get("key", ""))
	if key.is_empty():
		key = "app:%s:%s" % [apath, aname]

	var parts_raw: Variant = raw.get("sources", [])
	var parts: Array[Dictionary] = _aggregate_sources(parts_raw if parts_raw is Array else [], apath, out_src_meta)

	var app := {
		"key": key,
		"name": aname,
		"path": apath,
		"inside": inside,
		"parts": parts,
		"state": "unknown",
		"running_n": 0,
		"total_n": parts.size(),
		"summary": "",
		"depth": 0,
		"search_blob": "",
	}
	_recompute_app_summary(app)
	return app


func _recompute_app_summary(app: Dictionary) -> void:
	var parts: Array = app.parts
	var states: Array[String] = []
	var running_n := 0
	for p: Dictionary in parts:
		var ps := str(p.state)
		states.append(ps)
		if ps == "running":
			running_n += 1
	var worst := _worst_state(states) if not states.is_empty() else "unknown"
	var part_names: PackedStringArray = []
	for i in mini(parts.size(), 5):
		part_names.append(str(parts[i].display_name))
	var summary := ""
	if not parts.is_empty():
		summary = "работает %d из %d" % [running_n, parts.size()]
		if not part_names.is_empty():
			summary += " (" + ", ".join(part_names) + ("…" if parts.size() > 5 else "") + ")"
	app["state"] = worst
	app["running_n"] = running_n
	app["total_n"] = parts.size()
	app["summary"] = summary
	app["search_blob"] = ""


## Группирует источники с одинаковым key (реплики Compose и программы разных пользователей) за O(N).
func _aggregate_sources(raw_list: Array, fallback_path: String, out_meta: Array = []) -> Array[Dictionary]:
	var order: Array[String] = []
	var buckets: Dictionary = {} # key -> Dictionary (если 1) или Array[Dictionary] (если >= 2)
	var meta_by_key: Dictionary = {}
	for entry: Variant in raw_list:
		if not (entry is Dictionary):
			continue
		var d: Dictionary = entry
		var raw_kind: Variant = d.get("kind", "")
		var kind := (raw_kind as String) if (raw_kind is String and KIND_LABELS.has(raw_kind)) else _clean_fast(raw_kind).to_lower()
		if kind.is_empty():
			continue
		var ref := _clean_fast(d.get("ref", ""))
		var dname := _clean_fast(d.get("name", ""))
		if ref.is_empty():
			ref = dname
		if dname.is_empty():
			dname = ref.get_slice("/", 1) if kind == "compose" and ref.contains("/") else ref
		if ref.is_empty():
			continue
		var spath := _normalize_path(_clean_fast(d.get("path", "")))
		if spath.is_empty() and not fallback_path.is_empty() and kind in ["compose", "process"]:
			spath = fallback_path
		var key := _clean_fast(d.get("key", ""))
		if key.is_empty():
			key = "folder:%s:" % spath if kind == "folder" else "%s:%s:%s" % [kind, spath, ref]
		var st := _state_fast(d.get("state", "unknown"))
		var det := _clean_fast(d.get("detail", ""))
		var usr := _clean_fast(d.get("user", ""))
		var norm := {
			"key": key,
			"kind": kind,
			"ref": ref,
			"display_name": dname,
			"path": spath,
			"state": st,
			"detail": det,
			"user": usr,
			"ambiguous": false,
			"ambiguous_note": "",
			"replica_count": 1,
			"search_blob": "",
		}
		var m := {
			"raw_key": d.get("key", ""),
			"raw_kind": d.get("kind", ""),
			"raw_ref": d.get("ref", ""),
			"raw_user": d.get("user", null),
			"raw_state": d.get("state", ""),
			"raw_detail": d.get("detail", ""),
			"is_dup": false,
			"item_ref": norm,
		}
		out_meta.append(m)
		if not buckets.has(key):
			order.append(key)
			buckets[key] = norm
			meta_by_key[key] = [m]
		else:
			var existing: Variant = buckets[key]
			if existing is Dictionary:
				buckets[key] = [existing, norm]
			else:
				(existing as Array).append(norm)
			var mlist: Array = meta_by_key[key]
			mlist.append(m)
			for mm: Dictionary in mlist:
				mm["is_dup"] = true

	var out: Array[Dictionary] = []
	for k: String in order:
		var val: Variant = buckets[k]
		if val is Dictionary:
			var single: Dictionary = val
			_items_by_key[k] = single
			out.append(single)
			continue
		var group: Array = val
		var first: Dictionary = group[0]
		if first.kind == "compose":
			var works := 0
			var states: Array[String] = []
			for g: Dictionary in group:
				states.append(str(g.state))
				if g.state == "running":
					works += 1
			var worst := _worst_state(states)
			var det := "работает %d из %d" % [works, group.size()]
			var merged := first.duplicate()
			merged["state"] = worst
			merged["detail"] = det
			merged["ambiguous"] = false
			merged["ambiguous_note"] = ""
			merged["replica_count"] = group.size()
			merged["search_blob"] = ""
			_items_by_key[k] = merged
			out.append(merged)
		else:
			var users: PackedStringArray = []
			var seen_u: Dictionary = {}
			for g: Dictionary in group:
				var u: String = g.user
				if not u.is_empty() and not seen_u.has(u):
					seen_u[u] = true
					users.append(u)
			var users_str := ", ".join(users)
			var note := "Совпадений с этим ключом: %d" % group.size()
			if not users_str.is_empty():
				note += " (пользователи: %s)" % users_str
			note += ". Привязка не различает совпадения — показания будут неточными."
			var merged := first.duplicate()
			merged["state"] = "unknown"
			merged["user"] = users_str
			merged["detail"] = "совпадений: %d — показания будут неточными" % group.size()
			merged["ambiguous"] = true
			merged["ambiguous_note"] = note
			merged["replica_count"] = group.size()
			merged["search_blob"] = ""
			_items_by_key[k] = merged
			out.append(merged)
	return out


## Раскладывает приложения так, чтобы вложенные (inside) шли сразу за внешним приложением.
func _order_nested_apps(apps: Array[Dictionary]) -> Array[Dictionary]:
	if apps.is_empty():
		return []
	var path_last_idx: Dictionary = {}
	for i in apps.size():
		var p: String = apps[i].path
		if not p.is_empty():
			path_last_idx[p] = i

	var parent_of: Dictionary = {}
	var children_of: Dictionary = {}
	for i in apps.size():
		var ins: String = apps[i].inside
		if not ins.is_empty() and path_last_idx.has(ins):
			var pidx: int = path_last_idx[ins]
			if pidx != i and not _creates_cycle(parent_of, i, pidx):
				parent_of[i] = pidx
				if not children_of.has(pidx):
					children_of[pidx] = []
				(children_of[pidx] as Array).append(i)

	var roots: Array[int] = []
	for i in apps.size():
		if not parent_of.has(i):
			roots.append(i)

	var cmp := func(a: int, b: int) -> bool:
		var aa := apps[a]
		var bb := apps[b]
		var a_proj: bool = not _project_path.is_empty() and str(aa.path) == _project_path
		var b_proj: bool = not _project_path.is_empty() and str(bb.path) == _project_path
		if a_proj != b_proj:
			return a_proj
		var ai: String = aa.inside
		var bi: String = bb.inside
		if ai != bi:
			if ai.is_empty() != bi.is_empty():
				return ai.is_empty()
			return ai < bi
		var an := str(aa.name).to_lower()
		var bn := str(bb.name).to_lower()
		if an != bn:
			return an < bn
		return str(aa.path) < str(bb.path)

	roots.sort_custom(cmp)
	for pidx: Variant in children_of.keys():
		(children_of[pidx] as Array).sort_custom(cmp)

	var ordered: Array[Dictionary] = []
	var visited: Dictionary = {}
	for r: int in roots:
		_dfs_collect_app(r, 0, apps, children_of, visited, ordered)
	# Защита на случай нетипичных циклов во входных данных.
	for i in apps.size():
		if not visited.has(i):
			_dfs_collect_app(i, 0, apps, children_of, visited, ordered)
	return ordered


func _creates_cycle(parent_of: Dictionary, node: int, cand_parent: int) -> bool:
	var cur := cand_parent
	var steps := 0
	while parent_of.has(cur) and steps < 64:
		cur = int(parent_of[cur])
		if cur == node:
			return true
		steps += 1
	return false


func _dfs_collect_app(idx: int, depth: int, apps: Array[Dictionary], children_of: Dictionary, visited: Dictionary, out: Array[Dictionary]) -> void:
	if visited.has(idx):
		return
	visited[idx] = true
	var app := apps[idx]
	app["depth"] = depth
	out.append(app)
	if children_of.has(idx):
		for cidx: int in children_of[idx]:
			_dfs_collect_app(cidx, depth + 1, apps, children_of, visited, out)


func _is_system_dir(path: String) -> bool:
	if not _project_path.is_empty() and path == _project_path:
		return false
	return is_system_path(path)


func _key_in_system(key: String) -> bool:
	for item: Dictionary in _loose_items:
		if item.key == key:
			return true
	for app: Dictionary in _system_apps:
		if app.key == key or ("folder:%s:" % app.path) == key:
			return true
		for p: Dictionary in app.parts:
			if p.key == key:
				return true
	for f: Dictionary in _system_folders:
		if f.key == key:
			return true
	return false


## --- Построение плоского списка видимых строк с учётом поиска и свёрнутых групп ---

func _rebuild_rows(_from_update: bool) -> void:
	var tokens := _search_tokens(_search.text)
	var searching := not tokens.is_empty()
	var accepts_app := _binds_set.has("app")
	var accepts_folder := _binds_set.has("folder")
	var folder_only := accepts_folder and _binds.size() == 1

	var rows: Array[Dictionary] = []
	var seen_keys: Dictionary = {}
	var user_selectable_count := 0

	# 1. Папка проекта (доступна сразу, даже пока каталог ещё не пришёл).
	if accepts_folder and not _project_path.is_empty():
		var frow := _make_folder_row(_project_path, "Папка проекта", 0, false, false, searching)
		if not searching or _matches_tokens(frow.search_blob, tokens):
			rows.append({"id": "sec:project", "type": "section", "title": "ПАПКА ПРОЕКТА", "tone": GO, "h": H_SECTION, "focusable": false, "selectable": false})
			rows.append(frow)
			user_selectable_count += 1
		seen_keys[frow.key] = true

	# 2. Пользовательские приложения и папки.
	var user_rows: Array[Dictionary] = []
	if folder_only:
		# Режим только папок (например, шкаф папки): папки приложений и папки из room.folders.
		for app: Dictionary in _user_apps:
			var fkey := "folder:%s:" % app.path
			if app.path.is_empty() or seen_keys.has(fkey):
				continue
			seen_keys[fkey] = true
			var note := "Приложение: " + str(app.name)
			if not str(app.inside).is_empty():
				note += " · внутри " + str(app.inside)
			var frow := _make_folder_row(app.path, note, int(app.depth), false, false, searching)
			if searching:
				frow.search_blob += " " + _fold_fast(str(app.name) + " " + str(app.inside))
			if not searching or _matches_tokens(frow.search_blob, tokens):
				user_rows.append(frow)
				user_selectable_count += 1
		for fd: Dictionary in _user_folders:
			if seen_keys.has(fd.key):
				continue
			seen_keys[fd.key] = true
			var frow := _make_folder_row(fd.path, "", 0, false, false, searching)
			if not searching or _matches_tokens(frow.search_blob, tokens):
				user_rows.append(frow)
				user_selectable_count += 1
		if not user_rows.is_empty():
			rows.append({"id": "sec:app_folders", "type": "section", "title": "ПАПКИ ПРИЛОЖЕНИЙ И СЕРВЕРА", "count_text": _plural(user_rows.size(), "папка", "папки", "папок"), "tone": GO, "h": H_SECTION, "focusable": false, "selectable": false})
			rows.append_array(user_rows)
	else:
		var app_card_count := 0
		for app: Dictionary in _user_apps:
			var built := _build_app_rows(app, accepts_app, accepts_folder, false, searching, tokens, seen_keys)
			if not built.is_empty():
				app_card_count += 1
				for br: Dictionary in built:
					if bool(br.get("selectable", false)):
						user_selectable_count += 1
				user_rows.append_array(built)
		if not user_rows.is_empty():
			rows.append({"id": "sec:apps", "type": "section", "title": "ПРИЛОЖЕНИЯ", "count_text": _plural(app_card_count, "приложение", "приложения", "приложений"), "tone": GO, "h": H_SECTION, "focusable": false, "selectable": false})
			rows.append_array(user_rows)

		# Дополнительные пользовательские папки из room.folders, не привязанные к карточкам приложений.
		if accepts_folder:
			var extra_folders: Array[Dictionary] = []
			for fd: Dictionary in _user_folders:
				if seen_keys.has(fd.key):
					continue
				seen_keys[fd.key] = true
				var frow := _make_folder_row(fd.path, "", 0, false, false, searching)
				if not searching or _matches_tokens(frow.search_blob, tokens):
					extra_folders.append(frow)
					user_selectable_count += 1
			if not extra_folders.is_empty():
				rows.append({"id": "sec:folders", "type": "section", "title": "ПАПКИ СЕРВЕРА", "count_text": _plural(extra_folders.size(), "папка", "папки", "папок"), "tone": SOFT, "h": H_SECTION, "focusable": false, "selectable": false})
				rows.append_array(extra_folders)

	# 3. Свёрнутая группа «Системные и прочие» (все из loose + приложения/папки в системных каталогах).
	var sys_rows: Array[Dictionary] = []
	var sys_total_bindable := 0
	var sys_has_current := false
	var need_sys_rows := _sys_expanded or searching

	if folder_only:
		for app: Dictionary in _system_apps:
			var fkey := "folder:%s:" % app.path
			if app.path.is_empty() or seen_keys.has(fkey):
				continue
			seen_keys[fkey] = true
			sys_total_bindable += 1
			if fkey == _current_key:
				sys_has_current = true
			if need_sys_rows:
				var frow := _make_folder_row(app.path, "Системное: " + str(app.name), 0, false, true, searching)
				if searching:
					frow.search_blob += " " + _fold_fast(str(app.name))
				if not searching or _matches_tokens(frow.search_blob, tokens):
					sys_rows.append(frow)
		for fd: Dictionary in _system_folders:
			if seen_keys.has(fd.key):
				continue
			seen_keys[fd.key] = true
			sys_total_bindable += 1
			if fd.key == _current_key:
				sys_has_current = true
			if need_sys_rows:
				var frow := _make_folder_row(fd.path, "Системный каталог", 0, false, true, searching)
				if not searching or _matches_tokens(frow.search_blob, tokens):
					sys_rows.append(frow)
	else:
		# Сначала системные приложения, затем все записи из loose, затем системные папки.
		for app: Dictionary in _system_apps:
			if not need_sys_rows:
				var dry := _build_app_rows(app, accepts_app, accepts_folder, true, false, PackedStringArray(), seen_keys, true)
				for sr: Dictionary in dry:
					seen_keys[sr.key] = true
					sys_total_bindable += 1
					if sr.key == _current_key:
						sys_has_current = true
				continue
			var dry_all := _build_app_rows(app, accepts_app, accepts_folder, true, false, PackedStringArray(), seen_keys, true)
			for sr: Dictionary in dry_all:
				sys_total_bindable += 1
				if sr.key == _current_key:
					sys_has_current = true
			var shown_sys_app := _build_app_rows(app, accepts_app, accepts_folder, true, searching, tokens, seen_keys, false)
			sys_rows.append_array(shown_sys_app)

		for item: Dictionary in _loose_items:
			if not _binds_set.has(item.kind) or seen_keys.has(item.key):
				continue
			seen_keys[item.key] = true
			sys_total_bindable += 1
			if item.key == _current_key:
				sys_has_current = true
			if not need_sys_rows:
				continue
			if searching:
				var iblob := _item_search_blob(item)
				if item.key == _current_key:
					iblob += " подключено сейчас"
				var ur := str(_used.get(item.key, ""))
				if not ur.is_empty():
					iblob += " " + _fold_fast(ur)
				if not _matches_tokens(iblob, tokens):
					continue
			sys_rows.append(_make_source_row(item, "", false, 0, true, false))

		if accepts_folder:
			for fd: Dictionary in _system_folders:
				if seen_keys.has(fd.key):
					continue
				seen_keys[fd.key] = true
				sys_total_bindable += 1
				if fd.key == _current_key:
					sys_has_current = true
				if need_sys_rows:
					var frow := _make_folder_row(fd.path, "Системный каталог", 0, false, true, searching)
					if not searching or _matches_tokens(frow.search_blob, tokens):
						sys_rows.append(frow)

	var sys_match_selectable := 0
	for sr: Dictionary in sys_rows:
		if bool(sr.get("selectable", false)):
			sys_match_selectable += 1

	var show_sys_group := (sys_total_bindable > 0 and not searching) or (searching and sys_match_selectable > 0)
	if show_sys_group:
		var effective_expanded := _sys_expanded or searching
		var grp_title := "Системные службы и прочие" if not folder_only else "Системные каталоги"
		var grp_sub := "Найдено по поиску" if searching else ("Свернуть: Enter, Пробел или ←" if effective_expanded else "Без папки и системные каталоги · раскрыть: Enter, Пробел или →")
		var grp_count := "%d из %d" % [sys_match_selectable, sys_total_bindable] if searching else str(sys_total_bindable)
		rows.append({
			"id": "group:system",
			"type": "group_toggle",
			"title": grp_title,
			"subtitle": grp_sub,
			"count_text": grp_count,
			"expanded": effective_expanded,
			"has_current_inside": sys_has_current,
			"has_children": true,
			"toggle_x": 9999.0,
			"h": H_GROUP,
			"focusable": true,
			"selectable": false,
		})
		if effective_expanded:
			rows.append_array(sys_rows)

	# 4. Состояние загрузки / пустого списка / отказа разделов.
	var total_shown := user_selectable_count + (sys_match_selectable if show_sys_group else 0)
	if not _catalog_loaded:
		rows.append({
			"id": "empty:loading",
			"type": "empty",
			"title": "Читаем сервер…",
			"notes": [
				"Получаем список приложений, контейнеров, служб и процессов.",
				"Папка проекта и свой путь доступны уже сейчас." if accepts_folder else "Список обновится автоматически, как только сервер ответит.",
			],
			"icon_mode": "fresh",
			"icon_code": "waiting",
			"tone": GO,
			"h": H_EMPTY,
			"focusable": false,
			"selectable": false,
		})
	elif total_shown == 0:
		rows.append(_make_empty_state_row(searching, folder_only))

	# 5. Расставляем координаты Y и индекс _rows_by_id один раз за O(M).
	_rows_by_id.clear()
	var cursor_y := 6.0
	for i in rows.size():
		var r := rows[i]
		r["y"] = cursor_y
		r["_idx"] = i
		_rows_by_id[str(r.id)] = r
		cursor_y += float(r.h) + ROW_GAP
	cursor_y += 6.0

	_display_rows = rows
	_list_view.rows = rows
	_list_view.total_h = cursor_y
	_update_count_summary(user_selectable_count, sys_total_bindable, sys_match_selectable, searching)
	_clear_search_btn.visible = searching and total_shown == 0


func _app_search_blob(app: Dictionary) -> String:
	var blob := str(app.get("search_blob", ""))
	if not blob.is_empty():
		return blob
	blob = _fold_fast("%s %s %s приложение %s" % [app.name, app.path, app.inside, Kit.STATES.get(app.state, "")])
	app["search_blob"] = blob
	return blob


func _item_search_blob(item: Dictionary) -> String:
	var blob := str(item.get("search_blob", ""))
	if not blob.is_empty():
		return blob
	blob = _fold_fast("%s %s %s %s %s %s %s" % [
		item.display_name, item.ref, item.path, item.user,
		KIND_LABELS.get(item.kind, item.kind),
		Kit.STATES.get(item.state, ""), item.detail,
	])
	item["search_blob"] = blob
	return blob


func _build_app_rows(app: Dictionary, accepts_app: bool, accepts_folder: bool, in_system: bool, searching: bool, tokens: PackedStringArray, seen_keys: Dictionary, dry_run := false) -> Array[Dictionary]:
	var app_blob := _app_search_blob(app) if searching else ""
	var app_matches := not searching or _matches_tokens(app_blob, tokens)

	var child_rows: Array[Dictionary] = []
	var matching_children: Array[Dictionary] = []
	var any_bindable_child := false

	for p: Dictionary in app.parts:
		if not _binds_set.has(p.kind):
			continue
		if seen_keys.has(p.key):
			continue
		any_bindable_child = true
		if dry_run:
			child_rows.append({"key": p.key, "selectable": true})
			continue
		var crow := _make_source_row(p, app.name, true, int(app.depth), in_system, searching)
		crow["parent_row_id"] = app.key
		if searching:
			crow["search_blob"] = str(crow.search_blob) + " " + _fold_fast(str(app.name) + " " + str(app.path))
		child_rows.append(crow)
		if app_matches or _matches_tokens(crow.search_blob, tokens):
			matching_children.append(crow)

	if accepts_folder and not str(app.path).is_empty():
		var fkey := "folder:%s:" % app.path
		if not seen_keys.has(fkey):
			any_bindable_child = true
			if dry_run:
				child_rows.append({"key": fkey, "selectable": true})
			else:
				var frow := _make_folder_row(app.path, "Папка приложения " + str(app.name), int(app.depth), true, in_system, searching)
				frow["parent_row_id"] = app.key
				if searching:
					frow["search_blob"] = str(frow.search_blob) + " " + _fold_fast(str(app.name))
				child_rows.append(frow)
				if app_matches or _matches_tokens(frow.search_blob, tokens):
					matching_children.append(frow)

	var can_pick_app := accepts_app and not seen_keys.has(app.key)
	if not can_pick_app and not any_bindable_child:
		return []

	if dry_run:
		if can_pick_app:
			child_rows.append({"key": app.key, "selectable": true})
		return child_rows

	# Помечаем ключи занятыми, чтобы не было дублей ниже.
	if can_pick_app:
		seen_keys[app.key] = true
	for cr: Dictionary in child_rows:
		seen_keys[cr.key] = true

	var shown_children := matching_children if searching else child_rows
	if searching and not app_matches and shown_children.is_empty():
		return []

	var expanded := searching or not _collapsed_apps.has(app.key)
	var sub_parts: PackedStringArray = []
	if not str(app.path).is_empty():
		sub_parts.append(str(app.path))
	if not str(app.inside).is_empty():
		sub_parts.append("внутри " + str(app.inside))
	if not str(app.summary).is_empty():
		sub_parts.append(str(app.summary))

	var st: String = app.state
	var app_row := {
		"id": app.key,
		"type": "app",
		"kind": "app",
		"kind_short": "Приложение" if can_pick_app else "Группа",
		"key": app.key,
		"display_name": app.name,
		"full_name": app.name,
		"full_path": app.path,
		"subtitle": " · ".join(sub_parts),
		"state": st,
		"state_label": Kit.STATES.get(st, "Нет данных"),
		"state_tone": Kit.STATE_TONE.get(st, SOFT),
		"detail": app.summary,
		"user": "",
		"app_name": app.name,
		"inside": app.inside,
		"ambiguous": false,
		"ambiguous_note": "",
		"is_current": can_pick_app and app.key == _current_key,
		"used_room": str(_used.get(app.key, "")) if can_pick_app else "",
		"depth": int(app.depth),
		"in_system": in_system,
		"has_children": not shown_children.is_empty(),
		"expanded": expanded,
		"toggle_key": app.key,
		"toggle_x": 38.0,
		"h": H_APP,
		"focusable": can_pick_app or not shown_children.is_empty(),
		"selectable": can_pick_app,
		"source": {"kind": "app", "name": app.name, "path": app.path},
		"search_blob": app_blob,
	}

	var out: Array[Dictionary] = [app_row]
	if expanded and not shown_children.is_empty():
		out.append_array(shown_children)
	return out


func _make_source_row(item: Dictionary, app_name: String, as_part: bool, depth: int, in_system: bool, build_blob := false) -> Dictionary:
	var kind: String = item.kind
	var st: String = item.state
	var det: String = item.detail
	var spath: String = item.path
	var sub_bits: PackedStringArray = []
	if not det.is_empty():
		sub_bits.append(det)
	if not as_part and not spath.is_empty():
		sub_bits.append(spath)
	elif not as_part and spath.is_empty():
		sub_bits.append("без рабочей папки")

	var is_cur: bool = item.key == _current_key
	var used_room := str(_used.get(item.key, ""))
	var blob := ""
	if build_blob:
		blob = _item_search_blob(item)
		if is_cur:
			blob += " подключено сейчас"
		if not used_room.is_empty():
			blob += " " + _fold_fast(used_room)

	return {
		"id": item.key,
		"type": "part" if as_part else "loose",
		"kind": kind,
		"kind_short": KIND_SHORT.get(kind, kind),
		"key": item.key,
		"display_name": item.display_name,
		"full_name": item.ref,
		"full_path": spath,
		"subtitle": " · ".join(sub_bits),
		"state": st,
		"state_label": "Несколько" if bool(item.ambiguous) else Kit.STATES.get(st, "Нет данных"),
		"state_tone": AMBER if bool(item.ambiguous) else Kit.STATE_TONE.get(st, SOFT),
		"detail": det,
		"user": item.user,
		"app_name": app_name,
		"ambiguous": bool(item.ambiguous),
		"ambiguous_note": item.ambiguous_note,
		"is_current": is_cur,
		"used_room": used_room,
		"depth": depth,
		"in_system": in_system,
		"has_children": false,
		"h": H_PART if as_part else H_ROW,
		"focusable": true,
		"selectable": true,
		"source": {"kind": kind, "name": item.ref, "path": spath},
		"search_blob": blob,
	}


func _make_folder_row(fpath: String, note: String, depth: int, as_part: bool, in_system: bool, build_blob := false) -> Dictionary:
	var key := "folder:%s:" % fpath
	var fd: Dictionary = _folders_by_path.get(fpath, {})
	var fstat := str(fd.get("status", ""))
	var used_val: Variant = fd.get("used", null)
	var state_label := "Не измерялась"
	var state_tone := SOFT
	var detail_bits: PackedStringArray = []
	if fstat == "denied":
		state_label = "Доступ закрыт"
		state_tone = Kit.DENIED
		detail_bits.append("Нет прав на чтение папки")
	elif fstat == "absent":
		state_label = "Не найдена"
		state_tone = AMBER
		detail_bits.append("Папки нет на сервере")
	elif fstat == "unavailable":
		state_label = "Недоступна"
		state_tone = AMBER
		detail_bits.append("Не удалось прочитать папку")
	elif fstat == "ok":
		if used_val != null:
			var prefix := "не меньше " if bool(fd.get("partial", false)) else ""
			state_label = prefix + Kit.fmt_bytes(used_val)
			state_tone = GO
		else:
			state_label = "Доступна"
			state_tone = GO
		if fd.get("disk_free", null) != null:
			var mnt := str(fd.get("disk_mount", ""))
			detail_bits.append("свободно %s%s" % [Kit.fmt_bytes(fd.disk_free), (" на " + mnt) if not mnt.is_empty() else ""])

	var sub_bits: PackedStringArray = []
	if not note.is_empty():
		sub_bits.append(note)
	if not detail_bits.is_empty():
		sub_bits.append(" · ".join(detail_bits))

	var is_cur := key == _current_key
	var used_room := str(_used.get(key, ""))
	var blob := ""
	if build_blob:
		blob = _fold_fast("%s папка %s %s %s" % [fpath, note, state_label, used_room])
		if is_cur:
			blob += " подключено сейчас"

	return {
		"id": key,
		"type": "part" if as_part else "folder",
		"kind": "folder",
		"kind_short": "Папка",
		"key": key,
		"display_name": fpath,
		"full_name": fpath,
		"full_path": fpath,
		"subtitle": " · ".join(sub_bits) if not sub_bits.is_empty() else "Папка на сервере",
		"state": "completed" if fstat == "ok" else "unknown",
		"state_label": state_label,
		"state_tone": state_tone,
		"folder_status": fstat,
		"folder_info": fd,
		"detail": " · ".join(detail_bits),
		"user": "",
		"app_name": "",
		"ambiguous": false,
		"ambiguous_note": "",
		"is_current": is_cur,
		"used_room": used_room,
		"depth": depth,
		"in_system": in_system,
		"has_children": false,
		"h": H_PART if as_part else H_ROW,
		"focusable": true,
		"selectable": true,
		"source": {"kind": "folder", "name": fpath, "path": fpath},
		"search_blob": blob,
	}


func _make_empty_state_row(searching: bool, folder_only: bool) -> Dictionary:
	var failed_lines := _failed_section_lines(true)
	if searching:
		var notes: Array[String] = ["По запросу «%s» ничего не найдено (искали и среди системных)." % Kit.clean(_search.text)]
		if not failed_lines.is_empty():
			notes.append("Часть разделов сервера не прочитана: " + "; ".join(failed_lines) + ".")
		return {
			"id": "empty:search",
			"type": "empty",
			"title": "Ничего не найдено",
			"notes": notes,
			"icon_mode": "fresh",
			"icon_code": "unknown",
			"tone": SOFT,
			"h": H_EMPTY,
			"focusable": false,
			"selectable": false,
		}

	if not failed_lines.is_empty():
		var any_denied := false
		for sec: String in _relevant_sections(folder_only):
			if str(_sections.get(sec, {}).get("status", "")) == "denied":
				any_denied = true
				break
		var notes: Array[String] = []
		for ln: String in failed_lines:
			notes.append("• " + ln)
		if folder_only:
			notes.append("Можно ввести полный путь к папке вручную ниже.")
		return {
			"id": "empty:failed",
			"type": "empty",
			"title": "Источники не получены из-за отказа разделов" if not any_denied else "Доступ к разделам ограничен",
			"notes": notes,
			"icon_mode": "fresh" if any_denied else "warn",
			"icon_code": "denied" if any_denied else "warn",
			"tone": Kit.DENIED if any_denied else AMBER,
			"h": maxf(H_EMPTY, 84.0 + float(notes.size()) * 22.0),
			"focusable": false,
			"selectable": false,
		}

	return {
		"id": "empty:none",
		"type": "empty",
		"title": "Подходящих источников нет",
		"notes": [
			"Сервер ответил, но подходящих для этого предмета записей сейчас нет.",
			"Можно ввести полный путь к папке вручную ниже." if _binds_set.has("folder") else "Проверьте, запущены ли нужные службы и контейнеры на сервере.",
		],
		"icon_mode": "fresh",
		"icon_code": "unknown",
		"tone": SOFT,
		"h": H_EMPTY,
		"focusable": false,
		"selectable": false,
	}


## --- Разделы (docker, units, processes) и свежесть ---

func _relevant_sections(include_all_for_folder := false) -> Array[String]:
	var out: Array[String] = []
	var folder_only := _binds_set.has("folder") and _binds.size() == 1
	if _binds_set.has("app") or _binds_set.has("compose") or _binds_set.has("container") or (include_all_for_folder and folder_only):
		out.append("docker")
	if _binds_set.has("app") or _binds_set.has("unit") or (include_all_for_folder and folder_only):
		out.append("units")
	if _binds_set.has("app") or _binds_set.has("process") or (include_all_for_folder and folder_only):
		out.append("processes")
	return out


func _failed_section_lines(include_all_for_folder := false) -> PackedStringArray:
	var out: PackedStringArray = []
	if not _catalog_loaded:
		return out
	for sec: String in _relevant_sections(include_all_for_folder):
		var sd: Dictionary = _sections.get(sec, {})
		var st := str(sd.get("status", "ok"))
		if st != "ok":
			out.append(_section_message(sec, st, false))
	return out


static func _section_message(sec: String, status: String, cut: bool) -> String:
	var name := "Docker" if sec == "docker" else ("Службы systemd" if sec == "units" else "Процессы")
	match status:
		"denied":
			return "%s: нет прав на чтение" % name
		"absent":
			if sec == "docker":
				return "Docker: не установлен"
			if sec == "units":
				return "Службы systemd: не найдены"
			return "Процессы: недоступны"
		"unavailable":
			return "%s: не удалось прочитать" % name
		"ok":
			if cut:
				return "%s: список неполный (часть скрыта пределом)" % name
	return ""


func _refresh_notices() -> void:
	if not _catalog_loaded:
		if _last_notice_sig != "loading":
			_last_notice_sig = "loading"
			for child in _notices_box.get_children():
				_notices_box.remove_child(child)
				child.free()
			_notices_box.visible = false
		return

	var folder_only := _binds_set.has("folder") and _binds.size() == 1
	var secs := _relevant_sections(folder_only)
	var items: Array[Dictionary] = []
	var sig_parts: PackedStringArray = []
	for sec: String in secs:
		var sd: Dictionary = _sections.get(sec, {})
		var st := str(sd.get("status", "ok"))
		var cut := bool(sd.get("cut", false))
		if st == "ok" and not cut:
			continue
		if folder_only and st == "absent" and (not _user_apps.is_empty() or not _user_folders.is_empty() or not _project_path.is_empty()):
			continue
		var msg := _section_message(sec, st, cut)
		if msg.is_empty():
			continue
		sig_parts.append("%s:%s:%s" % [sec, st, str(cut)])
		items.append({"status": st, "msg": msg})

	var sig := "|".join(sig_parts)
	if sig == _last_notice_sig:
		return
	_last_notice_sig = sig

	for child in _notices_box.get_children():
		_notices_box.remove_child(child)
		child.free()

	for it: Dictionary in items:
		var st: String = it.status
		var msg: String = it.msg
		var tone := Kit.DENIED if st == "denied" else (AMBER if st != "ok" else SOFT)
		var bg := Color(0.085, 0.105, 0.132) if st == "denied" else (WARN_BG if st != "ok" else Color(0.075, 0.095, 0.120))
		var chip := PanelContainer.new()
		chip.add_theme_stylebox_override("panel", _pill_style(bg, tone))
		var r := row(chip, 6)
		r.alignment = BoxContainer.ALIGNMENT_CENTER
		var ic := MiniBadge.new()
		ic.custom_minimum_size = Vector2(15, 15)
		if st == "denied":
			ic.mode = "fresh"
			ic.code = "denied"
		else:
			ic.mode = "warn"
			ic.code = "warn"
		ic.tone = tone
		r.add_child(ic)
		r.add_child(_text(msg, 12, INK if st != "ok" else SOFT))
		_notices_box.add_child(chip)

	_notices_box.visible = not items.is_empty()


func _refresh_freshness() -> void:
	if not _catalog_loaded:
		_fresh_icon.code = "waiting"
		_fresh_icon.tone = GO
		_fresh_icon.queue_redraw()
		_fresh_label.text = "Читаем сервер…"
		_fresh_label.add_theme_color_override("font_color", GO)
		_fresh_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.06, 0.12, 0.16), GO))
		return
	var stamp := ""
	var cat_raw: Variant = _room.get("catalog", null)
	if cat_raw is Dictionary:
		stamp = Kit.fmt_time((cat_raw as Dictionary).get("measured_at", null), true)
	if not _fresh:
		_fresh_icon.code = "stale"
		_fresh_icon.tone = AMBER
		_fresh_icon.queue_redraw()
		_fresh_label.text = "Данные устарели" + (" · " + stamp if not stamp.is_empty() else "")
		_fresh_label.add_theme_color_override("font_color", AMBER)
		_fresh_pill.add_theme_stylebox_override("panel", _pill_style(WARN_BG, AMBER))
	else:
		_fresh_icon.code = "fresh"
		_fresh_icon.tone = GO
		_fresh_icon.queue_redraw()
		_fresh_label.text = "Актуально" + (" · " + stamp if not stamp.is_empty() else "")
		_fresh_label.add_theme_color_override("font_color", SOFT)
		_fresh_pill.add_theme_stylebox_override("panel", _pill_style(Color(0.065, 0.082, 0.105), CARD_BORDER))


func _update_count_summary(user_n: int, sys_total: int, sys_matched: int, searching: bool) -> void:
	if not _catalog_loaded:
		_count_label.text = "Загрузка каталога…"
		return
	if searching:
		_count_label.text = "Найдено: %d" % (user_n + sys_matched)
	elif user_n == 0 and sys_total == 0:
		var folder_only := _binds_set.has("folder") and _binds.size() == 1
		if not _failed_section_lines(folder_only).is_empty():
			_count_label.text = "Разделы не прочитаны"
		else:
			_count_label.text = "Нет подходящих"
	elif sys_total > 0:
		_count_label.text = "%d основных · %d системных" % [user_n, sys_total]
	else:
		_count_label.text = _plural(user_n, "источник", "источника", "источников")


## --- Выбор, инспектор и прокрутка ---

func _select_initial() -> void:
	_selected_idx = -1
	_selected_id = ""
	_selected_was_selectable = false

	# Сначала пробуем выделить текущий подключённый источник, если он есть в списке.
	if not _current_key.is_empty():
		for i in _display_rows.size():
			var r := _display_rows[i]
			if bool(r.get("selectable", false)) and str(r.get("key", "")) == _current_key:
				_set_selection(i, false)
				return

	# Иначе первую выбираемую строку.
	for i in _display_rows.size():
		if bool(_display_rows[i].get("selectable", false)):
			_set_selection(i, false)
			return

	# Иначе первую фокусируемую (например, заголовок системной группы, если пользовательских нет).
	for i in _display_rows.size():
		if bool(_display_rows[i].get("focusable", false)):
			_set_selection(i, false)
			return

	_list_view.selected_idx = -1
	_list_view.queue_redraw()


func _set_selection(idx: int, reveal := true) -> void:
	if idx < 0 or idx >= _display_rows.size() or not bool(_display_rows[idx].get("focusable", false)):
		_selected_idx = -1
		_selected_id = ""
		_selected_was_selectable = false
		_list_view.selected_idx = -1
		_list_view.queue_redraw()
		_refresh_inspector()
		return
	_selected_idx = idx
	_selected_id = str(_display_rows[idx].id)
	_selected_was_selectable = bool(_display_rows[idx].get("selectable", false))
	_anchor_idx = idx
	_vanished_notice = ""
	_list_view.selected_idx = idx
	if reveal:
		_list_view.reveal(idx)
	_list_view.queue_redraw()
	_refresh_inspector()


func _refresh_inspector() -> void:
	if _selected_idx < 0 or _selected_idx >= _display_rows.size():
		_insp_kind_badge.visible = false
		_insp_state_pill.visible = false
		_insp_tags_row.visible = false
		_insp_full_box.visible = false
		_insp_meta_card.visible = false
		_pick_btn.disabled = true
		_pick_btn.text = "Подключить   Enter"
		if not _vanished_notice.is_empty():
			_insp_title.text = "Источник пропал"
			_insp_warn_box.visible = true
			_insp_warn_label.text = _vanished_notice
			_insp_hint_label.text = "Список обновился, положение прокрутки сохранено. Выберите другой источник."
		elif not _catalog_loaded:
			_insp_title.text = "Читаем сервер"
			_insp_warn_box.visible = false
			_insp_hint_label.text = "Дождитесь ответа сервера или укажите свой путь к папке." if _binds_set.has("folder") else "Список приложений и служб появится сразу после ответа сервера."
		elif not _failed_section_lines(_binds_set.has("folder") and _binds.size() == 1).is_empty() and _search.text.strip_edges().is_empty():
			_insp_title.text = "Источники не получены"
			_insp_warn_box.visible = false
			_insp_hint_label.text = "Один или несколько разделов каталога вернули отказ. Проверьте права доступа или состояние служб на сервере."
		else:
			_insp_title.text = "Источник не выбран"
			_insp_warn_box.visible = false
			_insp_hint_label.text = "Выберите строку в списке слева или введите свой путь к папке." if _binds_set.has("folder") else "Выберите подходящий источник в списке слева."
		return

	var r := _display_rows[_selected_idx]
	var rtype: String = r.type

	if rtype == "group_toggle":
		_insp_kind_badge.visible = true
		_insp_kind_badge.text = "Группа"
		_insp_state_pill.visible = false
		_insp_tags_row.visible = false
		_insp_warn_box.visible = false
		_insp_full_box.visible = false
		_insp_meta_card.visible = false
		_insp_title.text = str(r.title)
		var exp_now: bool = r.get("expanded", false)
		_insp_hint_label.text = "Здесь собраны системные службы, источники без рабочей папки и системные каталоги. Поиск находит их даже в свёрнутом виде."
		_pick_btn.disabled = false
		_pick_btn.text = "Свернуть   Enter" if exp_now else "Раскрыть   Enter"
		return

	var kind: String = r.get("kind", "")
	var selectable: bool = r.get("selectable", false)
	_insp_kind_badge.visible = true
	_insp_kind_badge.text = KIND_LABELS.get(kind, kind)

	_insp_state_pill.visible = true
	var st: String = r.get("state", "unknown")
	var st_tone: Color = r.get("state_tone", SOFT)
	if bool(r.get("ambiguous", false)):
		_insp_state_icon.mode = "warn"
		_insp_state_icon.code = "warn"
	elif kind == "folder":
		var fstat := str(r.get("folder_status", ""))
		if fstat == "denied":
			_insp_state_icon.mode = "fresh"
			_insp_state_icon.code = "denied"
		elif fstat == "absent" or fstat == "unavailable":
			_insp_state_icon.mode = "warn"
			_insp_state_icon.code = "warn"
		else:
			_insp_state_icon.mode = "state"
			_insp_state_icon.code = "completed" if fstat == "ok" else "unknown"
	else:
		_insp_state_icon.mode = "state"
		_insp_state_icon.code = st
	_insp_state_icon.tone = st_tone
	_insp_state_icon.queue_redraw()
	_insp_state_label.text = str(r.get("state_label", ""))
	_insp_state_label.add_theme_color_override("font_color", st_tone)

	_insp_title.text = str(r.get("display_name", ""))

	var is_cur: bool = r.get("is_current", false)
	var used_room: String = r.get("used_room", "")
	_insp_cur_badge.visible = is_cur
	_insp_used_badge.visible = not used_room.is_empty()
	_insp_used_badge.text = "Уже стоит в комнате: " + used_room
	_insp_tags_row.visible = is_cur or not used_room.is_empty()

	if bool(r.get("ambiguous", false)):
		_insp_warn_box.visible = true
		_insp_warn_label.text = str(r.get("ambiguous_note", ""))
	else:
		_insp_warn_box.visible = false

	# Полный путь и полное имя всегда доступны для чтения целиком.
	var fpath := str(r.get("full_path", ""))
	var fname := str(r.get("full_name", ""))
	if not fpath.is_empty():
		_insp_full_box.visible = true
		_insp_full_caption.text = "Полный путь" if fname == fpath else "Полный путь и идентификатор"
		_insp_full_label.text = fpath if (fname.is_empty() or fname == fpath) else "%s\n%s" % [fpath, fname]
	elif not fname.is_empty():
		_insp_full_box.visible = true
		_insp_full_caption.text = "Полное имя"
		_insp_full_label.text = fname
	else:
		_insp_full_box.visible = false

	_insp_meta_card.visible = true
	_insp_kind_val.text = KIND_LABELS.get(kind, kind)

	var usr := str(r.get("user", ""))
	_insp_user_row_k.visible = not usr.is_empty()
	_insp_user_val.visible = not usr.is_empty()
	_insp_user_val.text = usr

	var app_n := str(r.get("app_name", ""))
	var show_app := not app_n.is_empty() and kind != "app"
	_insp_app_row_k.visible = show_app
	_insp_app_val.visible = show_app
	_insp_app_val.text = app_n

	var det := str(r.get("detail", ""))
	_insp_detail_row_k.visible = not det.is_empty()
	_insp_detail_val.visible = not det.is_empty()
	_insp_detail_val.text = det

	if not selectable:
		_insp_hint_label.text = "Этот предмет не подключается к приложению целиком — выберите одну из его частей ниже."
		_pick_btn.disabled = false
		_pick_btn.text = "Свернуть части" if bool(r.get("expanded", true)) else "Показать части"
	elif kind == "folder":
		_insp_hint_label.text = "Предмет будет показывать размер этой папки и свободное место на её разделе."
		_pick_btn.disabled = false
		_pick_btn.text = "Подключить   Enter"
	elif kind == "process":
		_insp_hint_label.text = "Процесс ищется по имени программы, пользователю и рабочей папке (без привязки к PID)."
		_pick_btn.disabled = false
		_pick_btn.text = "Подключить   Enter"
	else:
		_insp_hint_label.text = "Подключение не запускает и не останавливает ничего на сервере — только наблюдение."
		_pick_btn.disabled = false
		_pick_btn.text = "Подключить   Enter"


func _sync_scrollbar() -> void:
	if _list_view == null or _vscroll == null:
		return
	_list_view.clamp_scroll()
	var total := maxf(_list_view.total_h, 1.0)
	var page := maxf(_list_view.size.y, 1.0)
	_suppress_scroll = true
	_vscroll.min_value = 0.0
	_vscroll.max_value = total
	_vscroll.page = minf(page, total)
	_vscroll.value = _list_view.scroll_y
	_vscroll.visible = total > page + 1.0
	_suppress_scroll = false


func _on_scrollbar_changed(val: float) -> void:
	if _suppress_scroll:
		return
	_list_view.scroll_y = clampf(val, 0.0, _list_view.max_scroll())
	_list_view.queue_redraw()


func _on_list_scrolled(new_y: float) -> void:
	_suppress_scroll = true
	_vscroll.value = new_y
	_suppress_scroll = false


## --- Интерактив: поиск, группы, свой путь, выбор ---

func _on_search_changed(_text: String) -> void:
	if _suppress_search:
		return
	var prev_id := _selected_id
	_rebuild_rows(false)
	var kept := -1
	if not prev_id.is_empty():
		for i in _display_rows.size():
			if str(_display_rows[i].id) == prev_id and bool(_display_rows[i].get("selectable", false)):
				kept = i
				break
	if kept >= 0:
		_set_selection(kept, true)
	else:
		_select_initial()
		if _selected_idx >= 0:
			_list_view.reveal(_selected_idx)
		else:
			_list_view.scroll_y = 0.0
	_sync_scrollbar()
	_refresh_inspector()


func _clear_search() -> void:
	_search.text = ""
	_on_search_changed("")
	if get_viewport() != null and get_viewport().gui_get_focus_owner() == _search:
		_search.release_focus()


func _on_custom_path_changed(text: String) -> void:
	if text.is_empty():
		_path_pick_btn.disabled = true
		_path_status.text = "Введите полный путь от «/», без «..» и управляющих символов (до 256 байт)."
		_path_status.add_theme_color_override("font_color", DIM)
		return
	var res := validate_folder_path(text)
	if bool(res.ok):
		_path_pick_btn.disabled = false
		_path_status.text = "Путь корректен (%s) · наличие папки на сервере выяснится после подключения." % str(res.path)
		_path_status.add_theme_color_override("font_color", DONE)
	else:
		_path_pick_btn.disabled = true
		_path_status.text = str(res.error)
		_path_status.add_theme_color_override("font_color", DANGER_RED)


func _pick_custom_path() -> void:
	if _decided or not _binds_set.has("folder"):
		return
	var res := validate_folder_path(_path_edit.text)
	if not bool(res.ok):
		if _path_edit.text.is_empty():
			_path_status.text = "Введите полный путь, например /opt/app"
			_path_status.add_theme_color_override("font_color", DANGER_RED)
		return
	var p: String = res.path
	_emit_picked({"kind": "folder", "name": p, "path": p})


func _on_row_clicked(idx: int, double_click: bool, toggle_only: bool) -> void:
	if idx < 0 or idx >= _display_rows.size():
		return
	if get_viewport() != null:
		var foc := get_viewport().gui_get_focus_owner()
		if foc == _search or foc == _path_edit:
			foc.release_focus()
	var r := _display_rows[idx]
	if r.type == "group_toggle":
		_set_selection(idx, true)
		_toggle_group_row(idx)
		return
	if toggle_only and bool(r.get("has_children", false)):
		_set_selection(idx, true)
		_toggle_app_row(idx)
		return
	_set_selection(idx, true)
	if double_click:
		_activate_selected()


func _toggle_group_row(idx: int) -> void:
	if idx < 0 or idx >= _display_rows.size():
		return
	if not _search.text.strip_edges().is_empty():
		return
	_sys_expanded = not _sys_expanded
	var prev_scroll := _list_view.scroll_y
	_rebuild_rows(false)
	for i in _display_rows.size():
		if str(_display_rows[i].id) == "group:system":
			_set_selection(i, false)
			break
	_list_view.scroll_y = clampf(prev_scroll, 0.0, _list_view.max_scroll())
	_list_view.reveal(_selected_idx)
	_sync_scrollbar()


func _toggle_app_row(idx: int, force_expand := -1) -> void:
	if idx < 0 or idx >= _display_rows.size():
		return
	var r := _display_rows[idx]
	var key := str(r.get("toggle_key", ""))
	if key.is_empty():
		return
	var now_collapsed := _collapsed_apps.has(key)
	var want_expanded := now_collapsed if force_expand < 0 else (force_expand == 1)
	if want_expanded:
		_collapsed_apps.erase(key)
	else:
		_collapsed_apps[key] = true
	var prev_scroll := _list_view.scroll_y
	_rebuild_rows(false)
	for i in _display_rows.size():
		if str(_display_rows[i].id) == key:
			_set_selection(i, false)
			break
	_list_view.scroll_y = clampf(prev_scroll, 0.0, _list_view.max_scroll())
	_sync_scrollbar()


func _activate_selected() -> void:
	if _decided or _selected_idx < 0 or _selected_idx >= _display_rows.size():
		return
	var r := _display_rows[_selected_idx]
	if r.type == "group_toggle":
		_toggle_group_row(_selected_idx)
		return
	if not bool(r.get("selectable", false)):
		if bool(r.get("has_children", false)):
			_toggle_app_row(_selected_idx)
		return
	_emit_picked((r.source as Dictionary).duplicate())


func _emit_picked(source: Dictionary) -> void:
	if _decided:
		return
	_decided = true
	open(false)
	picked.emit(source)


func _back() -> void:
	var should_refuse := visible and not _decided
	_decided = true
	open(false)
	if should_refuse:
		refused.emit()


func _leaving() -> void:
	_blocked_open_keys.clear()


func _move_selection(delta: int) -> void:
	if _display_rows.is_empty():
		return
	var focusable_indices: Array[int] = []
	for i in _display_rows.size():
		if bool(_display_rows[i].get("focusable", false)):
			focusable_indices.append(i)
	if focusable_indices.is_empty():
		return
	if _selected_idx < 0:
		# Возвращаемся к ближайшему к _anchor_idx элементу.
		var best := focusable_indices[0]
		for fi: int in focusable_indices:
			if fi >= _anchor_idx:
				best = fi
				break
			best = fi
		_set_selection(best, true)
		return
	var pos := focusable_indices.find(_selected_idx)
	if pos < 0:
		_set_selection(focusable_indices[0], true)
		return
	var nxt := clampi(pos + delta, 0, focusable_indices.size() - 1)
	if nxt != pos:
		_set_selection(focusable_indices[nxt], true)


func _jump_parent_or_collapse() -> void:
	if _selected_idx < 0 or _selected_idx >= _display_rows.size():
		return
	var r := _display_rows[_selected_idx]
	if r.type == "group_toggle":
		if bool(r.get("expanded", false)):
			_toggle_group_row(_selected_idx)
		return
	if r.type == "app" and bool(r.get("has_children", false)) and bool(r.get("expanded", true)):
		_toggle_app_row(_selected_idx, 0)
		return
	var parent_id := str(r.get("parent_row_id", ""))
	if not parent_id.is_empty():
		for i in _display_rows.size():
			if str(_display_rows[i].id) == parent_id and bool(_display_rows[i].get("focusable", false)):
				_set_selection(i, true)
				return
	if bool(r.get("in_system", false)):
		for i in _display_rows.size():
			if str(_display_rows[i].id) == "group:system":
				_set_selection(i, true)
				return


func _expand_or_enter_group() -> void:
	if _selected_idx < 0 or _selected_idx >= _display_rows.size():
		return
	var r := _display_rows[_selected_idx]
	if r.type == "group_toggle":
		if not bool(r.get("expanded", false)):
			_toggle_group_row(_selected_idx)
		else:
			_move_selection(1)
		return
	if r.type == "app" and bool(r.get("has_children", false)):
		if not bool(r.get("expanded", true)):
			_toggle_app_row(_selected_idx, 1)
		else:
			_move_selection(1)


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


func _input(event: InputEvent) -> void:
	if not visible or not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.is_action("cycle_graphics"):
		return

	var is_e_key := key.physical_keycode == KEY_E or key.keycode == KEY_E or key.is_action("interact")
	var is_enter := key.keycode == KEY_ENTER or key.physical_keycode == KEY_ENTER or key.keycode == KEY_KP_ENTER or key.physical_keycode == KEY_KP_ENTER
	if not key.pressed:
		if is_e_key:
			_blocked_open_keys.erase(KEY_E)
		if is_enter:
			_blocked_open_keys.erase(KEY_ENTER)
			_blocked_open_keys.erase(KEY_KP_ENTER)
		if key.keycode == KEY_SPACE or key.physical_keycode == KEY_SPACE:
			_blocked_open_keys.erase(KEY_SPACE)
		return

	# E, которой открыли окно, ничего не выбирает и не печатается в поиск до отпускания.
	if is_e_key and (_blocked_open_keys.has(KEY_E) or (key.echo and _blocked_open_keys.has(KEY_E))):
		get_viewport().set_input_as_handled()
		return

	if key.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()
		return

	var foc := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	var in_search := foc == _search
	var in_path := foc == _path_edit

	# Ctrl+F фокусирует поиск.
	if key.ctrl_pressed and (key.physical_keycode == KEY_F or key.keycode == KEY_F):
		get_viewport().set_input_as_handled()
		_search.grab_focus()
		_search.select_all()
		return

	# Tab переключает между списком, поиском и полем своего пути (если оно видно).
	if key.keycode == KEY_TAB or key.physical_keycode == KEY_TAB:
		get_viewport().set_input_as_handled()
		if not key.echo:
			if in_search:
				if _custom_path_card.visible:
					_path_edit.grab_focus()
				else:
					_search.release_focus()
			elif in_path:
				_path_edit.release_focus()
			else:
				if _custom_path_card.visible:
					_path_edit.grab_focus()
				else:
					_search.grab_focus()
		return

	if in_path:
		if is_enter:
			get_viewport().set_input_as_handled()
			if not key.echo:
				_pick_custom_path()
		return

	# Enter подтверждает выбор (или раскрывает группу).
	if is_enter:
		get_viewport().set_input_as_handled()
		if not key.echo and not _blocked_open_keys.has(KEY_ENTER) and not _blocked_open_keys.has(KEY_KP_ENTER):
			_activate_selected()
		return

	# Стрелки вверх/вниз и PageUp/PageDown работают всегда, даже если фокус в строке поиска.
	if key.is_action_pressed("ui_up", true):
		get_viewport().set_input_as_handled()
		_move_selection(-1)
		return
	if key.is_action_pressed("ui_down", true):
		get_viewport().set_input_as_handled()
		_move_selection(1)
		return
	if key.keycode == KEY_PAGEUP:
		get_viewport().set_input_as_handled()
		_move_selection(-7)
		return
	if key.keycode == KEY_PAGEDOWN:
		get_viewport().set_input_as_handled()
		_move_selection(7)
		return

	var search_has_text := not _search.text.is_empty()

	# Раскрытие / сворачивание групп клавишами ←, → и Пробел (работают и при пустой строке поиска).
	if not in_search or not search_has_text:
		if key.is_action_pressed("ui_right", true):
			get_viewport().set_input_as_handled()
			_expand_or_enter_group()
			return
		if key.is_action_pressed("ui_left", true):
			get_viewport().set_input_as_handled()
			_jump_parent_or_collapse()
			return
		if key.keycode == KEY_SPACE or key.physical_keycode == KEY_SPACE:
			get_viewport().set_input_as_handled()
			if not key.echo and not _blocked_open_keys.has(KEY_SPACE) and _selected_idx >= 0 and _selected_idx < _display_rows.size():
				var r := _display_rows[_selected_idx]
				if r.type == "group_toggle":
					_toggle_group_row(_selected_idx)
				elif r.type == "app" and bool(r.get("has_children", false)):
					_toggle_app_row(_selected_idx)
			return

	if in_search:
		# Остальной ввод и редактирование принадлежат LineEdit поиска.
		return

	if key.keycode == KEY_HOME:
		get_viewport().set_input_as_handled()
		_move_selection(-10000)
		return
	if key.keycode == KEY_END:
		get_viewport().set_input_as_handled()
		_move_selection(10000)
		return

	if key.keycode == KEY_BACKSPACE and not _search.text.is_empty():
		get_viewport().set_input_as_handled()
		_search.text = _search.text.left(_search.text.length() - 1)
		_search.caret_column = _search.text.length()
		_on_search_changed(_search.text)
		return

	# Любые печатные буквы и цифры сразу начинают поиск (включая по свёрнутой системной группе).
	if not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed and key.unicode >= 32:
		var ch := char(key.unicode)
		if ch != " " or not _search.text.is_empty():
			get_viewport().set_input_as_handled()
			_search.grab_focus()
			_search.text += ch
			_search.caret_column = _search.text.length()
			_on_search_changed(_search.text)
			return


func _fit() -> void:
	var win := get_viewport_rect().size
	if win.x <= 0.0 or win.y <= 0.0:
		win = Vector2(1600.0, 900.0)
	var wide := clampf(win.x - 64.0, 960.0, 1560.0)
	if win.x <= 1680.0:
		wide = minf(wide, 1360.0)
	var tall := clampf(win.y - 52.0, 580.0, 920.0)
	panel.custom_minimum_size = Vector2(wide, tall)
	column.custom_minimum_size = Vector2(wide - 44.0, tall - 44.0)
	_search.custom_minimum_size = Vector2(clampf(wide * 0.27, 250.0, 390.0), 36.0)
	_sync_scrollbar.call_deferred()


## --- Утилиты ---

static func _source_key(source: Dictionary) -> String:
	if source.is_empty():
		return ""
	var kind := Kit.clean(source.get("kind", "")).to_lower()
	if kind.is_empty():
		return ""
	var path := _normalize_path(Kit.clean(source.get("path", "")))
	var sname := Kit.clean(source.get("name", ""))
	if kind == "folder":
		var fp := path if not path.is_empty() else _normalize_path(sname)
		return "folder:%s:" % fp if not fp.is_empty() else ""
	return "%s:%s:%s" % [kind, path, sname]


static func _normalize_path(raw: String) -> String:
	if raw.is_empty():
		return ""
	var p := raw
	while p.length() > 1 and p.ends_with("/"):
		p = p.left(p.length() - 1)
	return p


static func _worst_state(states: Array[String]) -> String:
	for st: String in STATE_PRIORITY:
		if st in states:
			return st
	return "unknown"


static func _fold(text: String) -> String:
	return text.to_lower().replace("ё", "е")


static func _search_tokens(raw: String) -> PackedStringArray:
	var folded := _fold(Kit.clean(raw))
	var out: PackedStringArray = []
	for part: String in folded.split(" ", false):
		if not part.is_empty():
			out.append(part)
	return out


static func _matches_tokens(blob: String, tokens: PackedStringArray) -> bool:
	for tok: String in tokens:
		if not blob.contains(tok):
			return false
	return true


static func _plural(n: int, one: String, few: String, many: String) -> String:
	var m100 := n % 100
	var m10 := n % 10
	if m100 >= 11 and m100 <= 14:
		return "%d %s" % [n, many]
	if m10 == 1:
		return "%d %s" % [n, one]
	if m10 >= 2 and m10 <= 4:
		return "%d %s" % [n, few]
	return "%d %s" % [n, many]


static func _meta_row(grid: GridContainer, label_text: String) -> Array:
	var k := _text(label_text, 13, SOFT)
	k.custom_minimum_size.x = 104
	grid.add_child(k)
	var v := line(grid, 13, INK, "")
	v.size_flags_horizontal = SIZE_EXPAND_FILL
	return [k, v]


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
