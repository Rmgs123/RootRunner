extends "res://scripts/sheet.gd"
## Главный терминал вблизи: цель и промежуточные серверы. Стрелки выбирают цель, пробел ставит сервер в путь, Enter проверяет.
## Пока лист открыт, меняется только черновик. Открытый портал остаётся прежним, пока не запущена новая проверка.

## Добавить сервер или открыть весь список: там записи меняют, удаляют и отключают.
signal add
signal manage

const Route := preload("res://scripts/route.gd")
const ServerList := preload("res://scripts/server_list.gd")

var hub: Hub
var route: Route

var _way: Label
var _rows := VBoxContainer.new()
var _scroll: ScrollContainer
var _cards := {}
var _state: Label
var _advice: Label
var _go: Button
var _drop: Button
var _through: Button
var _shorter: Button


func setup(who: Node, source: Hub, path: Route) -> void:
	hub = source
	route = path
	_frame(who, 700)
	var head := row(column)
	head.add_child(_text("Куда идём?", 26, INK))
	var tag := _text("Серверы вымышленные, проверка учебная", 15, AMBER)
	tag.size_flags_horizontal = SIZE_EXPAND_FILL
	tag.size_flags_vertical = SIZE_FILL
	tag.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	tag.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	head.add_child(tag)
	tag.visible = not route.live()
	_way = line(column, 22, CHOSEN)
	_rows.add_theme_constant_override("separation", 6)
	_scroll = scroll(column, _rows, 500.0)
	_state = line(column, 17, INK)
	_advice = line(column, 15, SOFT)
	var tools := row(column, 8)
	_go = button(tools, "Enter   проверить путь", _check, false)
	_through = button(tools, "Пробел   через этот сервер", _toggle, false)
	_shorter = button(tools, "Backspace   убрать", route.shorten, false)
	_drop = button(tools, "X   сбросить", route.cancel, false)
	tools = row(column, 8)
	button(tools, "A   добавить сервер", _leave.bind(add), false)
	button(tools, "Tab   изменить или отключить", _leave.bind(manage), false)
	line(column, 15, SOFT, "↑ ↓  цель    Esc  закрыть")
	hub.changed.connect(_build)
	hub.chosen.connect(func() -> void:
		if visible:
			route.pick(hub.selected))
	route.changed.connect(_show)
	_build()


func show_route() -> void:
	open(true)


func _opened() -> void:
	# Выбранный раньше путь остаётся на месте. Без него цель — запись, выбранная в списке.
	if route.goal:
		hub.select(route.goal)
	else:
		route.pick(hub.selected)
	_show()


func _build() -> void:
	for old in _rows.get_children():
		_rows.remove_child(old)
		old.queue_free()
	_cards.clear()
	for record: Dictionary in hub.profiles:
		var card := PanelContainer.new()
		card.mouse_filter = MOUSE_FILTER_PASS
		card.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				hub.select(record.id)
				if event.double_click:
					_check())
		var strip := row(card, 14)
		strip.add_child(ServerList.Badge.new(record.state))
		var words := VBoxContainer.new()
		words.mouse_filter = MOUSE_FILTER_IGNORE
		words.size_flags_horizontal = SIZE_EXPAND_FILL
		words.add_theme_constant_override("separation", 0)
		strip.add_child(words)
		line(words, 20, INK, record.name if record.name else "Без названия")
		line(words, 15, SOFT, record.address)
		var role := _text("", 16, GO)
		role.size_flags_vertical = SIZE_FILL
		role.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		strip.add_child(role)
		_rows.add_child(card)
		_cards[record.id] = [card, role]
	if hub.profiles.is_empty():
		line(_rows, 18, STOP if hub.problem else SOFT, "Список не загружен: %s" % hub.problem if hub.problem else "Серверов пока нет. Нажмите A, чтобы добавить первый.")
	_show()


func _show() -> void:
	if not visible:
		return
	_way.text = route.title()
	for id: String in _cards:
		mark(_cards[id][0], id == hub.selected)
		var at := route.hops.find(id)
		_cards[id][1].text = "промежуточный %d" % (at + 1) if at >= 0 else ("цель" if id == route.goal else ("подключено" if route.link and route.link.sessions.has(id) else ""))
	var other: bool = route.phase != Route.IDLE and route.chain != route.draft()
	var trouble := route.trouble()
	_state.text = trouble if trouble else (("Сейчас %s. " % route.title(true) if other else "") + route.summary())
	_state.add_theme_color_override("font_color", STOP if trouble or (route.phase == Route.FAILED and not other) else (DONE if route.phase == Route.OPEN else INK))
	_advice.text = "" if other else route.advice()
	_advice.visible = _advice.text != ""
	_go.disabled = trouble != ""
	_drop.disabled = route.phase == Route.IDLE
	_through.disabled = _cards.is_empty()
	_shorter.disabled = route.hops.is_empty()
	if _cards.has(hub.selected):
		_reveal.call_deferred(_cards[hub.selected][0])


func _reveal(card: Control) -> void:
	if is_instance_valid(card) and card.is_inside_tree():
		_scroll.ensure_control_visible(card)


func _toggle() -> void:
	if not route.toggle(hub.selected):
		_state.text = "Промежуточных серверов может быть не больше %d" % Route.MOST


## Лист закрывается, чтобы было видно, как путь загорается.
func _check() -> void:
	if route.request():
		open(false)


func _leave(what: Signal) -> void:
	open(false)
	what.emit()


## Клавиши листа не доходят до мира.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	var once: bool = event.pressed and not event.echo
	if event.is_action_pressed("ui_up", true) or event.is_action_pressed("ui_down", true):
		var rows := hub.profiles.map(func(record: Dictionary) -> String: return record.id)
		if rows:
			hub.select(rows[clampi(rows.find(hub.selected) + (-1 if event.is_action("ui_up") else 1), 0, rows.size() - 1)])
	elif once and event.physical_keycode == KEY_SPACE:
		_toggle()
	elif event.is_action_pressed("ui_accept"):
		_check()
	elif event.is_action_pressed("ui_cancel"):
		open(false)
	elif once and event.physical_keycode == KEY_BACKSPACE:
		route.shorten()
	elif once and event.physical_keycode == KEY_X:
		route.cancel()
	elif once and event.physical_keycode == KEY_A:
		_leave(add)
	elif event.is_action_pressed("server_list"):
		_leave(manage)
	elif event.is_action("cycle_graphics"):
		return
	get_viewport().set_input_as_handled()
