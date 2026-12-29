extends Node3D
## Точка входа: где находится игрок, переходы между мирами, уровень графики.
## В сцене одновременно один мир. Комната меняется только после удачного подключения, само подключение ведёт link.gd.

const Graphics := preload("res://scripts/graphics.gd")
const Hub := preload("res://scripts/hub.gd")
const Link := preload("res://scripts/link.gd")
const HomeRoom := preload("res://scripts/world/home_room.gd")
const Lobby := preload("res://scripts/world/lobby.gd")
const ServerRoom := preload("res://scripts/world/server_room.gd")
const ProjectRoom := preload("res://scripts/world/project_room.gd")
const DarkRoom := preload("res://scripts/world/dark_room.gd")
const Tablet := preload("res://scripts/world/tablet.gd")
const Core := preload("res://scripts/core.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Crowd := preload("res://scripts/crowd.gd")
const People := preload("res://scripts/people.gd")

const HOME := HomeRoom.HOME
const LOBBY := HomeRoom.LOBBY
const SERVER := HomeRoom.SERVER
const PROJECT := HomeRoom.PROJECT
## Сервер без агента: темнота и один терминал.
const DARK := DarkRoom.DARK
## Место → сцена, имя узла и подпись под адресом.
const PLACES := {HOME: [HomeRoom, "Home", "Личная серверная"], LOBBY: [Lobby, "Lobby", "вестибюль"], SERVER: [ServerRoom, "ServerRoom", "инженерный этаж"],
	PROJECT: [ProjectRoom, "ProjectRoom", "комната проекта"], DARK: [DarkRoom, "Dark", "RootRunner не установлен"]}

## Окно без фокуса рисуется реже: клиент подолгу живёт рядом с другой работой.
var background_fps := 20

## Вымышленные серверы вместо настоящих подключений. Проверки включают это до добавления сцены.
var demo := "--demo" in OS.get_cmdline_user_args()
## Папка со списком серверов. Другую задаёт ключ --data: для проверок и для списка на своём носителе.
var data := _folder()
var core := Core.new()
var hub := Hub.new()
var link := Link.new()
## Текущая комната и её вид.
var room: Node3D
var place := ""
## Запись, под которой открыт мир сервера. Дома пусто.
var target := ""
## Проект, чья комната открыта.
var project := ""

var _moving := false
## Сервер, вход на который готов, а переход ещё нет: его ответ мог прийти во время другого перехода.
var _due := ""
## Серверы, связь с которыми оборвалась: после возврата игрок остаётся там, где стоял.
var _broken := {}
## Сколько секунд подряд кадров меньше нужного.
var _late := 0.0
var _spot := ""
## Чего персонаж касался в прошлом кадре: касание считается один раз.
var _touch := ""
## Запись → её экраны и терминалы. Смена комнаты их не закрывает.
var _feeds := {}
var _tablet := Tablet.new()
## Другие участники.
var crowd := Crowd.new()
## Только что сохранённая запись: выбирается, как только появится в списке.
var _saved := ""
## Форма открыта из списка серверов и вернётся в него.
var _from_list := false

@onready var player: CharacterBody3D = $Player
@onready var hud: CanvasLayer = $Hud
@onready var _environment: Environment = $Environment.environment
@onready var _sky: Color = _environment.background_color


func _ready() -> void:
	Graphics.apply(Graphics.first_level(), get_viewport(), _environment)
	get_window().size_changed.connect(func() -> void: Graphics.fit(get_viewport()))
	core.open(demo, data)
	for part: Object in [hub, link, hud]:
		if "core" in part:
			part.set("core", core)
	hub.open()
	if not core.live or not "core" in hub:
		core.profiles_changed.connect(_show_records)
	hud.bind(player, hub, link)
	add_child(_tablet)
	_tablet.setup(player)
	add_child(crowd)
	crowd.setup(core, link, player)
	crowd.said.connect(func(text: String) -> void: hud.say(text, 3.0))
	hud.people.follow.connect(func(where: String, project_name: String) -> void:
		if where != place or project_name != project:
			go(where, target, "start", project_name))
	hud.inventory.looks.connect(func(title: String, tint: int) -> void:
		People.keep(title, tint)
		player.avatar.paint(People.colour(tint))
		crowd.look(title, tint))
	hud.list.entered.connect(enter)
	hud.list.left.connect(leave)
	link.ready.connect(_arrive)
	link.broken.connect(func(id: String) -> void: _broken[id] = true)
	hud.places.picked.connect(func(item: Dictionary) -> void: act(item))
	hud.list.edited.connect(func(id: String) -> void:
		_edit(id)
		_from_list = true)
	hud.list.removed.connect(_remove)
	hud.form.saved.connect(_keep)
	hud.form.closed.connect(func() -> void:
		if _from_list:
			hud.list.open(true)
		_from_list = false)
	hud.install.installed.connect(link.installed)
	hud.install.removed.connect(func(id: String) -> void:
		if core.live:
			link.installed(id))
	hud.panel.repair.connect(func() -> void: hud.install.show_for(hub.find(link.target)))
	link.changed.connect(func() -> void:
		# Новый вход после установки не вышел: причину покажет панель подключения.
		if link.refused() and hud.install.stage in ["done", "gone"]:
			hud.install.open(false))
	hud.screen.browse.connect(func(path: String) -> void:
		hud.screen.open(false)
		files(path))
	hud.inventory.opened.connect(_take)
	hud.inventory.graphics.connect(func(level: String) -> void:
		set_graphics(level)
		Graphics.save())
	hud.handbook.can_insert = func() -> bool: return target != "" and (not hud.screen.visible or _typing_into() != null)
	hud.handbook.insert.connect(_insert)
	# Крестик окна сначала спрашивает, не идёт ли копирование.
	get_tree().auto_accept_quit = false
	hud.farewell.leave.connect(func() -> void: get_tree().quit())
	for layer: Control in [hud.screen, hud.list]:
		layer.visibility_changed.connect(func() -> void:
			if not hud.screen.visible and not hud.list.visible:
				_tablet.put())
	var args := OS.get_cmdline_user_args()
	var at := args.find("--place")
	var first := args[at + 1] if at >= 0 and at + 1 < args.size() else HOME
	var forced := args.find("--outcome")
	if forced >= 0 and forced + 1 < args.size():
		link.forced = args[forced + 1]
	if first in [LOBBY, PROJECT, DARK]:
		link.sessions[hub.selected] = Link.BASIC if first == DARK else Link.SHARED
	open(first if PLACES.has(first) else HOME, hub.selected if first in [LOBBY, PROJECT, DARK] else "")


static func _folder() -> String:
	var args := OS.get_cmdline_user_args()
	var at := args.find("--data")
	return args[at + 1] if at >= 0 and at + 1 < args.size() else "user://"


## Экраны и терминалы сервера. Создаются один раз на запуск клиента.
func feeds_of(id: String) -> Feeds:
	if not _feeds.has(id):
		var record: Dictionary = hub.find(id)
		var feeds := Feeds.new()
		for item: Array in [["core", core], ["link", link]]:
			if item[0] in feeds:
				feeds.set(item[0], item[1])
		feeds.open(record, hub.freshness(record) if record else "")
		feeds.rebuilt.connect(_rebuild.bind(id))
		_feeds[id] = feeds
	return _feeds[id]


## Сразу ставит игрока в нужную комнату. id — запись, чей мир открыт, spawn — точка входа.
## У комнаты проекта ещё имя проекта. Если такого нет, открывается первый, а без проектов — вестибюль.
func open(where: String, id := "", spawn := "start", project_name := "") -> void:
	if where == PROJECT:
		var feeds := feeds_of(id)
		if feeds.known() and feeds.overview.projects and feeds.overview.find(project_name).is_empty():
			project_name = feeds.overview.projects[0].name
		elif feeds.overview.find(project_name).is_empty() or not feeds.known():
			where = LOBBY
	project = project_name if where == PROJECT else ""
	if room:
		remove_child(room)
		room.free()
	place = where
	target = "" if where == HOME else id
	var record: Dictionary = hub.find(target)
	room = PLACES[where][0].new()
	room.name = PLACES[where][1]
	room.target = record
	room.hub = hub
	room.link = link
	if "core" in room:
		room.core = core
	room.project = project
	if where != HOME:
		room.feeds = feeds_of(target)
	add_child(room)
	_environment.ambient_light_color = room.ambient
	var haze: Variant = room.get("haze")
	_environment.background_color = haze.color if haze else _sky
	_environment.fog_enabled = haze != null
	if haze:
		_environment.fog_mode = Environment.FOG_MODE_DEPTH
		_environment.fog_light_color = haze.color
		_environment.fog_light_energy = 1.0
		_environment.fog_density = 1.0
		_environment.fog_depth_begin = haze.from
		_environment.fog_depth_end = haze.to
		_environment.fog_depth_curve = 1.0
	# Отражённый свет высокого уровня хранит прежнюю комнату, пока его не включить заново.
	_environment.sdfgi_enabled = false
	_environment.set_deferred("sdfgi_enabled", _bounce())
	var entry: Array = room.spawns.get(spawn, room.spawns.start)
	player.pitch = 0.0
	player.place(entry[0], entry[1])
	crowd.enter(room, target, Crowd.word(where, project))
	_spot = ""
	_touch = ""
	hud.prompt({})
	if where == HOME:
		hud.where(PLACES[HOME][2], "" if core.live else "серверы вымышленные, подключения учебные")
	elif record:
		var alone: bool = link.sessions.get(id) == Link.BASIC and where != DARK
		hud.where("%s   %s" % [record.name, record.address], (PLACES[where][2] + (" " + project if project else "")) + (" · агента нет, общий мир недоступен" if alone else "")
				+ ("" if core.live else " · подключение учебное, показания искусственные"))
	else:
		hud.where("Серверная", "показания стоек искусственные, серверы не подключены")


## В пустой комнате отражённый свет не нужен ни на каком уровне.
func _bounce() -> bool:
	return Graphics.current.bounce and room.get("bounce") != false


## Просьба войти на сервер: портал, E рядом с ним или Enter в списке. Комната меняется только после входа.
func enter(id: String) -> void:
	if _moving or hub.find(id).is_empty():
		return
	hub.select(id)
	link.request(id)


func _arrive(id: String) -> void:
	# В тёмной комнате после установки вместо обычного перехода загорается свет.
	if place == DARK and target == id and link.sessions.get(id) == Link.SHARED:
		return
	if _broken.erase(id) and target == id and place != HOME and (place == DARK) == (link.sessions.get(id) == Link.BASIC):
		feeds_of(id).revive()
		hud.say("Связь восстановлена", 2.0)
		return
	for layer: Control in [hud.list, hud.places, hud.screen, hud.install, hud.files]:
		layer.open(false)
	_due = id


## Явное отключение: терминалы этого сервера закрываются вместе с ним.
func leave(id: String) -> void:
	link.close(id)
	_feeds.erase(id)
	hud.say("Отключено: %s" % hub.find(id).get("name", ""))
	if target == id:
		travel()


## К серверу или домой. Пустой id ведёт домой, к порталу, через который вошли.
func travel(id := "") -> void:
	if id.is_empty() and place != HOME:
		await go(HOME, "", target if target else "start")
	elif not hub.find(id).is_empty():
		await go(DARK if link.sessions.get(id) == Link.BASIC else LOBBY, id, "start")


## Учебные записи после правки в форме. Настоящие hub читает из библиотеки сам.
func _show_records() -> void:
	var stamp := func(at: int) -> String: return Time.get_datetime_string_from_unix_time(at) + "Z"
	var rows := []
	for item: Dictionary in core.api.profiles():
		var known: Dictionary = hub.find(item.id)
		rows.append({"id": item.id, "name": item.name, "address": item.address, "route": item.route, "state": known.get("state", "unknown"),
			"checked_at": stamp.call(known.checked) if known.get("checked", 0) else null})
	hub.read(JSON.stringify({"schema": Hub.SCHEMA, "demo": true, "as_of": stamp.call(hub._as_of), "profiles": rows}))


func _record(id: String) -> Dictionary:
	for item: Dictionary in core.api.profiles():
		if item.id == id:
			return item
	return {}


func _edit(id := "") -> void:
	hud.form.edit_record(_record(id) if id else {})


## Сохранили. Если вход остановился как раз на этой записи, причина могла исчезнуть.
func _keep(id: String) -> void:
	_saved = id
	if link.refused() and link.target == id:
		hud.list.open(false)
		hud.login.again()


func _remove(id: String) -> void:
	var title: String = hub.find(id).get("name", "")
	if not core.api.remove_profile(id):
		hud.say("Запись не удалена")
		return
	if link.target == id:
		link.cancel()
	link.close(id)
	_feeds.erase(id)
	hud.say("Удалено: %s" % title)
	if target == id:
		hud.list.open(false)
		travel()


## Планшет: на сервере терминал в руках, дома список серверов.
func tablet() -> void:
	if _moving or _tablet.held():
		return
	var feeds: Feeds = feeds_of(target) if target else null
	_moving = true
	player.hold = true
	# Руки заняты планшетом, поэтому персонаж сначала останавливается.
	for k in 30:
		if player.velocity.length() < 0.2:
			break
		await get_tree().process_frame
	if feeds:
		feeds.furnish({Tablet.ID: ["shell", ""]})
		# Терминал планшета закрыли вручную: достаётся новый.
		if feeds.on(Tablet.ID) == Feeds.OFF:
			feeds.show(Tablet.ID, feeds.start("shell"))
	_tablet.take(feeds, [] if feeds or place != HOME else room.server_rows())
	await get_tree().create_timer(0.34).timeout
	player.hold = false
	_moving = false
	if feeds:
		hud.screen.show_screen(feeds, Tablet.ID)
	else:
		hud.list.open(true)


func _take(item: String) -> void:
	match item:
		"tablet":
			tablet()
		"handbook":
			hud.handbook.show_book()
		"flash":
			files()


## Файлы: слева этот компьютер, справа сервер, на котором сейчас находится персонаж.
func files(path := "") -> void:
	if not core.live:
		hud.say("В учебном режиме файлов нет: серверы вымышлены", 3.0)
		return
	hud.files.show_desk(target if link.sessions.has(target) else "", path)


## На сервере изменились проекты. Двери вестибюля меняются на месте, из комнаты убранного проекта игрок выходит.
func _rebuild(id: String) -> void:
	if target != id or room == null:
		return
	if place == LOBBY:
		room.refresh()
	elif place == PROJECT and feeds_of(id).overview.find(project).is_empty():
		hud.say("Проекта %s больше нет" % project, 3.0)
		go(LOBBY, id, "start")


## Терминал, который открыт вблизи и принимает ввод.
func _typing_into() -> RefCounted:
	var feeds: Feeds = hud.screen.feeds
	var terminal: RefCounted = feeds.terminal(feeds.on(hud.screen.screen)) if hud.screen.visible and feeds else null
	return terminal if terminal and terminal.accepts() else null


## Команда из справочника. Enter нажимает человек. Без открытого терминала достаётся планшет.
func _insert(text: String) -> void:
	if not hud.screen.visible:
		hud.handbook.open(false)
		await tablet()
	var done := false
	if hud.screen.has_method("insert"):
		done = hud.screen.insert(text)
	elif _typing_into():
		_typing_into().type(text)
		done = true
	if not done:
		hud.say("Терминал не принимает ввод")


## В тёмной комнате загорается свет, и он же становится светом вестибюля. Вся смена короче полутора секунд.
func _light_up() -> void:
	_moving = true
	player.hold = true
	hud.install.open(false)
	room.wake(_environment)
	await get_tree().create_timer(DarkRoom.RISE - 0.1).timeout
	await hud.cover(true, true)
	open(LOBBY, target)
	for k in 3:
		await get_tree().process_frame
	await hud.cover(false)
	player.hold = false
	_moving = false


## Куда можно попасть на этом сервере, сверху вниз по этажам.
func places() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var feeds := feeds_of(target)
	var home := {"kind": "home", "title": "Домой", "note": "Личная серверная, выбор сервера", "sign": "⌂"}
	if place == DARK:
		return [{"kind": "go", "place": DARK, "spawn": "start", "sign": "1", "title": "Терминал", "note": "Остальные комнаты откроются, когда RootRunner установлен", "here": true},
			{"kind": "install", "sign": "+", "title": "Установить RootRunner", "note": "Включит свет и откроет мир этого сервера"}, home]
	if feeds.known():
		for item in feeds.overview.projects:
			out.append({"kind": "go", "place": PROJECT, "project": item.name, "spawn": "start", "floor": item.floor, "title": "%s · %s" % [item.room, item.name],
				"note": "Комната проекта", "here": place == PROJECT and project == item.name})
	out.append({"kind": "go", "place": LOBBY, "spawn": "lift", "floor": 1, "title": "Вестибюль", "note": "Телевизор, мониторы, двери проектов", "here": place == LOBBY})
	out.append({"kind": "go", "place": SERVER, "spawn": "lift", "floor": -1, "title": "Инженерный этаж", "note": "Зал 01 со стойками", "here": place == SERVER})
	for k in out.size():
		out[k].sign = str(out[k].floor).replace("-", "−")
		out[k].order = k
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.floor > b.floor if a.floor != b.floor else a.order < b.order)
	if link.sessions.get(target) == Link.SHARED:
		out.append({"kind": "people", "sign": "P", "title": "Кто здесь", "note": "Участники на этом сервере, приглашение и доступ"})
	if core.live:
		if feeds.editable:
			out.append({"kind": "project", "sign": "+", "title": "Добавить проект", "note": "Комната для проекта на этом сервере"})
			if place == PROJECT:
				out.append({"kind": "project", "name": project, "sign": "✎", "title": "Изменить проект " + project, "note": "Комната, этаж и папка"})
		out.append({"kind": "install", "sign": "R", "title": "RootRunner на сервере", "note": "Версия, обновление и удаление"})
	out.append(home)
	return out


