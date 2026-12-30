extends Control
## Файлы: две панели, флешка и ход копирования. Панель показывает папку этого компьютера или сервера, к которому есть соединение.
## Чтение ничего не меняет. Копирование начинается только после плана, где видны обе стороны, пользователь, хост, путь и занятые имена,
## а перед стартом назначение перепроверяется вне потока кадра.

## Уходить и возвращаться сюда можно сколько угодно: копирование идёт в библиотеке и от окна не зависит.
signal closed

const Base := preload("res://scripts/server_list.gd")
const Hub := preload("res://scripts/hub.gd")
const Page := preload("res://scripts/page.gd")
const Fit := preload("res://scripts/world/fit.gd")

const INK := Color(0.96, 0.97, 1.0)
const SOFT := Color(0.72, 0.78, 0.84)
const DIM := Color(0.50, 0.56, 0.62)
const GO := Color(0.36, 0.86, 0.94)
const AMBER := Color(1.0, 0.70, 0.32)
const STOP := Color(1.0, 0.60, 0.36)
const STAY := "Дождитесь окончания действия в этой папке, затем переходите дальше"
const ROOT_WARN := Color(1.0, 0.36, 0.32)
const DONE := Color(0.42, 0.90, 0.66)
const ROW := 27.0
const LETTERS := 16
const HINT := "Tab панель  Enter открыть  Backspace выше  Пробел отметить  F2 место  F3 просмотр  F5–F7 флешка  Shift+F4 файл  Shift+F7 папка  Shift+F6 имя  Del удалить  / фильтр  Ctrl+. скрытые  Esc закрыть"
const SORTS := [["name", "Имя"], ["size", "Размер"], ["modified", "Изменён"]]
const CHOICES := {
	"": "что делать?",
	"skip": "пропустить",
	"keep": "под исходным именем",
	"rename": "под именем",
	"replace": "заменить",
}
const MANY := 1 << 30

var player: Node
var hub: Hub
var link: RefCounted
var core: RefCounted

var _panes: Array[Pane] = []
var _active := 0
var _hint: Label
var _stick: Label
var _bar: Label
var _tools: HBoxContainer
var _tool_place: Button
var _tool_look: Button
var _tool_copy: Button
var _tool_take: Button
var _tool_put: Button
var _tool_touch: Button
var _tool_mkdir: Button
var _tool_rename: Button
var _tool_remove: Button
var _deed_bar: PanelContainer
var _deed_bar_text: Label
var _deed_bar_actions: HBoxContainer
var _deed_notice := ""
var _deed_notice_tone := STOP
var _over: PanelContainer
var _over_box_normal: StyleBoxFlat
var _over_box_warn: StyleBoxFlat
var _over_box_root: StyleBoxFlat
var _body: VBoxContainer
## Что открыто поверх панелей: "", places, plan, rename, text, find, deed_name, deed_delete, deed_result.
var _mode := ""
var _plan := {}
var _ignore_enter_until := 0
var _at := 0
var _side := 0
var _find: LineEdit
var _rename_edit: LineEdit
var _rename_err: Label
var _deed_what := ""
var _deed_key := ""
var _deed_edit: LineEdit
var _deed_err: Label
var _deed_submit: Button
var _deed_cancel: Button
var _deed_waiting := false
var _deed_modal_sig := ""
var _del_focus := 0
var _del_btn_cancel: Button
var _del_btn_yes: Button
var _del_hint: Label
var _preview_meta := {}
var _resume := false
var _places: Array[Dictionary] = []


## Список одной панели. Рисует только видимые строки и нижнюю строку состояния/подробностей.
class Pane extends Control:
	var desk: Control
	var side := 0
	var view := {}
	var first := 0

	func fits() -> int:
		return maxi(int((size.y - ROW * 4.0) / ROW), 1)

	func read() -> void:
		view = desk.core.api.files_view(side, first, fits() + 1)
		if view.get("open", false):
			var most := maxi(int(view.total) - fits(), 0)
			var next := clampi(first, clampi(int(view.cursor) - fits() + 1, 0, most), clampi(int(view.cursor), 0, most))
			if next != first:
				first = next
				view = desk.core.api.files_view(side, first, fits() + 1)
		queue_redraw()

	func _say(text: String, x: float, y: float, wide: float, color: Color, right := false, px := LETTERS) -> void:
		if wide <= 4.0 or text.is_empty():
			return
		var shown := Fit.middle(text, px, wide)
		if right:
			x += wide - Fit.measure(shown, px)
		draw_string(ThemeDB.fallback_font, Vector2(x, y + ROW * 0.5 + px * 0.36), shown, HORIZONTAL_ALIGNMENT_LEFT, -1, px, color)

	func _cursor_row() -> Dictionary:
		if not view.get("open", false):
			return {}
		var k: int = int(view.get("cursor", -1)) - first
		var rows: Array = view.get("rows", [])
		return rows[k] if k >= 0 and k < rows.size() else {}

	func _draw() -> void:
		var mine: bool = desk._active == side
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.050, 0.062, 0.078))
		draw_rect(Rect2(0, 0, size.x, ROW * 2.0), Color(0.12, 0.165, 0.21) if mine else Color(0.075, 0.092, 0.112))
		draw_rect(Rect2(0, 0, 4, ROW * 2.0), Color(1.0, 0.84, 0.60) if mine else Color(0.075, 0.092, 0.112))
		var wide := size.x - 24.0
		if not view.get("open", false):
			var err: String = view.get("error", "")
			_say("Папка не открылась" if err else "Место не выбрано", 14, 2, wide, STOP if err else INK, false, 18)
			_say(err if err else "F2 — выбрать компьютер или сервер", 14, ROW, wide, STOP if err else SOFT)
			return
		var head_title: String = view.address
		var is_root_pane: bool = str(view.get("id", "")) != "" and str(view.get("user", "")) == "root"
		if view.get("hidden", false):
			head_title += " · скрытые"
		var total: int = int(view.get("total", 0))
		var total_all: int = int(view.get("total_entries", total))
		var counter := ("отмечено %d" % int(view.chosen)) if int(view.chosen) > 0 else (
			("%d из %d" % [total, total_all]) if total != total_all else ("всего %d" % total)
		)
		_say(head_title, 14, 2, wide * 0.72, ROOT_WARN if is_root_pane else INK, false, 18)
		_say(counter, 14 + wide * 0.72, 2, wide * 0.28, AMBER if int(view.chosen) > 0 else DIM, true)
		var filter_text: String = view.get("filter", "")
		if filter_text:
			var f_part := "фильтр: " + filter_text
			var f_wide := minf(Fit.measure(f_part, LETTERS) + 12.0, wide * 0.45)
			_say(view.path, 14, ROW, wide - f_wide - 8.0, SOFT)
			_say(f_part, 14 + wide - f_wide, ROW, f_wide, GO, true)
		else:
			_say(view.path, 14, ROW, wide, SOFT)
		var name_wide := wide * 0.60
		for k in SORTS.size():
			var x: float = [14.0, 14.0 + name_wide, 14.0 + wide * 0.76][k]
			_say(SORTS[k][1] + ((" ↓" if view.descending else " ↑") if view.sort == SORTS[k][0] else ""), x, ROW * 2.0, [name_wide, wide * 0.14, wide * 0.24][k], DIM, k > 0, 14)
		var status: String = view.get("status", "")
		var rows: Array = view.get("rows", [])
		var words: String = {
			"loading": "Читаем папку…",
			"empty": "Папка пуста",
			"denied": "Нет доступа к этой папке",
			"stale": "Связь оборвалась — список мог устареть",
			"error": "Папка не открылась",
		}.get(status, "")
		if rows.is_empty():
			if status != "stale" and words:
				_say(words + (": " + view.error if view.error else ""), 14, ROW * 3.4, wide, SOFT if status in ["loading", "empty"] else STOP)
			elif status == "ready" and filter_text:
				_say("По фильтру «%s» ничего не найдено   / — изменить" % filter_text, 14, ROW * 3.4, wide, SOFT)
			elif status == "ready" and total_all > 0 and not view.get("hidden", false):
				_say("Все записи скрыты (%d). Ctrl+. — показать скрытые" % total_all, 14, ROW * 3.4, wide, SOFT)
		for k in mini(rows.size(), fits()):
			var row: Dictionary = rows[k]
			var y := ROW * (3.0 + k)
			if first + k == int(view.cursor):
				draw_rect(Rect2(4, y, size.x - 8, ROW), Color(0.15, 0.22, 0.29) if mine else Color(0.085, 0.105, 0.13))
			var ambig: bool = row.get("visually_ambiguous", false)
			var bad_utf8: bool = row.get("invalid_utf8", false)
			var ctrl: bool = row.get("control_chars", false)
			var special: bool = ambig or bad_utf8 or ctrl
			var tone: Color = AMBER if row.chosen else ({"dir": GO, "file": INK}.get(row.kind, DIM))
			if status == "stale":
				tone *= Color(1, 1, 1, 0.55)
			var mark: String = {"dir": "▸ ", "link": "↪ ", "other": "· "}.get(row.kind, "  ")
			var prefix := "✓ " if row.chosen else mark
			var disp: String = row.get("display_name", row.name)
			var suffix := " → " + str(row.target) if str(row.target) else ""
			var badge := ""
			if ambig:
				var blen: int = int(row.get("byte_len", 0))
				var rkey: String = str(row.get("key", ""))
				var short_hex := rkey.left(8) + (".." + rkey.right(4) if rkey.length() > 12 else "")
				var nhint: String = str(row.get("name_hint", ""))
				badge = " ⚠ %dБ · %s" % [blen, nhint if nhint and nhint.length() <= 18 else short_hex]
			elif bad_utf8:
				badge = " ⚠ не UTF-8 (%dБ)" % int(row.get("byte_len", 0))
			elif ctrl:
				badge = " ⚠ упр. знаки"
			var max_name := name_wide - 10.0
			if badge:
				var badge_w := minf(Fit.measure(badge, 13) + 6.0, max_name * 0.48)
				var base_w := maxf(max_name - badge_w, 40.0)
				_say(prefix + disp + suffix, 14, y, base_w, tone)
				var badge_color := AMBER if status != "stale" else AMBER * Color(1, 1, 1, 0.55)
				_say(badge, 14 + base_w, y, badge_w, badge_color, true, 13)
			else:
				_say(prefix + disp + suffix, 14, y, max_name, tone)
			_say(desk.amount(row.size) if row.kind == "file" else "", 14 + name_wide, y, wide * 0.14, SOFT, true)
			_say(desk.moment(int(row.modified)), 14 + wide * 0.76, y, wide * 0.24, DIM, true)
		_draw_footer(wide, status, words, rows)

	func _draw_footer(wide: float, status: String, words: String, rows: Array) -> void:
		var fy := size.y - ROW
		if status == "stale":
			draw_rect(Rect2(0, fy, size.x, ROW), Color(0.18, 0.10, 0.05))
			_say(words, 14, fy, wide, STOP, false, 14)
			return
		if status == "error" and not rows.is_empty():
			draw_rect(Rect2(0, fy, size.x, ROW), Color(0.20, 0.08, 0.07))
			_say("Ошибка: " + str(view.get("error", "")), 14, fy, wide, STOP, false, 14)
			return
		if status == "loading" and not rows.is_empty():
			draw_rect(Rect2(0, fy, size.x, ROW), Color(0.06, 0.12, 0.16))
			_say("Загружаем список… получено %d" % int(view.get("received_entries", view.total)), 14, fy, wide, GO, false, 14)
			return
		draw_rect(Rect2(0, fy, size.x, ROW), Color(0.040, 0.050, 0.064))
		var cur := _cursor_row()
		if cur.is_empty():
			return
		var ambig: bool = cur.get("visually_ambiguous", false)
		var bad_utf8: bool = cur.get("invalid_utf8", false)
		var ctrl: bool = cur.get("control_chars", false)
		var hint_str: String = cur.get("name_hint", "")
		var tag_str: String = cur.get("tag", "")
		if ambig or bad_utf8 or ctrl:
			draw_rect(Rect2(0, fy, size.x, ROW), Color(0.15, 0.11, 0.05))
			var lead := "⚠ Похожее имя" if ambig else ("⚠ Невалидный UTF-8" if bad_utf8 else "⚠ Скрытые/упр. знаки")
			var detail := lead
			if hint_str:
				detail += " (" + hint_str + ")"
			if tag_str:
				detail += " · " + tag_str
			else:
				detail += " · %d Б · hex=%s" % [int(cur.get("byte_len", 0)), str(cur.get("key", "")).left(24)]
			_say(detail, 14, fy, wide, AMBER, false, 13)
		elif cur.get("kind", "") == "link":
			_say("Ссылка: %s → %s" % [cur.get("display_name", cur.name), cur.get("target", "")], 14, fy, wide, DIM, false, 13)
		else:
			var full_n: String = cur.get("full_name", cur.get("display_name", cur.name))
			var nav := []
			if view.get("can_back", false):
				nav.append("Alt+← назад")
			if view.get("can_up", false):
				nav.append("Backspace выше")
			var right_txt := " · ".join(nav)
			var right_w := minf(Fit.measure(right_txt, 13) + 10.0, wide * 0.35) if right_txt else 0.0
			_say(full_n, 14, fy, wide - right_w - 6.0, SOFT if full_n.length() > 42 else DIM, false, 13)
			if right_txt:
				_say(right_txt, 14 + wide - right_w, fy, right_w, DIM, true, 13)

	func _gui_input(event: InputEvent) -> void:
		if not event is InputEventMouseButton or not event.pressed or desk._mode:
			return
		desk.focus(side)
		if not view.get("open", false):
			desk.choose_place()
			return
		var api: RefCounted = desk.core.api
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			api.files_cursor(side, clampi(int(view.cursor) + (3 if event.button_index == MOUSE_BUTTON_WHEEL_DOWN else -3), 0, maxi(int(view.total) - 1, 0)))
		elif event.button_index == MOUSE_BUTTON_LEFT:
			var line := int(event.position.y / ROW)
			if line < 2:
				desk.choose_place()
			elif line == 2:
				var part: float = (event.position.x - 14.0) / maxf(size.x - 24.0, 1.0)
				desk.sort_by(SORTS[0 if part < 0.6 else (1 if part < 0.75 else 2)][0])
			elif line >= 3 and line - 3 < mini(view.rows.size(), fits()):
				var index := first + line - 3
				api.files_cursor(side, index)
				if event.double_click:
					desk.enter()
				elif event.ctrl_pressed:
					api.files_pick(side, index, "toggle")
				elif event.shift_pressed:
					api.files_pick(side, index, "range")
				elif int(view.chosen) > 0:
					api.files_pick(side, index, "none")
		read()
		desk._update_tools()


