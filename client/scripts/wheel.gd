extends "res://scripts/sheet.gd"
## Колесо выбора: мышь указывает направление, цифры выбирают сразу, стрелки идут по кругу.
## Клавишу колеса можно удерживать: отпустили — выбрано. В середине — живое лицо персонажа, если оно есть.

signal picked(name: String)
## Нажата клавиша другого колеса.
signal other(action: String)

const Avatar := preload("res://scripts/avatar/avatar.gd")
const OUTER := 292.0
const INNER := 128.0
const FACE := 116.0
## По столько пунктов на странице: их хватает цифрам 1–9.
const PAGE := 9
## Удержание дольше этого — выбор отпусканием.
const HELD := 0.3

var items: Array[Dictionary] = []
## Что под курсором, -1 — середина.
var at := -1
var page := 0
## Действие, которым открыто колесо.
var action := ""

var _title: Label
var _foot: Label
var _dial := Control.new()
var _view := SubViewport.new()
var _camera := Camera3D.new()
var _avatar: Avatar
var _was := ""
var _opened_at := 0
var _middle := ""
## Где курсор появился. Пока он там, выбор не меняется: его ставит сама система.
var _from := Vector2.INF


func setup(who: Node) -> void:
	_frame(who)
	# Рамки нет: вокруг колеса виден мир и сам персонаж.
	panel.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	column.alignment = BoxContainer.ALIGNMENT_CENTER
	_title = _text("", 26, INK)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(_title)
	_dial.custom_minimum_size = Vector2.ONE * (OUTER * 2.0 + 8.0)
	_dial.mouse_filter = MOUSE_FILTER_IGNORE
	_dial.draw.connect(_paint)
	column.add_child(_dial)
	_foot = _text("", 15, SOFT)
	_foot.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(_foot)
	for words: Label in [_title, _foot]:
		words.add_theme_stylebox_override("normal", _box(BACK, 6, 8))
		words.size_flags_horizontal = SIZE_SHRINK_CENTER
	# Портрет смотрит на того же персонажа в том же мире, но видит только его слой.
	_view.size = Vector2i.ONE * int(FACE * 3.0)
	_view.msaa_3d = Viewport.MSAA_4X
	_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_view)
	_camera.cull_mask = Avatar.LAYER | Avatar.PORTRAIT
	_camera.fov = 21.0
	_camera.near = 0.05
	_camera.far = 3.0
	var air := Environment.new()
	air.background_mode = Environment.BG_COLOR
	air.background_color = Color(0.10, 0.13, 0.17)
	air.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	air.ambient_light_color = Color.WHITE
	air.ambient_light_energy = 0.7
	_camera.environment = air
	_view.add_child(_camera)
	set_process(false)


## Ключи пункта: name, title, note, off — почему сейчас нельзя, here — уже выбрано. face — чьё лицо показать в середине.
func show_wheel(by: String, title: String, list: Array[Dictionary], middle: String, face: Avatar = null) -> void:
	action = by
	items = list
	_title.text = title
	_middle = middle
	_avatar = face
	_was = face.mood if face else ""
	at = -1
	page = 0
	for k in items.size():
		if items[k].get("here", false):
			at = k
			page = floori(k / float(PAGE))
	_opened_at = Time.get_ticks_msec()
	_from = Vector2.INF
	_foot.text = "Мышь, ← → или 1–9  выбрать      %sEnter  подтвердить      Esc  закрыть" % ("Tab или колёсико  ещё      " if items.size() > PAGE else "")
	open(true)
	_choose(at)


func _opened() -> void:
	_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS if _avatar else SubViewport.UPDATE_DISABLED
	set_process(_avatar != null)
	if _avatar:
		_avatar.portrait = true
		_process(0.0)


## Просмотренное, но не выбранное выражение не остаётся на лице.
func _leaving() -> void:
	if _avatar and is_instance_valid(_avatar):
		_avatar.express(_was)
		_avatar.portrait = false
	_avatar = null
	_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	set_process(false)


func _process(_dt: float) -> void:
	if not is_instance_valid(_avatar):
		return
	var head: Vector3 = _avatar.face()
	var turn := Basis(Vector3.UP, _avatar.global_rotation.y + 0.22)
	_camera.look_at_from_position(head + turn * Vector3(0, 0.05, 1.15), head + Vector3(0, 0.05, 0))
	_dial.queue_redraw()


func _choose(k: int) -> void:
	at = k
	if at >= 0:
		page = floori(at / float(PAGE))
	if _avatar:
		_avatar.express(items[at].name if at >= 0 else "", true)
	_dial.queue_redraw()


func _turn(step: int) -> void:
	page = posmod(page + step, ceili(items.size() / float(PAGE)))
	_choose(-1)


func _pick() -> void:
	if at >= 0 and items[at].get("off", ""):
		return
	var name: String = items[at].name if at >= 0 else ""
	open(false)
	picked.emit(name)


func _first() -> int:
	return page * PAGE


func _count() -> int:
	return mini(PAGE, items.size() - _first())


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventMouseMotion:
		var way: Vector2 = event.position - _dial.get_global_rect().get_center()
		if _from == Vector2.INF:
			_from = event.position
		if event.position.distance_to(_from) < 12.0:
			return
		_from = -Vector2.ONE * 1e6
		var next := -1
		if way.length() > INNER * 0.9:
			next = _first() + posmod(roundi((way.angle() + PI * 0.5) / TAU * _count()), _count())
		if next != at:
			_choose(next)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_pick()
		elif event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN] and items.size() > PAGE:
			_turn(1 if event.button_index == MOUSE_BUTTON_WHEEL_DOWN else -1)
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			open(false)
	elif event is InputEventKey:
		if event.is_action("cycle_graphics"):
			return
		if event.is_action_released(action) and at >= 0 and Time.get_ticks_msec() - _opened_at > HELD * 1000.0:
			_opened_at = Time.get_ticks_msec() + 3600000
			_pick()
		elif event.pressed:
			_press(event)
	else:
		return
	get_viewport().set_input_as_handled()