## Переход с затемнением. Второй запрос во время перехода не принимается.
func go(where: String, id: String, spawn: String, project_name := "") -> void:
	if _moving:
		return
	_moving = true
	player.hold = true
	hub.select(id)
	await hud.cover(true)
	open(where, id, spawn, project_name)
	# Первые кадры новой комнаты готовят отражения и материалы, их не видно.
	for k in 3:
		await get_tree().process_frame
	await hud.cover(false)
	player.hold = false
	_moving = false


func act(spot: Dictionary) -> void:
	match spot.get("kind", ""):
		"portal":
			enter(spot.profile)
		"home":
			travel()
		"go":
			go(spot.place, target, spot.spawn, spot.get("project", ""))
		"places":
			hud.places.show_items("Куда ехать", places())
		"screen":
			hud.screen.show_screen(room.feeds, spot.screen)
		"list":
			hud.list.open(true)
		"add":
			_edit()
		"install":
			hud.install.show_for(hub.find(target))
		"project":
			hud.project.show_project(hub.find(target), feeds_of(target).overview.find(spot.get("name", "")))
		"people":
			people()
		"wardrobe":
			hud.wardrobe.show_stand(room.stand)
		"seat":
			player.sit(spot.seat)
		"stand":
			player.stand()
		"gesture":
			player.gesture(spot.gesture)


