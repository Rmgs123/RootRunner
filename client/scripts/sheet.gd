extends Control
## Лист поверх мира: затемнение, рамка посередине и столбец для содержимого. Пока он открыт, персонаж стоит, а курсор свободен.
## Здесь же общий вид надписей, полей и кнопок. Всё доступно с клавиатуры: Tab обходит поля, Enter нажимает, Esc закрывает.

signal closed

const Hub := preload("res://scripts/hub.gd")
const Keys := preload("res://scripts/keys.gd")

const INK := Color(0.93, 0.945, 0.965)
const SOFT := Color(0.70, 0.735, 0.78)
const DIM := Color(0.52, 0.56, 0.61)
## Единственный яркий цвет окон: выбор, фокус, главная кнопка, ссылка на сервер. Остальные цвета означают состояние.
const CHOSEN := Color(0.49, 0.72, 0.98)
const GO := CHOSEN
const AMBER := Color(0.95, 0.73, 0.42)
const DONE := Color(0.47, 0.82, 0.62)
const STOP := Color(0.97, 0.56, 0.44)
const BACK := Color(0.066, 0.074, 0.086, 0.98)
const CARD := Color(0.094, 0.105, 0.121)
const CARD_ON := Color(0.128, 0.160, 0.203)
const FIELD := Color(0.040, 0.046, 0.055)
const EDGE := Color(0.170, 0.188, 0.214)

static var _skin: Theme

var player: Node
var panel := PanelContainer.new()
var column := VBoxContainer.new()

var _resume := false


