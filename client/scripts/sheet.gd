extends Control
## Лист поверх мира: затемнение, рамка посередине и столбец для содержимого. Пока он открыт, персонаж стоит, а курсор свободен.
## Здесь же общий вид надписей, полей и кнопок. Всё доступно с клавиатуры: Tab обходит поля, Enter нажимает, Esc закрывает.

signal closed

const Hub := preload("res://scripts/hub.gd")
const Keys := preload("res://scripts/keys.gd")

const INK := Color(0.96, 0.97, 1.0)
const SOFT := Color(0.72, 0.78, 0.84)
const DIM := Color(0.52, 0.58, 0.65)
const AMBER := Color(1.0, 0.70, 0.32)
const CHOSEN := Color(1.0, 0.84, 0.60)
const GO := Color(0.30, 0.86, 0.96)
const DONE := Color(0.42, 0.90, 0.66)
const STOP := Color(1.0, 0.60, 0.36)
const BACK := Color(0.035, 0.043, 0.055, 0.95)

static var _skin: Theme

var player: Node
var panel := PanelContainer.new()
var column := VBoxContainer.new()

var _resume := false


## Собирает пустой лист. width — ширина содержимого, 0 — по содержимому.
func _frame(who: Node, width := 0.0) -> void:
	player = who
	visible = false
	theme = skin()
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_STOP
	var shade := ColorRect.new()
	shade.color = Color(0.01, 0.014, 0.02, 0.42)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(shade)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	centre.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(centre)
	panel.add_theme_stylebox_override("panel", _box(BACK, 8, 22))
	centre.add_child(panel)
	column.custom_minimum_size.x = width
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
	if value:
		_resume = player.active
		player.set_active(false)
		_opened()
	else:
		_leaving()
		if _resume:
			player.set_active(true)
		closed.emit()


func _opened() -> void:
	pass


func _leaving() -> void:
	pass


## Esc. Лист с несохранённым вводом спрашивает здесь.
func _back() -> void:
	open(false)


func _input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		_back()


## Что не взяли поля листа, до мира не доходит.
func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and not event.is_action("cycle_graphics"):
		get_viewport().set_input_as_handled()


## Чужая строка без управляющих и невидимых знаков.
static func plain(value: Variant) -> String:
	return Hub.clean({"text": str(value)}, "text")


## То же для вывода в несколько строк.
static func plain_lines(value: Variant) -> String:
	return "\n".join(Array(str(value).replace("\t", "    ").split("\n")).map(func(row: String) -> String: return " ".repeat(row.length() - row.lstrip(" ").length()) + plain(row)))


static func _box(color: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(radius)
	box.set_content_margin_all(margin)
	return box


static func _text(value: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = MOUSE_FILTER_IGNORE
	return label


## Строка с переносом по словам.
static func line(parent: Control, size: int, color: Color, value := "") -> Label:
	var label := _text(value, size, color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label


static func gap(height: float) -> Control:
	var space := Control.new()
	space.custom_minimum_size.y = height
	space.mouse_filter = MOUSE_FILTER_IGNORE
	return space


static func row(parent: Control, between := 10) -> HBoxContainer:
	var out := HBoxContainer.new()
	out.mouse_filter = MOUSE_FILTER_IGNORE
	out.add_theme_constant_override("separation", between)
	parent.add_child(out)
	return out


## keyboard — доступна ли по Tab. У кнопок с собственной клавишей фокус не нужен.
static func button(parent: Control, text: String, action: Callable, keyboard := true) -> Button:
	var out := Button.new()
	out.text = text
	out.theme = skin()
	out.focus_mode = FOCUS_ALL if keyboard else FOCUS_NONE
	out.pressed.connect(action)
	parent.add_child(out)
	return out


static func edit(parent: Control, hint := "") -> LineEdit:
	var out := LineEdit.new()
	out.placeholder_text = hint
	out.size_flags_horizontal = SIZE_EXPAND_FILL
	out.select_all_on_focus = true
	out.caret_blink = true
	# Иначе после Enter поле остаётся выделенным, но не принимает буквы.
	out.keep_editing_on_text_submit = true
	parent.add_child(out)
	return out


## Полоса прокрутки, которая растёт вместе с содержимым до most.
static func scroll(parent: Control, inner: Control, most: float, least := 40.0) -> ScrollContainer:
	var out := ScrollContainer.new()
	out.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	out.follow_focus = true
	parent.add_child(out)
	inner.size_flags_horizontal = SIZE_EXPAND_FILL
	out.add_child(inner)
	# Высота строк зависит от переносов и известна только после раскладки.
	inner.minimum_size_changed.connect(func() -> void: out.custom_minimum_size.y = clampf(inner.get_combined_minimum_size().y, least, most))
	return out


## Строка списка: выбранная светлее и с полосой слева.
static func mark(card: PanelContainer, on: bool, radius := 6, margin := 12.0) -> void:
	var box := _box(Color(0.13, 0.17, 0.21) if on else Color(0.065, 0.078, 0.095), radius, margin)
	box.border_width_left = 5
	box.border_color = CHOSEN if on else Color(0.065, 0.078, 0.095)
	card.add_theme_stylebox_override("panel", box)


static func skin() -> Theme:
	if _skin:
		return _skin
	_skin = Theme.new()
	var ring := _box(Color(0, 0, 0, 0), 6, 9)
	ring.draw_center = false
	ring.set_border_width_all(2)
	ring.border_color = CHOSEN
	for item: Array in [["normal", 0.105], ["hover", 0.16], ["pressed", 0.20], ["hover_pressed", 0.22], ["disabled", 0.055]]:
		var face := _box(Color(item[1], item[1] * 1.2, item[1] * 1.45), 6, 9)
		face.content_margin_left = 14
		face.content_margin_right = 14
		if (item[0] as String).ends_with("pressed"):
			face.border_width_bottom = 3
			face.border_color = CHOSEN
		_skin.set_stylebox(item[0], "Button", face)
	_skin.set_stylebox("focus", "Button", ring)
	_skin.set_font_size("font_size", "Button", 16)
	for name: String in ["font_color", "font_hover_color", "font_focus_color"]:
		_skin.set_color(name, "Button", Color(0.86, 0.90, 0.94))
	for name: String in ["font_pressed_color", "font_hover_pressed_color"]:
		_skin.set_color(name, "Button", INK)
	_skin.set_color("font_disabled_color", "Button", Color(0.42, 0.47, 0.53))
	var field := _box(Color(0.012, 0.017, 0.024), 5, 8)
	field.set_border_width_all(1)
	field.border_color = Color(0.20, 0.25, 0.30)
	field.content_margin_left = 12
	field.content_margin_right = 12
	_skin.set_stylebox("normal", "LineEdit", field)
	_skin.set_stylebox("read_only", "LineEdit", field)
	var edge := ring.duplicate() as StyleBoxFlat
	edge.set_corner_radius_all(5)
	_skin.set_stylebox("focus", "LineEdit", edge)
	_skin.set_font_size("font_size", "LineEdit", 18)
	_skin.set_color("font_color", "LineEdit", INK)
	_skin.set_color("font_placeholder_color", "LineEdit", Color(0.40, 0.46, 0.52))
	_skin.set_color("caret_color", "LineEdit", CHOSEN)
	_skin.set_color("selection_color", "LineEdit", Color(0.16, 0.40, 0.50))
	return _skin
