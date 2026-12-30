extends "res://scripts/sheet.gd"
## Инвентарь: планшет, справочник, флешка, настройки. Стрелки или мышь выбирают, Enter берёт, I или Esc закрывает.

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
## Предмет, название, пояснение, работает ли уже. {действие} заменяется его клавишей.
const THINGS := [["tablet", "Планшет", "Терминал этого сервера в руках. В личной серверной — список серверов. Клавиша {tablet}", true], ["handbook", "Справочник", "Команды Linux с пояснениями. Рядом с открытым терминалом — клавиша {toggle_hints}", true],
	["flash", "Флешка", "Перенос файлов. В учебном режиме не работает: настоящих серверов нет", false], ["settings", "Настройки", "Графика, клавиши, подсказки, персонаж, версии", true]]
const TILE := Vector2(210, 190)

var core: RefCounted
var hints_on := true

var _title: Label
var _grid := HBoxContainer.new()
var _tiles: Array[Button] = []
var _note: Label
var _settings := VBoxContainer.new()
var _keys := KeyPage.new()
var _to_keys: Button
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
var _foot: Label


## Рисунок предмета. Линии остаются чёткими при любом размере окна.
class Icon extends Control:
	const FILL := Color(0.05, 0.065, 0.085)
	var thing := ""
	var on := true

	func _init(name: String, ready: bool) -> void:
		thing = name
		on = ready
		custom_minimum_size = Vector2(96, 84)
		size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var ink := GO if on else DIM
		var warm := AMBER if on else DIM
		var c := size * 0.5
		match thing:
			"tablet":
				draw_style_box(_plate(ink), Rect2(c - Vector2(42, 29), Vector2(84, 58)))
				for k in 3:
					draw_line(c + Vector2(-30, -14 + k * 11), c + Vector2([6.0, 22.0, -12.0][k], -14 + k * 11), ink if k else warm, 3.0, true)
				draw_rect(Rect2(c + Vector2(-7, 4), Vector2(7, 9)), warm)
			"handbook":
				for s: float in [-1.0, 1.0]:
					var page := PackedVector2Array([c + Vector2(0, -24), c + Vector2(s * 40, -31), c + Vector2(s * 40, 23), c + Vector2(0, 30)])
					draw_colored_polygon(page, FILL)
					page.append(page[0])
					draw_polyline(page, ink, 2.5, true)
					for k in 3:
						draw_line(c + Vector2(s * 9, -12 + k * 12), c + Vector2(s * 31, -16 + k * 12), warm if k == 0 else ink, 2.0, true)
			"flash":
				draw_style_box(_plate(ink), Rect2(c - Vector2(38, 17), Vector2(54, 34)))
				draw_style_box(_plate(ink), Rect2(c + Vector2(13, -11), Vector2(25, 22)))
				for y: float in [-5.0, 2.0]:
					draw_rect(Rect2(c + Vector2(25, y), Vector2(6, 4)), ink)
				draw_circle(c + Vector2(-24, 0), 4.0, warm, true, -1.0, true)
			"settings":
				for k in 3:
					var at := c + Vector2([-14.0, 18.0, -2.0][k], -22.0 + k * 22.0)
					draw_line(Vector2(c.x - 38, at.y), Vector2(c.x + 38, at.y), ink, 3.0, true)
					draw_circle(at, 8.0, FILL, true, -1.0, true)
					draw_circle(at, 7.0, warm, false, 3.0, true)

	static func _plate(edge: Color) -> StyleBoxFlat:
		var box := StyleBoxFlat.new()
		box.bg_color = FILL
		box.border_color = edge
		box.set_border_width_all(3)
		box.set_corner_radius_all(6)
		return box


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, TILE.x * THINGS.size() + 36)
	_title = _text("", 26, INK)
	var head := row(column)
	_title.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(_title)
	_update = button(head, "", func() -> void: opened.emit("update"))
	_update.visible = false
	access = button(head, "Доступ ИИ…", func() -> void: opened.emit("access"))
	access.visible = false
	_grid.add_theme_constant_override("separation", 12)
	column.add_child(_grid)
	for thing: Array in THINGS.duplicate(true):
		if thing[0] == "flash" and core.live:
			thing[2] = "Файлы этого компьютера и серверов рядом, перенос между ними. Клавиша {files}"
			thing[3] = true
		var tile := button(_grid, "", _take.bind(thing))
		tile.custom_minimum_size = TILE
		var inner := VBoxContainer.new()
		inner.set_anchors_and_offsets_preset(PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 14)
		inner.alignment = BoxContainer.ALIGNMENT_CENTER
		inner.mouse_filter = MOUSE_FILTER_IGNORE
		inner.add_theme_constant_override("separation", 12)
		tile.add_child(inner)
		inner.add_child(Icon.new(thing[0], thing[3]))
		var title := _text(thing[1], 20, INK if thing[3] else DIM)
		title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		inner.add_child(title)
		if not thing[3]:
			var soon := _text("пока не работает", 14, AMBER)
			soon.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			inner.add_child(soon)
		tile.focus_entered.connect(_tell.bind(thing))
		tile.mouse_entered.connect(_tell.bind(thing))
		_tiles.append(tile)
	_note = line(column, 17, SOFT)
	_build_settings()
	column.add_child(_keys)
	_keys.changed.connect(func() -> void: rebound.emit())
	_foot = _text("", 15, SOFT)
	column.add_child(_foot)


