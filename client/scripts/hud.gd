extends CanvasLayer
## Подсказки управления и состояние. Не перехватывает ввод и не мешает обзору.

const ServerList := preload("res://scripts/server_list.gd")
const Choice := preload("res://scripts/choice.gd")
const Shelf := preload("res://scripts/shelf.gd")
const SourcePicker := preload("res://scripts/source_picker.gd")
const LimitPanel := preload("res://scripts/limit_panel.gd")
const BreakerPanel := preload("res://scripts/breaker_panel.gd")
const JournalPanel := preload("res://scripts/journal_panel.gd")
const Wheel := preload("res://scripts/wheel.gd")
const Keys := preload("res://scripts/keys.gd")
const RoutePanel := preload("res://scripts/route_panel.gd")
const ScreenView := preload("res://scripts/screen_view.gd")
const LinkPanel := preload("res://scripts/link_panel.gd")
const Wardrobe := preload("res://scripts/wardrobe.gd")
const ServerForm := preload("res://scripts/server_form.gd")
const KeyCheck := preload("res://scripts/key_check.gd")
const SecretPrompt := preload("res://scripts/secret_prompt.gd")
const Login := preload("res://scripts/login.gd")
const InstallPanel := preload("res://scripts/install_panel.gd")
const Inventory := preload("res://scripts/inventory.gd")
const Handbook := preload("res://scripts/handbook.gd")
const FileDesk := preload("res://scripts/file_desk.gd")
const ProjectForm := preload("res://scripts/project_form.gd")
const PeoplePanel := preload("res://scripts/people_panel.gd")
const RackPanel := preload("res://scripts/rack_panel.gd")
const Farewell := preload("res://scripts/farewell.gd")
const Sheet := preload("res://scripts/sheet.gd")
const NIGHT := Color(0.008, 0.010, 0.014)
const DAWN := Color(0.80, 0.82, 0.84)

## Вход клиента в библиотеку. Задаёт main.gd до bind.
var core: RefCounted

## Список серверов поверх мира.
var list := ServerList.new()
## Выбор этажа и комнаты.
var places := Choice.new()
var shelf := Shelf.new()
## К чему подключить предмет комнаты.
var sources := SourcePicker.new()
## Предупреждение о размере папки.
var limit := LimitPanel.new()
var breaker := BreakerPanel.new()
## Журнал приложения вблизи.
var journal := JournalPanel.new()
## Цель и путь на главном терминале Home.
var route := RoutePanel.new()
## Действия и эмоции персонажа.
var wheel := Wheel.new()
## Экран комнаты вблизи.
var screen := ScreenView.new()
## Выбор персонажа и скина.
var wardrobe := Wardrobe.new()
## Куда подключаемся и почему не вышло.
var panel := LinkPanel.new()
## Запись сервера: новая или существующая.
var form := ServerForm.new()
var key := KeyCheck.new()
var secret := SecretPrompt.new()
## Ключ сервера и пароль при входе.
var login := Login.new()
var install := InstallPanel.new()
var inventory := Inventory.new()
var handbook := Handbook.new()
## Файлы работают только с настоящими серверами.
var files := FileDesk.new()
var project := ProjectForm.new()
## Кто на сервере и кому открыт его мир.
var people := PeoplePanel.new()
var racks := RackPanel.new()
## Вопрос при закрытии окна, пока идёт копирование.
var farewell := Farewell.new()
var access := preload("res://scripts/access_panel.gd").new()
var leave := preload("res://scripts/leave_panel.gd").new()
## Новая версия программы.
var update := preload("res://scripts/update_panel.gd").new()

## Подсказки: строка главных клавиш, по клавише подсказок раскрывается полный список.
var _hints: PanelContainer
var _full := false
var _pause: Control
var _toast: Label
var _tween: Tween
var _where: Label
var _note: Label
## Напоминание, что ваши экраны видят другие.
var _air: PanelContainer
var _air_text: Label
var _prompt: PanelContainer
var _prompt_title: Label
var _prompt_note: Label
var _prompt_key: Control
var _prompt_letter: Label
var _player: Node
var _shade: ColorRect
## Всё, что открывается поверх мира и забирает управление.
var _layers: Array[Control] = []