func _press(event: InputEventKey) -> void:
	var digit := event.physical_keycode - KEY_1
	if event.is_action_pressed("ui_cancel") or event.is_action_pressed(action):
		open(false)
	elif event.is_action_pressed("ui_accept"):
		_pick()
	elif event.physical_keycode == KEY_TAB and items.size() > PAGE:
		if not event.echo:
			_turn(-1 if event.shift_pressed else 1)
	elif event.is_action_pressed("ui_right", true) or event.is_action_pressed("ui_down", true):
		_choose(_first() + (posmod(at - _first() + 1, _count()) if at >= 0 else 0))
	elif event.is_action_pressed("ui_left", true) or event.is_action_pressed("ui_up", true):
		_choose(_first() + posmod((at - _first() if at >= 0 else 0) - 1, _count()))
	elif digit >= 0 and digit < _count() and not event.echo:
		_choose(_first() + digit)
		_pick()
	elif event.is_action_pressed("gestures") or event.is_action_pressed("moods"):
		var next := "gestures" if event.is_action_pressed("gestures") else "moods"
		open(false)
		other.emit(next)


func _paint() -> void:
	var c := _dial.size * 0.5
	var font := get_theme_default_font()
	var n := _count()
	for k in n:
		var item := items[_first() + k]
		var on := _first() + k == at
		var off: bool = not (item.get("off", "") as String).is_empty()
		var mid := TAU * k / n - PI * 0.5
		var half := PI / n - 0.012
		var outer := OUTER + (4.0 if on else 0.0)
		var shape := PackedVector2Array()
		for j in 13:
			shape.append(c + Vector2.from_angle(mid - half + half * j / 6.0) * outer)
		for j in 13:
			shape.append(c + Vector2.from_angle(mid + half - half * j / 6.0) * INNER)
		_dial.draw_colored_polygon(shape, Color(0.16, 0.21, 0.26, 0.97) if on else Color(0.045, 0.055, 0.07, 0.94))
		if on:
			_dial.draw_arc(c, outer - 2.0, mid - half, mid + half, 24, CHOSEN if not off else DIM, 4.0, true)
		if item.get("here", false):
			_dial.draw_arc(c, INNER + 3.0, mid - half, mid + half, 24, DONE, 4.0, true)
		var spot := c + Vector2.from_angle(mid) * (INNER + OUTER) * 0.5
		var ink := DIM if off else (INK if on else Color(0.84, 0.88, 0.92))
		_word(font, str(k + 1), spot + Vector2(0, -12), 15, AMBER if not off else DIM)
		var words: PackedStringArray = (item.title as String).split("\n")
		for j in words.size():
			_word(font, words[j], spot + Vector2(0, 10 + j * 20), 17, ink)
	_centre(font, c)
	if items.size() > PAGE:
		var pages := ceili(items.size() / float(PAGE))
		for k in pages:
			_dial.draw_circle(Vector2(_dial.size.x - 14 - (pages - 1 - k) * 20, _dial.size.y - 12), 5.0, CHOSEN if k == page else DIM, true, -1.0, true)


func _centre(font: Font, c: Vector2) -> void:
	var title: String = items[at].title.replace("\n", " ") if at >= 0 else _middle
	if _avatar:
		var ring := PackedVector2Array()
		var uvs := PackedVector2Array()
		for k in 64:
			var way := Vector2.from_angle(TAU * k / 64.0)
			ring.append(c + way * FACE)
			uvs.append(Vector2(0.5, 0.5) + way * 0.5)
		_dial.draw_colored_polygon(ring, Color.WHITE, uvs, _view.get_texture())
		_dial.draw_arc(c, FACE, 0, TAU, 64, CHOSEN if at < 0 else Color(0.20, 0.25, 0.30), 3.0, true)
		var wide := font.get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x + 24
		_dial.draw_style_box(_box(BACK, 6, 0), Rect2(c + Vector2(-wide * 0.5, FACE - 42), Vector2(wide, 30)))
		_word(font, title, c + Vector2(0, FACE - 27), 17, INK)
		return
	_dial.draw_circle(c, FACE, Color(0.03, 0.037, 0.048, 0.94), true, -1.0, true)
	_word(font, title, c + Vector2(0, -12 if at >= 0 else 0), 20, INK if at >= 0 else SOFT)
	if at >= 0:
		var off: String = items[at].get("off", "")
		var words: PackedStringArray = (off if off else items[at].get("note", "") as String).split("\n")
		for k in words.size():
			_word(font, words[k], c + Vector2(0, 14 + k * 19), 14, AMBER if off else SOFT)


## Надпись серединой в точке.
func _word(font: Font, words: String, point: Vector2, height: int, ink: Color) -> void:
	var wide := font.get_string_size(words, HORIZONTAL_ALIGNMENT_LEFT, -1, height).x
	_dial.draw_string(font, point + Vector2(-wide * 0.5, height * 0.36), words, HORIZONTAL_ALIGNMENT_LEFT, -1, height, ink)
