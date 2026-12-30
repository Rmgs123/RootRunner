extends Control
## Экран вблизи: слева всё, что на нём можно показать, справа содержимое. Терминал принимает ввод.
## Выбор здесь сразу виден на том же экране в комнате.
## Настоящей оболочке уходят все клавиши, и Esc тоже, поэтому отойти от неё можно по Shift + Esc или крестиком.

signal closed
## Просьба открыть файлы проекта, который показан на экране.
signal browse(path: String)
## Дома на экран можно вывести другой сервер.
signal swap(screen: String)

const Base := preload("res://scripts/server_list.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Page := preload("res://scripts/page.gd")

const LiveTerminal := preload("res://scripts/live_terminal.gd")

## Клавиша → имя для настоящей оболочки.
const KEYS := {KEY_ENTER: "enter", KEY_KP_ENTER: "enter", KEY_BACKSPACE: "backspace", KEY_TAB: "tab", KEY_BACKTAB: "tab", KEY_ESCAPE: "escape", KEY_UP: "up", KEY_DOWN: "down", KEY_LEFT: "left", KEY_RIGHT: "right",
	KEY_HOME: "home", KEY_END: "end", KEY_INSERT: "insert", KEY_DELETE: "delete", KEY_PAGEUP: "page_up", KEY_PAGEDOWN: "page_down",
	KEY_F1: "f1", KEY_F2: "f2", KEY_F3: "f3", KEY_F4: "f4", KEY_F5: "f5", KEY_F6: "f6", KEY_F7: "f7", KEY_F8: "f8", KEY_F9: "f9", KEY_F10: "f10", KEY_F11: "f11", KEY_F12: "f12"}
## Размер букв настоящего терминала вблизи.
const LETTERS := 19

const EDIT := {KEY_ENTER: "enter", KEY_KP_ENTER: "enter", KEY_BACKSPACE: "back", KEY_UP: "up", KEY_DOWN: "down"}

var player: Node
var feeds: Feeds
var screen := ""
## Экран стоит дома: сервер на нём выбирает пользователь.
var at_home := false

var _title: Label
var _rows: VBoxContainer
var _scroll: ScrollContainer
var _page := Page.new()
var _hint: Label
var _cards := {}
var _resume := false


var _typed := -100000
var _panel: PanelContainer
var _side: VBoxContainer
var _power: Button
var _share: Button
## Кнопку питания нажали один раз, до этого времени ждём второго.
var _sure := 0
var _ask: PanelContainer
var _ask_text: Label
## Ячейка, с которой мышь начала выделение.
var _from := Vector2i(-1, -1)

## Сколько точек справа оставить открытому рядом справочнику.
var dock := 0.0:
	set(value):
		dock = value
		if _panel:
			_panel.offset_right = -48.0 - dock
			# Вдвоём им тесно: список уступает место терминалу, Alt со стрелками работает и без него.
			_side.visible = dock == 0.0


func setup(who: Node) -> void:
	player = who
	visible = false
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_STOP
	var shade := ColorRect.new()
	shade.color = Color(0.01, 0.014, 0.02, 0.60)
	shade.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	shade.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(shade)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(PRESET_FULL_RECT)
	panel.offset_left = 48
	panel.offset_right = -48
	panel.offset_top = 66
	panel.offset_bottom = -34
	panel.add_theme_stylebox_override("panel", Base._box(Color(0.035, 0.043, 0.055, 0.97), 8, 18))
	add_child(panel)
	_panel = panel
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)
	var body := HBoxContainer.new()
	body.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 18)
	column.add_child(body)
	var side := VBoxContainer.new()
	side.custom_minimum_size.x = 330
	side.add_theme_constant_override("separation", 10)
	body.add_child(side)
	_side = side
	_title = Base._text("", 20, Color(0.96, 0.97, 1.0))
	_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var head := HBoxContainer.new()
	side.add_child(head)
	_title.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(_title)
	var cross := Button.new()
	cross.text = "×"
	cross.tooltip_text = "Отойти от экрана"
	cross.focus_mode = FOCUS_NONE
	cross.flat = true
	cross.size_flags_vertical = SIZE_SHRINK_BEGIN
	cross.add_theme_font_size_override("font_size", 26)
	cross.pressed.connect(open.bind(false))
	head.add_child(cross)
	var keys := HBoxContainer.new()
	keys.add_theme_constant_override("separation", 8)
	side.add_child(keys)
	_power = _key("Закрывает или открывает оболочку на сервере", _on_power)
	_share = _key("Alt + S. Все в комнате увидят этот экран, печатать сможете только вы", _on_share)
	keys.add_child(_power)
	keys.add_child(_share)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	side.add_child(_scroll)
	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 4)
	_scroll.add_child(_rows)
	_page.size_flags_horizontal = SIZE_EXPAND_FILL
	_page.size_flags_vertical = SIZE_EXPAND_FILL
	_page.clip_contents = true
	_page.columns = 100
	_page.close = true
	_page.gui_input.connect(_on_mouse)
	_page.resized.connect(_fit)
	body.add_child(_page)
	_hint = Base._text("", 15, Color(0.70, 0.75, 0.81))
	# Иначе длинная строка не даёт экрану сузиться рядом со справочником.
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_hint)
	_build_ask()
	var blink := Timer.new()
	blink.wait_time = 0.55
	blink.autostart = true
	blink.timeout.connect(func() -> void:
		if visible:
			_page.cursor = not _page.cursor
			_page.queue_redraw())
	add_child(blink)