func setup(who: Node, records: Hub, state: RefCounted, source: RefCounted) -> void:
	player = who
	hub = records
	link = state
	core = source
	visible = false
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_STOP
	var shade := ColorRect.new()
	shade.color = Color(0.01, 0.014, 0.02, 0.60)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(shade)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(PRESET_FULL_RECT)
	panel.offset_left = 40
	panel.offset_right = -40
	panel.offset_top = 54
	panel.offset_bottom = -26
	panel.add_theme_stylebox_override("panel", Base._box(Color(0.035, 0.043, 0.055, 0.97), 8, 16))
	add_child(panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	panel.add_child(column)
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 12)
	head.add_child(Base._text("Файлы", 24, INK))
	_stick = Base._text("", 15, SOFT)
	_stick.size_flags_horizontal = SIZE_EXPAND_FILL
	_stick.size_flags_vertical = SIZE_FILL
	_stick.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_stick.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_stick.clip_text = true
	_stick.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	head.add_child(_stick)
	column.add_child(head)
	_tools = HBoxContainer.new()
	_tools.add_theme_constant_override("separation", 6)
	column.add_child(_tools)
	_tool_place = _tool_button(_tools, "Место", "Выбрать компьютер или сервер (F2)", func() -> void: choose_place())
	_tool_look = _tool_button(_tools, "Просмотр", "Просмотреть файл (F3)", func() -> void:
		var r := _row()
		if not r.is_empty():
			_look(r))
	_tool_copy = _tool_button(_tools, "Копировать", "Копировать в другую панель (F5)", func() -> void:
		if _panes[1 - _active].view.get("open", false) and take():
			put(1 - _active))
	_tool_take = _tool_button(_tools, "На флешку", "Положить на флешку (F6)", func() -> void: take())
	_tool_put = _tool_button(_tools, "Выложить", "Выложить с флешки сюда (F7)", func() -> void:
		if _panes[_active].view.get("open", false):
			put(_active))
	var gap := Control.new()
	gap.custom_minimum_size.x = 12.0
	_tools.add_child(gap)
	_tool_touch = _tool_button(_tools, "+ Файл", "Создать пустой файл (Shift+F4)", func() -> void: _open_deed_input("touch"))
	_tool_mkdir = _tool_button(_tools, "+ Папка", "Создать папку (Shift+F7)", func() -> void: _open_deed_input("mkdir"))
	_tool_rename = _tool_button(_tools, "Переименовать", "Переименовать (Shift+F6)", func() -> void: _open_deed_input("rename"))
	_tool_remove = _tool_button(_tools, "Удалить", "Удалить выбранное (Delete)", func() -> void: _ask_delete())
	_tool_remove.add_theme_color_override("font_color", STOP)
	_tool_remove.add_theme_color_override("font_hover_color", ROOT_WARN)
	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	column.add_child(body)
	for side in 2:
		var pane := Pane.new()
		pane.desk = self
		pane.side = side
		pane.clip_contents = true
		pane.size_flags_horizontal = SIZE_EXPAND_FILL
		pane.size_flags_vertical = SIZE_EXPAND_FILL
		pane.resized.connect(func() -> void:
			if visible:
				pane.read())
		body.add_child(pane)
		_panes.append(pane)
	_deed_bar = PanelContainer.new()
	_deed_bar.visible = false
	var db_box := Base._box(Color(0.065, 0.082, 0.105, 0.96), 6, 8)
	db_box.content_margin_top = 5
	db_box.content_margin_bottom = 5
	_deed_bar.add_theme_stylebox_override("panel", db_box)
	var db_row := HBoxContainer.new()
	db_row.add_theme_constant_override("separation", 8)
	_deed_bar.add_child(db_row)
	_deed_bar_text = Base._text("", 14, SOFT)
	_deed_bar_text.size_flags_horizontal = SIZE_EXPAND_FILL
	_deed_bar_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	db_row.add_child(_deed_bar_text)
	_deed_bar_actions = HBoxContainer.new()
	_deed_bar_actions.add_theme_constant_override("separation", 6)
	db_row.add_child(_deed_bar_actions)
	column.add_child(_deed_bar)
	_bar = Base._text("", 15, SOFT)
	_bar.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_bar)
	_hint = Base._text(HINT, 13, SOFT)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_hint)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	centre.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(centre)
	_over = PanelContainer.new()
	_over_box_normal = Base._box(Color(0.055, 0.070, 0.088, 0.99), 8, 20)
	_over_box_normal.set_border_width_all(1)
	_over_box_normal.border_color = Color(0.24, 0.32, 0.40)
	_over_box_warn = Base._box(Color(0.068, 0.058, 0.062, 0.99), 8, 20)
	_over_box_warn.set_border_width_all(2)
	_over_box_warn.border_color = Color(0.74, 0.42, 0.24)
	_over_box_root = Base._box(Color(0.095, 0.044, 0.048, 0.99), 8, 20)
	_over_box_root.set_border_width_all(2)
	_over_box_root.border_color = ROOT_WARN
	_over.add_theme_stylebox_override("panel", _over_box_normal)
	_over.visible = false
	centre.add_child(_over)
	_body = VBoxContainer.new()
	_body.add_theme_constant_override("separation", 6)
	_over.add_child(_body)
	core.files_changed.connect(_on_files)


