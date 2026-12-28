extends Control
## Файлы: две панели, флешка и ход копирования. Панель показывает папку этого компьютера или сервера, к которому есть соединение.
## Чтение ничего не меняет. Копирование начинается только после плана, где видны откуда, куда, сколько и занятые имена.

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
const HINT := "Tab  панель    Enter  открыть    Backspace  выше    Пробел  отметить    F3  посмотреть    F5  копировать напротив    F6  на флешку    F7  выложить    /  поиск    F2  место    Esc  закрыть"
const SORTS := [["name", "Имя"], ["size", "Размер"], ["modified", "Изменён"]]
const CHOICES := {"": "что делать?", "skip": "пропустить", "rename": "под именем", "replace": "заменить"}
const WAYS := ["skip", "rename", "replace"]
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
## Что открыто поверх панелей: "", places, plan, text или find.
var _mode := ""
var _plan := {}
var _at := 0
var _side := 0
var _find: LineEdit
var _resume := false
var _places: Array[Dictionary] = []


## Список одной панели. Рисует только видимые строки.
class Pane extends Control:
	var desk: Control
	var side := 0
	var view := {}
	var first := 0

	func fits() -> int:
		return maxi(int((size.y - ROW * 3.0) / ROW), 1)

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
		var shown := Fit.middle(text, px, wide)
		if right:
			x += wide - Fit.measure(shown, px)
		draw_string(ThemeDB.fallback_font, Vector2(x, y + ROW * 0.5 + px * 0.36), shown, HORIZONTAL_ALIGNMENT_LEFT, -1, px, color)

	func _draw() -> void:
		var mine: bool = desk._active == side
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.050, 0.062, 0.078))
		draw_rect(Rect2(0, 0, size.x, ROW * 2.0), Color(0.12, 0.165, 0.21) if mine else Color(0.075, 0.092, 0.112))
		draw_rect(Rect2(0, 0, 4, ROW * 2.0), Color(1.0, 0.84, 0.60) if mine else Color(0.075, 0.092, 0.112))
		var wide := size.x - 24.0
		if not view.get("open", false):
			_say("Место не выбрано", 14, 2, wide, INK, false, 18)
			_say("F2 — выбрать компьютер или сервер", 14, ROW, wide, SOFT)
			return
		_say(view.address, 14, 2, wide * 0.72, INK, false, 18)
		_say(("отмечено %d" % view.chosen) if view.chosen else "всего %d" % view.total, 14 + wide * 0.72, 2, wide * 0.28, AMBER if view.chosen else DIM, true)
		_say(view.path + ("   поиск: " + view.filter if view.filter else ""), 14, ROW, wide, GO if view.filter else SOFT)
		var name_wide := wide * 0.60
		for k in SORTS.size():
			var x: float = [14.0, 14.0 + name_wide, 14.0 + wide * 0.76][k]
			_say(SORTS[k][1] + ((" ↓" if view.descending else " ↑") if view.sort == SORTS[k][0] else ""), x, ROW * 2.0, [name_wide, wide * 0.14, wide * 0.24][k], DIM, k > 0, 14)
		var words: String = {"loading": "Читаем папку…", "empty": "Папка пуста", "denied": "Нет доступа к этой папке", "stale": "Связь оборвалась, список мог устареть", "error": "Папка не открылась"}.get(view.status, "")
		if view.status != "stale" and words and view.rows.is_empty():
			_say(words + (": " + view.error if view.error else ""), 14, ROW * 3.4, wide, SOFT if view.status in ["loading", "empty"] else STOP)
		for k in mini(view.rows.size(), fits()):
			var row: Dictionary = view.rows[k]
			var y := ROW * (3.0 + k)
			if first + k == view.cursor:
				draw_rect(Rect2(4, y, size.x - 8, ROW), Color(0.15, 0.22, 0.29) if mine else Color(0.085, 0.105, 0.13))
			var tone: Color = AMBER if row.chosen else ({"dir": GO, "file": INK}.get(row.kind, DIM))
			if view.status == "stale":
				tone *= Color(1, 1, 1, 0.55)
			var mark: String = {"dir": "▸ ", "link": "↪ ", "other": "· "}.get(row.kind, "  ")
			_say(("✓ " if row.chosen else mark) + row.name + (" → " + row.target if row.target else ""), 14, y, name_wide - 10, tone)
			_say(desk.amount(row.size) if row.kind == "file" else "", 14 + name_wide, y, wide * 0.14, SOFT, true)
			_say(desk.moment(row.modified), 14 + wide * 0.76, y, wide * 0.24, DIM, true)
		if view.status == "stale":
			draw_rect(Rect2(0, size.y - ROW, size.x, ROW), Color(0.16, 0.10, 0.05))
			_say(words, 14, size.y - ROW, wide, STOP)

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
				var part: float = (event.position.x - 14.0) / (size.x - 24.0)
				desk.sort_by(SORTS[0 if part < 0.6 else (1 if part < 0.75 else 2)][0])
			elif line - 3 < mini(view.rows.size(), fits()):
				var index := first + line - 3
				api.files_cursor(side, index)
				if event.double_click:
					desk.enter()
				elif event.ctrl_pressed:
					api.files_pick(side, index, "toggle")
				elif event.shift_pressed:
					api.files_pick(side, index, "range")
				elif view.chosen:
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
	panel.offset_left = 48
	panel.offset_right = -48
	panel.offset_top = 66
	panel.offset_bottom = -34
	panel.add_theme_stylebox_override("panel", Base._box(Color(0.035, 0.043, 0.055, 0.97), 8, 18))
	add_child(panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 10)
	panel.add_child(column)
	var head := HBoxContainer.new()
	head.add_child(Base._text("Файлы", 24, INK))
	_stick = Base._text("", 16, SOFT)
	_stick.size_flags_horizontal = SIZE_EXPAND_FILL
	_stick.size_flags_vertical = SIZE_FILL
	_stick.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_stick.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	head.add_child(_stick)
	column.add_child(head)
	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 12)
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
	_bar = Base._text("", 16, SOFT)
	column.add_child(_bar)
	_hint = Base._text(HINT, 14, SOFT)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_hint)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	centre.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(centre)
	_over = PanelContainer.new()
	var box := Base._box(Color(0.055, 0.070, 0.088, 0.99), 8, 22)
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
		api.files_open(0, "", "")
	var now: Dictionary = api.files_view(1, 0, 1)
	if id and (path or now.get("id", "") != id or not now.get("open", false) or now.status in ["stale", "error"]):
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
		if _mode == "text":
			_show_text()
	else:
		_write()
		if _mode == "plan":
			_draw_plan()