func _key(note: String, act: Callable) -> Button:
	var button := Button.new()
	button.tooltip_text = note
	button.focus_mode = FOCUS_NONE
	button.size_flags_horizontal = SIZE_EXPAND_FILL
	button.clip_text = true
	button.add_theme_font_size_override("font_size", 15)
	button.pressed.connect(act)
	return button


## Работающую оболочку закрывает второе нажатие.
func _on_power() -> void:
	if feeds.running(screen) and Time.get_ticks_msec() > _sure:
		_sure = Time.get_ticks_msec() + 4000
		_show_keys()
		create_tween().tween_interval(4.05).finished.connect(_show_keys)
		return
	_sure = 0
	_say(feeds.power(screen))
	_show_keys()


func _on_share() -> void:
	_say(feeds.share(screen))
	_show_keys()


func _say(error: String) -> void:
	if error:
		_hint.text = error


func _show_keys() -> void:
	if feeds == null or _power == null:
		return
	_power.text = ("Точно выключить?" if Time.get_ticks_msec() <= _sure and feeds.running(screen) else "Выключить") if feeds.lit(screen) else "Включить"
	_share.visible = not at_home and screen != Feeds.OWN
	_share.text = "Не показывать" if feeds.shared.has(screen) else "Показать всем"
	_share.disabled = feeds.shown.has(_page.feed)
	_share.modulate = Color(1.0, 0.74, 0.42) if feeds.shared.has(screen) else Color.WHITE


func _build_ask() -> void:
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	centre.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(centre)
	_ask = PanelContainer.new()
	var box := Base._box(Color(0.10, 0.12, 0.15, 0.98), 8, 22)
	box.set_border_width_all(2)
	box.border_color = Color(1.0, 0.70, 0.32)
	_ask.add_theme_stylebox_override("panel", box)
	_ask.visible = false
	_ask_text = Base._text("", 19, Color(0.96, 0.97, 1.0))
	_ask_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_ask.add_child(_ask_text)
	centre.add_child(_ask)


## Настоящая оболочка, открытая вблизи, или null.
func _shell() -> LiveTerminal:
	return feeds.terminal(_page.feed) as LiveTerminal if feeds else null


## Размер оболочки задаёт только экран, открытый вблизи: остальные показывают ту же сетку мельче или крупнее.
func _fit() -> void:
	var shell := _shell()
	if visible and shell and _page.size.x > 200.0:
		shell.fit(_page.room_for(LETTERS))


## Колесо листает, левая кнопка выделяет и сразу копирует, правая вставляет.
func _on_mouse(event: InputEvent) -> void:
	var shell := _shell()
	if event is InputEventMouseMotion and shell and _from.x >= 0:
		var to := _page.cell_at(event.position)
		_page.selection.assign([_from, to] if to != _from else [])
		_page.queue_redraw()
	if not event is InputEventMouseButton:
		return
	if event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var by := 3 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -3
		if shell:
			shell.scroll(by)
		else:
			_page.back += by
			_page.queue_redraw()
	elif shell and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_page.selection.clear()
			_from = _page.cell_at(event.position)
		else:
			_from = Vector2i(-1, -1)
			_copy()
		_page.queue_redraw()
	elif shell and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		shell.paste(DisplayServer.clipboard_get())


func _copy() -> bool:
	var shell := _shell()
	if shell == null or _page.selection.size() != 2:
		return false
	var a := _page.selection[0]
	var b := _page.selection[1]
	if b.y < a.y or (b.y == a.y and b.x < a.x):
		var other := a
		a = b
		b = other
	var text := shell.select(a, b)
	if text:
		DisplayServer.clipboard_set(text)
	return not text.is_empty()