## id — сервер для второй панели, path — его папка. Первая при первом открытии показывает этот компьютер.
func show_desk(id := "", path := "") -> void:
	var api: RefCounted = core.api
	if not api.files_view(0, 0, 1).get("open", false):
		_panes[0].first = 0
		api.files_open(0, "", "")
	var now: Dictionary = api.files_view(1, 0, 1)
	if id and now.get("id", "") != id and _held(1):
		pass
	elif id and (path or now.get("id", "") != id or not now.get("open", false) or now.get("status", "") in ["stale", "error"]):
		_panes[1].first = 0
		api.files_open(1, id, path)
	_active = 1 if id else 0
	open(true)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
	_deed_notice = ""
	_close_over()
	if value:
		_resume = player.active
		player.set_active(false)
		refresh.call_deferred()
	else:
		closed.emit()
		if _resume:
			player.set_active(true)


func refresh() -> void:
	for pane in _panes:
		pane.read()
	_write()
	_update_tools()
	_write_deed_bar()


func _on_files(data: Dictionary) -> void:
	if not visible:
		return
	if data.side >= 0:
		_panes[data.side].read()
		_update_tools()
		_write_deed_bar()
		if _mode == "text" and data.side == _side:
			_show_text()
		elif data.side == _side and _mode in ["deed_name", "deed_delete", "deed_result"]:
			_sync_deed_modal()
	else:
		_write()
		_update_tools()
		if _mode == "plan":
			_draw_plan()
		elif _mode == "rename":
			var ps: Dictionary = core.api.plan_state()
			if ps.get("state", "") != "ready":
				_draw_plan()


func focus(side: int) -> void:
	_active = side
	for pane in _panes:
		pane.queue_redraw()
	_update_tools()
	_write_deed_bar()


func _modal_width() -> float:
	return clampf(size.x - 160.0, 620.0, 1020.0)


## Флешка вверху, ход копирования, сверка и ошибки внизу.
func _write() -> void:
	var stick: Dictionary = core.api.carrier()
	if int(stick.get("count", 0)) > 0:
		var spath: String = stick.get("path", "")
		var where_from: String = stick.get("address", "") + (" · " + spath if spath else "")
		_stick.text = "На флешке %s, %s · %s" % [files_word(int(stick.count)), amount(stick.bytes), where_from]
	else:
		_stick.text = "Флешка пуста"
	var lines := PackedStringArray()
	var has_error := false
	var has_uncertain := false
	var has_active := false
	for item: Dictionary in core.api.transfers():
		var way := "%s → %s: " % [item.from, item.to]
		var uncertain: int = int(item.get("uncertain", 0))
		var verifying: int = int(item.get("verifying", 0))
		if item.active:
			has_active = true
			var pct := 100 if int(item.total) == 0 else int(100.0 * float(item.done) / maxf(float(item.total), 1.0))
			if verifying > 0 and int(item.done) >= int(item.total):
				lines.append(way + "%d%% (%s), проверка целостности и запись…   F9 — отменить" % [pct, amount(item.total)])
			else:
				lines.append(way + "%d%%, %s из %s (%d/%d).   Shift+F8 — пауза, F9 — отменить" % [pct, amount(item.done), amount(item.total), int(item.ready), int(item.count)])
		elif uncertain > 0:
			has_uncertain = true
			var f := _first_file(item.files, "unsure")
			var fname := Fit.middle(str(f.get("name", "")), 15, 240.0)
			var fnote := str(f.get("note", "неизвестный результат"))
			var act: String = f.get("action", "reconcile")
			if act == "confirm_commit":
				lines.append(way + "ТРЕБУЕТСЯ ПОДТВЕРЖДЕНИЕ: %s — %s.   F8 — завершить запись, F9 — отменить" % [fname, fnote])
			elif item.get("can_reconcile", true):
				lines.append(way + "НЕИЗВЕСТНЫЙ ИТОГ: %s — %s.   F8 — сверить с сервером" % [fname, fnote])
			else:
				lines.append(way + "НЕИЗВЕСТНЫЙ ИТОГ: %s — %s.   Переподключите сервер, затем F8 — сверить" % [fname, fnote])
		elif int(item.stuck) > 0:
			has_error = true
			var f: Dictionary = item.files[0] if not item.files.is_empty() else {"name": "", "note": "остановлено"}
			var fname := Fit.middle(str(f.name), 15, 240.0)
			var more := ", и ещё %d" % (int(item.stuck) - 1) if int(item.stuck) > 1 else ""
			var tail := "F8 — продолжить, F9 — отменить" if item.get("can_resume", true) else "переподключите сервер, затем F8 — продолжить, F9 — отменить"
			lines.append(way + "%s — %s%s.   %s" % [fname, f.note, more, tail])
		elif int(item.failed) > 0:
			has_error = true
			var f: Dictionary = item.files[0] if not item.files.is_empty() else {"name": "", "note": "ошибка"}
			lines.append(way + "не скопировано %d из %d. %s — %s.   F9 — убрать" % [int(item.failed), int(item.count), Fit.middle(str(f.name), 15, 240.0), f.note])
		elif int(item.ready) == 0:
			lines.append(way + ("отмена, убираем временные файлы…" if item.busy else "копирование отменено.   F9 — убрать"))
		else:
			var skipped: int = int(item.get("skipped", 0))
			var skip_note := " (пропущено %d)" % skipped if skipped > 0 else ""
			lines.append(way + "скопировано %d из %d, целостность подтверждена%s.   F9 — убрать" % [int(item.ready), int(item.count), skip_note])
	_bar.text = "\n".join(lines.slice(-3))
	var bar_color := STOP if has_error else (AMBER if has_uncertain else (GO if has_active else (DONE if not lines.is_empty() else SOFT)))
	_bar.add_theme_color_override("font_color", bar_color)
	_bar.visible = not lines.is_empty()


static func _first_file(files: Array, want_state: String) -> Dictionary:
	for item: Dictionary in files:
		if item.get("state", "") == want_state:
			return item
	return files[0] if not files.is_empty() else {}


static func files_word(count: int) -> String:
	return _plural(count, "файл", "файла", "файлов")


static func dirs_word(count: int) -> String:
	return _plural(count, "папка", "папки", "папок")


static func links_word(count: int) -> String:
	return _plural(count, "ссылка", "ссылки", "ссылок")


static func other_word(count: int) -> String:
	return _plural(count, "объект", "объекта", "объектов")


static func _plural(count: int, one: String, few: String, many: String) -> String:
	var tail := count % 100
	if tail >= 11 and tail <= 14:
		return "%d %s" % [count, many]
	return "%d %s" % [count, {1: one, 2: few, 3: few, 4: few}.get(tail % 10, many)]


static func _stem_end(fname: String, is_dir: bool) -> int:
	if is_dir or fname.is_empty():
		return fname.length()
	var dot := fname.rfind(".")
	return fname.length() if dot <= 0 else dot


static func _kind_ru(kind: String) -> String:
	return {"dir": "папка", "file": "файл", "link": "ссылка"}.get(kind, "объект")


static func _kind_icon(kind: String) -> String:
	return {"dir": "▸ ", "link": "↪ ", "other": "· "}.get(kind, "  ")


static func amount(bytes: Variant) -> String:
	if bytes == null or int(bytes) < 0:
		return "?"
	var value := float(bytes)
	for unit: String in ["Б", "КиБ", "МиБ", "ГиБ"]:
		if value < 1000.0 or unit == "ГиБ":
			return ("%d %s" % [roundi(value), unit]) if unit == "Б" or value >= 100.0 else ("%.1f %s" % [value, unit]).replace(".", ",")
		value /= 1024.0
	return ""


static func moment(seconds: int) -> String:
	if seconds <= 0:
		return ""
	var bias: int = Time.get_time_zone_from_system().bias * 60
	return Time.get_datetime_string_from_unix_time(seconds + bias, true).left(16)


func _row() -> Dictionary:
	var pane := _panes[_active]
	var k: int = int(pane.view.get("cursor", -1)) - pane.first
	return pane.view.rows[k] if pane.view.get("open", false) and k >= 0 and k < pane.view.rows.size() else {}


func enter() -> void:
	var row := _row()
	if row and row.kind == "dir":
		if _held(_active):
			return
		core.api.files_enter(_active, row.key)
	elif row:
		_look(row)
	_panes[_active].read()


func sort_by(what: String) -> void:
	var view := _panes[_active].view
	core.api.files_set(_active, "descending", view.sort == what and not view.descending)
	core.api.files_set(_active, "sort", what)
	_panes[_active].read()


func _clear_over_body() -> void:
	_find = null
	_rename_edit = null
	_rename_err = null
	_deed_edit = null
	_deed_err = null
	_deed_submit = null
	_deed_cancel = null
	_deed_waiting = false
	_deed_modal_sig = ""
	_del_btn_cancel = null
	_del_btn_yes = null
	_del_hint = null
	_over.add_theme_stylebox_override("panel", _over_box_normal)
	for old in _body.get_children():
		_body.remove_child(old)
		old.queue_free()
	var holder := _over.get_parent()
	if holder is Container:
		holder.queue_sort()