func bind(player: Node, hub: RefCounted, link: RefCounted, path: RefCounted) -> void:
	_player = player
	# Затемнение перехода лежит под подписями: адрес цели виден всё время.
	_shade = ColorRect.new()
	_shade.color = NIGHT
	_shade.modulate.a = 0.0
	_shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_shade)
	_tag()
	_build_prompt()
	_hints = _build_hints()
	add_child(_hints)
	_toast = _text("", 17, Sheet.INK)
	_toast.add_theme_stylebox_override("normal", Sheet.plate(Sheet.BACK, 13))
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.modulate.a = 0.0
	var dot := ColorRect.new()
	dot.color = Color(1, 1, 1, 0.55)
	dot.size = Vector2(4, 4)
	dot.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	dot.position -= Vector2(2, 2)
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dot)
	_pause = _build_pause()
	add_child(_pause)
	panel.setup(link, hub)
	panel.covered = busy
	add_child(panel)
	list.demo = not core.live
	list.setup(hub, player, link)
	places.setup(player)
	shelf.setup(player)
	sources.setup(player)
	limit.setup(player)
	breaker.setup(player)
	journal.setup(player)
	route.setup(player, hub, path)
	wheel.setup(player)
	screen.setup(player)
	wardrobe.setup(player)
	form.setup(player, core)
	install.setup(player, core)
	inventory.setup(player, core)
	handbook.setup(player, core)
	files.setup(player, hub, link, core)
	project.setup(player, core)
	people.setup(player, core)
	racks.setup(player)
	racks.help_requested.connect(func(query: String) -> void: handbook.show_book(false, "rack", query))
	farewell.setup(player, core)
	access.setup(player)
	leave.setup(player)
	update.setup(player)
	key.setup(player, core)
	secret.setup(player)
	login.setup(core, link, hub, key, secret)
	login.said.connect(func(text: String) -> void: say(text, 3.0))
	panel.verify.connect(login.check_key)
	wardrobe.worn.connect(func(title: String) -> void: say(title))
	inventory.hints.connect(func(_on: bool) -> void:
		_full = false
		_rebuild_hints())
	inventory.rebound.connect(_rename_keys)
	handbook.beside = func() -> bool: return screen.visible
	handbook.keys_taken.connect(func(_on: bool) -> void: _share())
	# Порядок важен: кто добавлен позже, тот первым получает клавиши.
	_layers = [list, places, shelf, sources, limit, breaker, journal, route, wheel, screen, wardrobe, form, install, inventory, handbook, files, project, people, racks, key, secret, farewell, access, update, leave]
	for layer in _layers:
		add_child(layer)
		layer.visibility_changed.connect(_share)
	# Сообщение видно и поверх открытого окна.
	var top := HBoxContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE, Control.PRESET_MODE_MINSIZE, 20)
	top.offset_top = 66
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(_toast)
	add_child(top)
	player.control_changed.connect(func(_active: bool) -> void: _share())
	player.view_changed.connect(func(third: bool) -> void:
		dot.visible = not third
		say("Вид от третьего лица" if third else "Вид от первого лица"))
	if player.avatar.problem:
		say("Персонаж не загружен: %s. Показан нейтральный." % player.avatar.problem, 6.0)
	if core.problem:
		say("Настоящие подключения недоступны: %s." % core.problem, 8.0)


## Кому принадлежат клавиши и место на экране, когда открыто несколько слоёв.
func _share() -> void:
	_pause.visible = not _player.active and not busy()
	# Вопрос о ключе или пароле важнее открытого раньше.
	if key.visible or secret.visible:
		for layer: Control in [list, places, shelf, sources, limit, breaker, route, wheel, inventory]:
			layer.open(false)
	# Под открытым окном подсказки мира только мешают читать.
	_hints.modulate.a = 0.0 if busy() else 1.0
	_prompt.modulate.a = 0.0 if busy() or _pause.visible else 1.0
	panel.modulate.a = 0.0 if key.visible or secret.visible or racks.visible else 1.0
	if handbook.visible and handbook.docked and not screen.visible:
		handbook.open(false)
	var beside: bool = handbook.visible and handbook.docked
	# Пока решают, закрывать ли программу, клавиши принадлежат только этому вопросу.
	var top: Control = leave if leave.visible else (update if update.visible else (access if access.visible else farewell))
	for layer in _layers:
		layer.set_process_input(layer == top or not top.visible)
	panel.set_process_input(not top.visible)
	# Крупный экран читает клавиши раньше полей ввода, поэтому на время уступает их тому, кто открыт поверх.
	screen.set_process_input(not (top.visible or key.visible or secret.visible or form.visible or install.visible or inventory.visible or (handbook.visible and handbook.keys)))
	# Журнал остаётся открытым, пока восстанавливают связь, но букв пароля не берёт.
	journal.set_process_input(not (top.visible or key.visible or secret.visible))
	var free := Handbook.DOCK if beside else 0.0
	if "dock" in screen:
		screen.set("dock", free)
	else:
		screen.offset_right = -free


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_hints"):
		_full = not _full
		_rebuild_hints()


