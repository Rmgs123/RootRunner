extends Node3D
## Точка входа: где находится игрок, переходы между мирами, уровень графики.
## В сцене одновременно один мир. Комната меняется только после удачного подключения, само подключение ведёт link.gd.

const Graphics := preload("res://scripts/graphics.gd")
const Keys := preload("res://scripts/keys.gd")
const Hub := preload("res://scripts/hub.gd")
const Link := preload("res://scripts/link.gd")
const Route := preload("res://scripts/route.gd")
const HomeRoom := preload("res://scripts/world/home_room.gd")
const Lobby := preload("res://scripts/world/lobby.gd")
const ServerRoom := preload("res://scripts/world/server_room.gd")
const ProjectRoom := preload("res://scripts/world/project_room.gd")
const DarkRoom := preload("res://scripts/world/dark_room.gd")
const Hangar := preload("res://scripts/world/hangar.gd")
const HomePlan := preload("res://scripts/home_plan.gd")
const Tablet := preload("res://scripts/world/tablet.gd")
const Core := preload("res://scripts/core.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Crowd := preload("res://scripts/crowd.gd")
const Builder := preload("res://scripts/builder.gd")
const Breaker := preload("res://scripts/breaker.gd")
const Journal := preload("res://scripts/journal.gd")
const BareRoom := preload("res://scripts/world/bare_room.gd")
const People := preload("res://scripts/people.gd")

## Home. Прежняя маленькая комната открывается только ключом --place home.
const HANGAR := Hangar.HANGAR
const HOME := HomeRoom.HOME
const LOBBY := HomeRoom.LOBBY
const SERVER := HomeRoom.SERVER
const PROJECT := HomeRoom.PROJECT
## Сервер без агента: темнота и один терминал.
const DARK := DarkRoom.DARK
## Место → сцена, имя узла и подпись под адресом.
const PLACES := {HOME: [HomeRoom, "Home", "Личная серверная"], LOBBY: [Lobby, "Lobby", "вестибюль"], SERVER: [ServerRoom, "ServerRoom", "инженерный этаж"],
	PROJECT: [ProjectRoom, "ProjectRoom", "комната проекта"], DARK: [DarkRoom, "Dark", "RootRunner не установлен"],
	HANGAR: [Hangar, "Hangar", "Home"]}

## Набор вымышленных серверов Home. У прежней комнаты в учебном режиме свой.
const HOME_LIST := "res://data/demo_home.json"

## Окно без фокуса рисуется реже: клиент подолгу живёт рядом с другой работой.
var background_fps := 20

## Вымышленные серверы вместо настоящих подключений. Проверки включают это до добавления сцены.
var demo := "--demo" in OS.get_cmdline_user_args()
## Папка со списком серверов. Другую задаёт ключ --data: для проверок и для списка на своём носителе.
var data := _folder()
## С какого места начать.
var first := _argument("--place", HANGAR)
var managed := false
var core := Core.new()
var hub := Hub.new()
var link := Link.new()
## Путь, выбранный на главном терминале Home. Живёт дольше комнаты: после возврата портал остаётся открытым.
var route := Route.new()
## Что стоит на домашних экранах и в своих порталах.
var plan := HomePlan.new()
## Текущая комната и её вид.
var room: Node3D
var place := ""
## Запись, под которой открыт мир сервера. Дома пусто.
var target := ""
## Проект, чья комната открыта.
var project := ""

var _moving := false
## Дом, из которого ушли к серверу: туда и возвращаются.
var _base := HANGAR
## Экран дома, для которого открывается соединение, и свой портал, у которого его ждут: [место, запись].
var _wait_screen := []
var _wait_portal := []
## Показанный исход проверки пути: сообщение о нём появляется один раз.
var _told := []
## Набор вымышленных серверов, который сейчас открыт.
var _roster := Hub.DEMO
## Сервер, вход на который готов, а переход ещё нет: его ответ мог прийти во время другого перехода.
var _due := ""
## Серверы, связь с которыми оборвалась: после возврата игрок остаётся там, где стоял.
var _broken := {}
## Сколько секунд подряд кадров меньше нужного.
var _late := 0.0
var _spot := ""
## Когда снова посчитать, кто видит ваши экраны.
var _air := 0.0
## До какого времени ждём второго нажатия на питание.
var _armed := 0
## Чего персонаж касался в прошлом кадре: касание считается один раз.
var _touch := ""
## Запись → её экраны и терминалы. Смена комнаты их не закрывает.
var _feeds := {}
var _tablet := Tablet.new()
## Другие участники.
var crowd := Crowd.new()
## Расстановка предметов в комнате проекта.
var builder := Builder.new()
var breaker := Breaker.new()
## Журнал, который читают вблизи, и подпись его окна.
var journal := Journal.new()
var _reading := {}
## Только что сохранённая запись: выбирается, как только появится в списке.
var _saved := ""
## Откуда открыта форма записи: туда она и вернётся.
var _from: Control

@onready var player: CharacterBody3D = $Player
@onready var hud: CanvasLayer = $Hud
@onready var _environment: Environment = $Environment.environment
@onready var _sky: Color = _environment.background_color


func _ready() -> void:
	Keys.restore()
	Graphics.apply(Graphics.first_level(), get_viewport(), _environment)
	get_window().size_changed.connect(_resize)
	var args := OS.get_cmdline_user_args()
	if not managed:
		core.open(demo, data)
	for part: Object in [hub, link, hud]:
		if "core" in part:
			part.set("core", core)
	route.hub = hub
	route.link = link
	plan.open(ProjectSettings.globalize_path(data).path_join("home.cfg") if core.live else "")
	hub.open()
	hub.changed.connect(route.prune)
	if not core.live or not "core" in hub:
		core.profiles_changed.connect(_show_records)
	hud.bind(player, hub, link, route)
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
	route.changed.connect(_route_news)
	link.broken.connect(func(id: String) -> void: _broken[id] = true)
	hud.wheel.picked.connect(func(name: String) -> void: _picked(hud.wheel.action, name))
	hud.wheel.other.connect(wheel)
	hud.places.picked.connect(func(item: Dictionary) -> void: act(item))
	hud.list.edited.connect(func(id: String) -> void:
		_edit(id)
		_from = hud.list)
	hud.route.add.connect(func() -> void:
		_edit()
		_from = hud.route)
	hud.route.manage.connect(func() -> void: hud.list.open(true))
	hud.screen.swap.connect(func(screen: String) -> void: _choose(HomePlan.SCREEN, screen))
	hud.list.removed.connect(_remove)
	hud.form.saved.connect(_keep)
	hud.form.closed.connect(func() -> void:
		if _from:
			_from.open(true)
		_from = null)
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
	hud.handbook.can_insert = func() -> bool: return _typing_into() != null or (target != "" and not hud.screen.visible)
	hud.handbook.insert.connect(_insert)
	builder.setup(self)
	breaker.setup(self)
	add_child(builder)
	add_child(breaker)
	journal.arrived.connect(hud.journal.add_lines)
	journal.turned.connect(hud.journal.set_state)
	journal.restarted.connect(func() -> void: hud.journal.show_journal(_reading))
	hud.journal.more_wanted.connect(journal.older)
	hud.journal.closed.connect(journal.close)
	# Крестик окна сначала спрашивает, не идёт ли копирование.
	if not managed:
		get_tree().auto_accept_quit = false
		hud.farewell.leave.connect(func() -> void: get_tree().quit())
	for layer: Control in [hud.screen, hud.list]:
		layer.visibility_changed.connect(func() -> void:
			if not hud.screen.visible and not hud.list.visible:
				_tablet.put())
	var forced := args.find("--outcome")
	if forced >= 0 and forced + 1 < args.size():
		link.forced = args[forced + 1]
	if first in [LOBBY, PROJECT, DARK]:
		link.sessions[hub.selected] = Link.BASIC if first == DARK else Link.SHARED
	open(first if PLACES.has(first) else HANGAR, hub.selected if first in [LOBBY, PROJECT, DARK] else "")


static func _argument(name: String, other: String) -> String:
	var args := OS.get_cmdline_user_args()
	var at := args.find(name)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else other


static func _folder() -> String:
	return _argument("--data", "user://")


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
		feeds.said.connect(func(text: String) -> void: hud.say(text, 3.0))
		_feeds[id] = feeds
	return _feeds[id]


## Сразу ставит игрока в нужную комнату. id — запись, чей мир открыт, spawn — точка входа.
## У комнаты проекта ещё имя проекта. Если такого нет, открывается первый, а без проектов — вестибюль.
func open(where: String, id := "", spawn := "start", project_name := "") -> void:
	if where in [HOME, HANGAR]:
		_base = where
		_adopt(HOME_LIST if where == HANGAR else Hub.DEMO)
	if where == PROJECT:
		var feeds := feeds_of(id)
		if feeds.known() and feeds.overview.projects and feeds.overview.find(project_name).is_empty():
			project_name = feeds.overview.projects[0].name
		elif feeds.overview.find(project_name).is_empty() or not feeds.known():
			where = LOBBY
	project = project_name if where == PROJECT else ""
	builder.leave()
	hud.journal.open(false)
	if room:
		remove_child(room)
		room.free()
	place = where
	target = "" if where in [HOME, HANGAR] else id
	var record: Dictionary = hub.find(target)
	var bare: bool = where == PROJECT and feeds_of(id).overview.find(project).get("bare", false)
	room = BareRoom.new() if bare else PLACES[where][0].new()
	room.name = PLACES[where][1]
	room.target = record
	room.hub = hub
	room.link = link
	if "core" in room:
		room.core = core
	if "route" in room:
		room.route = route
		room.plan = plan
		room.sources = _feeds
		room.feeds_of = feeds_of
	room.project = project
	if not where in [HOME, HANGAR]:
		room.feeds = feeds_of(target)
		if where == SERVER and link.sessions.get(target) == Link.SHARED:
			room.feeds.watch_racks()
	for one: String in _feeds:
		_feeds[one].watch_room(project if one == target and bare else "")
	add_child(room)
	room.sights()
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
	player.footing = room.get("footing")
	player.place(entry[0], entry[1])
	crowd.enter(room, target, Crowd.word(where, project))
	for one: String in _feeds:
		_feeds[one].place = Crowd.word(where, project) if one == target and link.sessions.get(one) == Link.SHARED else ""
	_spot = ""
	_touch = ""
	hud.prompt({})
	if where in [HOME, HANGAR]:
		hud.where(PLACES[where][2], "" if core.live else "серверы вымышленные, подключения учебные")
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
	# В Home к серверу ведёт портал: список выбирает цель, дальше нужен проверенный путь.
	if place == HANGAR:
		route.pick(id)
		hud.route.show_route()
		return
	link.request(id)


## Другой набор вымышленных серверов. С настоящими записями ничего не делает.
func _adopt(path: String) -> void:
	if core.live or path == _roster:
		return
	_roster = path
	route.cancel()
	route.hops.clear()
	route.goal = ""
	core.api.adopt(path)
	hub.open(path)


## Шаг через раскрытый портал: персонаж попадает на конечный сервер пути. В учебном режиме соединения за ним нет.
func through() -> void:
	var id := route.target()
	if _moving or route.phase != Route.OPEN or hub.find(id).is_empty():
		return
	if not core.live:
		link.sessions[id] = Link.SHARED
		link.ways[id] = route.chain.slice(0, -1)
		link.changed.emit()
	pass_to(id)


## Проход к серверу из дома. Если открыты и другие соединения, сначала решают, что с ними делать.
func pass_to(id: String) -> void:
	if _moving or not link.sessions.has(id) or hub.find(id).is_empty():
		return
	var rest := _others(id)
	if rest.is_empty():
		travel(id)
		return
	var names := ", ".join(rest.map(func(one: String) -> String: return hub.find(one).get("name", "")))
	var items: Array[Dictionary] = [{"kind": "pass", "record": id, "keep": true, "sign": "✓", "title": "Оставить работать", "note": "Терминалы продолжат: " + names},
		{"kind": "pass", "record": id, "keep": false, "sign": "×", "title": "Закрыть все", "note": "Отключит: %s. Их терминалы завершатся" % names}]
	hud.places.show_items("Дома открыты другие серверы", items)


func _others(id: String) -> Array:
	return link.sessions.keys().filter(func(one: String) -> bool: return one != id)


## Домашний экран. Подключённый открывается вблизи, остальные спрашивают, что на них показать.
func _at_screen(screen: String) -> void:
	var id := plan.at(HomePlan.SCREEN, screen)
	var record: Dictionary = hub.find(id)
	if link.sessions.has(id) and record:
		var feeds := feeds_of(id)
		if feeds.terminal(feeds.on(screen)) == null and feeds.on(screen) == Feeds.OFF:
			feeds.show(screen, feeds.start("shell"))
		hud.screen.show_screen(feeds, screen, true)
		return
	if record.is_empty():
		_choose(HomePlan.SCREEN, screen)
		return
	var items: Array[Dictionary] = [{"kind": "wire", "screen": screen, "record": id, "sign": "→", "title": "Подключить " + record.name, "note": "%s · %s" % [record.address, record.route]}]
	if room.shows(screen):
		items.append({"kind": "last", "screen": screen, "record": id, "sign": "…", "title": "Последние строки", "note": "Терминал остановлен, вывод можно прочитать"})
	items.append_array(_place_items(HomePlan.SCREEN, screen))
	hud.places.show_items("Экран: " + record.name, items)


## Свой портал. Шаг в проём или «Войти» подключают, E предлагает и сменить сервер.
func _at_portal(spot: Dictionary) -> void:
	var slot := str(spot.slot)
	var id := plan.at(HomePlan.PORTAL, slot)
	var record: Dictionary = hub.find(id)
	if record.is_empty():
		_choose(HomePlan.PORTAL, slot)
	elif not spot.get("touch", false):
		var items: Array[Dictionary] = [{"kind": "own", "slot": spot.slot, "touch": true, "sign": "→", "title": "Войти: " + record.name, "note": "%s · %s" % [record.address, record.route]}]
		items.append_array(_place_items(HomePlan.PORTAL, slot))
		hud.places.show_items("Свой портал", items)
	elif link.sessions.has(id):
		pass_to(id)
	else:
		_wait_portal = [spot.slot, id]
		link.request(id)


func _place_items(what: String, slot: String) -> Array[Dictionary]:
	return [{"kind": "choose", "what": what, "slot": slot, "sign": "⇄", "title": "Другой сервер", "note": "Нынешнее соединение останется открытым"},
		{"kind": "put", "what": what, "slot": slot, "record": "", "sign": "×", "title": "Освободить место", "note": "Запись сервера и соединение не изменятся"}]


## Какой сервер поставить на это место.
func _choose(what: String, slot: String) -> void:
	var items: Array[Dictionary] = []
	for record in hub.listed():
		items.append({"kind": "put", "what": what, "slot": slot, "record": record.id, "sign": "●" if link.sessions.has(record.id) else "", "title": record.name if record.name else "Без названия",
			"note": record.address + (" · подключено" if link.sessions.has(record.id) else "")})
	items.append({"kind": "add", "sign": "+", "title": "Добавить сервер", "note": "Новая запись появится в этом списке"})
	hud.places.show_items("Что показать на экране" if what == HomePlan.SCREEN else "Куда ведёт портал", items)


func _put(spot: Dictionary) -> void:
	plan.put(spot.what, spot.slot, spot.record)
	if spot.what == HomePlan.SCREEN and spot.record:
		_wire(spot.slot, spot.record)


## Соединение для домашнего экрана. Уже открытое используется то же самое.
func _wire(screen: String, id: String) -> void:
	if link.sessions.has(id):
		_at_screen(screen)
		return
	_wait_screen = [screen, id]
	link.request(id)


## Вход закончен, а персонаж дома. Портал пути раскрывается сам, экран получает терминал.
func _at_home(id: String) -> void:
	if _broken.erase(id) and _feeds.has(id):
		_feeds[id].revive()
	var screen: String = _wait_screen[0] if _wait_screen and _wait_screen[1] == id else ""
	var portal: int = _wait_portal[0] if _wait_portal and _wait_portal[1] == id else -1
	_wait_screen = []
	_wait_portal = []
	if portal >= 0 and room.portals[portal].global_position.distance_to(player.global_position) < 2.2 and not hud.busy():
		pass_to(id)
	elif screen:
		if hud.busy():
			var feeds := feeds_of(id)
			feeds.show(screen, feeds.start("shell"))
		else:
			_at_screen(screen)
	room.refresh()


func _route_news() -> void:
	var news := [route.serial, route.phase]
	if news == _told:
		return
	_told = news
	# О неудаче настоящего входа подробно говорит панель подключения.
	if place == HANGAR and (route.phase == Route.OPEN or (route.phase == Route.FAILED and not core.live)) and not hud.route.visible:
		hud.say(route.summary(), 3.0)
	elif place == HANGAR and route.phase == Route.FAILED:
		# «Путь проверен» не должно висеть рядом с отказом.
		hud.say("", 0.0)


func _arrive(id: String) -> void:
	if place == HANGAR:
		_at_home(id)
		return
	# В тёмной комнате после установки вместо обычного перехода загорается свет.
	if place == DARK and target == id and link.sessions.get(id) == Link.SHARED:
		return
	if _broken.erase(id) and target == id and place != HOME and (place == DARK) == (link.sessions.get(id) == Link.BASIC):
		feeds_of(id).revive()
		hud.say("Связь восстановлена", 2.0)
		return
	for layer: Control in [hud.list, hud.places, hud.shelf, hud.breaker, hud.journal, hud.route, hud.screen, hud.install, hud.files, hud.racks]:
		layer.open(false)
	_due = id


## Явное отключение: терминалы этого сервера закрываются вместе с ним.
func leave(id: String) -> void:
	_drop(id)
	hud.say("Отключено: %s" % hub.find(id).get("name", ""))
	if target == id:
		travel()


func _drop(id: String) -> void:
	if route.target() == id:
		route.cancel()
	_feeds.erase(id)
	link.close(id)
	if place == HANGAR:
		room.refresh()


## К серверу или домой. Пустой id ведёт в тот дом, откуда вышли, к порталу.
func travel(id := "") -> void:
	if id.is_empty():
		if not place in [HOME, HANGAR]:
			await go(_base, "", target if _base == HOME else "gate")
	elif not hub.find(id).is_empty():
		if _base == HANGAR:
			route.adopt(id)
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
	plan.forget(id)
	_drop(id)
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
	_tablet.take(feeds, [] if feeds else room.server_rows())
	await create_tween().tween_interval(0.34).finished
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
	elif place == PROJECT and feeds_of(id).overview.find(project).bare != ("goods" in room):
		go(PROJECT, id, "start", project)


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
	await create_tween().tween_interval(DarkRoom.RISE - 0.1).finished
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
	var home := {"kind": "home", "title": "Домой", "note": "Home, выбор сервера", "sign": "⌂"}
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
		out.append({"kind": "racks", "sign": "A/B", "title": "Службы и контейнеры", "note": "Состояние, нагрузка и события на стойках"})
		out.append({"kind": "people", "sign": "P", "title": "Кто здесь", "note": "Участники на этом сервере, приглашение и доступ"})
	if core.live:
		if feeds.editable:
			out.append({"kind": "project", "sign": "+", "title": "Добавить проект", "note": "Комната для проекта на этом сервере"})
			if place == PROJECT:
				out.append({"kind": "project", "name": project, "sign": "✎", "title": "Изменить проект " + project, "note": "Комната, этаж и папка"})
		out.append({"kind": "install", "sign": "R", "title": "RootRunner на сервере", "note": "Версия, обновление и удаление"})
	out.append(home)
	return out


## Журнал с экрана комнаты крупно. Сервер читается, только пока окно открыто.
func _read(id: String) -> void:
	var good: Dictionary = room.feeds.good(id)
	if good.is_empty() or not good.source:
		return
	if room.feeds.status() == "unknown" or (core.live and room.feeds.status() != "fresh"):
		hud.say("Журнал откроется, когда восстановится связь", 3.0)
		return
	_reading = {"title": room.feeds.label(good.source) if good.source.kind == "process" else good.source.name, "kind": good.source.kind, "server": "%s · %s" % [room.target.name, room.target.address]}
	hud.journal.show_journal(_reading)
	if not journal.open(room.feeds, good.source):
		hud.journal.open(false)
		hud.say("Экран ещё подключается к журналу, попробуйте через секунду", 3.0)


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
		"power":
			_power(spot.screen)
		"share":
			_share(spot.screen)
		"breaker":
			breaker.ask(spot.good)
		"journal":
			_read(spot.good)
		"route":
			hud.route.show_route()
		"gate":
			through()
		"own":
			_at_portal(spot)
		"desk":
			_at_screen(spot.screen)
		"wire":
			_wire(spot.screen, spot.record)
		"last":
			hud.screen.show_screen(feeds_of(spot.record), spot.screen, true)
		"choose":
			_choose(spot.what, spot.slot)
		"put":
			_put(spot)
		"pass":
			if not spot.keep:
				for one: String in _others(spot.record):
					_drop(one)
			travel(spot.record)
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
		"racks":
			var feeds := feeds_of(target)
			if link.sessions.get(target) == Link.SHARED:
				feeds.watch_racks()
			hud.racks.show_for(feeds, spot.get("code", ""))
		"wardrobe":
			hud.wardrobe.show_stand(room.stand)
		"build":
			builder.act(spot)
		"seat":
			player.sit(spot.seat)
		"stand":
			player.stand()


## Список участников есть только у общего мира.
func people() -> void:
	if link.sessions.get(target) == Link.SHARED:
		hud.people.show_people(hub.find(target), Crowd.word(place, project))
	else:
		hud.say("Список участников есть в мире сервера, где установлен RootRunner", 3.0)


## Колесо действий или эмоций. У нейтрального персонажа вместо лица визор, поэтому эмоций у него нет.
func wheel(kind: String) -> void:
	var body: Node3D = player.avatar
	if kind == "gestures":
		hud.wheel.show_wheel(kind, "Действия", gestures(), "Выберите")
		return
	var list: Array[Dictionary] = []
	for name: String in body.moods():
		list.append({"name": name, "title": body.Faces.title(name).replace(" ", "\n"), "here": name == body.mood})
	if list:
		hud.wheel.show_wheel(kind, "Эмоции", list, "Спокойное лицо", body)
	else:
		hud.say("У этой модели нет мимики" if body.source else "У нейтрального персонажа нет лица. Эмоции есть у своих моделей, их выбирают в гардеробе", 4.0)


func _picked(kind: String, name: String) -> void:
	if kind == "moods":
		player.avatar.express(name)
		hud.say(player.avatar.Faces.title(name) if name else "Спокойное лицо")
	elif name and not player.gesture(name):
		hud.say("Сначала остановитесь и встаньте")


## Кнопка питания. Работающую оболочку закрывает только второе нажатие подряд.
func _power(screen: String) -> void:
	var feeds: Feeds = room.feeds_at(screen)
	if feeds == null or (place == HANGAR and not link.sessions.has(feeds.record.id)):
		_at_screen(screen)
		return
	if feeds.running(screen) and room.armed != screen:
		room.armed = screen
		_armed = Time.get_ticks_msec() + 4000
		return
	room.armed = ""
	var error := feeds.power(screen)
	if error:
		hud.say(error, 3.0)


func _share(screen: String) -> void:
	var feeds: Feeds = room.feeds_at(screen)
	var error := feeds.share(screen)
	if error:
		hud.say(error, 3.5)
	elif feeds.shared.has(screen):
		hud.say("Экран видят все в комнате. Печатаете только вы", 3.0)
	else:
		hud.say("Экран снова видите только вы", 2.0)


## Действия персонажа. Сидя и в приседе доступны только подходящие.
func gestures() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var acts: GDScript = player.avatar.motion.Acts
	var still: bool = not player.sitting.busy() and not player.low()
	for item: Array in acts.LIST:
		out.append({"name": item[0], "title": item[1], "off": "" if still or item[0] in acts.LIGHT else "Сначала встаньте",
			"note": "Держится, пока\nстоите на месте" if acts.TIME[item[0]] == 0.0 else "Быстро: клавиша %d" % (out.size() + 1)})
	return out


func _process(dt: float) -> void:
	core.tick()
	for feeds: Feeds in _feeds.values():
		feeds.tick(dt)
	if room.armed and Time.get_ticks_msec() > _armed:
		room.armed = ""
	_air -= dt
	if _air <= 0.0:
		_air = 0.5
		var watched: Feeds = _feeds.get(target)
		hud.on_air(watched.shared.size() if watched else 0, watched.watchers() if watched else 0)
	_keep_up(dt)
	link.tick(dt)
	route.tick(dt)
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
	var spot := builder.tick() if builder.on else _spot_now()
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
			spot.note += " · %s  сесть" % Keys.name_of("sit")
		return spot
	return {"id": seat.id, "kind": "seat", "seat": seat, "title": seat.title, "note": "%s или %s" % [Keys.name_of("interact"), Keys.name_of("sit")]} if seat else {}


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
		act(builder.tick() if builder.on else _spot_now())
	elif player.active and event.is_action_pressed("places"):
		if place in [HOME, HANGAR]:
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
	elif player.active and event.is_action_pressed("build"):
		builder.toggle()
		get_viewport().set_input_as_handled()
	elif player.active and event.is_action_pressed("go_home"):
		travel()
	elif player.active and event.is_action_pressed("sit"):
		if player.sitting.busy():
			player.stand()
		else:
			player.sit(room.seat_near(player.global_position, player.yaw, false))
	elif player.active and (event.is_action_pressed("gestures") or event.is_action_pressed("moods")):
		wheel("gestures" if event.is_action_pressed("gestures") else "moods")
		get_viewport().set_input_as_handled()
	elif player.active and event is InputEventKey and event.pressed and not event.echo and event.physical_keycode >= KEY_1 and event.physical_keycode <= KEY_9:
		var acts: Array = player.avatar.motion.Acts.LIST
		if not player.gesture(acts[event.physical_keycode - KEY_1][0]):
			hud.say("Сначала остановитесь и встаньте")


func _resize() -> void:
	Graphics.fit(get_viewport())


func detach() -> void:
	process_mode = Node.PROCESS_MODE_DISABLED
	get_window().size_changed.disconnect(_resize)
	journal.close()
	for feeds: Feeds in _feeds.values():
		feeds.place = ""
	link.cancel()
	core.detach_scene()


func _notification(what: int) -> void:
	if managed:
		return
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		hud.farewell.ask()
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		Engine.max_fps = background_fps
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		Engine.max_fps = 0
		# Серверы могли добавить во втором окне RootRunner.
		if core.api:
			core.api.refresh_profiles()