func _open_over(mode: String, title: String, drop_old_plan := true) -> void:
	if drop_old_plan and _mode in ["plan", "rename"]:
		core.api.plan_drop()
	if _mode == "deed_delete" and mode != "deed_delete" and mode != "deed_result":
		core.api.files_do(_side, "cancel", "", "")
	_mode = mode
	_clear_over_body()
	_over.visible = true
	var title_lbl := Base._text(Fit.middle(title, 22, _modal_width()), 22, INK)
	_body.add_child(title_lbl)


func _close_over(drop_plan := true) -> void:
	if drop_plan and _mode in ["plan", "rename"]:
		core.api.plan_drop()
	if _mode == "deed_delete":
		core.api.files_do(_side, "cancel", "", "")
	_mode = ""
	_over.visible = false
	_clear_over_body()


func _tool_button(parent: Control, caption: String, tip: String, pressed_cb: Callable) -> Button:
	var btn := Button.new()
	btn.text = caption
	btn.tooltip_text = tip
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 13)
	btn.pressed.connect(pressed_cb)
	parent.add_child(btn)
	return btn


func _update_tools() -> void:
	if _tool_place == null or _panes.size() < 2:
		return
	var view := _panes[_active].view
	var is_open: bool = view.get("open", false)
	var st: String = str(view.get("status", ""))
	var deed: Dictionary = view.get("deed", {})
	var busy_deed: bool = str(deed.get("state", "")) == "working"
	var row := _row()
	var has_row := not row.is_empty()
	var has_target: bool = int(view.get("chosen", 0)) > 0 or has_row
	var can_act: bool = is_open and st in ["ready", "empty", "loading"] and not busy_deed
	var other_open: bool = _panes[1 - _active].view.get("open", false)
	var stick_count: int = int(core.api.carrier().get("count", 0))
	_tool_look.disabled = not is_open or not has_row or str(row.get("kind", "")) != "file"
	_tool_copy.disabled = not is_open or not other_open or not has_target
	_tool_take.disabled = not is_open or not has_target
	_tool_put.disabled = not is_open or stick_count == 0
	_tool_touch.disabled = not can_act
	_tool_mkdir.disabled = not can_act
	_tool_rename.disabled = not can_act or not has_row
	_tool_remove.disabled = not can_act or not has_target


## Пока идёт действие, из папки не уходим: иначе удаление остановится, а его итог потеряется.
func _held(side: int) -> bool:
	if str(core.api.files_view(side, 0, 1).get("deed", {}).get("state", "")) != "working":
		return false
	_deed_notice = STAY
	_deed_notice_tone = AMBER
	_write_deed_bar()
	return true


func _write_deed_bar() -> void:
	if _deed_bar == null or _panes.size() < 2:
		return
	if _deed_notice == STAY and not _panes.any(func(pane: Object) -> bool:
			return str(pane.view.get("deed", {}).get("state", "")) == "working"):
		_deed_notice = ""
	for old in _deed_bar_actions.get_children():
		_deed_bar_actions.remove_child(old)
		old.queue_free()
	if not _deed_notice.is_empty():
		_deed_bar.visible = true
		_deed_bar_text.text = _deed_notice
		_deed_bar_text.add_theme_color_override("font_color", _deed_notice_tone)
		_button(_deed_bar_actions, "×", func() -> void:
			_deed_notice = ""
			_write_deed_bar())
		return
	var deed_side := _active
	var deed: Dictionary = _panes[_active].view.get("deed", {})
	var st: String = str(deed.get("state", ""))
	if st.is_empty() or st == "asking":
		var other := 1 - _active
		var other_deed: Dictionary = _panes[other].view.get("deed", {})
		var ost: String = str(other_deed.get("state", ""))
		if ost in ["working", "failed", "unknown"]:
			deed_side = other
			deed = other_deed
			st = ost
		else:
			_deed_bar.visible = false
			return
	_deed_bar.visible = true
	var hidden_by: String = str(deed.get("hidden_by", ""))
	var place: String = str(deed.get("place", ""))
	var note: String = str(deed.get("note", ""))
	var prefix := ""
	if st == "working" and str(deed.get("what", "")) == "remove" and int(deed.get("count", 0)) > 1:
		note = "Удаляем: %d из %d (ошибок: %d)…" % [int(deed.get("done", 0)), int(deed.get("count", 0)), int(deed.get("failed", 0))]
	if place and deed_side != _active:
		prefix = Fit.middle(place, 14, 240.0) + ": "
	_deed_bar_text.text = prefix + note
	var tone := SOFT
	match st:
		"working":
			tone = GO
		"done":
			tone = AMBER if not hidden_by.is_empty() else DONE
		"unknown":
			tone = AMBER
		"failed":
			tone = STOP
	_deed_bar_text.add_theme_color_override("font_color", tone)
	if hidden_by in ["hidden", "both"]:
		var s := deed_side
		_button(_deed_bar_actions, "Показать скрытые", func() -> void:
			core.api.files_set(s, "hidden", true)
			_panes[s].read()
			_write_deed_bar())
	if hidden_by in ["filter", "both"]:
		var s := deed_side
		_button(_deed_bar_actions, "Сбросить фильтр", func() -> void:
			core.api.files_set(s, "filter", "")
			_panes[s].read()
			_write_deed_bar())
	if st in ["failed", "unknown"] and (deed.get("details", []).size() > 1 or int(deed.get("count", 0)) > 1):
		var s := deed_side
		_button(_deed_bar_actions, "Подробности", func() -> void:
			_side = s
			_deed_what = str(deed.get("what", ""))
			_draw_deed_result(_panes[s].view.get("deed", {})))
	if st in ["done", "failed", "unknown"]:
		var s := deed_side
		_button(_deed_bar_actions, "×", func() -> void:
			core.api.files_do(s, "cancel", "", "")
			_panes[s].read()
			_write_deed_bar())


func _pane_who_text(view: Dictionary, max_w: float) -> String:
	var host: String = str(view.get("host", view.get("address", "")))
	var user: String = str(view.get("user", ""))
	var path: String = str(view.get("path", ""))
	var who := ("%s (%s)" % [host, user]) if host == "Этот компьютер" and user else (("%s @ %s" % [user, host]) if user and host != "Этот компьютер" else host)
	if path:
		var path_w := maxf(max_w - Fit.measure(who + " · ", 15) - 60.0, 140.0)
		return "%s · %s" % [who, Fit.middle(path, 15, path_w)]
	return who


func _open_deed_input(what: String) -> void:
	var view := _panes[_active].view
	if not view.get("open", false):
		return
	var st: String = str(view.get("status", ""))
	if st == "stale":
		_deed_notice = "Связь с сервером потеряна — переподключитесь и повторите"
		_deed_notice_tone = STOP
		_write_deed_bar()
		return
	if st in ["denied", "error"]:
		_deed_notice = "В этой папке нельзя выполнять действия: сначала откройте её без ошибки"
		_deed_notice_tone = STOP
		_write_deed_bar()
		return
	var cur_deed: Dictionary = view.get("deed", {})
	if str(cur_deed.get("state", "")) == "working":
		_deed_notice = "Подождите окончания предыдущего действия в этой панели"
		_deed_notice_tone = AMBER
		_write_deed_bar()
		return
	var row := _row()
	if what == "rename" and row.is_empty():
		return
	_deed_notice = ""
	_write_deed_bar()
	_side = _active
	_deed_what = what
	_deed_key = str(row.get("key", "")) if what == "rename" else ""
	_deed_waiting = false
	var title: String = {"mkdir": "Новая папка", "touch": "Новый пустой файл", "rename": "Переименовать"}.get(what, "Имя")
	_open_over("deed_name", title)
	var rw := clampf(size.x - 240.0, 520.0, 780.0)
	var is_root_pane: bool = str(view.get("id", "")) != "" and str(view.get("user", "")) == "root"
	_wrapped("Где:  " + _pane_who_text(view, rw), ROOT_WARN if is_root_pane else SOFT, 15, rw)
	var initial := ""
	var is_dir := false
	if what == "rename":
		is_dir = str(row.get("kind", "")) == "dir"
		var full_n: String = str(row.get("full_name", row.get("display_name", row.name)))
		var disp_n: String = str(row.get("display_name", row.name))
		_wrapped("Текущее имя:  %s" % Fit.middle(full_n, 15, rw - 130.0), INK, 15, rw)
		if row.get("visually_ambiguous", false) or row.get("invalid_utf8", false) or row.get("control_chars", false):
			var meta := PackedStringArray()
			if row.get("invalid_utf8", false):
				meta.append("не UTF-8 (работа по байтам)")
			if row.get("name_hint", ""):
				meta.append(str(row.name_hint))
			if row.get("tag", ""):
				meta.append(str(row.tag))
			else:
				meta.append("hex=" + _deed_key.left(20))
			_wrapped("⚠ " + " · ".join(meta), AMBER, 13, rw)
		if str(row.get("kind", "")) == "link":
			_wrapped("Переименуется сама символическая ссылка, её цель не изменится.", SOFT, 13, rw)
		initial = disp_n if (row.get("invalid_utf8", false) or row.get("control_chars", false)) else full_n
	_deed_edit = LineEdit.new()
	_deed_edit.custom_minimum_size.x = rw
	_deed_edit.add_theme_font_size_override("font_size", 18)
	_deed_edit.placeholder_text = {"mkdir": "Введите имя новой папки", "touch": "Введите имя нового файла", "rename": "Введите новое имя"}.get(what, "")
	_deed_edit.text = initial
	_deed_edit.text_changed.connect(func(_t: String) -> void:
		if _deed_err and not _deed_waiting:
			_deed_err.text = "")
	_body.add_child(_deed_edit)
	_deed_err = _wrapped("", STOP, 14, rw)
	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	_body.add_child(btns)
	var submit_txt: String = {"mkdir": "Создать папку (Enter)", "touch": "Создать файл (Enter)", "rename": "Переименовать (Enter)"}.get(what, "Применить (Enter)")
	_deed_submit = _button(btns, submit_txt, func() -> void: _submit_deed_name())
	_deed_cancel = _button(btns, "Отмена (Esc)", func() -> void: _close_over())
	_wrapped("Enter  подтвердить    Esc  отменить", DIM, 13, rw)
	var sel_end := _stem_end(initial, is_dir) if what == "rename" else -1
	_focus_deed_edit.call_deferred(sel_end)


