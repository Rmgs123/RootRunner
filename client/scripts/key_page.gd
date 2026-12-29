extends VBoxContainer
## Страница настроек: какая клавиша что делает. Кнопка ждёт новую клавишу, Esc отменяет.

signal changed

const Base := preload("res://scripts/sheet.gd")
const Keys := preload("res://scripts/keys.gd")

## Действие, для которого ждём клавишу.
var waiting := ""

var _buttons := {}
var _note: Label
var _reset: Button


func _init() -> void:
	add_theme_constant_override("separation", 12)
	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 14)
	grid.add_theme_constant_override("v_separation", 6)
	add_child(grid)
	# Столбцы читаются сверху вниз, а сетка заполняется по строкам.
	var half := ceili(Keys.LIST.size() / 2.0)
	for k in half:
		for at: int in [k, k + half]:
			if at < Keys.LIST.size():
				_line(grid, Keys.LIST[at])
	_note = Base.line(self, 16, Base.SOFT)
	_reset = Base.button(Base.row(self), "Вернуть обычные клавиши", func() -> void:
		Keys.reset()
		refresh("Все клавиши снова обычные")
		first().grab_focus()
		changed.emit())


func _line(grid: GridContainer, item: Array) -> void:
	var label := Base._text(item[1], 17, Base.INK)
	label.custom_minimum_size.x = 215
	grid.add_child(label)
	var one := Base.button(grid, "", _ask.bind(item[0]))
	one.custom_minimum_size = Vector2(150, 36)
	_buttons[item[0]] = one


func first() -> Button:
	return _buttons[Keys.LIST[0][0]]


func refresh(words := "") -> void:
	waiting = ""
	for action: String in _buttons:
		_buttons[action].text = Keys.name_of(action)
	_reset.disabled = not Keys.changed()
	_say(words if words else "Выберите действие и нажмите для него новую клавишу. Если она занята, действия поменяются клавишами", Base.SOFT)


func _say(words: String, colour: Color) -> void:
	_note.text = words
	_note.add_theme_color_override("font_color", colour)


func _ask(action: String) -> void:
	refresh()
	waiting = action
	_buttons[action].text = "…"
	_say("%s: нажмите клавишу. Esc — оставить прежнюю" % Keys.title(action), Base.CHOSEN)


## Пока ждём клавишу, она никому больше не достаётся.
func _input(event: InputEvent) -> void:
	if waiting.is_empty() or not is_visible_in_tree():
		return
	if event is InputEventMouseButton and event.pressed:
		refresh()
	if not event is InputEventKey:
		return
	get_viewport().set_input_as_handled()
	if not event.pressed or event.echo:
		return
	if event.physical_keycode == KEY_ESCAPE:
		refresh()
		return
	var done := Keys.assign(waiting, event.physical_keycode)
	if done.ok:
		refresh(done.text)
		changed.emit()
	else:
		_say(done.text + ". Нажмите другую, Esc — оставить прежнюю", Base.STOP)
