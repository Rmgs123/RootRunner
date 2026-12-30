extends "res://scripts/sheet.gd"
## Окно предела папки: задаёт желаемый размер папки для предупреждения в комнате.
## Число и единица (МиБ, ГиБ, ТиБ), ползунок, готовые варианты (+25 %, +50 %, ×2, «Без предела»),
## живой вид заполнения с отметкой предела и неблокирующие предупреждения.
## Ничего не отправляет на сервер: получает словарь folder и текущее значение, наружу отдаёт только saved.

signal saved(limit: Variant)

const Kit := preload("res://scripts/widgets/kit.gd")

const MIN_BYTES: int = 1
const MAX_BYTES: int = 9007199254740991 # 2^53 - 1
const KIB: int = 1024
const MIB: int = 1048576
const GIB: int = 1073741824
const TIB: int = 1099511627776

const UI_UNITS := ["МиБ", "ГиБ", "ТиБ"]
const UNIT_MULT := {
	"Б": 1,
	"КиБ": KIB,
	"МиБ": MIB,
	"ГиБ": GIB,
	"ТиБ": TIB,
}

const UNIT_ALIASES := {
	"б": "Б", "b": "Б", "байт": "Б", "байта": "Б", "байтов": "Б", "byte": "Б", "bytes": "Б",
	"киб": "КиБ", "кб": "КиБ", "к": "КиБ", "kib": "КиБ", "kb": "КиБ", "k": "КиБ",
	"миб": "МиБ", "мб": "МиБ", "м": "МиБ", "mib": "МиБ", "mb": "МиБ", "m": "МиБ",
	"гиб": "ГиБ", "гб": "ГиБ", "г": "ГиБ", "gib": "ГиБ", "gb": "ГиБ", "g": "ГиБ",
	"тиб": "ТиБ", "тб": "ТиБ", "т": "ТиБ", "tib": "ТиБ", "tb": "ТиБ", "t": "ТиБ",
}

const CARD_BG := Color(0.062, 0.078, 0.100)
const CARD_BORDER := Color(0.168, 0.216, 0.270)
const INSPECTOR_BG := Color(0.048, 0.062, 0.082)
const CHIP_BG := Color(0.082, 0.102, 0.128)
const CHIP_ACTIVE_BG := Color(0.160, 0.215, 0.275)
const WARN_BG := Color(0.165, 0.115, 0.055)
const ERR_BG := Color(0.175, 0.070, 0.070)
const INFO_BG := Color(0.055, 0.100, 0.135)
const DANGER_RED := Color(0.98, 0.36, 0.30)