func _build_settings() -> void:
	_settings.add_theme_constant_override("separation", 16)
	column.add_child(_settings)
	var strip := _setting("Графика")
	var group := ButtonGroup.new()
	for level: String in Graphics.ORDER:
		var one := button(strip, (Graphics.LEVELS[level].title as String).capitalize(), func() -> void: graphics.emit(level))
		one.toggle_mode = true
		one.button_group = group
		_levels[level] = one
	_marks.cycle_graphics = _text("", 15, DIM)
	strip.add_child(_marks.cycle_graphics)
	strip = _setting("Клавиши")
	_to_keys = button(strip, "Посмотреть и изменить", _page.bind("keys"))
	strip = _setting("Подсказки")
	_hint_switch = button(strip, "", func() -> void:
		hints_on = not hints_on
		hints.emit(hints_on)
		_refresh())
	_marks.toggle_hints = _text("", 15, DIM)
	strip.add_child(_marks.toggle_hints)
	cross = button(_setting("Окно"), "Крестик: в трей", func() -> void: close_mode.emit())
	cross.get_parent().hide()
	updates = _setting("Обновления")
	_check = button(updates, "Проверить сейчас", func() -> void: opened.emit("update"))
	_auto = button(updates, "", func() -> void: auto_update.emit())
	updates.hide()
	_build_looks()
	_folder = line(_setting("Персонаж"), 16, SOFT)
	_folder.size_flags_horizontal = SIZE_EXPAND_FILL
	_folder.get_parent().get_child(0).size_flags_vertical = SIZE_SHRINK_BEGIN
	strip = _setting("О программе")
	strip.get_child(0).size_flags_vertical = SIZE_SHRINK_BEGIN
	line(strip, 16, SOFT, "RootRunner %s · Godot %s\n%s" % [plain(core.api.release()), Engine.get_version_info().string,
		"Подключения настоящие." if core.live else "Подключения учебные" + (": %s." % plain(core.problem) if core.problem else ", серверы вымышлены.")]).size_flags_horizontal = SIZE_EXPAND_FILL


## version — новая версия или пусто, auto — проверяет ли программа сама.
func show_updates(version: String, auto: bool) -> void:
	_update.visible = version != ""
	_update.text = "Обновить до " + version
	_check.text = _update.text if version else "Проверить сейчас"
	_auto.text = "Узнавать о новых версиях: %s" % ("да" if auto else "нет")


## Как вас видят другие. Свои модели к ним не передаются.
func _build_looks() -> void:
	var strip := _setting("Ваше имя")
	_name = edit(strip, "без имени видна учётная запись")
	_name.max_length = People.LONGEST
	_name.text_changed.connect(func(_text: String) -> void: looks.emit(_name.text, _tint))
	strip = _setting("Куртка")
	var group := ButtonGroup.new()
	for k in People.COLOURS.size():
		var one := button(strip, "", func() -> void:
			_tint = k
			looks.emit(_name.text, _tint))
		one.toggle_mode = true
		one.button_group = group
		one.tooltip_text = People.COLOURS[k][0]
		one.custom_minimum_size = Vector2(46, 40)
		for state: String in ["normal", "hover", "pressed", "hover_pressed"]:
			var face := _box(People.colour(k).lightened(0.12 if state.begins_with("hover") else 0.0), 6, 9)
			if state.ends_with("pressed"):
				face.set_border_width_all(3)
				face.border_color = CHOSEN
			one.add_theme_stylebox_override(state, face)
		_jackets.append(one)
	line(_setting(""), 15, DIM, "Другие видят вашу модель и её эмоции. По сети идёт только название модели: у кого её нет, тот видит нейтральную фигуру в этой куртке. Учётную запись показывает сервер.").size_flags_horizontal = SIZE_EXPAND_FILL


func _setting(title: String) -> HBoxContainer:
	var strip := row(_settings, 12)
	var label := _text(title, 18, INK)
	label.custom_minimum_size.x = 160
	strip.add_child(label)
	return strip


func _opened() -> void:
	_page()


## Пустое имя — предметы, settings — настройки, keys — клавиши.
func _page(name := "") -> void:
	var settings := name == "settings"
	_title.text = {"": "Инвентарь", "settings": "Настройки", "keys": "Клавиши"}[name]
	_grid.visible = name.is_empty()
	_note.visible = name.is_empty()
	_settings.visible = settings
	_keys.visible = name == "keys"
	_keys.refresh()
	_foot.text = "Tab и стрелки  выбрать      Enter  изменить      Esc  назад" if name else "← →  выбрать      Enter  взять      Esc  закрыть"
	_refresh()
	((_levels[Graphics.level] if settings else (_keys.first() if name else _tiles[0])) as Button).grab_focus()


func _refresh() -> void:
	(_levels[Graphics.level] as Button).set_pressed_no_signal(true)
	var me := People.saved()
	_tint = me.tint
	if not _name.has_focus():
		_name.text = me.name
	_jackets[_tint].set_pressed_no_signal(true)
	for action: String in _marks:
		_marks[action].text = Keys.name_of(action)
	_hint_switch.text = "Показаны" if hints_on else "Скрыты"
	_folder.text = "Выбирают в гардеробе личной серверной. Папка с моделями:\n%s" % plain(Roster.folder())


func _tell(thing: Array) -> void:
	_note.text = thing[2]
	for item: Array in Keys.LIST:
		_note.text = _note.text.replace("{%s}" % item[0], Keys.name_of(item[0]))
	_note.add_theme_color_override("font_color", SOFT if thing[3] else AMBER)


func _take(thing: Array) -> void:
	if not thing[3]:
		_tell(thing)
	elif thing[0] == "settings":
		_page("settings")
	else:
		open(false)
		opened.emit(thing[0])


func _back() -> void:
	if _keys.visible:
		_page("settings")
		_to_keys.grab_focus()
	elif _settings.visible:
		_page()
		_tiles[-1].grab_focus()
	else:
		open(false)


func _input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.is_action_pressed("inventory") and not _name.has_focus():
		get_viewport().set_input_as_handled()
		open(false)
		return
	super(event)