func _focus_deed_edit(sel_end := -1) -> void:
	if not is_instance_valid(_deed_edit):
		return
	_deed_edit.grab_focus()
	if sel_end >= 0:
		_deed_edit.select(0, sel_end)
		_deed_edit.caret_column = sel_end
	else:
		_deed_edit.caret_column = _deed_edit.text.length()


func _submit_deed_name() -> void:
	if _mode != "deed_name" or _deed_edit == null or _deed_waiting:
		return
	var res: Dictionary = core.api.files_do(_side, _deed_what, _deed_key, _deed_edit.text)
	if not res.get("ok", false):
		if _deed_err:
			_deed_err.text = str(res.get("note", "Недопустимое имя"))
			_deed_err.add_theme_color_override("font_color", STOP)
		_focus_deed_edit.call_deferred(-1)
		return
	_deed_waiting = true
	_deed_edit.editable = false
	if _deed_submit:
		_deed_submit.disabled = true
	if _deed_cancel:
		_deed_cancel.disabled = true
	if _deed_err:
		_deed_err.text = "Выполняется…"
		_deed_err.add_theme_color_override("font_color", GO)
	_panes[_side].read()
	_sync_deed_modal()


func _ask_delete() -> void:
	var view := _panes[_active].view
	if not view.get("open", false):
		return
	var chosen: int = int(view.get("chosen", 0))
	var row := _row()
	if chosen == 0 and row.is_empty():
		return
	_deed_notice = ""
	var key := "" if chosen > 0 else str(row.get("key", ""))
	var res: Dictionary = core.api.files_do(_active, "remove", key, "")
	if not res.get("ok", false):
		_deed_notice = str(res.get("note", "Не удалось подготовить удаление"))
		_deed_notice_tone = STOP
		_write_deed_bar()
		return
	_side = _active
	_deed_what = "remove"
	_panes[_side].read()
	var deed: Dictionary = _panes[_side].view.get("deed", {})
	if str(deed.get("state", "")) == "asking":
		_draw_delete(deed)
	else:
		_write_deed_bar()


func _draw_delete(deed: Dictionary) -> void:
	var is_root: bool = deed.get("is_root", false)
	var title := "Удалить под root навсегда?" if is_root else "Удалить навсегда?"
	_open_over("deed_delete", title)
	_over.add_theme_stylebox_override("panel", _over_box_root if is_root else _over_box_warn)
	var title_lbl := _body.get_child(0) as Label
	if is_root:
		title_lbl.add_theme_color_override("font_color", ROOT_WARN)
	var dw := clampf(size.x - 200.0, 560.0, 860.0)
	var host: String = str(deed.get("host", ""))
	var user: String = str(deed.get("user", ""))
	var path: String = str(deed.get("path", ""))
	var where_lbl := "Компьютер:  %s" % host if host == "Этот компьютер" else "Сервер:  %s" % host
	_wrapped(where_lbl, INK, 15, dw)
	if is_root:
		var root_badge := PanelContainer.new()
		var rb := Base._box(Color(0.32, 0.08, 0.08, 0.98), 5, 8)
		rb.content_margin_top = 4
		rb.content_margin_bottom = 4
		rb.set_border_width_all(1)
		rb.border_color = ROOT_WARN
		root_badge.add_theme_stylebox_override("panel", rb)
		var rtxt := Base._text("⚠ Учётная запись: root — права администратора на сервере", 15, ROOT_WARN)
		rtxt.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		root_badge.add_child(rtxt)
		_body.add_child(root_badge)
	else:
		_wrapped("Учётная запись:  %s" % user, INK, 15, dw)
	_wrapped("Папка:  %s" % Fit.middle(path, 15, dw - 80.0), SOFT, 15, dw)

	var count: int = int(deed.get("count", 0))
	var f_cnt: int = int(deed.get("files", 0))
	var d_cnt: int = int(deed.get("dirs", 0))
	var l_cnt: int = int(deed.get("links", 0))
	var o_cnt: int = int(deed.get("other", 0))
	var parts := PackedStringArray()
	if f_cnt > 0:
		parts.append(files_word(f_cnt))
	if d_cnt > 0:
		parts.append(dirs_word(d_cnt))
	if l_cnt > 0:
		parts.append(links_word(l_cnt))
	if o_cnt > 0:
		parts.append(other_word(o_cnt))
	if count == 1:
		var details_one: Array = deed.get("details", [])
		var k_ru: String = _kind_ru(str(details_one[0].get("kind", "file"))) if not details_one.is_empty() else "объект"
		_wrapped("К удалению (%s):  %s" % [k_ru, Fit.middle(str(deed.get("name", "")), 16, dw - 180.0)], INK, 16, dw)
	else:
		_wrapped("Выбрано %d: %s" % [count, ", ".join(parts)], INK, 16, dw)

	var details: Array = deed.get("details", [])
	var list_box := PanelContainer.new()
	var lb := Base._box(Color(0.036, 0.044, 0.056, 0.96), 6, 8)
	list_box.add_theme_stylebox_override("panel", lb)
	var scroll := ScrollContainer.new()
	var max_list_h := clampf(size.y * 0.22, 72.0, 210.0)
	var rows_shown := mini(details.size() + (1 if count > details.size() else 0), 8)
	scroll.custom_minimum_size = Vector2(dw - 16.0, minf(float(maxi(rows_shown, 1)) * 24.0 + 8.0, max_list_h))
	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 2)
	vbox.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(vbox)
	for item: Dictionary in details:
		var k: String = str(item.get("kind", "file"))
		var disp: String = str(item.get("full_name", item.get("name", "")))
		var tag_s: String = str(item.get("tag", ""))
		var line_txt := "%s%s  (%s)" % [_kind_icon(k), Fit.middle(disp, 14, dw - 170.0), _kind_ru(k)]
		if tag_s:
			line_txt += "  ⚠ " + tag_s
		var lbl := Base._text(line_txt, 14, AMBER if tag_s else (GO if k == "dir" else (DIM if k == "link" else INK)))
		vbox.add_child(lbl)
	if count > details.size():
		vbox.add_child(Base._text("… и ещё %d" % (count - details.size()), 13, DIM))
	list_box.add_child(scroll)
	_body.add_child(list_box)

	if d_cnt > 0:
		_wrapped("Удаляются только пустые папки. Непустые папки останутся нетронутыми.", SOFT, 13, dw)
	if l_cnt > 0:
		_wrapped("Символические ссылки удаляются сами, без перехода по ним.", SOFT, 13, dw)
	_wrapped("Вернуть удалённое нельзя: корзины нет.", ROOT_WARN if is_root else STOP, 15, dw)

	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 12)
	_body.add_child(btns)
	_del_btn_cancel = _button(btns, "›  Отмена (Esc)", func() -> void: _cancel_delete())
	_del_btn_yes = _button(btns, "Удалить навсегда", func() -> void: _confirm_delete())
	_del_hint = _wrapped("", SOFT, 13, dw)
	_set_del_focus(0)


func _set_del_focus(which: int) -> void:
	_del_focus = clampi(which, 0, 1)
	if _del_btn_cancel:
		_del_btn_cancel.text = "›  Отмена (Esc)" if _del_focus == 0 else "Отмена (Esc)"
		_del_btn_cancel.add_theme_color_override("font_color", INK if _del_focus == 0 else SOFT)
	if _del_btn_yes:
		_del_btn_yes.text = "›  Удалить навсегда" if _del_focus == 1 else "Удалить навсегда"
		_del_btn_yes.add_theme_color_override("font_color", ROOT_WARN if _del_focus == 1 else STOP)
	if _del_hint:
		if _del_focus == 0:
			_del_hint.text = "Enter  отменить (по умолчанию)    ← → / Tab  перейти к кнопке удаления    Esc  отмена"
			_del_hint.add_theme_color_override("font_color", SOFT)
		else:
			_del_hint.text = "Enter / Пробел  подтвердить удаление навсегда    ← → / Tab  вернуться к отмене    Esc  отмена"
			_del_hint.add_theme_color_override("font_color", ROOT_WARN)


func _cancel_delete() -> void:
	core.api.files_do(_side, "cancel", "", "")
	_close_over()
	_panes[_side].read()
	_write_deed_bar()


func _confirm_delete() -> void:
	if _mode != "deed_delete":
		return
	var res: Dictionary = core.api.files_do(_side, "confirm", "", "")
	_panes[_side].read()
	var deed: Dictionary = _panes[_side].view.get("deed", {})
	if not res.get("ok", false):
		_draw_deed_result(deed if not deed.is_empty() else {"what": "remove", "state": "failed", "note": str(res.get("note", "Удаление отменено")), "details": []})
		return
	_draw_deed_result(deed)
	_sync_deed_modal()


func _deed_sig(deed: Dictionary) -> String:
	return "%s|%s|%d|%d|%d|%s" % [
		str(deed.get("id", 0)),
		str(deed.get("state", "")),
		int(deed.get("done", 0)),
		int(deed.get("failed", 0)),
		deed.get("details", []).size(),
		str(deed.get("note", "")),
	]