## Список участников есть только у общего мира.
func people() -> void:
	if link.sessions.get(target) == Link.SHARED:
		hud.people.show_people(hub.find(target), Crowd.word(place, project))
	else:
		hud.say("Список участников есть в мире сервера, где установлен RootRunner", 3.0)


## Список жестов. Сидя и на ходу остаются только подходящие.
func gestures() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var acts: Array = player.avatar.motion.Acts.LIST
	for k in acts.size():
		if not player.sitting.busy() or acts[k][0] in player.avatar.motion.Acts.LIGHT:
			out.append({"kind": "gesture", "gesture": acts[k][0], "sign": str(k + 1), "title": acts[k][1], "note": "Держится, пока стоите на месте" if player.avatar.motion.Acts.TIME[acts[k][0]] == 0.0 else "Клавиша %d в любое время" % (k + 1)})
	return out


func _process(dt: float) -> void:
	core.tick()
	for feeds: Feeds in _feeds.values():
		feeds.tick(dt)
	_keep_up(dt)
	link.tick(dt)
	player.avatar.motion.typing = hud.screen.typing()
	crowd.terminal = _typing_into() != null
	if _saved and not hub.find(_saved).is_empty():
		hub.select(_saved)
		_saved = ""
	if room.has_method("keep"):
		room.keep(player.global_position)
	if _moving:
		return
	if place == DARK and link.sessions.get(target) == Link.SHARED and (hud.install.visible or not hud.busy()):
		_light_up()
		return
	if _due:
		var id := _due
		_due = ""
		travel(id)
		return
	var through: Dictionary = room.crossed(player.global_position)
	var touch: String = through.get("id", through.get("kind", ""))
	if touch != _touch:
		_touch = touch
		if through:
			act(through)
	if _moving:
		return
	var spot := _spot_now()
	var id: String = spot.get("id", "")
	if id != _spot:
		_spot = id
		# Подойти к порталу — то же, что выбрать его строку в списке.
		if spot.has("profile"):
			hub.select(spot.profile)
		hud.prompt(spot)