## Кладёт текст в открытый терминал без Enter. Ложь — вставлять некуда.
func insert(text: String) -> bool:
	var terminal := feeds.terminal(_page.feed) if visible and feeds else null
	if terminal == null or not terminal.accepts():
		return false
	if terminal is LiveTerminal:
		return terminal.paste(text)
	terminal.type(text)
	return true


## Открывает экран комнаты вблизи.
func show_screen(source: Feeds, id: String, home := false) -> void:
	at_home = home
	_leave()
	_sure = 0
	feeds = source
	screen = id
	feeds.changed.connect(_on_changed)
	feeds.arranged.connect(_build)
	_page.feeds = feeds
	_build()
	open(true)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
	if value:
		_resume = player.active
		player.set_active(false)
		_fit.call_deferred()
	else:
		_leave()
		closed.emit()
		if _resume:
			player.set_active(true)


func _leave() -> void:
	if feeds and feeds.changed.is_connected(_on_changed):
		feeds.changed.disconnect(_on_changed)
		feeds.arranged.disconnect(_build)
	_clear()


func _clear() -> void:
	for card: Control in _cards.values():
		_rows.remove_child(card)
		card.queue_free()
	_cards.clear()


func _on_changed(feed: String) -> void:
	if feed == _page.feed:
		_page.queue_redraw()
		_show_ask()
		_show_keys()


func _show_ask() -> void:
	var shell := _shell()
	_ask.visible = shell != null and shell.pasting > 0
	if _ask.visible:
		_ask_text.text = ("Вставить в терминал несколько строк (%d)?" % shell.pasting if shell.pasting > 1 else "В тексте есть служебные знаки. Вставить?") + "\n%s\n\nEnter  вставить      Esc  отменить" % shell.address
		_ask.reset_size()


func _choices() -> Array[Dictionary]:
	var out := feeds.items()
	if feeds.terminals.size() < Feeds.MOST:
		var programs := feeds.programs()
		for program: String in programs:
			out.append({"id": "new:" + program, "title": "+ Новый терминал" + (": " + programs[program] if programs.size() > 1 else "")})
	if at_home:
		out.append({"id": "new:server", "title": "Другой сервер…"})
	return out


func _build() -> void:
	var feed := feeds.on(screen)
	if feed != _page.feed:
		_page.back = 0
		_page.selection.clear()
	_page.feed = feed
	_page.queue_redraw()
	_title.text = str(feeds.record.get("name", "Сервер не выбран")) + "\nЧто показать на экране"
	_clear()
	for item in _choices():
		var on: bool = item.id == feed
		var fresh_one: bool = item.id.begins_with("new:")
		var card := PanelContainer.new()
		var box := Base._box(Color(0.13, 0.17, 0.21) if on else Color(0.065, 0.078, 0.095), 5, 8)
		box.border_width_left = 4
		box.border_color = Color(1.0, 0.84, 0.60) if on else Color(0.065, 0.078, 0.095)
		card.add_theme_stylebox_override("panel", box)
		var label := Base._text(item.title, 16, Color(0.36, 0.95, 0.66) if fresh_one else (Color(0.96, 0.97, 1.0) if on else Color(0.76, 0.81, 0.86)))
		label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		label.clip_text = true
		card.add_child(label)
		card.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				choose.call_deferred(item.id))
		_rows.add_child(card)
		_cards[item.id] = card
	if _cards.has(feed):
		_reveal.call_deferred(feed)
	_fit.call_deferred()
	_show_ask()
	_show_keys()
	var terminal := feeds.terminal(feed)
	if terminal is LiveTerminal:
		_hint.text = "Shift + Esc  отойти      Alt + ↑ ↓  сменить      Alt + N  новый терминал      Alt + W  закрыть      " + ("" if at_home or screen == Feeds.OWN else "Alt + S  показать всем      ") + "Shift + PageUp  листать      выделение копирует, правая кнопка вставляет"
		return
	_hint.text = "Alt + ↑ ↓  сменить      Alt + N  новый терминал      " + ("Alt + W  закрыть терминал      PageUp, PageDown  листать      " if terminal else "") + "Esc  отойти      " + ("Учебный терминал, на сервер ничего не уходит" if terminal and terminal.accepts() else ("Enter  открыть файлы" if feeds.live() and feed.begins_with("files:") else "Только просмотр"))


## feed — источник или new:<программа>.
func choose(feed: String) -> void:
	if feed == "new:server":
		open(false)
		swap.emit(screen)
		return
	if feed.begins_with("new:"):
		feed = feeds.start(feed.trim_prefix("new:"), feeds.project(_page.feed).get("name", ""))
		if feed.is_empty():
			_hint.text = "Новый терминал не открылся: нет соединения или их уже слишком много"
	if feed:
		feeds.show(screen, feed)


