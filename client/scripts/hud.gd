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

var _hints: PanelContainer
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
	_toast = _text("", 22, Color(0.93, 0.95, 0.98))
	_toast.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 48)
	_toast.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_toast.modulate.a = 0.0
	add_child(_toast)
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
	inventory.hints.connect(func(on: bool) -> void: _hints.visible = on)
	inventory.rebound.connect(_rename_keys)
	handbook.beside = func() -> bool: return screen.visible
	handbook.keys_taken.connect(func(_on: bool) -> void: _share())
	# Порядок важен: кто добавлен позже, тот первым получает клавиши.
	_layers = [list, places, shelf, sources, limit, breaker, journal, route, wheel, screen, wardrobe, form, install, inventory, handbook, files, project, people, racks, key, secret, farewell, access, update, leave]
	for layer in _layers:
		add_child(layer)
		layer.visibility_changed.connect(_share)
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
	_hints.modulate.a = 0.0 if wardrobe.visible or racks.visible else 1.0
	_prompt.modulate.a = 0.0 if wheel.visible or racks.visible else 1.0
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
		_hints.visible = not _hints.visible
		inventory.hints_on = _hints.visible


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
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.035, 0.043, 0.055, alpha)
	box.set_corner_radius_all(6)
	box.content_margin_left = 18
	box.content_margin_right = 18
	box.content_margin_top = 14
	box.content_margin_bottom = 14
	return box


func _tag() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 14)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not core.live:
		row.add_child(_text("ДЕМО", 16, Color(1.0, 0.70, 0.32)))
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
	warm.bg_color = Color(1.0, 0.70, 0.32)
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
	var plate := _panel(1.0)
	plate.bg_color = Color(0.90, 0.92, 0.95)
	plate.content_margin_top = 3
	plate.content_margin_bottom = 3
	plate.content_margin_left = 13
	plate.content_margin_right = 13
	cap.add_theme_stylebox_override("panel", plate)
	cap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cap.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_prompt_letter = _text(Keys.name_of("interact"), 22, Color(0.05, 0.06, 0.08))
	_prompt_letter.remove_theme_color_override("font_shadow_color")
	cap.add_child(_prompt_letter)
	row.add_child(cap)
	_prompt_key = cap
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 1)
	_prompt_title = _text("", 21, Color(0.96, 0.97, 1.0))
	_prompt_note = _text("", 16, Color(0.76, 0.81, 0.86))
	column.add_child(_prompt_title)
	column.add_child(_prompt_note)
	row.add_child(column)
	_prompt.add_child(row)
	_prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 96)
	_prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_prompt.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(_prompt)


## Клавиши сменили в настройках: подсказки называют новые.
func _rename_keys() -> void:
	_prompt_letter.text = Keys.name_of("interact")
	var shown := _hints.visible
	var place := _hints.get_index()
	remove_child(_hints)
	_hints.queue_free()
	_hints = _build_hints()
	_hints.visible = shown
	add_child(_hints)
	move_child(_hints, place)


func _hint_rows() -> Array:
	var key := Keys.name_of
	var walk := " ".join(["move_forward", "move_left", "move_back", "move_right"].map(key))
	var out := [[walk, "идти"], [key.call("move_fast"), "бег"], ["Мышь или стрелки", "смотреть"], [key.call("toggle_view"), "первое или третье лицо"],
		["Колесо", "отдалить камеру"], [key.call("server_list"), "список серверов"], [key.call("interact"), "действие рядом, экран вблизи"], [key.call("sit"), "сесть или встать"],
		[key.call("crouch"), "присесть: нажать или держать"], [key.call("gestures") + " или 1–9", "действия: помахать, поклониться"], [key.call("moods"), "эмоции"],
		[key.call("places"), "куда пойти"], [key.call("go_home"), "домой"], [key.call("tablet"), "планшет с терминалом"]]
	if core.live:
		out.append([key.call("files"), "файлы и флешка"])
	return out + [["Esc", "вернуть курсор"], [key.call("people"), "кто на сервере"], [key.call("build"), "расставить предметы"], [key.call("cycle_graphics"), "графика"], [key.call("toggle_hints"), "скрыть подсказки"]]


func _build_hints() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _panel(0.62))
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var grid := GridContainer.new()
	grid.columns = 2
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 3)
	for item: Array in _hint_rows():
		grid.add_child(_text(item[0], 15, Color(0.95, 0.97, 1.0)))
		grid.add_child(_text(item[1], 15, Color(0.70, 0.75, 0.81)))
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 8)
	column.add_child(grid)
	ServerList.button(column, Keys.name_of("inventory") + "   инвентарь и настройки", func() -> void: inventory.open(true), false)
	panel.add_child(column)
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 28)
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	return panel


func _build_pause() -> Control:
	var shade := ColorRect.new()
	shade.color = Color(0.02, 0.025, 0.035, 0.45)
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
	var title := _text("Щёлкните или нажмите Enter, чтобы войти", 24, Color(0.96, 0.97, 1.0))
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var note := _text("Esc вернёт курсор в любой момент", 16, Color(0.70, 0.75, 0.81))
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(title)
	column.add_child(note)
	panel.add_child(column)
	centre.add_child(panel)
	shade.add_child(centre)
	return shade