func focus(side: int) -> void:
	_active = side
	for pane in _panes:
		pane.queue_redraw()


## Флешка вверху, ход копирования внизу.
func _write() -> void:
	var stick: Dictionary = core.api.carrier()
	_stick.text = "На флешке %s, %s · с %s" % [files_word(stick.count), amount(stick.bytes), stick.address] if stick.count else "Флешка пуста"
	var lines := PackedStringArray()
	var trouble := false
	for item: Dictionary in core.api.transfers():
		var way := "%s → %s: " % [item.from, item.to]
		if item.active:
			lines.append(way + "%d%%, %s из %s.   F9 — остановить" % [int(100.0 * float(item.done) / maxf(float(item.total), 1.0)), amount(item.done), amount(item.total)])
		elif item.stuck:
			trouble = true
			lines.append(way + "%s — %s%s.   F8 — продолжить, F9 — отменить" % [item.files[0].name, item.files[0].note, ", и ещё %d" % (item.stuck - 1) if item.stuck > 1 else ""])
		elif item.failed:
			trouble = true
			lines.append(way + "не скопировано %d из %d. %s — %s.   F9 — убрать" % [item.failed, item.count, item.files[0].name, item.files[0].note])
		elif item.ready == 0:
			lines.append(way + "копирование отменено.   F9 — убрать")
		else:
			lines.append(way + "скопировано %d из %d, контрольные суммы совпали.   F9 — убрать" % [item.ready, item.count])
	_bar.text = "\n".join(lines.slice(-3))
	_bar.add_theme_color_override("font_color", STOP if trouble else (DONE if lines else SOFT))
	_bar.visible = not lines.is_empty()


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
	var k: int = pane.view.get("cursor", -1) - pane.first
	return pane.view.rows[k] if pane.view.get("open", false) and k >= 0 and k < pane.view.rows.size() else {}


func enter() -> void:
	var row := _row()
	if row and row.kind == "dir":
		core.api.files_enter(_active, row.key)
	elif row and row.kind == "file":
		_look(row)
	_panes[_active].read()


func sort_by(what: String) -> void:
	var view := _panes[_active].view
	core.api.files_set(_active, "descending", view.sort == what and not view.descending)
	core.api.files_set(_active, "sort", what)
	_panes[_active].read()


