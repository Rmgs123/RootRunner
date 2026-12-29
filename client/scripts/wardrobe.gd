extends Control
## Выбор персонажа и скина у домашнего гардероба. Слева список, на подиуме живой персонаж.
## Стрелки вверх и вниз — персонаж, влево и вправо — скин, Q и E или мышь — повернуть, Enter — надеть, Esc — оставить прежнего.

signal worn(title: String)

const Base := preload("res://scripts/server_list.gd")
const Avatar := preload("res://scripts/avatar/avatar.gd")
const Profile := preload("res://scripts/avatar/avatar_profile.gd")
const Roster := preload("res://scripts/avatar/roster.gd")

const INK := Color(0.96, 0.97, 1.0)
const SOFT := Color(0.70, 0.75, 0.81)
## Пока выбор листают, модель не читается с диска.
const SETTLE := 0.12

var player: Node
var people: Array[Dictionary] = []
var at := 0
var skin := 0
## Кто сейчас на подиуме. Уходит к игроку при выборе, поэтому второй раз не загружается.
var preview: Avatar
var shown := ""

var _stand := {}
var _camera: Camera3D
var _view := 0.0
var _spin := 0.0
var _spin_goal := 0.0
var _rows: VBoxContainer
var _cards: Array[PanelContainer] = []
var _skins: HBoxContainer
var _status: Label
var _resume := false
var _wait := -1.0
var _task := -1
var _loading := ""
var _loaded: Profile
var _from := Transform3D.IDENTITY


func setup(who: Node) -> void:
	player = who
	visible = false
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_STOP
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Base._box(Color(0.035, 0.043, 0.055, 0.92), 8, 22))
	panel.set_anchors_and_offsets_preset(PRESET_CENTER_LEFT, PRESET_MODE_MINSIZE, 48)
	panel.grow_vertical = GROW_DIRECTION_BOTH
	add_child(panel)
	var column := VBoxContainer.new()
	column.custom_minimum_size.x = 440
	column.add_theme_constant_override("separation", 12)
	panel.add_child(column)
	column.add_child(Base._text("Гардероб", 28, INK))
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)
	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 5)
	scroll.add_child(_rows)
	_rows.minimum_size_changed.connect(func() -> void: scroll.custom_minimum_size.y = clampf(_rows.get_combined_minimum_size().y, 40.0, 400.0))
	column.add_child(Base._text("Скин", 17, SOFT))
	_skins = HBoxContainer.new()
	_skins.add_theme_constant_override("separation", 8)
	column.add_child(_skins)
	_status = Base._text("", 17, SOFT)
	_status.custom_minimum_size.y = 26
	column.add_child(_status)
	column.add_child(Base._text("↑ ↓  персонаж      ← →  скин      Q  E  повернуть\nEnter  надеть      Esc  оставить прежнего", 15, SOFT))
	_camera = Camera3D.new()
	_camera.fov = 34.0
	_camera.near = 0.05
	add_child(_camera)
	if DirAccess.dir_exists_absolute(Roster.folder()):
		Avatar.warm.call_deferred(player)


## stand — описание подиума из комнаты: at — верх подиума, yaw — куда смотрит персонаж, eye и aim — откуда и куда смотрит камера.
func show_stand(stand: Dictionary) -> void:
	_stand = stand
	people = Roster.list()
	at = people.size() - 1
	skin = 0
	var now: String = player.avatar.source
	for k in people.size():
		for j in people[k].skins.size():
			if people[k].skins[j].profile == now:
				at = k
				skin = j
	_spin = 0.0
	_spin_goal = 0.0
	_view = 0.0
	_from = player.camera.global_transform
	_build()
	open(true)
	_pick_changed(0.0)


func open(value: bool) -> void:
	if value == visible:
		return
	visible = value
	if value:
		_resume = player.active
		player.set_active(false)
		_camera.global_transform = _from
		_camera.fov = player.camera.fov
		_camera.current = true
	else:
		_drop_preview()
		player.camera.current = true
		if _resume:
			player.set_active(true)


func _drop_preview() -> void:
	_wait = -1.0
	shown = ""
	if preview:
		preview.queue_free()
		preview = null


func _build() -> void:
	for card in _cards:
		_rows.remove_child(card)
		card.queue_free()
	_cards.clear()
	for k in people.size():
		var card := PanelContainer.new()
		var line := HBoxContainer.new()
		line.mouse_filter = MOUSE_FILTER_IGNORE
		var name_label := Base._text(people[k].title, 19, INK)
		name_label.size_flags_horizontal = SIZE_EXPAND_FILL
		line.add_child(name_label)
		if people[k].skins.size() > 1:
			line.add_child(Base._text("скинов: %d" % people[k].skins.size(), 15, SOFT))
		card.add_child(line)
		card.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				choose(k, 0))
		_rows.add_child(card)
		_cards.append(card)
	_mark()