## Живой графический вид: сколько занято сейчас, где встанет отметка предела и граница раздела.
class LimitPreview extends Control:
	var used_known := false
	var used_bytes := 0.0
	var partial := false
	var folder_status := ""
	var disk_known := false
	var disk_mount := ""
	var disk_total := 0.0
	var disk_free := 0.0

	var has_limit := false
	var limit_valid := true
	var limit_bytes := 0.0

	func _init() -> void:
		custom_minimum_size = Vector2(420, 162)
		mouse_filter = MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		var c := Kit.ctx(self, r)
		var font := ThemeDB.fallback_font
		var w := size.x
		var pad := 16.0
		var ix := pad
		var iw := maxf(w - pad * 2.0, 100.0)

		# Рамка карточки предпросмотра.
		var below_used := has_limit and limit_valid and used_known and limit_bytes < used_bytes
		var over_disk := has_limit and limit_valid and disk_known and disk_total > 0.0 and limit_bytes > disk_total
		var near_limit := has_limit and limit_valid and used_known and not below_used and limit_bytes > 0.0 and (used_bytes / limit_bytes) >= 0.80
		var accent := DANGER_RED if (not limit_valid or below_used) else (AMBER if (over_disk or near_limit) else GO)

		draw_rect(r, CARD_BG, true)
		draw_rect(r, accent.darkened(0.28) if (below_used or over_disk or not limit_valid) else CARD_BORDER, false, 1.5)
		draw_rect(Rect2(0.0, 0.0, 4.0, size.y), accent, true)

		# Верхняя строка: «Занято сейчас» слева, «Отметка предела» справа.
		var top_y := 12.0
		draw_string(font, Vector2(ix, top_y + 12.0), "ЗАНЯТО СЕЙЧАС", HORIZONTAL_ALIGNMENT_LEFT, iw * 0.48, 12, SOFT)
		var right_cap := "ОТМЕТКА ПРЕДЕЛА"
		var rcw := font.get_string_size(right_cap, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		draw_string(font, Vector2(ix + iw - rcw, top_y + 12.0), right_cap, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, SOFT)

		var used_str := "Неизвестно"
		if used_known:
			used_str = ("не меньше " if partial else "") + Kit.fmt_bytes(used_bytes)
		draw_string(font, Vector2(ix, top_y + 39.0), used_str, HORIZONTAL_ALIGNMENT_LEFT, iw * 0.52, 22, INK if used_known else DIM)

		var lim_str := "Без предела"
		var lim_col := SOFT
		if not limit_valid:
			lim_str = "Некорректно"
			lim_col = DANGER_RED
		elif has_limit:
			lim_str = Kit.fmt_bytes(limit_bytes)
			lim_col = DANGER_RED if below_used else (AMBER if (over_disk or near_limit) else GO)
		var lsw := font.get_string_size(lim_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x
		draw_string(font, Vector2(ix + iw - lsw, top_y + 39.0), lim_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, lim_col)

		# Горизонтальная шкала заполнения и отметки.
		var bar_y := top_y + 58.0
		var bar_h := 24.0
		var bar := Rect2(ix, bar_y, iw, bar_h)
		draw_rect(bar, Kit.TRACK, true)
		draw_rect(bar, Color(0.20, 0.26, 0.32), false, 1.0)

		var scale_max := _compute_scale(over_disk)
		var show_disk_mark := disk_known and disk_total > 0.0 and disk_total <= scale_max * 1.01 and (over_disk or (has_limit and limit_valid and disk_total <= scale_max))

		# Заполнение папки (или штриховка при неизвестном размере).
		if used_known and used_bytes > 0.0:
			var used_frac := clampf(used_bytes / scale_max, 0.008, 1.0)
			var used_w := bar.size.x * used_frac
			if below_used:
				var lim_w := bar.size.x * clampf(limit_bytes / scale_max, 0.0, used_frac)
				if lim_w > 0.0:
					draw_rect(Rect2(bar.position.x, bar.position.y, lim_w, bar.size.y), GO.darkened(0.10), true)
				draw_rect(Rect2(bar.position.x + lim_w, bar.position.y, maxf(used_w - lim_w, 2.0), bar.size.y), DANGER_RED, true)
			else:
				var fill_c := AMBER if near_limit else GO
				draw_rect(Rect2(bar.position.x, bar.position.y, used_w, bar.size.y), fill_c, true)
			if partial and used_w < bar.size.x - 6.0:
				var ext_w := minf(bar.size.x * 0.08, bar.size.x - used_w)
				var sx := bar.position.x + used_w + 2.0
				while sx < bar.position.x + used_w + ext_w:
					var w2 := minf(5.0, bar.end.x - sx)
					draw_rect(Rect2(sx, bar.position.y, w2, bar.size.y), AMBER * Color(1, 1, 1, 0.45), true)
					sx += 10.0
		elif not used_known:
			# Диагональные штрихи: размер папки неизвестен.
			var sx := bar.position.x + 6.0
			while sx < bar.end.x - 6.0:
				draw_line(Vector2(sx, bar.end.y - 2.0), Vector2(minf(sx + 10.0, bar.end.x - 2.0), bar.position.y + 2.0), Color(0.22, 0.28, 0.35, 0.55), 2.0, true)
				sx += 18.0

		# Вертикальная пунктирная граница раздела диска (если умещается на шкале).
		if show_disk_mark:
			var dx := bar.position.x + bar.size.x * clampf(disk_total / scale_max, 0.04, 0.98)
			var dy := bar.position.y - 4.0
			while dy < bar.end.y + 4.0:
				draw_line(Vector2(dx, dy), Vector2(dx, minf(dy + 5.0, bar.end.y + 4.0)), SOFT, 2.0, true)
				dy += 9.0
			var d_lbl := "Раздел %s" % Kit.fmt_bytes(disk_total)
			var dlw := font.get_string_size(d_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
			var dlx := clampf(dx - dlw * 0.5, ix, ix + iw - dlw)
			draw_string(font, Vector2(dlx, bar.end.y + 17.0), d_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, SOFT)

		# Вертикальная линия отметки предела с треугольником сверху.
		if has_limit and limit_valid:
			var lim_frac := clampf(limit_bytes / scale_max, 0.015, 0.985)
			var mx := bar.position.x + bar.size.x * lim_frac
			var mcol := DANGER_RED if below_used else (AMBER if over_disk else INK)
			draw_line(Vector2(mx, bar.position.y - 6.0), Vector2(mx, bar.end.y + 6.0), mcol, 3.0, true)
			draw_colored_polygon(PackedVector2Array([
				Vector2(mx - 6.0, bar.position.y - 9.0),
				Vector2(mx + 6.0, bar.position.y - 9.0),
				Vector2(mx, bar.position.y - 1.0),
			]), mcol)

		# Нижняя строка: сводка по отношению к пределу + сведения о разделе диска.
		var foot_y := bar.end.y + 43.0
		var status_txt := ""
		var status_col := SOFT
		if not limit_valid:
			status_txt = "Исправьте значение предела"
			status_col = DANGER_RED
		elif not has_limit:
			status_txt = "Предупреждение по пределу отключено"
			status_col = SOFT
		elif not used_known:
			status_txt = "Размер папки пока неизвестен — отметка начнёт работать после замера"
			status_col = SOFT
		elif below_used:
			var pct := (used_bytes / maxf(limit_bytes, 1.0)) * 100.0
			status_txt = "Уже превышен (%s от предела) — сработает сразу" % Kit.fmt_pct(pct)
			status_col = DANGER_RED
		elif over_disk:
			var pct := (used_bytes / maxf(limit_bytes, 1.0)) * 100.0
			status_txt = "Предел больше раздела · занято %s от предела" % Kit.fmt_pct(pct)
			status_col = AMBER
		elif near_limit:
			var pct := (used_bytes / maxf(limit_bytes, 1.0)) * 100.0
			status_txt = "Близко к пределу (%s занято)" % Kit.fmt_pct(pct)
			status_col = AMBER
		else:
			var pct := (used_bytes / maxf(limit_bytes, 1.0)) * 100.0
			var rem := maxf(limit_bytes - used_bytes, 0.0)
			status_txt = "Занято %s от предела · запас %s" % [Kit.fmt_pct(pct), Kit.fmt_bytes(rem)]
			status_col = DONE

		var right_disk := ""
		if disk_known and disk_total > 0.0:
			var mnt := (" «%s»" % disk_mount) if not disk_mount.is_empty() else ""
			right_disk = "Раздел%s: свободно %s из %s" % [mnt, Kit.fmt_bytes(disk_free), Kit.fmt_bytes(disk_total)]
		elif folder_status == "denied":
			right_disk = "Доступ к папке закрыт"
		elif folder_status == "absent":
			right_disk = "Папка не найдена"
		elif folder_status == "unavailable":
			right_disk = "Нет ответа по папке"

		var rdw := font.get_string_size(right_disk, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x if not right_disk.is_empty() else 0.0
		var left_avail := maxf(iw - (rdw + 16.0 if rdw > 0.0 else 0.0), 120.0)
		if below_used or over_disk or near_limit:
			Kit.warn_icon(c, Vector2(ix + 7.0, foot_y - 4.0), 6.5, status_col)
			draw_string(font, Vector2(ix + 19.0, foot_y), Kit.fit_end(font, status_txt, 13, left_avail - 19.0), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, status_col)
		else:
			draw_string(font, Vector2(ix, foot_y), Kit.fit_end(font, status_txt, 13, left_avail), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, status_col)

		if not right_disk.is_empty():
			draw_string(font, Vector2(ix + iw - rdw, foot_y), right_disk, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, DIM)

	func _compute_scale(over_disk: bool) -> float:
		var hi := 1.0
		if used_known and used_bytes > 0.0:
			hi = maxf(hi, used_bytes * 1.18)
		if has_limit and limit_valid and limit_bytes > 0.0:
			hi = maxf(hi, limit_bytes * 1.18)
		if disk_known and disk_total > 0.0:
			if over_disk:
				hi = maxf(hi, maxf(limit_bytes, disk_total) * 1.12)
			elif disk_total <= hi * 4.5 or (not used_known and not has_limit):
				hi = maxf(hi, disk_total * 1.05)
		return maxf(hi, 1.0)


# --- Состояние окна ---

var _folder: Dictionary = {}
var _used_known := false
var _used_bytes := 0.0
var _partial := false
var _disk_known := false
var _disk_mount := ""
var _disk_total := 0.0
var _disk_free := 0.0

var _unit := "ГиБ"
var _explicit_unit := ""
var _no_limit := true
var _valid := true
var _limit_bytes: int = 0
var _error_text := ""
var _slider_min := float(MIB)
var _slider_max := float(TIB)

var _decided := false
var _suppress_input := false
var _suppress_slider := false
var _blocked_open_keys: Dictionary = {}

# --- Узлы интерфейса ---

var _path_label: Label
var _full_path_box: PanelContainer
var _full_path_label: Label
var _preview: LimitPreview

var _value_edit: LineEdit
var _unit_btns: Dictionary = {} # unit_name -> Button
var _slider: HSlider
var _slider_min_lbl: Label
var _slider_max_lbl: Label

var _preset_25: Button
var _preset_50: Button
var _preset_2x: Button
var _preset_none: Button
var _preset_hint: Label

var _warn_box: PanelContainer
var _warn_label: Label
var _error_box: PanelContainer
var _error_label: Label
var _disclaimer_box: PanelContainer

var _save_btn: Button
var _cancel_btn: Button
var _foot: Label


func setup(who: Node) -> void:
	_frame(who)
	column.add_theme_constant_override("separation", 11)

	# 1. Заголовок и путь папки (с полным чтением, если путь длинный).
	var head := row(column, 12)
	head.alignment = BoxContainer.ALIGNMENT_CENTER
	head.add_child(_text("Предел папки", 24, INK))
	_path_label = _text("", 16, GO)
	_path_label.size_flags_horizontal = SIZE_EXPAND_FILL
	_path_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_path_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_path_label.clip_text = true
	head.add_child(_path_label)

	_full_path_box = PanelContainer.new()
	_full_path_box.add_theme_stylebox_override("panel", _card_style(Color(0.040, 0.052, 0.068), CARD_BORDER, 5, 7))
	_full_path_box.visible = false
	var fp_scroll := ScrollContainer.new()
	fp_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	fp_scroll.custom_minimum_size = Vector2(0, 38)
	var fp_inner := VBoxContainer.new()
	fp_inner.size_flags_horizontal = SIZE_EXPAND_FILL
	_full_path_label = line(fp_inner, 13, SOFT, "")
	_full_path_label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	fp_scroll.add_child(fp_inner)
	_full_path_box.add_child(fp_scroll)
	column.add_child(_full_path_box)

	# 2. Живой вид заполнения и положения отметки.
	_preview = LimitPreview.new()
	_preview.size_flags_horizontal = SIZE_EXPAND_FILL
	column.add_child(_preview)

	# 3. Карточка ввода числа, единиц, ползунка и готовых вариантов.
	var ctrl_card := PanelContainer.new()
	ctrl_card.add_theme_stylebox_override("panel", _card_style(INSPECTOR_BG, CARD_BORDER, 7, 14))
	column.add_child(ctrl_card)
	var ctrl_col := VBoxContainer.new()
	ctrl_col.add_theme_constant_override("separation", 10)
	ctrl_card.add_child(ctrl_col)

	var input_row := row(ctrl_col, 10)
	input_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var num_lbl := _text("Отметка", 15, SOFT)
	num_lbl.custom_minimum_size.x = 76
	input_row.add_child(num_lbl)

	_value_edit = edit(input_row, "Например: 25 или 25,5 ГиБ")
	_value_edit.custom_minimum_size = Vector2(210, 38)
	_value_edit.select_all_on_focus = false
	_value_edit.keep_editing_on_text_submit = false
	_value_edit.text_changed.connect(_on_value_text_changed)
	_value_edit.text_submitted.connect(func(_v: String) -> void: _save())

	var units_row := row(input_row, 6)
	for u: String in UI_UNITS:
		var ubtn := Button.new()
		ubtn.text = u
		ubtn.focus_mode = FOCUS_ALL
		ubtn.custom_minimum_size = Vector2(62, 38)
		ubtn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		ubtn.add_theme_font_size_override("font_size", 15)
		var captured_u := u
		ubtn.pressed.connect(func() -> void: _select_unit(captured_u))
		units_row.add_child(ubtn)
		_unit_btns[u] = ubtn

	# Ползунок.
	var slider_col := VBoxContainer.new()
	slider_col.add_theme_constant_override("separation", 3)
	_slider = HSlider.new()
	_slider.min_value = 0.0
	_slider.max_value = 1000.0
	_slider.step = 1.0
	_slider.size_flags_horizontal = SIZE_EXPAND_FILL
	_slider.custom_minimum_size.y = 24
	_slider.value_changed.connect(_on_slider_changed)
	slider_col.add_child(_slider)
	var bounds_row := row(slider_col, 8)
	_slider_min_lbl = _text("", 12, DIM)
	_slider_min_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	bounds_row.add_child(_slider_min_lbl)
	_slider_max_lbl = _text("", 12, DIM)
	_slider_max_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	bounds_row.add_child(_slider_max_lbl)
	ctrl_col.add_child(slider_col)

	# Готовые варианты: +25 %, +50 %, ×2, «Без предела».
	var presets_row := row(ctrl_col, 8)
	presets_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_preset_25 = _make_preset_button(presets_row, "+25 %", func() -> void: _apply_multiplier(1.25))
	_preset_50 = _make_preset_button(presets_row, "+50 %", func() -> void: _apply_multiplier(1.50))
	_preset_2x = _make_preset_button(presets_row, "×2", func() -> void: _apply_multiplier(2.0))
	_preset_none = _make_preset_button(presets_row, "Без предела", _apply_no_limit)

	_preset_hint = line(ctrl_col, 12, DIM, "")
	_preset_hint.visible = false

	# 4. Предупреждения (неблокирующие) и ошибки ввода (блокирующие).
	_warn_box = PanelContainer.new()
	_warn_box.add_theme_stylebox_override("panel", _card_style(WARN_BG, AMBER.darkened(0.12), 6, 10))
	_warn_box.visible = false
	_warn_label = line(_warn_box, 14, INK, "")
	column.add_child(_warn_box)

	_error_box = PanelContainer.new()
	_error_box.add_theme_stylebox_override("panel", _card_style(ERR_BG, DANGER_RED.darkened(0.12), 6, 10))
	_error_box.visible = false
	_error_label = line(_error_box, 14, INK, "")
	column.add_child(_error_box)

	# 5. Честное постоянное пояснение (всегда видно).
	_disclaimer_box = PanelContainer.new()
	_disclaimer_box.add_theme_stylebox_override("panel", _card_style(INFO_BG, GO.darkened(0.35), 6, 9))
	var disc := line(_disclaimer_box, 13, SOFT, "Это только предупреждение в комнате: сервер ничего не ограничивает и не удаляет.")
	disc.size_flags_horizontal = SIZE_EXPAND_FILL
	column.add_child(_disclaimer_box)

	# 6. Кнопки и подсказка клавиш.
	var actions := row(column, 10)
	_foot = line(actions, 13, SOFT, "Enter  сохранить      Esc  отмена")
	_foot.size_flags_horizontal = SIZE_EXPAND_FILL
	_save_btn = button(actions, "Сохранить   Enter", _save, true)
	_save_btn.custom_minimum_size.x = 180
	_cancel_btn = button(actions, "Отмена   Esc", _back, true)


func _ready() -> void:
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	_fit()


## Открывает окно предела для папки folder (словарь из прочитанного на сервере) и текущего предела current (байты int или null).
func show_limit(folder: Dictionary, current: Variant = null) -> void:
	_decided = false
	_folder = folder.duplicate(true)
	_capture_open_keys()

	var fpath := Kit.clean(folder.get("path", ""))
	if fpath.is_empty():
		fpath = "Папка"
	_path_label.text = fpath
	_path_label.tooltip_text = fpath
	_full_path_label.text = fpath

	var used_v := Kit.nonneg(folder.get("used", null))
	_used_known = not is_nan(used_v)
	_used_bytes = used_v if _used_known else 0.0
	_partial = bool(folder.get("partial", false))

	var disk_raw: Variant = folder.get("disk", null)
	var disk: Dictionary = disk_raw if disk_raw is Dictionary else {}
	var d_total := Kit.nonneg(disk.get("total", null))
	var d_free := Kit.nonneg(disk.get("free", null))
	_disk_known = not is_nan(d_total) and d_total > 0.0
	_disk_mount = Kit.clean(disk.get("mount", ""))
	_disk_total = d_total if _disk_known else 0.0
	_disk_free = d_free if not is_nan(d_free) else 0.0

	_preview.used_known = _used_known
	_preview.used_bytes = _used_bytes
	_preview.partial = _partial
	_preview.folder_status = Kit.clean(folder.get("status", "")).to_lower()
	_preview.disk_known = _disk_known
	_preview.disk_mount = _disk_mount
	_preview.disk_total = _disk_total
	_preview.disk_free = _disk_free

	# Разбираем стартовое значение current (байты или null).
	var init_bytes := _parse_current_bytes(current)
	_setup_slider_bounds(init_bytes)
	_refresh_preset_labels()

	if init_bytes > 0:
		_no_limit = false
		_valid = true
		_limit_bytes = init_bytes
		_error_text = ""
		var formatted := _format_for_edit(init_bytes)
		_unit = str(formatted.unit)
		_explicit_unit = str(formatted.get("explicit", ""))
		_suppress_input = true
		_value_edit.text = str(formatted.text)
		_suppress_input = false
	else:
		_no_limit = true
		_valid = true
		_limit_bytes = 0
		_error_text = ""
		_unit = _pick_default_unit()
		_explicit_unit = ""
		_suppress_input = true
		_value_edit.text = ""
		_suppress_input = false

	_sync_slider_from_bytes()
	_refresh_state_ui()
	_fit()
	open(true)
	if get_viewport() != null and get_viewport().gui_get_focus_owner() == _value_edit:
		_value_edit.release_focus()


## --- Вспомогательные геттеры / программный доступ для проверок ---

func current_limit() -> Variant:
	if not _valid:
		return null
	return null if _no_limit else _limit_bytes


func is_valid_limit() -> bool:
	return _valid


func is_no_limit() -> bool:
	return _no_limit and _valid


func active_unit() -> String:
	return _unit


func input_text() -> String:
	return _value_edit.text


func set_input_text(text: String) -> void:
	_value_edit.text = text
	_on_value_text_changed(text)


func warning_text() -> String:
	return _warn_label.text if _warn_box.visible else ""


func error_text() -> String:
	return _error_label.text if _error_box.visible else ""


## Разбирает строку ввода предела: «25», «25 ГиБ», «25,5», «25.5», «9 007 199 254 740 991 Б».
## Возвращает {ok: bool, bytes: int, unit: String, explicit_unit: bool, no_limit: bool, error: String}.
static func parse_limit_text(raw: String, fallback_unit := "ГиБ") -> Dictionary:
	var cleaned := Kit.clean(raw)
	if cleaned.is_empty():
		return {"ok": false, "bytes": 0, "unit": fallback_unit, "explicit_unit": false, "no_limit": false, "error": "Введите число больше нуля или выберите «Без предела»"}

	var low := cleaned.to_lower().replace("ё", "е")
	if low in ["без предела", "нет предела", "нет", "снять", "отключить", "none", "off", "null"]:
		return {"ok": true, "bytes": 0, "unit": fallback_unit, "explicit_unit": false, "no_limit": true, "error": ""}

	# Отделяем ведущую числовую часть (цифры, пробелы-разделители тысяч, знак, точка/запятая) от хвоста единицы.
	var s := cleaned.replace("\u00a0", " ").replace("\u202f", " ").strip_edges()
	var n := s.length()
	var idx := 0
	var negative := false
	if idx < n and (s[idx] == "-" or s[idx] == "+"):
		negative = s[idx] == "-"
		idx += 1
	while idx < n and s[idx] == " ":
		idx += 1

	var num_start := idx
	var sep_count := 0
	var digit_count := 0
	var num_buf := ""
	while idx < n:
		var ch := s[idx]
		var code := s.unicode_at(idx)
		if code >= 48 and code <= 57:
			num_buf += ch
			digit_count += 1
			idx += 1
		elif ch == "," or ch == ".":
			sep_count += 1
			if sep_count > 1:
				return {"ok": false, "bytes": 0, "unit": fallback_unit, "explicit_unit": false, "no_limit": false, "error": "Неверный формат числа: лишний разделитель"}
			num_buf += "."
			idx += 1
		elif ch == " " or ch == "_":
			idx += 1
		else:
			break

	if digit_count == 0 or idx == num_start:
		return {"ok": false, "bytes": 0, "unit": fallback_unit, "explicit_unit": false, "no_limit": false, "error": "Введите число, например 25 или 25,5 ГиБ"}

	var unit_tail := s.substr(idx).strip_edges()
	var resolved_unit := fallback_unit if UNIT_MULT.has(fallback_unit) else "ГиБ"
	var explicit_unit := false
	if not unit_tail.is_empty():
		var ukey := unit_tail.to_lower().replace("ё", "е").trim_suffix(".")
		if not UNIT_ALIASES.has(ukey):
			return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": false, "no_limit": false, "error": "Неизвестная единица «%s». Используйте МиБ, ГиБ или ТиБ" % unit_tail}
		resolved_unit = str(UNIT_ALIASES[ukey])
		explicit_unit = true

	if negative:
		return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": "Предел должен быть больше нуля"}

	# Точный разбор целой и дробной частей без переполнения int64.
	var dot := num_buf.find(".")
	var whole_str := num_buf if dot < 0 else num_buf.left(dot)
	var frac_str := "" if dot < 0 else num_buf.substr(dot + 1)

	# Убираем ведущие нули целой части.
	var w_start := 0
	while w_start < whole_str.length() and whole_str[w_start] == "0":
		w_start += 1
	whole_str = whole_str.substr(w_start)

	var mult: int = int(UNIT_MULT[resolved_unit])
	var max_whole: int = MAX_BYTES / mult

	var whole: int = 0
	for k in whole_str.length():
		var d := whole_str.unicode_at(k) - 48
		if whole > (max_whole - d) / 10:
			return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": "Предел не больше 9 007 199 254 740 991 байт (~8 192 ТиБ)"}
		whole = whole * 10 + d

	var base_bytes: int = whole * mult
	var frac_nonzero := false
	for k in frac_str.length():
		if frac_str[k] != "0":
			frac_nonzero = true
			break

	if base_bytes == MAX_BYTES and frac_nonzero:
		return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": "Предел не больше 9 007 199 254 740 991 байт"}

	var frac_bytes: int = 0
	if frac_nonzero:
		# Берём до 15 значащих знаков после запятой для точного округления до байта.
		var frac_cut := frac_str.left(15)
		var frac_f := ("0." + frac_cut).to_float()
		frac_bytes = int(round(frac_f * float(mult)))

	if base_bytes > MAX_BYTES - frac_bytes:
		return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": "Предел не больше 9 007 199 254 740 991 байт"}

	var total: int = base_bytes + frac_bytes
	if total < MIN_BYTES:
		return {"ok": false, "bytes": 0, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": "Предел должен быть больше нуля"}

	return {"ok": true, "bytes": total, "unit": resolved_unit, "explicit_unit": explicit_unit, "no_limit": false, "error": ""}


## --- Обработчики ввода, единиц, ползунка и пресетов ---

func _on_value_text_changed(text: String) -> void:
	if _suppress_input:
		return
	var res := parse_limit_text(text, _unit)
	if bool(res.ok):
		if bool(res.no_limit):
			_no_limit = true
			_valid = true
			_limit_bytes = 0
			_error_text = ""
			_explicit_unit = ""
		else:
			_no_limit = false
			_valid = true
			_limit_bytes = int(res.bytes)
			_error_text = ""
			if bool(res.explicit_unit):
				_explicit_unit = str(res.unit)
				if _explicit_unit in UI_UNITS:
					_unit = _explicit_unit
			else:
				_explicit_unit = ""
	else:
		_no_limit = false
		_valid = false
		_limit_bytes = 0
		_error_text = str(res.error)
		_explicit_unit = ""
	_sync_slider_from_bytes()
	_refresh_state_ui()


func _select_unit(new_unit: String) -> void:
	if not (new_unit in UI_UNITS):
		return
	_unit = new_unit
	_explicit_unit = ""
	if _no_limit:
		_refresh_state_ui()
		return
	# Если пользователь ввёл «25 ГиБ» и нажал «ТиБ», оставляем числовую часть «25» и пересчитываем в «ТиБ».
	var stripped := _strip_unit_suffix(_value_edit.text)
	if not stripped.is_empty():
		_suppress_input = true
		_value_edit.text = stripped
		_value_edit.caret_column = stripped.length()
		_suppress_input = false
		_on_value_text_changed(stripped)
	else:
		_refresh_state_ui()


func _on_slider_changed(val: float) -> void:
	if _suppress_slider:
		return
	var t := clampf(val / 1000.0, 0.0, 1.0)
	var lo := log(maxf(_slider_min, 1.0))
	var hi := log(maxf(_slider_max, _slider_min + 1.0))
	var raw_bytes := exp(lerpf(lo, hi, t))
	var snapped := _snap_human_bytes(raw_bytes)
	_no_limit = false
	_valid = true
	_limit_bytes = clampi(int(snapped.bytes), MIN_BYTES, MAX_BYTES)
	_unit = str(snapped.unit)
	_explicit_unit = ""
	_error_text = ""
	_suppress_input = true
	_value_edit.text = str(snapped.text)
	_suppress_input = false
	_refresh_state_ui()


func _apply_multiplier(factor: float) -> void:
	if not _used_known or _used_bytes <= 0.0:
		return
	var raw := _used_bytes * factor
	var target: int = MAX_BYTES if raw >= float(MAX_BYTES) else clampi(int(round(raw)), MIN_BYTES, MAX_BYTES)
	_set_limit_bytes(target)


func _apply_no_limit() -> void:
	_no_limit = true
	_valid = true
	_limit_bytes = 0
	_error_text = ""
	_explicit_unit = ""
	_suppress_input = true
	_value_edit.text = ""
	_suppress_input = false
	_sync_slider_from_bytes()
	_refresh_state_ui()


func _set_limit_bytes(bytes: int) -> void:
	var clamped := clampi(bytes, MIN_BYTES, MAX_BYTES)
	_no_limit = false
	_valid = true
	_limit_bytes = clamped
	_error_text = ""
	var formatted := _format_for_edit(clamped)
	_unit = str(formatted.unit)
	_explicit_unit = str(formatted.get("explicit", ""))
	_suppress_input = true
	_value_edit.text = str(formatted.text)
	_suppress_input = false
	_sync_slider_from_bytes()
	_refresh_state_ui()


func _refresh_preset_labels() -> void:
	var can_rel := _used_known and _used_bytes > 0.0
	_preset_25.disabled = not can_rel
	_preset_50.disabled = not can_rel
	_preset_2x.disabled = not can_rel
	if can_rel:
		_preset_25.text = "+25 %%  (%s)" % Kit.fmt_bytes(minf(_used_bytes * 1.25, float(MAX_BYTES)))
		_preset_50.text = "+50 %%  (%s)" % Kit.fmt_bytes(minf(_used_bytes * 1.50, float(MAX_BYTES)))
		_preset_2x.text = "×2  (%s)" % Kit.fmt_bytes(minf(_used_bytes * 2.0, float(MAX_BYTES)))
		_preset_hint.visible = false
	else:
		_preset_25.text = "+25 %"
		_preset_50.text = "+50 %"
		_preset_2x.text = "×2"
		_preset_hint.visible = true
		_preset_hint.text = "Варианты от текущего размера появятся после замера папки. Сейчас можно задать предел вручную или ползунком." if not _used_known else "Папка сейчас пуста (0 Б) — введите предел вручную или выберите ползунком."


func _refresh_state_ui() -> void:
	# Кнопки единиц.
	var shown_unit := _explicit_unit if not _explicit_unit.is_empty() else _unit
	for u: String in UI_UNITS:
		var btn: Button = _unit_btns[u]
		var on := u == shown_unit and not _no_limit
		btn.add_theme_color_override("font_color", INK if on else SOFT)
		btn.add_theme_stylebox_override("normal", _chip_style(on))
		btn.add_theme_stylebox_override("hover", _chip_style(on, true))
		btn.add_theme_stylebox_override("pressed", _chip_style(true))

	# Подсветка «Без предела».
	_preset_none.add_theme_color_override("font_color", INK if _no_limit else SOFT)
	_preset_none.add_theme_stylebox_override("normal", _chip_style(_no_limit))
	_preset_none.add_theme_stylebox_override("hover", _chip_style(_no_limit, true))

	# Обновляем живой предпросмотр.
	_preview.has_limit = not _no_limit
	_preview.limit_valid = _valid
	_preview.limit_bytes = float(_limit_bytes) if (not _no_limit and _valid) else 0.0
	_preview.queue_redraw()

	# Ошибки валидации (блокируют сохранение).
	_error_box.visible = not _valid and not _error_text.is_empty()
	_error_label.text = _error_text

	# Предупреждения (НЕ блокируют сохранение!).
	var warns: PackedStringArray = []
	if _valid and not _no_limit:
		if _used_known and float(_limit_bytes) < _used_bytes:
			warns.append("Предел (%s) меньше уже занятого (%s) — предупреждение сработает сразу. Сохранить всё равно можно." % [Kit.fmt_bytes(_limit_bytes), Kit.fmt_bytes(_used_bytes)])
		if _disk_known and _disk_total > 0.0 and float(_limit_bytes) > _disk_total:
			var mnt := (" «%s»" % _disk_mount) if not _disk_mount.is_empty() else ""
			warns.append("Предел (%s) больше всего раздела%s (%s) — достичь его на этом разделе не получится. Сохранить всё равно можно." % [Kit.fmt_bytes(_limit_bytes), mnt, Kit.fmt_bytes(_disk_total)])
	_warn_box.visible = not warns.is_empty()
	_warn_label.text = "\n".join(warns)

	_save_btn.disabled = not _valid
	_save_btn.text = "Сохранить без предела   Enter" if (_valid and _no_limit) else "Сохранить   Enter"


func _setup_slider_bounds(init_bytes: int) -> void:
	var lo := float(MIB)
	var hi := float(TIB)
	if _used_known and _used_bytes > 0.0:
		lo = clampf(_used_bytes * 0.25, float(MIB), float(GIB) * 16.0)
		hi = maxf(_used_bytes * 4.0, lo * 16.0)
	elif _disk_known and _disk_total > 0.0:
		lo = clampf(_disk_total * 0.01, float(MIB), float(GIB))
		hi = maxf(_disk_total * 1.25, lo * 16.0)
	else:
		lo = float(16 * MIB)
		hi = float(2 * TIB)

	if _disk_known and _disk_total > 0.0:
		hi = maxf(hi, _disk_total * 1.25)
	if init_bytes > 0:
		lo = minf(lo, maxf(float(init_bytes) * 0.5, float(MIB)))
		hi = maxf(hi, minf(float(init_bytes) * 1.5, float(MAX_BYTES)))

	_slider_min = clampf(lo, float(MIB), float(MAX_BYTES) * 0.5)
	_slider_max = clampf(maxf(hi, _slider_min * 4.0), _slider_min * 2.0, float(MAX_BYTES))
	_slider_min_lbl.text = Kit.fmt_bytes(_slider_min)
	_slider_max_lbl.text = Kit.fmt_bytes(_slider_max)


func _sync_slider_from_bytes() -> void:
	_suppress_slider = true
	if _no_limit or not _valid or _limit_bytes <= 0:
		_slider.value = 0.0
	else:
		var lo := log(maxf(_slider_min, 1.0))
		var hi := log(maxf(_slider_max, _slider_min + 1.0))
		var cur := log(clampf(float(_limit_bytes), _slider_min, _slider_max))
		var t := clampf((cur - lo) / maxf(hi - lo, 0.0001), 0.0, 1.0)
		_slider.value = roundf(t * 1000.0)
	_suppress_slider = false


func _save() -> void:
	if _decided or not _valid:
		return
	var result: Variant = null if _no_limit else _limit_bytes
	_decided = true
	open(false)
	saved.emit(result)


func _back() -> void:
	_decided = true
	open(false)


func _leaving() -> void:
	_blocked_open_keys.clear()


func _capture_open_keys() -> void:
	_blocked_open_keys.clear()
	for k: int in [KEY_E, KEY_ENTER, KEY_KP_ENTER]:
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
	var is_enter := key.keycode == KEY_ENTER or key.physical_keycode == KEY_ENTER or key.keycode == KEY_KP_ENTER or key.physical_keycode == KEY_KP_ENTER
	var is_e := key.keycode == KEY_E or key.physical_keycode == KEY_E or key.is_action("interact")
	if not key.pressed:
		if is_enter:
			_blocked_open_keys.erase(KEY_ENTER)
			_blocked_open_keys.erase(KEY_KP_ENTER)
		if is_e:
			_blocked_open_keys.erase(KEY_E)
		return
	if is_e and _blocked_open_keys.has(KEY_E):
		get_viewport().set_input_as_handled()
		return
	if key.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()
		return
	if is_enter:
		get_viewport().set_input_as_handled()
		if not key.echo and not _blocked_open_keys.has(KEY_ENTER) and not _blocked_open_keys.has(KEY_KP_ENTER):
			_save()
		return


func _fit() -> void:
	var win := get_viewport_rect().size
	if win.x <= 0.0 or win.y <= 0.0:
		win = Vector2(1600.0, 900.0)
	var wide := clampf(win.x - 80.0, 680.0, 860.0)
	panel.custom_minimum_size = Vector2(wide, 0.0)
	column.custom_minimum_size = Vector2(wide - 44.0, 0.0)
	var path_w := ThemeDB.fallback_font.get_string_size(_path_label.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	_full_path_box.visible = not _path_label.text.is_empty() and path_w > maxf((wide - 44.0) * 0.52, 240.0)


## --- Утилиты форматирования ---

func _pick_default_unit() -> String:
	var ref := _used_bytes if (_used_known and _used_bytes > 0.0) else (_disk_total if _disk_known else float(GIB))
	if ref >= float(TIB):
		return "ТиБ"
	if ref >= float(GIB):
		return "ГиБ"
	return "МиБ"


static func _parse_current_bytes(raw: Variant) -> int:
	if raw == null:
		return 0
	if raw is int:
		var v: int = raw
		return clampi(v, 0, MAX_BYTES) if v > 0 else 0
	if raw is float:
		var f: float = raw
		if is_nan(f) or is_inf(f) or f < 1.0:
			return 0
		return MAX_BYTES if f >= float(MAX_BYTES) else int(round(f))
	return 0


static func _format_for_edit(bytes: int) -> Dictionary:
	if bytes >= TIB:
		var v := float(bytes) / float(TIB)
		var txt := _fmt_edit_float(v)
		var check := parse_limit_text(txt, "ТиБ")
		if bool(check.ok):
			return {"text": txt, "unit": "ТиБ", "explicit": ""}
		return {"text": "%d Б" % bytes, "unit": "ТиБ", "explicit": "Б"}
	if bytes >= GIB:
		var v := float(bytes) / float(GIB)
		return {"text": _fmt_edit_float(v), "unit": "ГиБ", "explicit": ""}
	if bytes >= MIB:
		var v := float(bytes) / float(MIB)
		return {"text": _fmt_edit_float(v), "unit": "МиБ", "explicit": ""}
	if bytes >= KIB and bytes % KIB == 0:
		return {"text": "%d КиБ" % (bytes / KIB), "unit": "МиБ", "explicit": "КиБ"}
	return {"text": "%d Б" % bytes, "unit": "МиБ", "explicit": "Б"}


static func _fmt_edit_float(val: float) -> String:
	if absf(val - roundf(val)) < 0.005:
		return "%d" % int(round(val))
	if absf(val * 10.0 - roundf(val * 10.0)) < 0.05:
		return ("%.1f" % val).replace(".", ",")
	return ("%.2f" % val).replace(".", ",")


static func _snap_human_bytes(raw: float) -> Dictionary:
	var unit := "МиБ"
	var mult := float(MIB)
	if raw >= float(TIB):
		unit = "ТиБ"
		mult = float(TIB)
	elif raw >= float(GIB):
		unit = "ГиБ"
		mult = float(GIB)
	var scaled := raw / mult
	var step := 0.5 if scaled < 10.0 else (1.0 if scaled < 50.0 else (5.0 if scaled < 200.0 else (10.0 if scaled < 1000.0 else 50.0)))
	var snapped := maxf(snappedf(scaled, step), step)
	var bytes_f := snapped * mult
	if bytes_f > float(MAX_BYTES):
		bytes_f = float(MAX_BYTES)
		snapped = bytes_f / mult
	var bytes_i := clampi(int(round(bytes_f)), MIN_BYTES, MAX_BYTES)
	return {"bytes": bytes_i, "unit": unit, "text": _fmt_edit_float(snapped)}


static func _strip_unit_suffix(raw: String) -> String:
	var s := Kit.clean(raw).replace("\u00a0", " ").replace("\u202f", " ").strip_edges()
	var idx := 0
	if idx < s.length() and (s[idx] == "+" or s[idx] == "-"):
		idx += 1
	while idx < s.length():
		var ch := s[idx]
		var code := s.unicode_at(idx)
		if (code >= 48 and code <= 57) or ch == "," or ch == "." or ch == " " or ch == "_":
			idx += 1
		else:
			break
	return s.left(idx).strip_edges()


func _make_preset_button(parent: Control, text: String, action: Callable) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.focus_mode = FOCUS_ALL
	btn.size_flags_horizontal = SIZE_EXPAND_FILL
	btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	btn.add_theme_font_size_override("font_size", 14)
	btn.pressed.connect(action)
	parent.add_child(btn)
	return btn


static func _card_style(bg: Color, border: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := _box(bg, radius, margin)
	box.set_border_width_all(1)
	box.border_color = border
	return box


static func _chip_style(active: bool, hover := false) -> StyleBoxFlat:
	var bg := CHIP_ACTIVE_BG if active else (CHIP_BG.lightened(0.06) if hover else CHIP_BG)
	var box := _box(bg, 5, 6)
	box.content_margin_left = 10
	box.content_margin_right = 10
	box.set_border_width_all(2 if active else 1)
	box.border_color = CHOSEN if active else CARD_BORDER
	return box
