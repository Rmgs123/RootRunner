extends "res://scripts/sheet.gd"
## Справочник команд: поиск, разделы, карточка. Ничего не запускает: команда попадает в терминал без Enter, запускает её человек.
## Открывается на весь экран или сбоку от открытого терминала. Сбоку клавиши принадлежат либо справочнику, либо терминалу.

## Вставить текст команды в терминал.
signal insert(text: String)
## Кому сейчас идут клавиши в режиме сбоку: true — справочнику.
signal keys_taken(on: bool)

const Page := preload("res://scripts/page.gd")
const DOCK := 500.0
const LIMIT := 24

var core: RefCounted
var docked := false
## Справочник принимает клавиши. На весь экран — всегда.
var keys := true
## Есть ли куда вставить команду. Задаёт hud.gd.
var can_insert := func() -> bool: return false
## Открыт ли вблизи экран, рядом с которым можно встать.
var beside := func() -> bool: return false

var _shade: ColorRect
var _find: LineEdit
var _split := BoxContainer.new()
var _rows := VBoxContainer.new()
var _list: ScrollContainer
var _card := VBoxContainer.new()
var _card_view := ScrollContainer.new()
var _insert: Button
var _copy: Button
var _foot: Label
## Строки списка: {kind: topic, card или back, id, title, command}.
var _items: Array[Dictionary] = []
var _marks: Array[PanelContainer] = []
var _at := 0
var _topic := ""
var _place := ""
var _shown := {}


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who)
	_shade = get_child(0)
	var head := row(column)
	head.add_child(_text("Справочник", 26, INK))
	_find = edit(head, "что нужно сделать или команда")
	_find.select_all_on_focus = false
	_find.clear_button_enabled = true
	_find.text_changed.connect(func(_text: String) -> void: _look())
	_find.text_submitted.connect(func(_text: String) -> void: _press())
	_split.add_theme_constant_override("separation", 16)
	_split.size_flags_vertical = SIZE_EXPAND_FILL
	column.add_child(_split)
	_rows.add_theme_constant_override("separation", 5)
	_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	_list = ScrollContainer.new()
	_card.add_theme_constant_override("separation", 9)
	_card.size_flags_horizontal = SIZE_EXPAND_FILL
	for item: Array in [[_list, _rows], [_card_view, _card]]:
		var view: ScrollContainer = item[0]
		view.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		view.size_flags_horizontal = SIZE_EXPAND_FILL
		view.size_flags_vertical = SIZE_EXPAND_FILL
		var inset := MarginContainer.new()
		inset.add_theme_constant_override("margin_right", 12)
		inset.size_flags_horizontal = SIZE_EXPAND_FILL
		inset.add_child(item[1])
		view.add_child(inset)
		_split.add_child(view)
	_card_view.size_flags_stretch_ratio = 1.35
	var tools := row(column)
	_insert = button(tools, "Вставить в терминал", _put)
	_copy = button(tools, "Скопировать", _copy_command)
	_foot = line(column, 15, SOFT)


func _ready() -> void:
	get_viewport().size_changed.connect(_fit)


func show_book(beside_screen := false, place := "", query := "") -> void:
	_place = place
	docked = beside_screen
	_shade.visible = not docked
	_split.vertical = docked
	_fit()
	_topic = ""
	_shown = {}
	_find.text = query
	_look()
	open(true)
	_take(true)


## Сбоку справочник занимает только свою полосу, остальное окно остаётся терминалу.
func _fit() -> void:
	var window := get_viewport_rect().size
	set_anchors_preset(PRESET_RIGHT_WIDE if docked else PRESET_FULL_RECT)
	offset_left = -DOCK if docked else 0.0
	offset_right = 0.0
	offset_top = 0.0
	offset_bottom = 0.0
	panel.custom_minimum_size = Vector2(DOCK - 24, window.y - 100) if docked else Vector2(minf(1240, window.x - 96), minf(720, window.y - 90))


func _take(on: bool) -> void:
	keys = on
	if on:
		_find.grab_focus()
	elif get_viewport().gui_get_focus_owner():
		get_viewport().gui_release_focus()
	_say()
	keys_taken.emit(on)


func _leaving() -> void:
	if docked:
		_take(false)
	docked = false


func _say(words := "") -> void:
	_foot.text = words if words else (Keys.name_of("toggle_hints") + "  вернуться к справочнику" if not keys else ("↑ ↓  выбрать    Enter  вставить    %s  закрыть" % Keys.name_of("toggle_hints") if docked else "↑ ↓  выбрать    Enter  открыть или вставить    Tab  кнопки    Esc  закрыть"))
	_foot.add_theme_color_override("font_color", DONE if words else SOFT)
	var some: bool = can_insert.call()
	_insert.disabled = _shown.is_empty() or not some
	_insert.text = "Вставить в терминал" if some else "Вставить: терминала нет"
	_copy.disabled = _shown.is_empty()


## Пустой запрос показывает разделы или карточки раздела.
func _look() -> void:
	var query := _find.text.strip_edges()
	var found: Array[Dictionary] = []
	if query:
		for hit: Dictionary in core.api.guide_search(query, _place, LIMIT):
			found.append({"kind": "card", "id": hit.id, "title": hit.title, "command": hit.command})
	else:
		for topic: Dictionary in core.api.guide_topics():
			if _topic.is_empty():
				found.append({"kind": "topic", "id": topic.id, "title": topic.title, "command": "%d" % topic.cards.size()})
			elif topic.id == _topic:
				found.append({"kind": "back", "id": "", "title": "← Все разделы", "command": ""})
				for hit: Dictionary in topic.cards:
					found.append({"kind": "card", "id": hit.id, "title": hit.title, "command": hit.command})
	_items = found
	for old in _rows.get_children():
		_rows.remove_child(old)
		old.queue_free()
	_marks.clear()
	for k in _items.size():
		_rows.add_child(_line(k))
	if _items.is_empty():
		line(_rows, 17, SOFT, "Ничего не нашлось. Попробуйте другие слова, например «место на диске».")
	_choose(1 if _topic and query.is_empty() and _items.size() > 1 else 0)