func _draw_deed_result(deed: Dictionary) -> void:
	var st: String = str(deed.get("state", ""))
	var what: String = str(deed.get("what", _deed_what))
	var title := "Удаление"
	if st == "working":
		title = "Удаляем…"
	elif st == "unknown":
		title = "Итог неизвестен"
	elif what == "remove":
		title = "Итог удаления"
	else:
		title = "Итог действия"
	_open_over("deed_result", title, false)
	_deed_modal_sig = _deed_sig(deed)
	var rw := clampf(size.x - 200.0, 560.0, 860.0)
	var place: String = str(deed.get("place", ""))
	if place:
		_wrapped(Fit.middle(place, 14, rw), SOFT, 14, rw)
	var count: int = int(deed.get("count", 0))
	var done_cnt: int = int(deed.get("done", 0))
	var fail_cnt: int = int(deed.get("failed", 0))
	if st == "working":
		_wrapped("Выполнено %d из %d%s…" % [done_cnt, count, (" (ошибок: %d)" % fail_cnt) if fail_cnt > 0 else ""], GO, 16, rw)
		if count > 1:
			var btns := HBoxContainer.new()
			btns.add_theme_constant_override("separation", 8)
			_body.add_child(btns)
			_button(btns, "Остановить оставшиеся", func() -> void: core.api.files_do(_side, "cancel", "", ""))
		return
	var tone := AMBER if st == "unknown" else (DONE if st == "done" and fail_cnt == 0 else STOP)
	_wrapped(str(deed.get("note", "")), tone, 15, rw)
	var details: Array = deed.get("details", [])
	if not details.is_empty():
		var list_box := PanelContainer.new()
		var lb := Base._box(Color(0.036, 0.044, 0.056, 0.96), 6, 8)
		list_box.add_theme_stylebox_override("panel", lb)
		var scroll := ScrollContainer.new()
		var max_list_h := clampf(size.y * 0.28, 84.0, 260.0)
		scroll.custom_minimum_size = Vector2(rw - 16.0, minf(float(mini(details.size(), 9)) * 24.0 + 10.0, max_list_h))
		var vbox := VBoxContainer.new()
		vbox.add_theme_constant_override("separation", 3)
		vbox.size_flags_horizontal = SIZE_EXPAND_FILL
		scroll.add_child(vbox)
		for item: Dictionary in details:
			var ok_it: bool = item.get("ok", false)
			var nm: String = str(item.get("full_name", item.get("name", "")))
			var nt: String = str(item.get("note", ""))
			var mark := "✓ " if ok_it else "✗ "
			var line_txt := mark + Fit.middle(nm, 14, rw * 0.42) + (" — " + nt if nt else "")
			var lbl := Base._text(line_txt, 14, DONE if ok_it else STOP)
			lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			lbl.custom_minimum_size.x = rw - 40.0
			vbox.add_child(lbl)
		list_box.add_child(scroll)
		_body.add_child(list_box)
	if count > details.size() and not details.is_empty():
		_wrapped("Показано записей: %d из %d (удалено: %d, ошибок: %d)." % [details.size(), count, done_cnt, fail_cnt], DIM, 13, rw)
	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	_body.add_child(btns)
	_button(btns, "Закрыть (Esc)", func() -> void: _close_over())
	_wrapped("Esc / Enter  закрыть", DIM, 13, rw)


func _sync_deed_modal() -> void:
	var deed: Dictionary = _panes[_side].view.get("deed", {})
	var st: String = str(deed.get("state", ""))
	if _mode == "deed_name":
		if not _deed_waiting:
			return
		if st == "done":
			_deed_waiting = false
			_close_over()
			_write_deed_bar()
		elif st == "failed":
			_deed_waiting = false
			if is_instance_valid(_deed_edit):
				_deed_edit.editable = true
			if is_instance_valid(_deed_submit):
				_deed_submit.disabled = false
			if is_instance_valid(_deed_cancel):
				_deed_cancel.disabled = false
			if is_instance_valid(_deed_err):
				_deed_err.text = str(deed.get("note", "Не удалось выполнить"))
				_deed_err.add_theme_color_override("font_color", STOP)
			_focus_deed_edit.call_deferred(-1)
		elif st == "unknown":
			_deed_waiting = false
			_draw_deed_result(deed)
	elif _mode == "deed_delete":
		if st.is_empty() or st == "done":
			_close_over()
			_write_deed_bar()
		elif st in ["working", "failed", "unknown"]:
			_draw_deed_result(deed)
	elif _mode == "deed_result":
		if st == "done" and int(deed.get("failed", 0)) == 0 and str(deed.get("what", "")) == "remove":
			_close_over()
			_write_deed_bar()
		elif st in ["working", "failed", "unknown", "done"]:
			if _deed_sig(deed) != _deed_modal_sig:
				_draw_deed_result(deed)
		else:
			_close_over()


func _line(text: String, color := SOFT, px := 16) -> Label:
	var label := Base._text(text, px, color)
	_body.add_child(label)
	return label


func _wrapped(text: String, color := SOFT, px := 15, max_w := -1.0) -> Label:
	var label := Base._text(text, px, color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = max_w if max_w > 0.0 else _modal_width()
	_body.add_child(label)
	return label


func _button(parent: Control, caption: String, pressed_cb: Callable, disabled_now := false) -> Button:
	var btn := Button.new()
	btn.text = caption
	btn.disabled = disabled_now
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 14)
	btn.pressed.connect(pressed_cb)
	parent.add_child(btn)
	return btn


## Этот компьютер, его диски и серверы, к которым сейчас есть соединение.
func choose_place() -> void:
	_places = [{"id": "", "title": "Этот компьютер"}]
	if OS.has_feature("windows"):
		for k in DirAccess.get_drive_count():
			_places.append({"id": "", "path": DirAccess.get_drive_name(k) + "/", "title": "Этот компьютер · диск " + DirAccess.get_drive_name(k)})
	for record: Dictionary in hub.profiles:
		if link.sessions.has(record.id):
			_places.append({"id": record.id, "title": "%s · %s" % [record.name, record.address]})
	_at = 0
	for k in _places.size():
		if _places[k].id != "" and _places[k].id == _panes[_active].view.get("id", ""):
			_at = k
	_draw_places()


func _draw_places() -> void:
	_open_over("places", "Что показать в этой панели")
	var mw := clampf(_modal_width(), 500.0, 760.0)
	for k in _places.size():
		var title := Fit.middle(str(_places[k].title), 18, mw - 24.0)
		var label := _line(("›  " if k == _at else "    ") + title, INK if k == _at else SOFT, 18)
		label.mouse_filter = MOUSE_FILTER_STOP
		label.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				_at = k
				_take_place.call_deferred())
	if not _places.any(func(item: Dictionary) -> bool: return item.id != ""):
		_line("Серверы появятся здесь после входа на них", DIM)
	_line("↑ ↓  выбрать    Enter  открыть    Esc  закрыть", DIM, 14)


func _take_place() -> void:
	var place := _places[_at]
	_close_over()
	if _held(_active):
		return
	_panes[_active].first = 0
	core.api.files_open(_active, place.id, place.get("path", ""))
	_panes[_active].read()


func _look(row: Dictionary) -> void:
	_preview_meta = row.duplicate()
	core.api.files_preview(_active, row.key)
	_side = _active
	_open_over("text", str(row.get("display_name", row.name)))
	_show_text()


func _show_text() -> void:
	var data: Dictionary = core.api.files_text(_side)
	var title: String = (_body.get_child(0) as Label).text
	for old in _body.get_children().slice(1):
		_body.remove_child(old)
		old.queue_free()
	var mw := _modal_width()
	if _preview_meta.get("visually_ambiguous", false) or _preview_meta.get("invalid_utf8", false) or _preview_meta.get("control_chars", false):
		var meta_parts := PackedStringArray()
		if _preview_meta.get("name_hint", ""):
			meta_parts.append(str(_preview_meta.name_hint))
		if _preview_meta.get("tag", ""):
			meta_parts.append(str(_preview_meta.tag))
		else:
			meta_parts.append("hex=" + str(_preview_meta.get("key", "")).left(24))
		_wrapped("⚠ " + " · ".join(meta_parts), AMBER, 14, mw)
	match data.get("state", ""):
		"ready":
			if data.get("empty", false):
				_line("Файл пуст (0 Б).", SOFT, 16)
				_line("Только чтение    Esc  закрыть", DIM, 14)
			else:
				var label := RichTextLabel.new()
				label.bbcode_enabled = false
				label.text = data.text
				label.custom_minimum_size = Vector2(minf(size.x - 220.0, 1080.0), clampf(size.y - 330.0, 200.0, 700.0))
				label.add_theme_font_override("normal_font", Page.mono())
				label.add_theme_font_size_override("normal_font_size", 16)
				label.add_theme_color_override("default_color", INK)
				label.selection_enabled = true
				_body.add_child(label)
				var fsize: int = int(data.get("size", -1))
				var shown_b: int = int(data.get("shown_bytes", -1))
				var head_note := ""
				if data.get("cut", false):
					head_note = ("Показано начало файла (%s из %s). " % [amount(shown_b), amount(fsize)]) if fsize >= 0 and shown_b >= 0 else "Показано начало файла. "
				elif fsize >= 0:
					head_note = "%s · " % amount(fsize)
				_line(head_note + "Только чтение    Esc  закрыть", DIM, 14)
		"binary":
			var bsize: int = int(data.get("size", -1))
			_line("Двоичный файл (%s), текстовый просмотр недоступен." % (amount(bsize) if bsize >= 0 else "размер неизвестен"), SOFT, 16)
			var hex_sample: String = data.get("hex", "")
			if hex_sample:
				var hex_lbl := _wrapped("Начало (hex): " + hex_sample.left(192), DIM, 13, minf(mw, 780.0))
				hex_lbl.add_theme_font_override("font", Page.mono())
			_line("Только чтение    Esc  закрыть", DIM, 14)
		"loading":
			_line("Читаем…    Esc  закрыть")
		_:
			_wrapped("Файл не прочитан: %s    Esc  закрыть" % data.get("error", "нет ответа"), STOP, 16, minf(mw, 720.0))
	(_body.get_child(0) as Label).text = title


