extends "res://scripts/sheet.gd"
## Список серверов поверх мира. Работает с клавиатуры и мышью, показывает те же записи, что порталы.
## Стрелки и щелчок выбирают, Enter и двойной щелчок ведут в мир сервера. Отсюда же записи добавляют, меняют и удаляют.

signal entered(id: String)
## Явное отключение от сервера.
signal left(id: String)
## Открыть форму записи. Пустой id — новая.
signal edited(id: String)
## Удаление подтверждено вторым нажатием.
signal removed(id: String)

const TONE := {"fresh": Color(0.30, 0.86, 0.96), "stale": Color(1.0, 0.62, 0.24), "unknown": Color(0.68, 0.76, 0.94)}
const WIDTH := 700.0

var hub: Hub
var link: RefCounted
## Серверы вымышленные, об этом сказано в заголовке.
var demo := true:
	set(value):
		demo = value
		if _tag:
			_tag.visible = value

var _rows := VBoxContainer.new()
var _scroll: ScrollContainer
var _order: Label
var _tag: Label
var _cards := {}
var _needs: Array[Button] = []
## Что ждёт второго нажатия: "x" — отключение, "delete" — удаление.
var _sure := ""
var _sure_of := ""


## Значок актуальности: круг, заштрихованный круг, пустая рамка. Те же формы на табличках порталов.
class Badge extends Control:
	var state := "unknown"

	func _init(value: String) -> void:
		state = value
		custom_minimum_size = Vector2(22, 22)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := size * 0.5
		var tone: Color = TONE[state]
		if state == "fresh":
			draw_circle(c, 8.0, tone, true, -1.0, true)
		elif state == "stale":
			draw_circle(c, 7.5, tone, false, 2.0, true)
			for k in [-4.0, 0.0, 4.0]:
				var reach := 5.0 - absf(k) * 0.35
				draw_line(c + Vector2(k - reach, k + reach) * 0.7, c + Vector2(k + reach, k - reach) * 0.7, tone, 1.6, true)
		else:
			draw_rect(Rect2(c - Vector2(7, 7), Vector2(14, 14)), tone, false, 2.5)


func setup(source: Hub, who: Node, state: RefCounted) -> void:
	hub = source
	link = state
	_frame(who, WIDTH)
	var head := row(column)
	head.add_child(_text("Серверы", 26, INK))
	_tag = _text("Демо, соединения учебные", 15, AMBER)
	_tag.size_flags_horizontal = SIZE_EXPAND_FILL
	_tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_tag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tag.size_flags_vertical = SIZE_FILL
	_tag.visible = demo
	head.add_child(_tag)
	_rows.add_theme_constant_override("separation", 6)
	_scroll = scroll(column, _rows, 500.0)
	var tools := row(column, 8)
	button(tools, "A   добавить", func() -> void: _edit(""), false)
	_needs = [button(tools, "E   изменить", func() -> void: _edit(hub.selected), false), button(tools, "Delete   удалить", func() -> void: _ask("delete"), false),
		button(tools, "X   отключиться", func() -> void: _ask("x"), false)]
	_order = line(column, 15, SOFT)
	hub.changed.connect(_build)
	hub.chosen.connect(_mark)
	link.changed.connect(_build)
	_build()


func _opened() -> void:
	_sure = ""
	_mark()


func _leaving() -> void:
	_sure = ""


func _build() -> void:
	for old in _rows.get_children():
		_rows.remove_child(old)
		old.queue_free()
	_cards.clear()
	for record: Dictionary in hub.listed():
		_rows.add_child(_card(record))
	if hub.problem:
		line(_rows, 18, STOP, "Список не загружен: %s" % hub.problem)
	elif hub.profiles.is_empty():
		line(_rows, 18, SOFT, "Серверов пока нет. Нажмите A, чтобы добавить первый.")
	_mark()


func _card(record: Dictionary) -> PanelContainer:
	var card := PanelContainer.new()
	card.mouse_filter = MOUSE_FILTER_PASS
	card.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			hub.select(record.id)
			if event.double_click:
				_enter())
	var strip := row(card, 14)
	strip.add_child(Badge.new(record.state))
	var words := VBoxContainer.new()
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.add_theme_constant_override("separation", 1)
	strip.add_child(words)
	var open_now := {"shared": "подключено", "basic": "подключено, агента нет"}.get(link.sessions.get(record.id, ""), "") as String
	line(words, 20, INK, (record.name if record.name else "Без названия") + (" · " + open_now if open_now else ""))
	line(words, 16, Color(0.72, 0.80, 0.86), record.address)
	line(words, 15, TONE[record.state], "%s · %s" % [record.route, hub.freshness(record)])
	_cards[record.id] = card
	return card


func _mark() -> void:
	if _sure_of != hub.selected:
		_sure = ""
	var some: bool = not hub.find(hub.selected).is_empty()
	var linked: bool = link.sessions.has(hub.selected)
	for one in _needs:
		one.disabled = not some
	_needs[2].visible = linked
	match _sure:
		"x":
			_order.text = "Ещё раз X — отключиться. Терминалы этого сервера закроются."
		"delete":
			_order.text = "Ещё раз Delete — удалить запись «%s».%s На самом сервере ничего не изменится." % [hub.find(hub.selected).get("name", ""), " Соединение закроется." if linked else ""]
		_:
			_order.text = "↑ ↓  выбрать    Enter  войти    S  порядок: %s    Esc  закрыть" % ("по имени" if hub.by_name else "как сохранены")
	_order.add_theme_color_override("font_color", STOP if _sure else SOFT)
	for id: String in _cards:
		mark(_cards[id], id == hub.selected)
	if visible and _cards.has(hub.selected):
		_show_row.call_deferred(_cards[hub.selected])


func _show_row(card: Control) -> void:
	if is_instance_valid(card) and card.is_inside_tree():
		_scroll.ensure_control_visible(card)


func _enter() -> void:
	if hub.find(hub.selected).is_empty():
		return
	open(false)
	entered.emit(hub.selected)


func _edit(id: String) -> void:
	open(false)
	edited.emit(id)


## Отключение и удаление выполняются только со второго нажатия подряд на той же записи.
func _ask(what: String) -> void:
	if hub.find(hub.selected).is_empty() or (what == "x" and not link.sessions.has(hub.selected)):
		return
	if _sure != what:
		_sure = what
		_sure_of = hub.selected
		_mark()
		return
	_sure = ""
	if what == "x":
		open(false)
		left.emit(hub.selected)
	else:
		removed.emit(hub.selected)
		_mark()


## Клавиши списка не доходят до мира.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	var once: bool = event.pressed and not event.echo
	if event.is_action_pressed("ui_up", true):
		hub.step(-1)
	elif event.is_action_pressed("ui_down", true):
		hub.step(1)
	elif event.is_action_pressed("ui_accept"):
		_enter()
	elif event.is_action_pressed("ui_cancel") or event.is_action_pressed("server_list"):
		open(false)
	elif once and event.physical_keycode == KEY_S:
		hub.sort(not hub.by_name)
	elif once and event.physical_keycode == KEY_X:
		_ask("x")
	elif once and event.physical_keycode == KEY_DELETE:
		_ask("delete")
	elif once and event.physical_keycode == KEY_A:
		_edit("")
	elif once and event.physical_keycode in [KEY_E, KEY_F4]:
		if not hub.find(hub.selected).is_empty():
			_edit(hub.selected)
	elif event.is_action("cycle_graphics"):
		return
	get_viewport().set_input_as_handled()
