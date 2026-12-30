extends "res://scripts/sheet.gd"
## Инвентарь: планшет, справочник, флешка, настройки. Стрелки или мышь выбирают, Enter берёт, I или Esc закрывает.
## Настройки разложены по вкладкам: общие, персонаж, клавиши, о программе.

## Предмет взяли: tablet, handbook, flash. Настройки открываются здесь же.
signal opened(item: String)
signal graphics(level: String)
signal close_mode
## Проверять ли обновления самой программе.
signal auto_update
signal hints(on: bool)
## Имя и цвет куртки, которые видят другие участники.
signal looks(name: String, tint: int)
## Клавиши изменились.
signal rebound

const Graphics := preload("res://scripts/graphics.gd")
const Roster := preload("res://scripts/avatar/roster.gd")
const People := preload("res://scripts/people.gd")
const KeyPage := preload("res://scripts/key_page.gd")
## Предмет, название, пояснение, работает ли уже, клавиша быстрого вызова.
const THINGS := [["tablet", "Планшет", "Терминал сервера в руках. Дома открывает список серверов", true, "tablet"],
	["handbook", "Справочник", "Команды Linux с пояснениями и примерами", true, ""],
	["flash", "Флешка", "Перенос файлов. В учебном режиме не работает: настоящих серверов нет", false, "files"],
	["settings", "Настройки", "Графика, клавиши, персонаж, обновления", true, ""]]
const PAGES := [["settings", "Общие"], ["look", "Персонаж"], ["keys", "Клавиши"], ["about", "О программе"]]
const WIDTH := 760.0

var core: RefCounted
var hints_on := true

var _title: Label
var _grid := VBoxContainer.new()
var _tiles: Array[Button] = []
## Пояснения предметов по порядку.
var _notes: Array[Label] = []
var _caps := {}
var _tabs := HBoxContainer.new()
var _tab := {}
var _settings := VBoxContainer.new()
var _look := VBoxContainer.new()
var _about := VBoxContainer.new()
var _keys := KeyPage.new()
var _marks := {}
var _levels := {}
var access: Button
var cross: Button
## Строка настроек об обновлениях.
var updates: HBoxContainer
var _update: Button
var _check: Button
var _auto: Button
var _hint_switch: Button
var _name: LineEdit
var _jackets: Array[Button] = []
var _tint := 0
var _folder: Label
var _foot: KeyLine


## Рисунок предмета одной линией. Остаётся чётким при любом размере окна.
class Icon extends Control:
	var thing := ""
	var on := true

	func _init(name: String, ready: bool) -> void:
		thing = name
		on = ready
		custom_minimum_size = Vector2(40, 40)
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var ink := SOFT if on else DIM * Color(1, 1, 1, 0.7)
		var c := size * 0.5
		match thing:
			"tablet":
				draw_style_box(_plate(ink), Rect2(c - Vector2(15, 11), Vector2(30, 22)))
				draw_polyline(PackedVector2Array([c + Vector2(-9, -5), c + Vector2(-4, -1), c + Vector2(-9, 3)]), ink, 1.8, true)
				draw_line(c + Vector2(-1, 5), c + Vector2(8, 5), ink, 1.8, true)
			"handbook":
				for s: float in [-1.0, 1.0]:
					draw_polyline(PackedVector2Array([c + Vector2(0, -9), c + Vector2(s * 15, -12), c + Vector2(s * 15, 9), c + Vector2(0, 12), c + Vector2(0, -9)]), ink, 1.8, true)
			"flash":
				draw_style_box(_plate(ink), Rect2(c - Vector2(15, 7), Vector2(20, 14)))
				draw_style_box(_plate(ink), Rect2(c + Vector2(4, -5), Vector2(10, 10)))
			"settings":
				for k in 3:
					var at := c + Vector2([-6.0, 7.0, -1.0][k], -9.0 + k * 9.0)
					draw_line(Vector2(c.x - 15, at.y), Vector2(c.x + 15, at.y), ink, 1.8, true)
					draw_circle(at, 3.6, CARD, true, -1.0, true)
					draw_circle(at, 3.6, ink, false, 1.8, true)

	static func _plate(edge: Color) -> StyleBoxFlat:
		var box := StyleBoxFlat.new()
		box.draw_center = false
		box.border_color = edge
		box.set_border_width_all(2)
		box.set_corner_radius_all(3)
		return box


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, WIDTH)
	_title = _text("", 24, INK)
	var head := row(column)
	_title.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(_title)
	_update = primary(button(head, "", func() -> void: opened.emit("update")))
	_update.visible = false
	access = button(head, "Доступ ИИ…", func() -> void: opened.emit("access"))
	access.visible = false
	_grid.add_theme_constant_override("separation", 8)
	column.add_child(_grid)
	for thing: Array in THINGS.duplicate(true):
		if thing[0] == "flash" and core.live:
			thing[2] = "Файлы этого компьютера и серверов рядом, перенос между ними"
			thing[3] = true
		_tile(thing)
	for k in _tiles.size():
		# Стрелки вбок ходят по списку так же, как вверх и вниз.
		_tiles[k].focus_neighbor_right = _tiles[k].get_path_to(_tiles[mini(k + 1, _tiles.size() - 1)])
		_tiles[k].focus_neighbor_left = _tiles[k].get_path_to(_tiles[maxi(k - 1, 0)])
	_tabs.add_theme_constant_override("separation", 6)
	column.add_child(_tabs)
	var group := ButtonGroup.new()
	for page: Array in PAGES:
		var one := button(_tabs, page[1], _page.bind(page[0]))
		one.toggle_mode = true
		one.button_group = group
		_tab[page[0]] = one
	_build_settings()
	column.add_child(_keys)
	_keys.changed.connect(func() -> void: rebound.emit())
	_foot = foot(column)