func _open_over(mode: String, title: String) -> void:
	_close_over()
	_mode = mode
	_over.visible = true
	_body.add_child(Base._text(title, 22, INK))


func _close_over() -> void:
	# План, который ушёл в работу или закрыт, больше не нужен.
	if _mode == "plan":
		core.api.plan_drop()
	_mode = ""
	_over.visible = false
	_find = null
	for old in _body.get_children():
		_body.remove_child(old)
		old.queue_free()
	_over.reset_size()


func _line(text: String, color := SOFT, px := 16) -> Label:
	var label := Base._text(text, px, color)
	_body.add_child(label)
	return label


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
	for k in _places.size():
		var label := _line(("›  " if k == _at else "    ") + _places[k].title, INK if k == _at else SOFT, 18)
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
	core.api.files_open(_active, place.id, place.get("path", ""))
	_panes[_active].read()


func _look(row: Dictionary) -> void:
	core.api.files_preview(_active, row.key)
	_side = _active
	_open_over("text", row.name)
	_show_text()


func _show_text() -> void:
	var data: Dictionary = core.api.files_text(_side)
	var title: String = (_body.get_child(0) as Label).text
	for old in _body.get_children().slice(1):
		_body.remove_child(old)
		old.queue_free()
	match data.get("state", ""):
		"ready":
			var label := RichTextLabel.new()
			label.bbcode_enabled = false
			label.text = data.text
			label.custom_minimum_size = Vector2(minf(size.x - 260.0, 1100.0), size.y - 300.0)
			label.add_theme_font_override("normal_font", Page.mono())
			label.add_theme_font_size_override("normal_font_size", 16)
			label.add_theme_color_override("default_color", INK)
			label.selection_enabled = true
			_body.add_child(label)
			_line(("Показано начало файла. " if data.cut else "") + "Только чтение    Esc  закрыть", DIM, 14)
		"binary":
			_line("Это не текст, показывать нечего.    Esc  закрыть")
		"loading":
			_line("Читаем…")
		_:
			_line("Файл не прочитан: %s    Esc  закрыть" % data.get("error", "нет ответа"), STOP)
	(_body.get_child(0) as Label).text = title


## Отмеченное, а без отметок файл под курсором, попадает на флешку.
func take() -> bool:
	var view := _panes[_active].view
	if not view.get("open", false):
		return false
	var marked: bool = view.chosen > 0
	if not marked:
		core.api.files_pick(_active, view.cursor, "one")
	var done: Dictionary = core.api.carrier_take(_active)
	core.api.files_pick(_active, 0, "none")
	_panes[_active].read()
	_write()
	if done.count == 0:
		_stick.text = "На флешку не легло ничего: копируются только обычные файлы, без папок и ссылок"
	elif done.skipped:
		_stick.text += " · пропущено %d, это не обычные файлы" % done.skipped
	return done.count > 0


## План: откуда, куда, сколько и что делать с занятыми именами. До Enter на сервере ничего не меняется.
func put(side: int) -> void:
	_side = side
	_at = -1
	core.api.plan(side)
	_draw_plan()


func _draw_plan() -> void:
	_plan = core.api.plan_state()
	var plan := _plan
	_mode = ""
	_open_over("plan", "Скопировать файлы")
	var stick: Dictionary = core.api.carrier()
	var view := _panes[_side].view
	_line("Откуда   %s" % stick.address, INK)
	_line("Куда       %s   %s" % [view.address, view.path], INK)
	if plan.error:
		_line(plan.error, STOP)
		_line("Esc  закрыть", DIM, 14)
		return
	if plan.state != "ready":
		_line("Смотрим, что уже есть в этой папке…")
		return
	if _at < 0:
		_at = 0
		for k in plan.items.size():
			if plan.items[k].taken and plan.items[k].choice.is_empty():
				_at = k
				break
	var clash: bool = plan.items.any(func(item: Dictionary) -> bool: return item.taken)
	_line("%s, %s. Свободно: %s" % [files_word(plan.items.size()), amount(plan.need), amount(plan.free) if plan.free >= 0 else "неизвестно, сервер не сообщил"], SOFT)
	if plan.short:
		_line("Места не хватает. Уберите часть файлов или освободите место.", STOP)
	var from := clampi(_at - 5, 0, maxi(plan.items.size() - 12, 0))
	for k in range(from, mini(from + 12, plan.items.size())):
		var item: Dictionary = plan.items[k]
		var words := "%s%s   %s" % ["›  " if k == _at else "    ", Fit.middle(item.name, 16, 420.0), amount(item.size)]
		if item.taken:
			words += "   имя занято — %s%s" % [CHOICES[item.choice], " " + item.new_name if item.choice == "rename" else ""]
		_line(words, (STOP if item.taken and item.choice.is_empty() else (AMBER if item.choice == "replace" else INK)) if k == _at or item.taken else SOFT)
	if plan.items.size() > 12:
		_line("    … всего %d" % plan.items.size(), DIM)
	_line("")
	_line("Enter  копировать    ↑ ↓  выбрать файл    ← →  решение для занятого имени    A  такое же для всех    Esc  отменить" if clash else ("Enter  копировать    Esc  отменить" if plan.ready else "Esc  отменить"), GO if plan.ready else DIM, 14)
	if plan.items.any(func(item: Dictionary) -> bool: return item.choice == "replace"):
		_line("Прежние файлы с этими именами будут заменены без возможности вернуть.", AMBER, 14)