func _line(k: int) -> PanelContainer:
	var item := _items[k]
	var card := PanelContainer.new()
	card.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_choose(k)
			if item.kind != "card":
				_press.call_deferred())
	var words: BoxContainer = VBoxContainer.new() if item.kind == "card" else HBoxContainer.new()
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.add_theme_constant_override("separation", 1)
	card.add_child(words)
	line(words, 17, INK, plain(item.title)).size_flags_horizontal = SIZE_EXPAND_FILL
	if item.command:
		var command := _text(plain(item.command), 15, GO if item.kind == "card" else DIM)
		if item.kind == "card":
			command.add_theme_font_override("font", Page.mono())
			command.clip_text = true
			command.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		words.add_child(command)
	_marks.append(card)
	return card


func _choose(k: int) -> void:
	_at = clampi(k, 0, maxi(_items.size() - 1, 0))
	for j in _marks.size():
		mark(_marks[j], j == _at, 5, 9.0)
	var item: Dictionary = _items[_at] if _items else {}
	_shown = core.api.guide_card(item.id) if item.get("kind") == "card" else {}
	_draw_card()
	_say()
	_reveal.call_deferred()


func _reveal() -> void:
	# Сбоку список занимает столько, сколько строк нашлось, остальное достаётся карточке.
	_list.size_flags_vertical = SIZE_FILL if docked else SIZE_EXPAND_FILL
	_list.custom_minimum_size.y = minf(_rows.get_combined_minimum_size().y, 280.0) if docked else 0.0
	if _at < _marks.size() and _marks[_at].is_inside_tree():
		_list.ensure_control_visible(_marks[_at])


func _draw_card() -> void:
	for old in _card.get_children():
		_card.remove_child(old)
		old.queue_free()
	_card_view.scroll_vertical = 0
	if _shown.is_empty():
		line(_card, 17, SOFT, "Выберите раздел или начните печатать: «почему не запускается служба», «место на диске», «grep»." if _items else "")
		return
	line(_card, 21, INK, plain(_shown.title))
	_mono(plain(_shown.command), 19, GO)
	for part: Array in [["", "explanation", SOFT], ["Что увидите", "expect", SOFT], ["Что нужно", "requires", SOFT]]:
		_part(part[0], plain(_shown.get(part[1], "")), part[2])
	if _shown.get("example", ""):
		var card := PanelContainer.new()
		var edge := _box(Color(0.075, 0.062, 0.040), 6, 12)
		edge.border_width_left = 4
		edge.border_color = AMBER
		card.add_theme_stylebox_override("panel", edge)
		_card.add_child(card)
		var inner := VBoxContainer.new()
		card.add_child(inner)
		line(inner, 15, AMBER, "%s · вымышленный вывод, не с вашего сервера" % plain(_shown.get("label", "Учебный пример")))
		var sample := line(inner, 15, INK, plain_lines(_shown.example))
		sample.add_theme_font_override("font", Page.mono())
		sample.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
		_part("Как читать", plain(_shown.get("read", "")), SOFT)
	_part("Осторожно", plain(_shown.get("caution", "")), AMBER)
	_part("Источник", plain(_shown.get("source", "")), DIM)


func _part(title: String, text: String, color: Color) -> void:
	if text:
		line(_card, 16, color, (title + ". " if title else "") + text)


func _mono(text: String, size: int, color: Color) -> void:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _box(Color(0.012, 0.017, 0.024), 5, 12))
	_card.add_child(card)
	var label := line(card, size, color, text)
	label.add_theme_font_override("font", Page.mono())
	label.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY


## Enter: раздел открывается, команда вставляется.
func _press() -> void:
	if _items.is_empty():
		return
	var item := _items[_at]
	if item.kind == "card":
		_put()
		return
	_topic = item.id if item.kind == "topic" else ""
	_look()


func _put() -> void:
	if _shown.is_empty() or not can_insert.call():
		return
	var beside_now := docked
	insert.emit(plain(_shown.command))
	if beside_now:
		_take(false)
		_say("Вставлено. Проверьте команду и нажмите Enter в терминале.")


func _copy_command() -> void:
	DisplayServer.clipboard_set(plain(_shown.get("command", "")))
	_say("Команда скопирована.")


func _back() -> void:
	if not docked and _topic and _find.text.is_empty():
		_topic = ""
		_look()
	else:
		open(false)


func _input(event: InputEvent) -> void:
	# F1 рядом с открытым экраном: открыть, взять клавиши, закрыть.
	if event is InputEventKey and event.is_action_pressed("toggle_hints") and beside.call():
		get_viewport().set_input_as_handled()
		if not visible:
			show_book(true)
		elif keys:
			open(false)
		else:
			_take(true)
		return
	if not visible:
		return
	if docked and event is InputEventMouseButton and event.pressed:
		var mine := panel.get_global_rect().has_point(event.position)
		if mine != keys:
			_take(mine)
		return
	if not keys:
		return
	if event is InputEventKey and _find.has_focus() and (event.is_action_pressed("ui_up", true) or event.is_action_pressed("ui_down", true)):
		get_viewport().set_input_as_handled()
		if _items:
			_choose(posmod(_at + (-1 if event.is_action_pressed("ui_up", true) else 1), _items.size()))
		return
	super(event)


func _unhandled_input(event: InputEvent) -> void:
	if keys:
		super(event)