func _tile(thing: Array) -> void:
	var tile := button(_grid, "", _take.bind(thing))
	tile.custom_minimum_size.y = 74
	var inner := HBoxContainer.new()
	inner.set_anchors_and_offsets_preset(PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 16)
	inner.mouse_filter = MOUSE_FILTER_IGNORE
	inner.add_theme_constant_override("separation", 16)
	tile.add_child(inner)
	inner.add_child(Icon.new(thing[0], thing[3]))
	var words := VBoxContainer.new()
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.alignment = BoxContainer.ALIGNMENT_CENTER
	words.add_theme_constant_override("separation", 1)
	inner.add_child(words)
	words.add_child(_text(thing[1], 18, INK if thing[3] else DIM))
	var note := _text(thing[2], 15, SOFT if thing[3] else DIM)
	words.add_child(note)
	_notes.append(note)
	if thing[4]:
		var cap := KeyLine.cap(Keys.name_of(thing[4]))
		inner.add_child(cap)
		_caps[thing[4]] = cap.get_child(0)
	_tiles.append(tile)


func _build_settings() -> void:
	for page: VBoxContainer in [_settings, _look, _about]:
		page.add_theme_constant_override("separation", 14)
		# Окно не прыгает при смене вкладки.
		page.custom_minimum_size.y = 236
		column.add_child(page)
	var strip := _setting("Графика")
	var group := ButtonGroup.new()
	for level: String in Graphics.ORDER:
		var one := button(strip, (Graphics.LEVELS[level].title as String).capitalize(), func() -> void: graphics.emit(level))
		one.toggle_mode = true
		one.button_group = group
		_levels[level] = one
	_mark_key(strip, "cycle_graphics")
	strip = _setting("Подсказки на экране")
	_hint_switch = button(strip, "", func() -> void:
		hints_on = not hints_on
		hints.emit(hints_on)
		_refresh())
	_mark_key(strip, "toggle_hints")
	cross = button(_setting("Крестик окна"), "Крестик: в трей", func() -> void: close_mode.emit())
	cross.get_parent().hide()
	updates = _setting("Обновления")
	_check = button(updates, "Проверить сейчас", func() -> void: opened.emit("update"))
	_auto = button(updates, "", func() -> void: auto_update.emit())
	updates.hide()
	_build_looks()
	line(_setting("Версия", _about), 16, SOFT, "RootRunner %s · Godot %s" % [plain(core.api.release()), Engine.get_version_info().string]).size_flags_horizontal = SIZE_EXPAND_FILL
	line(_setting("Подключения", _about), 16, SOFT, "Настоящие" if core.live else "Учебные" + (": %s" % plain(core.problem) if core.problem else ", серверы вымышлены")).size_flags_horizontal = SIZE_EXPAND_FILL


func _mark_key(strip: Control, action: String) -> void:
	var cap := KeyLine.cap("")
	strip.add_child(cap)
	_marks[action] = cap.get_child(0)