## Решение для занятого имени. Замену папки или самого файла план не разрешает, тогда берётся следующий способ.
func _decide(by: int, every := false) -> void:
	var item: Dictionary = _plan.items[_at]
	if not item.taken:
		return
	if every:
		for k in _plan.items.size():
			if k != _at and _plan.items[k].taken and item.choice:
				core.api.plan_choose(k, item.choice)
	else:
		var way := WAYS.find(item.choice) if item.choice else (-1 if by > 0 else WAYS.size())
		for n in WAYS.size():
			way = posmod(way + by, WAYS.size())
			if core.api.plan_choose(_at, WAYS[way]):
				break
	_draw_plan()


func _search() -> void:
	_open_over("find", "Поиск в этой папке")
	_find = LineEdit.new()
	_find.custom_minimum_size.x = 420
	_find.add_theme_font_size_override("font_size", 18)
	_find.text = _panes[_active].view.filter
	_find.text_changed.connect(func(text: String) -> void:
		core.api.files_set(_active, "filter", text)
		_panes[_active].read())
	_body.add_child(_find)
	_line("Enter  оставить    Esc  убрать поиск", DIM, 14)
	_find.grab_focus.call_deferred()
	_find.caret_column = _find.text.length()


func _transfer(action: String) -> void:
	for item: Dictionary in core.api.transfers():
		var over: bool = not item.active and item.stuck == 0
		core.api.transfer_do(item.id, "drop" if over and action == "cancel" else action)
	_write()


## Клавиши менеджера не доходят до мира.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	if _mode == "find" and event.pressed and not event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_ESCAPE]:
		return
	get_viewport().set_input_as_handled()
	if not event.pressed:
		return
	match _mode:
		"":
			_keys(event)
		"find":
			if event.keycode == KEY_ESCAPE:
				core.api.files_set(_active, "filter", "")
			_close_over()
			_panes[_active].read()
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
			elif event.keycode in [KEY_UP, KEY_DOWN] and _plan.items:
				_at = clampi(_at + (1 if event.keycode == KEY_DOWN else -1), 0, _plan.items.size() - 1)
				_draw_plan()
			elif event.keycode in [KEY_LEFT, KEY_RIGHT] and _plan.items:
				_decide(1 if event.keycode == KEY_RIGHT else -1)
			elif event.physical_keycode == KEY_A and _plan.items:
				_decide(0, true)
			elif event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo and _plan.ready and core.api.plan_start():
				_mode = ""
				_close_over()
				_write()
		_:
			if event.keycode in [KEY_ESCAPE, KEY_ENTER, KEY_F3]:
				_close_over()


func _keys(event: InputEventKey) -> void:
	var api: RefCounted = core.api
	var pane := _panes[_active]
	var view := pane.view
	var ready: bool = view.get("open", false)
	var cursor: int = view.get("cursor", 0)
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
		KEY_F8, KEY_F9:
			_transfer("go" if event.keycode == KEY_F8 else "cancel")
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
		KEY_ENTER, KEY_KP_ENTER:
			enter()
		KEY_BACKSPACE:
			api.files_up(_active)
		KEY_SPACE, KEY_INSERT:
			api.files_pick(_active, cursor, "toggle")
			api.files_cursor(_active, mini(cursor + 1, maxi(int(view.total) - 1, 0)))
		KEY_F3:
			if _row().get("kind", "") == "file":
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