## Отмеченное, а без отметок файл под курсором, попадает на флешку.
func take() -> bool:
	var view := _panes[_active].view
	if not view.get("open", false):
		return false
	var marked: bool = int(view.chosen) > 0
	if not marked:
		core.api.files_pick(_active, int(view.cursor), "one")
	var done: Dictionary = core.api.carrier_take(_active)
	core.api.files_pick(_active, 0, "none")
	_panes[_active].read()
	_write()
	if int(done.count) == 0:
		_stick.text = "На флешку не легло ничего: копируются только обычные файлы, без папок и ссылок"
	elif int(done.skipped) > 0:
		_stick.text += " · пропущено %d, это не обычные файлы" % int(done.skipped)
	return int(done.count) > 0


## План: обе стороны, пользователь, хост, путь, размер и решения для конфликтов.
## До подтверждения и перепроверки на сервере ничего не меняется.
func put(side: int) -> void:
	_side = side
	_at = -1
	core.api.plan(side)
	_draw_plan()


func _fmt_endpoint(ep: Dictionary, fallback_addr: String, fallback_path: String, max_w: float) -> String:
	var host: String = ep.get("host", "")
	var user: String = ep.get("user", "")
	var path: String = ep.get("path", "")
	if host.is_empty():
		host = fallback_addr
	if path.is_empty():
		path = fallback_path
	var who := ("%s (%s)" % [host, user]) if host == "Этот компьютер" and user else (("%s @ %s" % [user, host]) if user and host != "Этот компьютер" else host)
	if path:
		var path_w := maxf(max_w - Fit.measure(who + " · ", 15) - 90.0, 140.0)
		return "%s · %s" % [who, Fit.middle(path, 15, path_w)]
	return who


func _ways_for(item: Dictionary) -> Array[String]:
	var ways: Array[String] = ["skip"]
	if item.get("can_keep", false):
		ways.append("keep")
	ways.append("rename")
	if item.get("can_replace", false):
		ways.append("replace")
	return ways


func _draw_plan() -> void:
	_plan = core.api.plan_state()
	var plan := _plan
	var pstate: String = plan.get("state", "")
	if pstate == "started" or (pstate.is_empty() and _mode == "plan"):
		_close_over(true)
		_write()
		return
	_open_over("plan", "Скопировать файлы", false)
	var mw := _modal_width()
	var stick: Dictionary = core.api.carrier()
	var view := _panes[_side].view
	var from_ep: Dictionary = plan.get("from", {})
	var to_ep: Dictionary = plan.get("to", {})
	_line("Откуда:  " + _fmt_endpoint(from_ep, str(stick.get("address", "")), str(stick.get("path", "")), mw), INK, 15)
	_line("Куда:    " + _fmt_endpoint(to_ep, str(view.get("address", "")), str(view.get("path", "")), mw), INK, 15)
	if str(plan.get("error", "")):
		_wrapped(str(plan.error), STOP, 15, mw)
		_line("Esc  закрыть", DIM, 14)
		return
	if pstate == "asking":
		_line("Смотрим, что уже есть в папке назначения…", SOFT, 15)
		_line("Esc  отменить", DIM, 14)
		return
	var checking: bool = pstate == "checking" or plan.get("checking", false)
	var notice: String = plan.get("notice", "")
	if checking:
		_wrapped("Проверяем актуальность папки назначения перед копированием…", GO, 15, mw)
	elif notice:
		_wrapped("⚠ " + notice, STOP, 15, mw)
	var items: Array = plan.get("items", [])
	if _at < 0 or _at >= items.size():
		_at = 0
		for k in items.size():
			if items[k].get("stale", false) or (items[k].taken and str(items[k].choice).is_empty()):
				_at = k
				break
	elif notice and not checking:
		# После возврата из перепроверки переводим курсор на первый устаревший элемент.
		for k in items.size():
			if items[k].get("stale", false) or not items[k].get("resolved", true):
				_at = k
				break
	var clash: bool = items.any(func(item: Dictionary) -> bool: return item.taken or item.get("stale", false))
	_line("%s, %s. Свободно: %s" % [files_word(items.size()), amount(plan.need), amount(plan.free) if int(plan.free) >= 0 else "неизвестно (сервер не сообщил)"], SOFT, 15)
	if plan.get("short", false):
		_wrapped("Места не хватает. Пропустите часть файлов или освободите место.", STOP, 15, mw)
	var max_rows := 9 if size.y < 820.0 else 12
	var from_i := clampi(_at - max_rows / 2, 0, maxi(items.size() - max_rows, 0))
	var name_w := mw * 0.36
	var target_w := mw * 0.32
	for k in range(from_i, mini(from_i + max_rows, items.size())):
		var item: Dictionary = items[k]
		var amb_mark := " ⚠" if (item.get("visually_ambiguous", false) or item.get("invalid_utf8", false) or item.get("control_chars", false)) else ""
		var words := "%s%s%s   %s" % ["›  " if k == _at else "    ", Fit.middle(str(item.name), 15, name_w), amb_mark, amount(item.size)]
		var ch: String = item.get("choice", "")
		var ctxt: String = item.get("conflict_text", "имя занято")
		var is_stale: bool = item.get("stale", false)
		var color := SOFT
		if is_stale:
			var sreason: String = str(item.get("stale_reason", ctxt))
			words += "   ⚠ %s" % Fit.middle(sreason, 15, target_w * 1.4)
			color = STOP
		elif item.taken or not ch.is_empty():
			if ch == "rename":
				var label_head := (ctxt + " → ") if ctxt else "→ "
				words += "   %s%s" % [label_head, Fit.middle(str(item.new_name), 15, target_w)]
				color = GO if k == _at else INK
			elif ch == "replace":
				words += "   %s — ЗАМЕНИТЬ" % ctxt
				color = AMBER
			elif ch == "skip":
				words += "   %s — пропустить" % (ctxt if ctxt else "файл")
				color = DIM if k != _at else SOFT
			elif ch == "keep":
				words += "   под исходным именем"
				color = DONE if k == _at else SOFT
			else:
				words += "   %s — %s" % [ctxt if ctxt else "конфликт", CHOICES.get(ch, "что делать?")]
				color = STOP
		elif k == _at:
			color = INK
		var row_lbl := _line(words, color, 15)
		row_lbl.mouse_filter = MOUSE_FILTER_STOP
		var idx := k
		row_lbl.gui_input.connect(func(event: InputEvent) -> void:
			if checking:
				return
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				_at = idx
				_draw_plan.call_deferred())
	if items.size() > max_rows:
		_line("    … всего %d" % items.size(), DIM, 14)
	if _at >= 0 and _at < items.size():
		var sel: Dictionary = items[_at]
		if sel.get("visually_ambiguous", false) or sel.get("invalid_utf8", false) or sel.get("control_chars", false) or str(sel.get("full_name", "")).length() > 56:
			var info_parts := PackedStringArray([Fit.middle(str(sel.get("full_name", sel.name)), 13, mw * 0.55)])
			if sel.get("name_hint", ""):
				info_parts.append(str(sel.name_hint))
			if sel.get("tag", ""):
				info_parts.append(str(sel.tag))
			_wrapped("⚠ Выбрано: " + " · ".join(info_parts), AMBER, 13, mw)
	var controls := HBoxContainer.new()
	controls.add_theme_constant_override("separation", 8)
	_body.add_child(controls)
	_button(controls, "Своё имя (N)", func() -> void: _open_rename(), checking or items.is_empty())
	_button(controls, "Копировать (Enter)", func() -> void: _confirm_plan_start(), checking or not plan.get("ready", false))
	_button(controls, "Отмена (Esc)", func() -> void: _close_over(), false)
	if checking:
		_wrapped("Идёт проверка назначения…   Esc  отменить", DIM, 13, mw)
	else:
		var hint_plan := "Enter  копировать    ↑ ↓  файл    ← →  способ    N  своё имя    A  ко всем спорным    Esc  отменить" if clash else "Enter  копировать    ↑ ↓  файл    N  своё имя    Esc  отменить"
		_wrapped(hint_plan, GO if plan.get("ready", false) else DIM, 13, mw)
	if items.any(func(item: Dictionary) -> bool: return item.get("choice", "") == "replace"):
		_wrapped("Прежние файлы с отмеченными именами будут заменены без возможности вернуть.", AMBER, 13, mw)


func _confirm_plan_start(by_key := false) -> void:
	if _mode != "plan":
		return
	_plan = core.api.plan_state()
	if not _plan.get("ready", false) or _plan.get("checking", false):
		_draw_plan()
		return
	if core.api.plan_start():
		# При быстром ответе второй Enter уже попадает в панель под диалогом.
		if by_key:
			_ignore_enter_until = Time.get_ticks_msec() + 220
		_draw_plan()