## Открыт ли список или экран поверх мира.
func busy() -> bool:
	return _layers.any(func(layer: Control) -> bool: return layer.visible)


## Где находится пользователь. Пометка о демонстрации видна всегда.
func where(title: String, note: String) -> void:
	_where.text = title
	_note.text = note


## Действие рядом. Пустой словарь убирает подсказку. У места без действия нет клавиши.
func prompt(spot: Dictionary) -> void:
	_prompt.visible = not spot.is_empty()
	if spot:
		_prompt_title.text = ("Войти: " if spot.kind == "portal" else "") + str(spot.title)
		_prompt_note.text = spot.note
		_prompt_key.visible = spot.kind != "info"
		_prompt.reset_size()


## Затемнение перехода, возвращается по его окончании. bright — светлая вспышка вместо темноты.
func cover(on: bool, bright := false) -> void:
	if on:
		_shade.color = DAWN if bright else NIGHT
	var fade := create_tween()
	fade.tween_property(_shade, "modulate:a", 1.0 if on else 0.0, 0.22 if on else 0.32)
	await fade.finished


func say(text: String, seconds := 1.4) -> void:
	_toast.text = text
	# Длинное сообщение переносится, короткое не растягивает плашку.
	var wide := _toast.get_theme_font("font").get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x
	_toast.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if wide > 760.0 else TextServer.AUTOWRAP_OFF
	_toast.custom_minimum_size.x = 786.0 if wide > 760.0 else 0.0
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(_toast, "modulate:a", 1.0, 0.12)
	_tween.tween_interval(seconds)
	_tween.tween_property(_toast, "modulate:a", 0.0, 0.4)


func _text(value: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.6))
	label.add_theme_constant_override("shadow_offset_x", 0)
	label.add_theme_constant_override("shadow_offset_y", 1)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


static func _panel(alpha: float) -> StyleBoxFlat:
	var box := Sheet.plate(Sheet.BACK * Color(1, 1, 1, alpha), 14)
	box.shadow_size = 0
	box.content_margin_left = 18
	box.content_margin_right = 18
	return box


func _tag() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not core.live:
		row.add_child(_text("ДЕМО", 16, Sheet.AMBER))
	_where = _text("", 16, Color(0.95, 0.97, 1.0))
	_note = _text("", 16, Color(0.70, 0.75, 0.81))
	row.add_child(_where)
	row.add_child(_note)
	var plate := _panel(0.72)
	plate.content_margin_top = 7
	plate.content_margin_bottom = 7
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", plate)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(28, 20)
	panel.add_child(row)
	add_child(panel)


	_air = PanelContainer.new()
	var warm := _panel(0.95)
	warm.bg_color = Sheet.AMBER
	warm.content_margin_top = 7
	warm.content_margin_bottom = 7
	_air.add_theme_stylebox_override("panel", warm)
	_air.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_air.position = Vector2(28, 64)
	_air.visible = false
	_air_text = _text("", 16, Color(0.06, 0.05, 0.03))
	_air_text.remove_theme_color_override("font_shadow_color")
	_air.add_child(_air_text)
	add_child(_air)


## count — сколько своих экранов показано, near — сколько людей в тех же комнатах.
func on_air(count: int, near: int) -> void:
	_air.visible = count > 0
	if count:
		_air_text.text = ("Ваш экран видят другие" if count == 1 else "Другие видят ваши экраны: %d" % count) + (" · рядом %d" % near if near else " · рядом никого")
		_air.reset_size()


func _build_prompt() -> void:
	_prompt = PanelContainer.new()
	_prompt.add_theme_stylebox_override("panel", _panel(0.80))
	_prompt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_prompt.visible = false
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 16)
	var cap := PanelContainer.new()
	var plate := Sheet.KeyLine.cap_box()
	plate.content_margin_top = 3
	plate.content_margin_bottom = 4
	plate.content_margin_left = 12
	plate.content_margin_right = 12
	cap.add_theme_stylebox_override("panel", plate)
	cap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_prompt_letter = _text(Keys.name_of("interact"), 18, Sheet.INK)
	_prompt_letter.remove_theme_color_override("font_shadow_color")
	cap.add_child(_prompt_letter)
	row.add_child(cap)
	_prompt_key = cap
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 1)
	_prompt_title = _text("", 18, Color(0.96, 0.97, 1.0))
	_prompt_note = _text("", 15, Color(0.76, 0.81, 0.86))
	column.add_child(_prompt_title)
	column.add_child(_prompt_note)
	row.add_child(column)
	_prompt.add_child(row)
	_prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 92)
	_prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_prompt.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(_prompt)