## Клавиша в рамке и слово рядом. Рисуется поверх обычной кнопки, поэтому её подпись остаётся текстом «клавиша   слово».
class KeyButton extends Button:
	func _init() -> void:
		for state: String in ["font_color", "font_hover_color", "font_focus_color", "font_pressed_color", "font_hover_pressed_color", "font_disabled_color"]:
			add_theme_color_override(state, Color(0, 0, 0, 0))

	func _draw() -> void:
		var parts := text.split("   ", true, 1)
		var font := get_theme_font("font")
		var tone := Color(1, 1, 1, 0.42 if disabled else 1.0)
		var ink := Color(0.045, 0.070, 0.105) if theme_type_variation == "Primary" and not disabled else INK
		var wide := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
		var x := maxf((size.x - wide) * 0.5, 8.0)
		if parts.size() < 2:
			draw_string(font, Vector2(x, size.y * 0.5 + 5.5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, ink * tone)
			return
		var cap := font.get_string_size(parts[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x + 12.0
		draw_style_box(KeyLine.cap_box(), Rect2(x - 4.0, size.y * 0.5 - 10.0, cap, 20.0))
		draw_string(font, Vector2(x + 2.0, size.y * 0.5 + 4.5), parts[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, SOFT * tone)
		draw_string(font, Vector2(x + cap + 4.0, size.y * 0.5 + 5.5), parts[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 16, ink * tone)


## Строка подсказок под окном: «Enter  войти      Esc  закрыть». Клавиши — в рамках, длинная строка переносится.
class KeyLine extends HFlowContainer:
	var text := "":
		set(value):
			if value != text:
				text = value
				_fill()
	var _tone := DIM

	static func cap_box() -> StyleBoxFlat:
		var box := StyleBoxFlat.new()
		box.bg_color = Color(0.150, 0.166, 0.190)
		box.set_corner_radius_all(4)
		box.set_border_width_all(1)
		box.border_width_bottom = 2
		box.border_color = Color(0.255, 0.280, 0.315)
		box.content_margin_left = 7
		box.content_margin_right = 7
		box.content_margin_top = 1
		box.content_margin_bottom = 2
		return box

	static func word(value: String, size: int, colour: Color) -> Label:
		var label := Label.new()
		label.text = value
		label.add_theme_font_size_override("font_size", size)
		label.add_theme_color_override("font_color", colour)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		return label

	## Клавиша в рамке.
	static func cap(name: String, size := 13) -> PanelContainer:
		var out := PanelContainer.new()
		out.add_theme_stylebox_override("panel", cap_box())
		out.mouse_filter = Control.MOUSE_FILTER_IGNORE
		out.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		out.custom_minimum_size.x = size + 12
		var label := word(name, size, INK)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		out.add_child(label)
		return out

	func _init(value := "") -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		add_theme_constant_override("h_separation", 18)
		add_theme_constant_override("v_separation", 6)
		text = value

	## Предупреждение вместо подсказок.
	func tone(colour: Color) -> void:
		if colour != _tone:
			_tone = colour
			_fill()

	func _fill() -> void:
		for old in get_children():
			remove_child(old)
			old.queue_free()
		var parts := text.replace("\n", "    ").split("    ", false)
		for part in parts:
			var pair := part.strip_edges().split("  ", false, 1)
			if pair.is_empty():
				continue
			var strip := HBoxContainer.new()
			strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
			strip.add_theme_constant_override("separation", 7)
			if pair.size() == 2:
				strip.add_child(cap(pair[0]))
			var said := word(pair[-1].strip_edges(), 14, _tone)
			strip.add_child(said)
			if parts.size() == 1 and pair.size() == 1:
				# Одна длинная фраза переносится по словам.
				said.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				said.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			add_child(strip)


## Собирает пустой лист. width — ширина содержимого, 0 — по содержимому.
func _frame(who: Node, width := 0.0) -> void:
	player = who
	visible = false
	theme = skin()
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_STOP
	var shade := ColorRect.new()
	shade.color = Color(0.015, 0.018, 0.024, 0.58)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(shade)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	centre.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(centre)
	panel.add_theme_stylebox_override("panel", plate())
	centre.add_child(panel)
	column.custom_minimum_size.x = width
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
	if value:
		modulate.a = 0.0
		create_tween().tween_property(self, "modulate:a", 1.0, 0.10)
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


## Подложка окна: тонкая кромка и тень отделяют его от мира.
static func plate(color := BACK, margin := 24.0) -> StyleBoxFlat:
	var box := _box(color, 10, margin)
	box.set_border_width_all(1)
	box.border_color = EDGE
	box.shadow_color = Color(0, 0, 0, 0.35)
	box.shadow_size = 18
	return box


## Подсказки под чертой внизу окна.
static func foot(parent: Control, value := "") -> KeyLine:
	var block := VBoxContainer.new()
	block.mouse_filter = MOUSE_FILTER_IGNORE
	block.add_theme_constant_override("separation", 12)
	var rule := ColorRect.new()
	rule.color = EDGE
	rule.custom_minimum_size.y = 1
	rule.mouse_filter = MOUSE_FILTER_IGNORE
	block.add_child(rule)
	var out := KeyLine.new(value)
	block.add_child(out)
	parent.add_child(block)
	return out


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
	var out: Button = KeyButton.new() if text.contains("   ") else Button.new()
	out.text = text
	out.theme = skin()
	out.focus_mode = FOCUS_ALL if keyboard else FOCUS_NONE
	out.pressed.connect(action)
	parent.add_child(out)
	return out


## Главное действие окна. Оно одно.
static func primary(one: Button) -> Button:
	one.theme_type_variation = "Primary"
	return one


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


## Строка списка: выбранная светлее и в рамке.
static func mark(card: PanelContainer, on: bool, radius := 7, margin := 13.0) -> void:
	card.add_theme_stylebox_override("panel", item_box(on, radius, margin))


static func item_box(on: bool, radius := 7, margin := 13.0) -> StyleBoxFlat:
	var box := _box(CARD_ON if on else CARD, radius, margin)
	box.set_border_width_all(1)
	box.border_color = CHOSEN * Color(1, 1, 1, 0.75) if on else CARD
	return box


static func skin() -> Theme:
	if _skin:
		return _skin
	_skin = Theme.new()
	var ring := _box(Color(0, 0, 0, 0), 8, 9)
	ring.draw_center = false
	ring.set_border_width_all(2)
	ring.set_expand_margin_all(2)
	ring.border_color = CHOSEN
	for item: Array in [["normal", Color(0.128, 0.142, 0.163)], ["hover", Color(0.170, 0.188, 0.214)], ["pressed", Color(0.150, 0.225, 0.320)], ["hover_pressed", Color(0.175, 0.255, 0.355)], ["disabled", Color(0.090, 0.099, 0.113)]]:
		var face := _box(item[1], 6, 8)
		face.content_margin_left = 15
		face.content_margin_right = 15
		face.set_border_width_all(1)
		face.border_color = CHOSEN * Color(1, 1, 1, 0.7) if (item[0] as String).ends_with("pressed") else (item[1] as Color).lightened(0.07)
		_skin.set_stylebox(item[0], "Button", face)
		var main := face.duplicate() as StyleBoxFlat
		main.bg_color = {"normal": CHOSEN, "hover": CHOSEN.lightened(0.18), "disabled": item[1]}.get(item[0], CHOSEN.darkened(0.12))
		main.border_color = main.bg_color
		_skin.set_stylebox(item[0], "Primary", main)
	_skin.set_type_variation("Primary", "Button")
	_skin.set_stylebox("focus", "Button", ring)
	_skin.set_font_size("font_size", "Button", 16)
	for name: String in ["font_color", "font_hover_color", "font_focus_color"]:
		_skin.set_color(name, "Button", Color(0.87, 0.895, 0.925))
		_skin.set_color(name, "Primary", Color(0.045, 0.070, 0.105))
	for name: String in ["font_pressed_color", "font_hover_pressed_color"]:
		_skin.set_color(name, "Button", INK)
		_skin.set_color(name, "Primary", Color(0.045, 0.070, 0.105))
	_skin.set_color("font_disabled_color", "Button", Color(0.42, 0.455, 0.50))
	var bar := _box(Color(0, 0, 0, 0), 3, 3)
	_skin.set_stylebox("scroll", "VScrollBar", bar)
	for item: Array in [["grabber", 0.24], ["grabber_highlight", 0.34], ["grabber_pressed", 0.40]]:
		_skin.set_stylebox(item[0], "VScrollBar", _box(Color(item[1], item[1] * 1.09, item[1] * 1.22), 3, 3))
	var field := _box(FIELD, 6, 8)
	field.set_border_width_all(1)
	field.border_color = Color(0.215, 0.238, 0.270)
	field.content_margin_left = 12
	field.content_margin_right = 12
	_skin.set_stylebox("normal", "LineEdit", field)
	_skin.set_stylebox("read_only", "LineEdit", field)
	var edge := ring.duplicate() as StyleBoxFlat
	edge.set_corner_radius_all(6)
	edge.set_expand_margin_all(0)
	_skin.set_stylebox("focus", "LineEdit", edge)
	_skin.set_font_size("font_size", "LineEdit", 17)
	_skin.set_color("font_color", "LineEdit", INK)
	_skin.set_color("font_placeholder_color", "LineEdit", Color(0.42, 0.455, 0.50))
	_skin.set_color("caret_color", "LineEdit", CHOSEN)
	_skin.set_color("selection_color", "LineEdit", Color(0.17, 0.33, 0.52))
	return _skin