## Открывает ввод своего имени для выбранного файла в плане (не меняя исходник и не сбрасывая план).
func _open_rename() -> void:
	var items: Array = _plan.get("items", [])
	if _at < 0 or _at >= items.size() or _plan.get("checking", false):
		return
	var item: Dictionary = items[_at]
	_open_over("rename", "Новое имя для копии", false)
	var rw := clampf(size.x - 240.0, 520.0, 780.0)
	_wrapped("Исходный файл (не изменится): %s" % Fit.middle(str(item.get("full_name", item.name)), 15, rw - 240.0), SOFT, 15, rw)
	if item.get("visually_ambiguous", false) or item.get("invalid_utf8", false) or item.get("control_chars", false):
		var meta := PackedStringArray()
		if item.get("name_hint", ""):
			meta.append(str(item.name_hint))
		if item.get("tag", ""):
			meta.append(str(item.tag))
		_wrapped("⚠ " + " · ".join(meta), AMBER, 13, rw)
	_rename_edit = LineEdit.new()
	_rename_edit.custom_minimum_size.x = rw
	_rename_edit.add_theme_font_size_override("font_size", 18)
	var initial: String = str(item.get("new_name", "")) if item.get("choice", "") == "rename" else str(item.get("name", ""))
	_rename_edit.text = initial
	_rename_edit.text_changed.connect(func(_t: String) -> void:
		if _rename_err:
			_rename_err.text = "")
	_body.add_child(_rename_edit)
	_rename_err = _wrapped("", STOP, 14, rw)
	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	_body.add_child(btns)
	_button(btns, "Применить (Enter)", func() -> void: _submit_rename())
	_button(btns, "Назад к плану (Esc)", func() -> void: _draw_plan())
	_wrapped("Enter  применить новое имя    Esc  вернуться к плану без изменений", DIM, 13, rw)
	_rename_edit.grab_focus.call_deferred()
	_rename_edit.caret_column = _rename_edit.text.length()


func _submit_rename() -> void:
	if _mode != "rename" or _rename_edit == null:
		return
	var res: Dictionary = core.api.plan_rename(_at, _rename_edit.text)
	if res.get("ok", false):
		_draw_plan()
	else:
		if _rename_err:
			_rename_err.text = str(res.get("error", "Недопустимое имя файла"))
		_rename_edit.grab_focus.call_deferred()


## Решение для занятого или устаревшего имени. Замену папки, ссылки или самого файла план не разрешает.
func _decide(by: int, every := false) -> void:
	var items: Array = _plan.get("items", [])
	if _at < 0 or _at >= items.size() or _plan.get("checking", false):
		return
	var item: Dictionary = items[_at]
	if not item.taken and not item.get("stale", false):
		return
	if every:
		var chosen_way: String = item.get("choice", "")
		if chosen_way.is_empty():
			return
		for k in items.size():
			if k != _at and (items[k].taken or items[k].get("stale", false)):
				core.api.plan_choose(k, chosen_way)
	else:
		var ways := _ways_for(item)
		var cur: String = item.get("choice", "")
		var way := ways.find(cur) if cur else (-1 if by > 0 else ways.size())
		for _n in ways.size():
			way = posmod(way + by, ways.size())
			if core.api.plan_choose(_at, ways[way]):
				break
	_draw_plan()


func _search() -> void:
	_open_over("find", "Поиск в этой папке")
	_find = LineEdit.new()
	_find.custom_minimum_size.x = minf(480.0, _modal_width())
	_find.add_theme_font_size_override("font_size", 18)
	_find.text = _panes[_active].view.filter
	_find.text_changed.connect(func(text: String) -> void:
		core.api.files_set(_active, "filter", text)
		_panes[_active].read())
	_body.add_child(_find)
	_line("Enter  оставить фильтр    Esc  убрать фильтр", DIM, 14)
	_find.grab_focus.call_deferred()
	_find.caret_column = _find.text.length()


func _transfer(action: String) -> void:
	for item: Dictionary in core.api.transfers():
		var over: bool = not item.active and int(item.stuck) == 0
		core.api.transfer_do(item.id, "drop" if over and action == "cancel" else action)
	_write()


## Клавиши менеджера не доходят до мира.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	if _mode in ["find", "rename"] and not event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_ESCAPE]:
		return
	if _mode == "deed_name" and not _deed_waiting and not event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_ESCAPE]:
		return
	get_viewport().set_input_as_handled()
	if not event.pressed:
		return
	match _mode:
		"":
			if event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
				if event.echo or Time.get_ticks_msec() < _ignore_enter_until:
					return
			else:
				_ignore_enter_until = 0
			_keys(event)
		"find":
			if event.keycode == KEY_ESCAPE:
				core.api.files_set(_active, "filter", "")
			_close_over()
			_panes[_active].read()
			_write_deed_bar()
		"rename":
			if event.keycode == KEY_ESCAPE:
				_draw_plan()
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
				_submit_rename()
		"deed_name":
			if _deed_waiting:
				return
			if event.keycode == KEY_ESCAPE:
				_close_over()
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
				_ignore_enter_until = Time.get_ticks_msec() + 220
				_submit_deed_name()
		"deed_delete":
			if event.echo:
				return
			if event.keycode == KEY_ESCAPE:
				_cancel_delete()
			elif event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_TAB, KEY_BACKTAB]:
				_set_del_focus(1 - _del_focus)
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
				_ignore_enter_until = Time.get_ticks_msec() + 220
				if _del_focus == 1:
					_confirm_delete()
				else:
					_cancel_delete()
			elif event.keycode == KEY_SPACE and _del_focus == 1:
				_confirm_delete()
		"deed_result":
			var d: Dictionary = _panes[_side].view.get("deed", {})
			if str(d.get("state", "")) == "working":
				return
			if event.keycode in [KEY_ESCAPE, KEY_ENTER, KEY_KP_ENTER] and not event.echo:
				_ignore_enter_until = Time.get_ticks_msec() + 220
				_close_over()
		"places":
			if event.keycode in [KEY_UP, KEY_DOWN]:
				_at = posmod(_at + (1 if event.keycode == KEY_DOWN else -1), _places.size())
				_draw_places()
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
				_take_place()
			elif event.keycode in [KEY_ESCAPE, KEY_F2]:
				_close_over()
		"plan":
			if event.keycode == KEY_ESCAPE:
				_close_over()
			elif _plan.get("checking", false):
				return
			elif event.keycode in [KEY_UP, KEY_DOWN] and not _plan.get("items", []).is_empty():
				_at = clampi(_at + (1 if event.keycode == KEY_DOWN else -1), 0, _plan.items.size() - 1)
				_draw_plan()
			elif event.keycode in [KEY_LEFT, KEY_RIGHT] and not _plan.get("items", []).is_empty():
				_decide(1 if event.keycode == KEY_RIGHT else -1)
			elif (event.physical_keycode == KEY_N or event.keycode == KEY_F2) and not event.echo and not _plan.get("items", []).is_empty():
				_open_rename()
			elif event.physical_keycode == KEY_A and not event.echo and not _plan.get("items", []).is_empty():
				_decide(0, true)
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
				_confirm_plan_start(true)
		_:
			if event.keycode in [KEY_ESCAPE, KEY_ENTER, KEY_F3]:
				_close_over()


func _keys(event: InputEventKey) -> void:
	var api: RefCounted = core.api
	var pane := _panes[_active]
	var view := pane.view
	var ready: bool = view.get("open", false)
	var cursor: int = int(view.get("cursor", 0))
	match event.keycode:
		KEY_ESCAPE:
			open(false)
			return
		KEY_TAB, KEY_BACKTAB:
			focus(1 - _active)
			return
		KEY_F2:
			choose_place()
			return
		KEY_F7:
			if ready:
				if event.shift_pressed:
					if not event.echo:
						_open_deed_input("mkdir")
				else:
					put(_active)
			return
		KEY_F8:
			_transfer("pause" if event.shift_pressed else "go")
			return
		KEY_F9:
			_transfer("cancel")
			return
	if not ready:
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
			choose_place()
		return
	match event.keycode:
		KEY_UP, KEY_DOWN, KEY_PAGEUP, KEY_PAGEDOWN, KEY_HOME, KEY_END:
			var by: int = {KEY_UP: -1, KEY_DOWN: 1, KEY_PAGEUP: -pane.fits(), KEY_PAGEDOWN: pane.fits(), KEY_HOME: -MANY, KEY_END: MANY}[event.keycode]
			var to := clampi(cursor + by, 0, maxi(int(view.total) - 1, 0))
			if event.shift_pressed:
				api.files_pick(_active, to, "range")
			api.files_cursor(_active, to)
		KEY_LEFT:
			if event.alt_pressed and not _held(_active):
				api.files_back(_active)
		KEY_ENTER, KEY_KP_ENTER:
			enter()
		KEY_BACKSPACE:
			if not _held(_active):
				api.files_up(_active)
		KEY_SPACE, KEY_INSERT:
			api.files_pick(_active, cursor, "toggle")
			api.files_cursor(_active, mini(cursor + 1, maxi(int(view.total) - 1, 0)))
		KEY_F3:
			if not _row().is_empty():
				_look(_row())
		KEY_F4:
			if event.shift_pressed and not event.echo:
				_open_deed_input("touch")
		KEY_F5:
			if not event.shift_pressed and _panes[1 - _active].view.get("open", false) and take():
				put(1 - _active)
		KEY_F6:
			if event.shift_pressed:
				if not event.echo:
					_open_deed_input("rename")
			else:
				take()
		KEY_DELETE:
			if not event.echo:
				_ask_delete()
		KEY_SLASH, KEY_KP_DIVIDE:
			_search()
		_:
			if event.ctrl_pressed and event.physical_keycode == KEY_A:
				api.files_pick(_active, cursor, "all")
			elif event.ctrl_pressed and event.physical_keycode == KEY_R:
				api.files_refresh(_active)
			elif event.ctrl_pressed and event.physical_keycode == KEY_F:
				_search()
			elif event.physical_keycode == KEY_PERIOD and event.ctrl_pressed:
				api.files_set(_active, "hidden", not view.hidden)
			elif event.physical_keycode == KEY_SLASH:
				_search()
	pane.read()
	_update_tools()
	_write_deed_bar()