## Клавиши сменили в настройках: подсказки называют новые.
func _rename_keys() -> void:
	_prompt_letter.text = Keys.name_of("interact")
	_rebuild_hints()


func _rebuild_hints() -> void:
	var place := _hints.get_index()
	remove_child(_hints)
	_hints.queue_free()
	_hints = _build_hints()
	add_child(_hints)
	move_child(_hints, place)
	_share()


## Клавиша, что она делает, раздел полного списка.
func _hint_rows() -> Array:
	var key := Keys.name_of
	var walk := " ".join(["move_forward", "move_left", "move_back", "move_right"].map(key))
	var out := [[walk, "идти", "Движение"], [key.call("move_fast"), "бег", "Движение"], [key.call("crouch"), "присесть: нажать или держать", "Движение"], [key.call("sit"), "сесть или встать", "Движение"],
		["Мышь или стрелки", "смотреть", "Движение"], [key.call("toggle_view"), "первое или третье лицо", "Движение"], ["Колесо", "отдалить камеру", "Движение"],
		[key.call("server_list"), "список серверов", "Серверы и комнаты"], [key.call("interact"), "действие рядом, экран вблизи", "Серверы и комнаты"], [key.call("places"), "куда пойти", "Серверы и комнаты"], [key.call("go_home"), "домой", "Серверы и комнаты"],
		[key.call("tablet"), "планшет с терминалом", "Серверы и комнаты"], [key.call("people"), "кто на сервере", "Серверы и комнаты"], [key.call("build"), "расставить предметы", "Серверы и комнаты"]]
	if core.live:
		out.append([key.call("files"), "файлы и флешка", "Серверы и комнаты"])
	return out + [[key.call("inventory"), "инвентарь и настройки", "Остальное"], [key.call("gestures") + " или 1–9", "действия персонажа", "Остальное"], [key.call("moods"), "эмоции", "Остальное"],
		[key.call("cycle_graphics"), "графика", "Остальное"], ["Esc", "вернуть курсор", "Остальное"], [key.call("toggle_hints"), "свернуть подсказки", "Остальное"]]


func _build_hints() -> PanelContainer:
	var out := PanelContainer.new()
	out.mouse_filter = Control.MOUSE_FILTER_IGNORE
	out.visible = inventory.hints_on or _full
	if _full:
		out.add_theme_stylebox_override("panel", _panel(0.94))
		var parts := HBoxContainer.new()
		parts.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parts.add_theme_constant_override("separation", 36)
		var columns := {}
		for item: Array in _hint_rows():
			if not columns.has(item[2]):
				var column := VBoxContainer.new()
				column.mouse_filter = Control.MOUSE_FILTER_IGNORE
				column.add_theme_constant_override("separation", 7)
				column.add_child(Sheet._text(item[2], 14, Sheet.DIM))
				columns[item[2]] = column
				parts.add_child(column)
			var strip := Sheet.row(columns[item[2]], 10)
			strip.add_child(Sheet.KeyLine.cap(item[0]))
			strip.add_child(Sheet._text(item[1], 15, Sheet.INK))
		out.add_child(parts)
	else:
		var plate := _panel(0.72)
		plate.content_margin_top = 8
		plate.content_margin_bottom = 8
		out.add_theme_stylebox_override("panel", plate)
		var strip := Sheet.row(out, 18)
		for item: Array in [["interact", "действие"], ["server_list", "серверы"], ["places", "куда пойти"], ["tablet", "терминал"], ["inventory", "инвентарь"], ["toggle_hints", "все клавиши"]]:
			var pair := Sheet.row(strip, 7)
			pair.add_child(Sheet.KeyLine.cap(Keys.name_of(item[0])))
			pair.add_child(Sheet._text(item[1], 14, Sheet.SOFT))
	out.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 24)
	out.grow_vertical = Control.GROW_DIRECTION_BEGIN
	return out


func _build_pause() -> Control:
	var shade := ColorRect.new()
	shade.color = Color(0.015, 0.018, 0.024, 0.50)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _panel(0.88))
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 6)
	var title := _text("Щёлкните или нажмите Enter, чтобы войти", 20, Color(0.96, 0.97, 1.0))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var note := _text("Esc вернёт курсор в любой момент", 15, Color(0.70, 0.75, 0.81))
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(title)
	column.add_child(note)
	panel.add_child(column)
	centre.add_child(panel)
	shade.add_child(centre)
	return shade