## version — новая версия или пусто, auto — проверяет ли программа сама.
func show_updates(version: String, auto: bool) -> void:
	_update.visible = version != ""
	_update.text = "Обновить до " + version
	_check.text = _update.text if version else "Проверить сейчас"
	_auto.text = "Узнавать о новых версиях: %s" % ("да" if auto else "нет")


## Как вас видят другие. Свои модели к ним не передаются.
func _build_looks() -> void:
	var strip := _setting("Ваше имя", _look)
	_name = edit(strip, "без имени видна учётная запись")
	_name.max_length = People.LONGEST
	_name.text_changed.connect(func(_text: String) -> void: looks.emit(_name.text, _tint))
	strip = _setting("Куртка", _look)
	var group := ButtonGroup.new()
	for k in People.COLOURS.size():
		var one := button(strip, "", func() -> void:
			_tint = k
			looks.emit(_name.text, _tint))
		one.toggle_mode = true
		one.button_group = group
		one.tooltip_text = People.COLOURS[k][0]
		one.custom_minimum_size = Vector2(44, 36)
		for state: String in ["normal", "hover", "pressed", "hover_pressed"]:
			var face := _box(People.colour(k).lightened(0.12 if state.begins_with("hover") else 0.0), 6, 9)
			if state.ends_with("pressed"):
				face.set_border_width_all(3)
				face.border_color = CHOSEN
			one.add_theme_stylebox_override(state, face)
		_jackets.append(one)
	line(_setting("", _look), 15, DIM, "Другие видят вашу модель и её эмоции. По сети идёт только название модели: у кого её нет, тот видит нейтральную фигуру в этой куртке. Учётную запись показывает сервер.").size_flags_horizontal = SIZE_EXPAND_FILL
	_folder = line(_setting("Модель", _look), 16, SOFT)
	_folder.size_flags_horizontal = SIZE_EXPAND_FILL
	_folder.get_parent().get_child(0).size_flags_vertical = SIZE_SHRINK_BEGIN


func _setting(title: String, page: Control = _settings) -> HBoxContainer:
	var strip := row(page, 12)
	var label := _text(title, 16, SOFT)
	label.custom_minimum_size.x = 190
	strip.add_child(label)
	return strip


func _opened() -> void:
	_page()


## Пустое имя — предметы, остальные — вкладки настроек из PAGES.
func _page(name := "") -> void:
	_title.text = "Настройки" if name else "Инвентарь"
	_grid.visible = name.is_empty()
	_tabs.visible = not name.is_empty()
	_settings.visible = name == "settings"
	_look.visible = name == "look"
	_keys.visible = name == "keys"
	_about.visible = name == "about"
	_keys.refresh()
	_foot.text = "Tab и стрелки  выбрать      Enter  изменить      Esc  назад" if name else "↑ ↓  выбрать      Enter  взять      Esc  закрыть"
	_refresh()
	if name:
		(_tab[name] as Button).button_pressed = true
	((_levels[Graphics.level] if name == "settings" else (_tab[name] if name else _tiles[0])) as Button).grab_focus()


func _refresh() -> void:
	(_levels[Graphics.level] as Button).button_pressed = true
	var me := People.saved()
	_tint = me.tint
	if not _name.has_focus():
		_name.text = me.name
	_jackets[_tint].button_pressed = true
	for action: String in _marks:
		_marks[action].text = Keys.name_of(action)
	for action: String in _caps:
		_caps[action].text = Keys.name_of(action)
	_hint_switch.text = "Показаны" if hints_on else "Скрыты"
	_folder.text = "Выбирают в гардеробе личной серверной. Папка с моделями:\n%s" % plain(Roster.folder())


static func _things() -> Array:
	return THINGS.map(func(thing: Array) -> String: return thing[0])


func _take(thing: Array) -> void:
	if not thing[3]:
		_notes[_things().find(thing[0])].add_theme_color_override("font_color", AMBER)
	elif thing[0] == "settings":
		_page("settings")
	else:
		open(false)
		opened.emit(thing[0])


func _back() -> void:
	if _grid.visible:
		open(false)
	else:
		_page()
		_tiles[-1].grab_focus()


func _input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.is_action_pressed("inventory") and not _name.has_focus():
		get_viewport().set_input_as_handled()
		open(false)
		return
	super(event)
