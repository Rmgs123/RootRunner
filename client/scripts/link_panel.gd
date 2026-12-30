extends MarginContainer
## Куда подключаемся, что сейчас происходит и почему не вышло. Лежит поверх комнаты, ходить и смотреть не мешает.

const Base := preload("res://scripts/sheet.gd")
const Link := preload("res://scripts/link.gd")
const WIDTH := 440.0
const INK := Color(0.96, 0.97, 1.0)
const SOFT := Color(0.72, 0.78, 0.84)
const DIM := Color(0.46, 0.51, 0.57)
const GO := Color(0.30, 0.86, 0.96)
const DONE := Color(0.42, 0.90, 0.66)
const STOP := Color(1.0, 0.60, 0.36)

## Просьба сверить ключ сервера.
signal verify
## Просьба обновить или починить пакет на сервере.
signal repair

var link: Link
var hub: RefCounted
## Открыт ли поверх мира список: тогда клавиши принадлежат ему.
var covered := Callable()

var _name: Label
var _address: Label
var _title: Label
var _text: Label
var _steps: VBoxContainer
var _marks: Array[Mark] = []
var _time: Label
var _again: Button
var _check: Button
var _fix: Button
var _close: Button


## Шаг: пустое кольцо, бегущая дуга, галочка.
class Mark extends Control:
	var state := 0
	var turn := 0.0

	func _init() -> void:
		custom_minimum_size = Vector2(22, 22)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := size * 0.5
		if state == 2:
			draw_circle(c, 8.5, DONE, true, -1.0, true)
			draw_polyline(PackedVector2Array([c + Vector2(-4, 0.2), c + Vector2(-1.2, 3.2), c + Vector2(4.2, -3.2)]), Color(0.03, 0.05, 0.05), 2.2, true)
			return
		draw_arc(c, 7.5, 0.0, TAU, 32, DIM * Color(1, 1, 1, 0.6), 2.0, true)
		if state == 1:
			draw_arc(c, 7.5, turn, turn + PI * 0.75, 20, GO, 2.6, true)


func setup(source: Link, records: RefCounted) -> void:
	link = source
	hub = records
	visible = false
	mouse_filter = MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	add_theme_constant_override("margin_right", 28)
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", Base.plate(Base.BACK, 22))
	card.custom_minimum_size.x = WIDTH
	card.size_flags_horizontal = SIZE_SHRINK_END
	card.size_flags_vertical = SIZE_SHRINK_CENTER
	add_child(card)
	var column := VBoxContainer.new()
	column.mouse_filter = MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 6)
	card.add_child(column)
	_name = Base.line(column, 24, INK)
	_address = Base.line(column, 16, SOFT)
	column.add_child(Base.gap(8))
	_title = Base.line(column, 20, STOP)
	_text = Base.line(column, 16, SOFT)
	_steps = VBoxContainer.new()
	_steps.mouse_filter = MOUSE_FILTER_IGNORE
	_steps.add_theme_constant_override("separation", 8)
	column.add_child(_steps)
	for step: Array in Link.STEPS:
		var row := HBoxContainer.new()
		row.mouse_filter = MOUSE_FILTER_IGNORE
		row.add_theme_constant_override("separation", 12)
		var mark := Mark.new()
		mark.size_flags_vertical = SIZE_SHRINK_BEGIN
		row.add_child(mark)
		var label := Base.line(row, 16, SOFT)
		label.text = step[1]
		label.size_flags_horizontal = SIZE_EXPAND_FILL
		_marks.append(mark)
		_steps.add_child(row)
	_time = Base.line(column, 15, DIM)
	column.add_child(Base.gap(6))
	var row := HBoxContainer.new()
	row.mouse_filter = MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 10)
	column.add_child(row)
	_again = Base.primary(Base.button(row, "Enter   повторить", func() -> void: link.retry(), false))
	_check = Base.primary(Base.button(row, "Enter   сверить ключ", func() -> void: verify.emit(), false))
	_fix = Base.button(row, "U   ", func() -> void: repair.emit(), false)
	_close = Base.button(row, "Esc   закрыть", func() -> void: link.cancel(), false)
	link.changed.connect(refresh)
	link.stepped.connect(refresh)


func refresh() -> void:
	visible = link.pending() or link.refused()
	if not visible:
		return
	var record: Dictionary = hub.find(link.target)
	_name.text = record.name if record.get("name") else "Без названия"
	_address.text = "%s\n%s" % [record.get("address", ""), _way(record)]
	var refused := link.refused()
	_title.visible = refused
	_text.visible = refused
	_steps.visible = not refused
	_time.visible = not refused
	if refused:
		_title.text = Link.REASONS[link.reason][0]
		_text.text = Link.REASONS[link.reason][1]
	else:
		var at := 0
		for k in Link.STEPS.size():
			if Link.STEPS[k][0] == link.phase:
				at = k
		for k in _marks.size():
			_marks[k].state = 2 if k < at else (1 if k == at else 0)
			_marks[k].queue_redraw()
			(_marks[k].get_parent().get_child(1) as Label).add_theme_color_override("font_color", INK if k == at else (SOFT if k < at else DIM))
	_again.visible = link.can_retry()
	_check.visible = _about_key()
	_fix.visible = link.repairable()
	_fix.text = "U   " + {"version_mismatch": "обновить агент", "access_denied": "у меня есть sudo"}.get(link.reason, "починить агент")
	_close.text = "Esc   закрыть" if refused else "Esc   отменить"


## Каким путём идёт вход: выбранным на главном терминале или собственным маршрутом записи.
func _way(record: Dictionary) -> String:
	return "через " + " → ".join(link.hops.map(func(id: String) -> String: return hub.find(id).get("name", "без названия"))) if link.hops else str(record.get("route", ""))


## Отказ из-за ключа сервера: его можно узнать и сверить прямо отсюда.
func _about_key() -> bool:
	return link.refused() and link.reason in ["unknown_host_key", "changed_host_key"]


func _process(dt: float) -> void:
	if not visible or link.refused():
		return
	# Пока клиент ждёт пароль, время не идёт.
	if link.phase == "asking":
		_time.text = "Нужен ваш ответ"
		return
	_time.text = "Прошло %d с. На сервере ничего не запущено." % int(link.elapsed)
	for mark in _marks:
		if mark.state == 1:
			mark.turn = fposmod(mark.turn + dt * 5.0, TAU)
			mark.queue_redraw()


## Панель забирает только две свои клавиши, остальные управляют персонажем.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey or (covered.is_valid() and covered.call()):
		return
	if event.is_action_pressed("ui_cancel"):
		link.cancel()
	elif event.is_action_pressed("ui_accept") and event.physical_keycode != KEY_SPACE and link.can_retry():
		link.retry()
	elif event.is_action_pressed("ui_accept") and event.physical_keycode != KEY_SPACE and _about_key():
		verify.emit()
	elif event.pressed and not event.echo and event.physical_keycode == KEY_U and link.repairable():
		repair.emit()
	else:
		return
	get_viewport().set_input_as_handled()