func _mark() -> void:
	for k in _cards.size():
		_cards[k].add_theme_stylebox_override("panel", _plate(k == at))
	for chip in _skins.get_children():
		_skins.remove_child(chip)
		chip.queue_free()
	for j in people[at].skins.size():
		var chip := PanelContainer.new()
		chip.add_theme_stylebox_override("panel", _plate(j == skin))
		chip.add_child(Base._text(people[at].skins[j].title, 17, INK))
		chip.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				choose(at, j))
		_skins.add_child(chip)
	_reveal.call_deferred()


func _reveal() -> void:
	if visible and at < _cards.size() and _cards[at].is_inside_tree():
		_rows.get_parent().ensure_control_visible(_cards[at])


static func _plate(on: bool) -> StyleBoxFlat:
	var box := Base._box(Color(0.13, 0.17, 0.21) if on else Color(0.065, 0.078, 0.095), 6, 9)
	box.border_width_left = 5
	box.border_color = Color(1.0, 0.84, 0.60) if on else Color(0.065, 0.078, 0.095)
	return box


func choose(who: int, look: int) -> void:
	who = posmod(who, people.size())
	look = posmod(look, people[who].skins.size())
	if who == at and look == skin:
		return
	at = who
	skin = look
	_mark()
	_pick_changed(SETTLE)


func _pick() -> Dictionary:
	return people[at].skins[skin]


func _pick_changed(wait: float) -> void:
	_wait = wait
	_status.text = "Загрузка…"


## Модель читается в фоновом потоке: картинка в это время не замирает.
func _load_now() -> void:
	_wait = -1.0
	_loading = _pick().profile
	if _loading.is_empty():
		_loaded = null
		_put_on_stand()
		return
	_loaded = Profile.new()
	_task = WorkerThreadPool.add_task(_loaded.open.bind(_loading), true, "Персонаж")


func _put_on_stand() -> void:
	# За время загрузки выбор мог уйти дальше.
	if _loading != _pick().profile or not visible:
		if _loaded and _loaded.scene:
			_loaded.scene.free()
		_loaded = null
		return
	if _loaded and _loaded.problem:
		_status.text = "Не загрузился: " + _loaded.problem
		_loaded = null
		return
	var next := Avatar.new()
	next.jacket = player.avatar.jacket
	get_tree().root.add_child(next)
	next.wear(_loaded, _loading)
	_loaded = null
	if preview:
		preview.free()
	preview = next
	shown = _loading
	next.reset(_stand.at, _facing())
	next.set_shown(true)
	next.motion.play("wave")
	var tall: float = _pick().height
	_status.text = ("Рост %s м" % ("%.2f" % tall).replace(".", ",") if tall > 0.0 else "Без внешней модели") + (" · сейчас на вас" if shown == player.avatar.source else "")


func _facing() -> float:
	return _stand.yaw + _spin


func _process(dt: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_put_on_stand()
	if not visible:
		return
	if _wait >= 0.0 and _task < 0:
		_wait -= dt
		if _wait <= 0.0:
			_load_now()
	_spin += (_spin_goal - _spin) * (1.0 - exp(-dt * 10.0))
	if preview:
		preview.tick(dt, _stand.at, _facing(), Vector3.ZERO, _facing(), 0.0)
	_view = minf(_view + dt / 0.55, 1.0)
	var e := smoothstep(0.0, 1.0, _view)
	var goal := Transform3D(Basis.IDENTITY, _stand.eye).looking_at(_stand.aim)
	_camera.global_transform = _from.interpolate_with(goal, e)
	_camera.fov = lerpf(player.camera.fov, 34.0, e)


## Надеть того, кто на подиуме.
func wear() -> void:
	if _task >= 0 or _wait >= 0.0 or preview == null or shown != _pick().profile:
		return
	var title: String = people[at].title + ("" if people[at].skins.size() < 2 else " · " + _pick().title)
	Roster.remember(people[at].id, _pick().id)
	var next := preview
	preview = null
	if next.source == player.avatar.source:
		next.queue_free()
	else:
		player.wear(next)
		worn.emit(title)
	open(false)


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT and event.position.x > size.x * 0.36:
		_spin_goal += event.relative.x * 0.010
		return
	if not event is InputEventKey or event.is_action("cycle_graphics"):
		return
	get_viewport().set_input_as_handled()
	if event.is_action_pressed("ui_cancel"):
		open(false)
	elif event.is_action_pressed("ui_accept"):
		wear()
	elif event.is_action_pressed("ui_up", true):
		choose(at - 1, 0)
	elif event.is_action_pressed("ui_down", true):
		choose(at + 1, 0)
	elif event.is_action_pressed("ui_left"):
		choose(at, skin - 1)
	elif event.is_action_pressed("ui_right"):
		choose(at, skin + 1)
	elif event.pressed and event.physical_keycode in [KEY_Q, KEY_E]:
		_spin_goal += 0.45 if event.physical_keycode == KEY_E else -0.45


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		if _loaded and _loaded.scene:
			_loaded.scene.free()
