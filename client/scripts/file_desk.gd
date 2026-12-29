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
const DONE := Color(0.42, 0.90, 0.66)
const ROW := 27.0
const LETTERS := 16
const HINT := "Tab  панель    Enter  открыть    Backspace  выше    Alt+←  назад    Пробел  отметить    F3  просмотр    F5  копировать    F6  на флешку    F7  выложить    /  фильтр    Ctrl+.  скрытые    F2  место    Esc  закрыть"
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
var _over: PanelContainer
var _body: VBoxContainer
## Что открыто поверх панелей: "", places, plan, rename, text или find.
var _mode := ""
var _plan := {}
var _ignore_enter_until := 0
var _at := 0
var _side := 0
var _find: LineEdit
var _rename_edit: LineEdit
var _rename_err: Label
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
		if view.get("hidden", false):
			head_title += " · скрытые"
		var total: int = int(view.get("total", 0))
		var total_all: int = int(view.get("total_entries", total))
		var counter := ("отмечено %d" % int(view.chosen)) if int(view.chosen) > 0 else (
			("%d из %d" % [total, total_all]) if total != total_all else ("всего %d" % total)
		)
		_say(head_title, 14, 2, wide * 0.72, INK, false, 18)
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
			_say("Ссылка (только просмотр): %s → %s" % [cur.get("display_name", cur.name), cur.get("target", "")], 14, fy, wide, DIM, false, 13)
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
	var box := Base._box(Color(0.055, 0.070, 0.088, 0.99), 8, 20)
	box.set_border_width_all(1)
	box.border_color = Color(0.24, 0.32, 0.40)
	_over.add_theme_stylebox_override("panel", box)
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
	if id and (path or now.get("id", "") != id or not now.get("open", false) or now.get("status", "") in ["stale", "error"]):
		_panes[1].first = 0
		api.files_open(1, id, path)
	_active = 1 if id else 0
	open(true)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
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


func _on_files(data: Dictionary) -> void:
	if not visible:
		return
	if data.side >= 0:
		_panes[data.side].read()
		if _mode == "text" and data.side == _side:
			_show_text()
	else:
		_write()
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
	var tail := count % 100
	if tail >= 11 and tail <= 14:
		return "%d файлов" % count
	return "%d %s" % [count, {1: "файл", 2: "файла", 3: "файла", 4: "файла"}.get(tail % 10, "файлов")]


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
	for old in _body.get_children():
		_body.remove_child(old)
		old.queue_free()
	_over.reset_size()


func _open_over(mode: String, title: String, drop_old_plan := true) -> void:
	if drop_old_plan and _mode in ["plan", "rename"]:
		core.api.plan_drop()
	_mode = mode
	_clear_over_body()
	_over.visible = true
	var title_lbl := Base._text(Fit.middle(title, 22, _modal_width()), 22, INK)
	_body.add_child(title_lbl)


func _close_over(drop_plan := true) -> void:
	if drop_plan and _mode in ["plan", "rename"]:
		core.api.plan_drop()
	_mode = ""
	_over.visible = false
	_clear_over_body()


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
		"rename":
			if event.keycode == KEY_ESCAPE:
				_draw_plan()
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
				_submit_rename()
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
			if event.alt_pressed:
				api.files_back(_active)
		KEY_ENTER, KEY_KP_ENTER:
			enter()
		KEY_BACKSPACE:
			api.files_up(_active)
		KEY_SPACE, KEY_INSERT:
			api.files_pick(_active, cursor, "toggle")
			api.files_cursor(_active, mini(cursor + 1, maxi(int(view.total) - 1, 0)))
		KEY_F3:
			if not _row().is_empty():
				_look(_row())
		KEY_F5:
			if _panes[1 - _active].view.get("open", false) and take():
				put(1 - _active)
		KEY_F6:
			take()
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