## Дверь или лифт рядом важнее экрана, на который упал взгляд.
func _spot_now() -> Dictionary:
	if player.sitting.busy() and not player.sitting.seated():
		return {}
	var spot: Dictionary = {} if player.sitting.busy() else room.spot_near(player.global_position, player.yaw)
	if spot:
		return spot
	spot = room.screen_aimed(player.camera.global_transform, player.global_position + Vector3(0, 1.5, 0))
	if player.sitting.busy():
		return spot if spot else {"id": "stand", "kind": "stand", "title": "Встать", "note": "Или шагните в любую сторону"}
	var seat: Dictionary = room.seat_near(player.global_position, player.yaw)
	if spot:
		if seat:
			spot.note += " · C  сесть"
		return spot
	return {"id": seat.id, "kind": "seat", "seat": seat, "title": seat.title, "note": "E или C"} if seat else {}


## Лёгкий уровень рисует точка в точку, пока видеокарта успевает. Если три секунды подряд меньше 40 кадров, картинка чуть мельчает.
func _keep_up(dt: float) -> void:
	if Graphics.level != "low" or _moving or not get_window().has_focus() or Engine.get_frames_per_second() >= 40.0:
		_late = 0.0
		return
	_late += dt
	if _late > 3.0:
		_late = 0.0
		Graphics.yield_step(get_viewport())