func _step(by: int) -> void:
	var list := feeds.items()
	var k := 0
	for j in list.size():
		if list[j].id == _page.feed:
			k = j
	choose(list[posmod(k + by, list.size())].id)


func _reveal(feed: String) -> void:
	if _cards.has(feed) and _cards[feed].is_inside_tree():
		_scroll.ensure_control_visible(_cards[feed])


## Печатает ли пользователь прямо сейчас: сидящий персонаж в это время тоже стучит по клавишам.
func typing() -> bool:
	return visible and Time.get_ticks_msec() - _typed < 700


## Клавиши экрана не доходят до мира.
func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	if event.is_action("cycle_graphics"):
		return
	get_viewport().set_input_as_handled()
	if not event.pressed:
		return
	_typed = Time.get_ticks_msec()
	var shell := _shell()
	if shell and shell.pasting:
		if event.is_action_pressed("ui_accept") and event.physical_keycode != KEY_SPACE:
			shell.confirm(true)
		elif event.is_action_pressed("ui_cancel"):
			shell.confirm(false)
		return
	var terminal := feeds.terminal(_page.feed)
	if event.alt_pressed and not event.ctrl_pressed:
		match event.physical_keycode:
			KEY_UP:
				_step(-1)
			KEY_DOWN:
				_step(1)
			KEY_N:
				if not event.echo:
					choose("new:shell")
			KEY_S when not at_home and screen != Feeds.OWN:
				if not event.echo:
					_on_share()
			KEY_W:
				if terminal and not event.echo:
					feeds.close(terminal.id)
			_:
				if shell and event.unicode >= 32:
					shell.press(char(event.unicode), 2)
		return
	if shell:
		_drive(shell, event)
		return
	if event.is_action_pressed("ui_cancel"):
		open(false)
	elif feeds.live() and _page.feed.begins_with("files:") and event.keycode in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
		browse.emit(feeds.project(_page.feed).get("path", ""))
	elif event.keycode in [KEY_PAGEUP, KEY_PAGEDOWN]:
		_page.back += 8 if event.keycode == KEY_PAGEUP else -8
		_page.queue_redraw()
	elif terminal and terminal.accepts():
		_page.back = 0
		if event.ctrl_pressed and not event.alt_pressed:
			if event.physical_keycode == KEY_C:
				terminal.press("cancel")
			elif event.physical_keycode == KEY_L:
				terminal.press("clear")
		elif EDIT.has(event.keycode):
			terminal.press(EDIT[event.keycode])
		elif event.unicode >= 32:
			terminal.type(char(event.unicode))
	elif event.keycode in [KEY_UP, KEY_DOWN]:
		_step(-1 if event.keycode == KEY_UP else 1)


## Клавиши настоящей оболочки. Себе экран оставляет только сочетания с Shift, которых программы не ждут.
func _drive(shell: LiveTerminal, event: InputEventKey) -> void:
	var code: Key = event.keycode
	if event.shift_pressed and code == KEY_ESCAPE:
		open(false)
	elif not shell.accepts():
		if code in [KEY_ENTER, KEY_KP_ENTER] and not event.echo:
			shell.start()
			_fit()
		elif code == KEY_ESCAPE:
			open(false)
	elif event.shift_pressed and code in [KEY_PAGEUP, KEY_PAGEDOWN]:
		shell.scroll(int(shell.state.rows) / 2 * (1 if code == KEY_PAGEUP else -1))
	elif event.shift_pressed and ((event.ctrl_pressed and event.physical_keycode == KEY_V) or code == KEY_INSERT):
		shell.paste(DisplayServer.clipboard_get())
	elif event.shift_pressed and event.ctrl_pressed and event.physical_keycode == KEY_C:
		_copy()
	else:
		if _page.selection:
			_page.selection.clear()
		var mods := (1 if event.shift_pressed else 0) + (4 if event.ctrl_pressed else 0) + (2 if event.alt_pressed else 0)
		if KEYS.has(code):
			shell.press(KEYS[code], mods)
		elif event.unicode >= 32:
			# Правый Alt печатает знаки вместе с Ctrl и Alt, это обычный текст.
			shell.type(char(event.unicode))
		elif event.ctrl_pressed and event.physical_keycode >= KEY_A and event.physical_keycode <= KEY_Z:
			# Сочетания работают по месту клавиши, раскладка не важна.
			shell.press(char(event.physical_keycode).to_lower(), mods & 6)
		elif event.ctrl_pressed and event.physical_keycode in [KEY_SPACE, KEY_BRACKETLEFT, KEY_BACKSLASH, KEY_BRACKETRIGHT]:
			shell.press(char(event.physical_keycode), 4)