func set_graphics(level: String) -> void:
	Graphics.apply(level, get_viewport(), _environment)
	_environment.sdfgi_enabled = _bounce()
	hud.say("Графика: %s" % Graphics.current.title)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("cycle_graphics"):
		set_graphics(Graphics.next_level())
		Graphics.save()
	elif _moving:
		return
	elif event.is_action_pressed("server_list"):
		hud.list.open(true)
		get_viewport().set_input_as_handled()
	elif player.active and event.is_action_pressed("interact"):
		act(_spot_now())
	elif player.active and event.is_action_pressed("places"):
		if place == HOME:
			hud.list.open(true)
		else:
			hud.places.show_items("Куда пойти", places())
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("inventory") and not hud.busy():
		hud.inventory.open(true)
		get_viewport().set_input_as_handled()
	elif player.active and event.is_action_pressed("tablet"):
		tablet()
	elif player.active and event.is_action_pressed("files"):
		files()
	elif player.active and event.is_action_pressed("people"):
		people()
		get_viewport().set_input_as_handled()
	elif player.active and event.is_action_pressed("go_home"):
		travel()
	elif player.active and event.is_action_pressed("sit"):
		if player.sitting.busy():
			player.stand()
		else:
			player.sit(room.seat_near(player.global_position, player.yaw, false))
	elif player.active and event.is_action_pressed("gestures"):
		hud.places.show_items("Жесты", gestures())
		get_viewport().set_input_as_handled()
	elif player.active and event is InputEventKey and event.pressed and not event.echo and event.physical_keycode >= KEY_1 and event.physical_keycode <= KEY_9:
		var acts: Array = player.avatar.motion.Acts.LIST
		if not player.gesture(acts[event.physical_keycode - KEY_1][0]):
			hud.say("Сначала остановитесь и встаньте")


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		hud.farewell.ask()
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		Engine.max_fps = background_fps
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		Engine.max_fps = 0
		# Серверы могли добавить во втором окне RootRunner.
		if core.api:
			core.api.refresh_profiles()
