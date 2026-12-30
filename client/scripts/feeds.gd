extends RefCounted
## Всё, что можно вывести на экраны одного сервера: сводка, проекты, выпуски, папки, терминалы.
## Живёт дольше комнат: переход между ними не закрывает терминалы и не меняет, что на каком экране.

## Изменилось содержимое одного источника.
signal changed(feed: String)
## Изменился набор источников или раскладка по экранам.
signal arranged
## Агент прислал другой список проектов: пора обновить двери комнат.
signal rebuilt
## Изменились предметы в комнатах.
signal furnished
## Сервер ответил на правку предмета. error пуст, если принял.
signal kept(id: String, error: String)
## Рубильник: прочитанные планы или, при done, итог действия.
signal controlled(serial: int, done: bool, data: Dictionary)

const Overview := preload("res://scripts/overview.gd")
const RackMonitor := preload("res://scripts/rack_monitor.gd")
const Hub := preload("res://scripts/hub.gd")
const Widget := preload("res://scripts/widgets/widget.gd")
const Terminal := preload("res://scripts/terminal.gd")
const LiveTerminal := preload("res://scripts/live_terminal.gd")
const Shown := preload("res://scripts/shown.gd")

const OFF := "off"
const OVERVIEW := "overview"
const PROJECTS := "projects"
const MOST := 24
## Сколько замеров нагрузки помнит график, около восьми минут.
const PAST := 60
const ROOM := "res://data/demo_room.json"

var record := {}
var freshness := ""
var overview := Overview.new()
var racks := RackMonitor.new()
var _watching := false
## Проект комнаты, предметы которой сейчас на виду.
var _looks := ""
## Замеры нагрузки по ключу источника: {cpu, memory, at}.
var _loads := {}
## Журналы по ключу источника. Только в памяти: в мир и на диск строки не попадают.
var _logs := {}
## Учебные или настоящие терминалы, вид ввода и вывода у них общий.
var terminals: Array[RefCounted] = []
## Источник настоящих сведений. Назначается до open().
var core: RefCounted
var link: RefCounted

## Сообщение для пользователя.
signal said(text: String)

## Сколько своих экранов можно показывать разом.
const MOST_SHARED := 4
## Личный экран: его не показывают и чужим не занимают.
const OWN := "tablet"

## Комната, где стоит человек, как в crowd.gd. Пусто — он не в мире этого сервера, и показывать некому.
var place := "":
	set(value):
		if value != place:
			place = value
			_keep_shares()
			_on_shows(record.get("id", ""))
## Чужие экраны этой комнаты: источник → Shown.
var shown := {}
## Свои терминалы, которые видят другие: экран → {feed, term, place}.
var shared := {}
## Экран → чужой показ, вместо которого человек выбрал своё.
var _refused := {}
## Экран → что на нём было до выключения.
var _before := {}

## Можно ли менять проекты на этом сервере.
var editable := false
## Предметы всех комнат: id, project, kind, look, view, source {kind, name, path} или пусто, mark, at, yaw, revision.
var goods: Array[Dictionary] = []
## Что найдено на сервере: catalog и folders. Пусто — ещё не читали.
var room := {}

## Агент хоть раз ответил, и его сведения сейчас обновляются.
var _seen := false
var _fresh := false
var _at := 0
## Экран → источник, выбранный пользователем или комнатой.
var _shown := {}
var _count := 0
## Учебный рубильник помнит источник до подтверждения.
var _trial := {}
## Источники и предметы по ключу, только на время общего обновления: перебирать каталог для каждого предмета долго.
var _index := {}


func open(entry: Dictionary, words: String) -> void:
	record = entry
	freshness = words
	if live():
		core.world_changed.connect(_on_world)
		core.racks_changed.connect(_on_racks)
		core.room_changed.connect(_on_room)
		core.lost.connect(_on_lost)
		core.reading_changed.connect(_on_reading)
		core.shows_changed.connect(_on_shows)
		core.control_answered.connect(func(data: Dictionary) -> void:
			if data.id == record.id:
				controlled.emit(data.serial, data.done, data.data))
		core.item_changed.connect(func(data: Dictionary) -> void:
			if data.id == record.id:
				_answer(data.item, data.error))
		_on_world(record.id)
	else:
		overview.open()
		room = JSON.parse_string(FileAccess.get_file_as_string(ROOM))
		if known():
			racks.demo()
			if status() == "stale":
				racks.stale()


func watch_racks() -> void:
	if live() and not _watching:
		_watching = true
		core.api.watch_racks(record.id)


func _on_racks(id: String) -> void:
	if id == record.get("id", "") and _fresh and _watching:
		racks.take(core.api.racks(id))
		_measure()
		_refresh()


## Читать сервер для этой комнаты. Пустое имя — человек вышел, папки больше не измеряются.
func watch_room(project_name: String) -> void:
	if live() and _looks != project_name:
		_looks = project_name
		_logs = {}
		core.api.watch_room(record.id, project_name)
		_want_loads()


## Нагрузку сервер считает дольше остального, поэтому она нужна, только пока её показывает хоть один экран.
func _want_loads() -> void:
	if _looks and goods_of(_looks).any(func(item: Dictionary) -> bool: return item.source and item.source.kind != "process" and view_of(item) == "load"):
		watch_racks()


func _on_room(id: String) -> void:
	if id == record.get("id", "") and _fresh:
		room = core.api.room(id)
		_refresh()


## Пришло показание одного источника: перерисовать нужно только его экраны.
func _on_reading(id: String, key: String) -> void:
	if id != record.get("id", "") or not _fresh:
		return
	var data: Dictionary = core.api.reading(id, key)
	if key.begins_with("load:"):
		key = key.trim_prefix("load:")
		var past: Dictionary = _loads.get(key, {})
		# После перезапуска программы прежний график к ней не относится.
		if past.is_empty() or data.get("changed"):
			past = {"cpu": [], "memory": []}
		past.cpu = (past.cpu + [data.get("cpu_pct")]).slice(-PAST)
		past.memory = (past.memory + [data.get("memory")]).slice(-PAST)
		past.at = data.get("measured_at")
		past.status = data.get("status", "")
		_loads[key] = past
	else:
		_logs[key] = data
	for item in goods:
		if item.source and key_of(item.source) == key:
			changed.emit("widget:" + item.id)


func live() -> bool:
	return core != null and core.live


## Агент прислал новые сведения.
func _on_world(id: String) -> void:
	if id != record.get("id", ""):
		return
	var world: Dictionary = core.api.world(id)
	if _watching and not _fresh and world.fresh:
		core.api.watch_racks(id)
	if world.fresh and not _fresh and _looks:
		core.api.watch_room(id, _looks)
	_fresh = world.fresh
	if not _fresh:
		racks.stale()
		_refresh()
		return
	var plan := func(item: Dictionary) -> Array: return [item.name, item.room, item.floor, item.active, item.stage, item.bare]
	var before := overview.projects.map(plan)
	overview.read_live(world.machine, world.projects)
	editable = world.editable
	_seen = true
	_take_goods(world.items)
	_at = int(Time.get_unix_time_from_system())
	if overview.projects.map(plan) != before:
		arranged.emit()
		rebuilt.emit()
	_refresh()


## Последние сведения остаются, но больше не выдаются за текущие.
func _on_lost(id: String) -> void:
	if id == record.get("id", ""):
		_fresh = false
		racks.stale()
		_refresh()


func _refresh() -> void:
	_index = {"goods": {}, "sources": _by_key(_apps() + room.get("catalog", {}).get("loose", [])), "folders": _by_key(room.get("folders", []))}
	for item in goods:
		_index.goods[item.id] = item
	for screen: String in _shown:
		changed.emit(_shown[screen])
	for item in goods:
		if item.source and not _shown.has("item:" + item.id):
			changed.emit("widget:" + item.id)
	_index = {}


## Есть ли сведения о машине. Без агента их нет, остаются терминалы.
func known() -> bool:
	return _seen if live() else record.get("state", "unknown") != "unknown"


## fresh, stale или unknown. У настоящего сервера это слова о самих показаниях, а не о последнем входе.
func status() -> String:
	if live():
		return ("fresh" if _fresh else "stale") if _seen else "unknown"
	return record.get("state", "unknown")


func words() -> String:
	if not live():
		return freshness if freshness else "сведений нет"
	if _fresh:
		return "показания обновляются"
	var bias: int = Time.get_time_zone_from_system().bias * 60
	return "показания устарели, последние в " + Time.get_time_string_from_unix_time(_at + bias).left(5) if _seen else "показаний нет, агент не установлен"


## Источники в порядке списка: {id, title}.
func items() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if known() or not live():
		out = [{"id": OVERVIEW, "title": "Состояние сервера"}, {"id": PROJECTS, "title": "Все проекты"}]
	if known():
		for item in overview.projects:
			out.append({"id": "deploy:" + item.name, "title": "Выпуск " + item.name})
			out.append({"id": "files:" + item.name, "title": ("Файлы " if live() else "Папки ") + item.name})
	for terminal in terminals:
		out.append({"id": terminal.id, "title": terminal.title()})
	for one: String in shown:
		out.append({"id": one, "title": shown[one].title()})
	for item in goods:
		if item.source:
			out.append({"id": "widget:" + item.id, "title": label(item.source)})
	out.append({"id": OFF, "title": "Выключить экран"})
	return out


func has(feed: String) -> bool:
	return items().any(func(item: Dictionary) -> bool: return item.id == feed)


func title(feed: String) -> String:
	if feed == OFF:
		return "Экран выключен"
	for item in items():
		if item.id == feed:
			return item.title
	return "Экран выключен"


func project(feed: String) -> Dictionary:
	return overview.find(feed.get_slice(":", 1)) if known() and feed.contains(":") else {}


func terminal(feed: String) -> RefCounted:
	for item in terminals:
		if item.id == feed:
			return item
	return shown.get(feed)


## Какие программы можно открыть в новом терминале.
func programs() -> Dictionary:
	return LiveTerminal.PROGRAMS if live() else Terminal.PROGRAMS


## Новый терминал. Пустая строка — открыто слишком много или соединения нет.
func start(program := "shell", project_name := "") -> String:
	if terminals.size() >= MOST or not programs().has(program):
		return ""
	var item: RefCounted = LiveTerminal.new() if live() else Terminal.new()
	if live() and not item.setup(core, record):
		return ""
	_count += 1
	item.id = "term-%d" % _count
	item.number = _count
	item.program = program
	item.project = project_name
	if not live():
		item.setup(record, overview)
	item.changed.connect(changed.emit.bind(item.id))
	terminals.append(item)
	arranged.emit()
	return item.id


func close(feed: String) -> void:
	var item := terminal(feed)
	if not item in terminals:
		return
	terminals.erase(item)
	if live():
		item.stop()
	for screen: String in _shown:
		if _shown[screen] == feed:
			_shown[screen] = OFF
	arranged.emit()


## Что показывает экран. Источник, которого больше нет, выключает экран.
func on(screen: String) -> String:
	var feed: String = _shown.get(screen, "")
	var guest := guest_of(screen)
	if guest and _refused.get(screen) != guest and not _working(feed):
		return guest
	# Экран подключённого предмета сам показывает свой источник, пока человек не выбрал другое.
	if feed.is_empty():
		var item := good(screen.get_slice(":", 1).get_slice("/", 0)) if screen.begins_with("item:") else {}
		feed = "widget:" + item.id if item and item.source else OFF
	return feed if feed == OFF or has(feed) else OFF


func show(screen: String, feed: String) -> void:
	var guest := guest_of(screen)
	if feed == guest:
		_refused.erase(screen)
		if _working(_shown.get(screen, "")):
			_shown[screen] = OFF
	else:
		if guest:
			_refused[screen] = guest
		_shown[screen] = feed
	arranged.emit()


# --- Питание и показ

## Чужой показ на этом мониторе или пусто. Из двух остаётся тот, кто вошёл на сервер раньше.
func guest_of(screen: String) -> String:
	var best := ""
	if screen != OWN and not shared.has(screen):
		for one: String in shown:
			if shown[one].screen == screen and (best.is_empty() or shown[one].by < shown[best].by):
				best = one
	return best


## Свой терминал, в котором уже работали.
func _working(feed: String) -> bool:
	var item := terminal(feed)
	return item is LiveTerminal and item.used and item.accepts()


## На экране своя работающая оболочка: выключение её завершит.
func running(screen: String) -> bool:
	var item := terminal(on(screen))
	return item in terminals and (not live() or item.accepts())


## Горит ли экран: пустой и остановленный включают той же кнопкой.
func lit(screen: String) -> bool:
	var feed := on(screen)
	return feed != OFF and (not terminal(feed) in terminals or running(screen))


## Кнопка питания. Выключение закрывает оболочку, включение открывает новую или возвращает прежнюю картинку.
## Возвращает причину отказа или пусто.
func power(screen: String) -> String:
	var feed := on(screen)
	if running(screen):
		_before.erase(screen)
		close(feed)
		return ""
	if lit(screen):
		_before[screen] = feed
		show(screen, OFF)
		return ""
	var item := terminal(feed)
	if item in terminals:
		return "" if item.start() else "Не включается: нет соединения с сервером"
	var last: String = _before.get(screen, "")
	_before.erase(screen)
	if last.is_empty() or not has(last):
		last = start("shell", place.trim_prefix("project:") if place.begins_with("project:") else "")
		if last.is_empty():
			return "Не включается: нет соединения или терминалов уже слишком много"
	show(screen, last)
	return ""


## Кнопка показа. Возвращает причину отказа или пусто.
func share(screen: String) -> String:
	if shared.has(screen):
		_unshare(screen)
		arranged.emit()
		return ""
	var item := terminal(on(screen))
	if item is Shown:
		return "Этот экран уже показывает %s" % item.owner
	if not live():
		return "В учебном режиме показывать некому"
	if place.is_empty() or screen == OWN:
		return "Показывать можно в комнатах сервера, где стоит пакет RootRunner"
	if not item is LiveTerminal or not item.accepts():
		return "Показать можно работающий терминал. Остальное на экранах все видят и так"
	if shared.size() >= MOST_SHARED:
		return "Показывать можно не больше %d экранов сразу" % MOST_SHARED
	if not core.api.show_start(record.id, screen, place, item.term):
		return "Показ не начался: нет связи с общим миром"
	shared[screen] = {"feed": item.id, "term": item.term, "place": place}
	arranged.emit()
	return ""


## Видят ли этот источник другие.
func is_shared(feed: String) -> bool:
	return shared.values().any(func(one: Dictionary) -> bool: return one.feed == feed)


## Сколько человек стоит в комнатах, где висят ваши экраны.
func watchers() -> int:
	var places := shared.values().map(func(one: Dictionary) -> String: return one.place)
	return core.api.people(record.id).people.filter(func(person: Dictionary) -> bool: return not person.you and person.place in places).size() if shared else 0


func _unshare(screen: String) -> void:
	shared.erase(screen)
	core.api.show_stop(record.id, screen)


## Показ относится к одной оболочке на одном мониторе. Сменили картинку, закрыли терминал, убрали предмет или ушли с сервера — он закончен.
func _keep_shares() -> void:
	for screen: String in shared.keys():
		var one: Dictionary = shared[screen]
		var item := terminal(one.feed)
		if place.is_empty() or item == null or not item.accepts() or item.term != one.term or _shown.get(screen) != one.feed or (screen.begins_with("item:") and good(screen.get_slice(":", 1).get_slice("/", 0)).is_empty()):
			_unshare(screen)
			said.emit("Показ экрана закончен")
			arranged.emit()


func _on_shows(id: String) -> void:
	if not live() or id != record.get("id", ""):
		return
	var now := {}
	var moved := false
	for data: Dictionary in core.api.shows(id) if place else []:
		if data.place != place:
			continue
		var key := "show:%d/%s" % [data.by, data.screen]
		now[key] = true
		if not shown.has(key):
			var one := Shown.new()
			shown[key] = one
			one.setup(core, record, data, key)
			one.changed.connect(changed.emit.bind(key))
			said.emit("%s показывает свой экран" % one.owner)
			moved = true
		shown[key].hear(data)
	for key: String in shown.keys():
		if not now.has(key):
			shown.erase(key)
			for screen: String in _refused.keys():
				if _refused[screen] == key:
					_refused.erase(screen)
			moved = true
	if moved:
		arranged.emit()


## Первая раскладка комнаты: экран → источник или [программа, проект] для нового терминала.
## Экраны, которые уже чем-то заняты, не трогает.
func furnish(plan: Dictionary) -> void:
	if live():
		plan = _wake(plan)
	for screen: String in plan:
		if not _shown.has(screen):
			_shown[screen] = start(plan[screen][0], plan[screen][1]) if plan[screen] is Array else plan[screen]
	arranged.emit()


## Настоящий сервер комната не нагружает: она открывает одну оболочку, и только если ни одной нет.
## Оболочки, которые остановил обрыв связи, после нового входа открываются заново на прежних экранах.
func _wake(plan: Dictionary) -> Dictionary:
	revive()
	var out := {}
	var shell: String = terminals[0].id if terminals else ""
	for screen: String in plan:
		if not plan[screen] is Array:
			out[screen] = plan[screen]
		elif plan[screen][0] == "shell" and not out.values().any(func(feed: String) -> bool: return feed.begins_with("term-")):
			if shell.is_empty():
				shell = start()
			out[screen] = shell if shell else OFF
	return out


func revive() -> void:
	for item in terminals:
		if live() and not item.accepts() and item.state.get("reason", "") == "link_lost":
			item.start()


func tick(dt: float) -> void:
	for item in terminals:
		item.tick(dt)
	for one: Shown in shown.values():
		one.tick(dt)
	if shared:
		_keep_shares()


# --- Предметы комнат

func may_build() -> bool:
	return (editable and _fresh) if live() else known()


func goods_of(project_name: String) -> Array[Dictionary]:
	return goods.filter(func(item: Dictionary) -> bool: return item.project == project_name)


func good(id: String) -> Dictionary:
	if _index:
		return _index.goods.get(id, {})
	for item in goods:
		if item.id == id:
			return item
	return {}


func _take_goods(list: Array) -> void:
	var now: Array[Dictionary] = []
	for item: Dictionary in list:
		var one := item.duplicate()
		one.at = Vector3(item.at[0], item.at[1], item.at[2])
		one.yaw = int(item.yaw)
		one.revision = int(item.revision)
		one.source = item.source if item.source else {}
		now.append(one)
	_change(now)


## Экран, с которого сняли источник или дали другой, забывает прежний выбор человека.
func _change(now: Array[Dictionary]) -> void:
	if now == goods:
		return
	for item in now:
		var before := good(item.id)
		if before and key_of(before.source) != key_of(item.source):
			_shown.erase("item:" + item.id)
	goods = now
	_want_loads()
	furnished.emit()
	arranged.emit()


## Правка предмета целиком, base — номер правки, которую видел человек.
func put(edit: Dictionary) -> void:
	if live():
		core.api.put_item(record.id, edit)
		return
	var item := edit.duplicate()
	item.erase("base")
	item.revision = int(edit.base) + 1
	var now := goods.filter(func(one: Dictionary) -> bool: return one.id != item.id)
	now.append(item)
	_change(now)
	_answer(item.id, "")


func take(id: String, base: int) -> void:
	if live():
		core.api.remove_item(record.id, id, base)
		return
	_change(goods.filter(func(one: Dictionary) -> bool: return one.id != id))
	_answer(id, "")


## Ответ и новые сведения приходят разными путями: сначала берём сведения, чтобы предмет уже был на месте.
func _answer(id: String, error: String) -> void:
	if live():
		_on_world(record.id)
	kept.emit(id, error)


## Что сделает рубильник с источником. Ответ приходит сигналом controlled с тем же номером.
func plan(serial: int, source: Dictionary) -> void:
	if live():
		core.api.plan_control(record.id, serial, source)
		return
	_trial = {"serial": serial, "source": source}
	var entry := found(source)
	if entry.is_empty():
		controlled.emit.call_deferred(serial, false, {"status": "missing"})
		return
	var on: bool = entry.state == "running"
	var plans := []
	for action: String in ["restart", "stop"] if on else ["start"]:
		plans.append({"action": action, "login": "demo", "user": "demo", "needs_root": false, "states": _trial_states(entry, source, on), "dependents": [], "triggered_by": [], "autostart": true if source.kind == "unit" else null})
	controlled.emit.call_deferred(serial, false, {"status": "ready", "plans": plans})


## Отправляет подтверждённое действие. Один план — один запуск.
func pull(serial: int, action: String) -> void:
	if live():
		core.api.run_control(record.id, serial, action)
		return
	if _trial.get("serial") != serial:
		controlled.emit.call_deferred(serial, true, {"status": "unsent"})
		return
	var source: Dictionary = _trial.source
	_trial = {}
	var on := action != "stop"
	for app: Dictionary in _apps() + [{"sources": room.get("catalog", {}).get("loose", [])}]:
		for part: Dictionary in app.sources:
			if part.key == key_of(source):
				part.merge({"state": "running" if on else "stopped", "detail": "running" if on else "остановлен"}, true)
	_refresh()
	controlled.emit.call_deferred(serial, true, {"status": "done", "states": _trial_states(found(source), source, on)})


func unplan() -> void:
	_trial = {}
	if live():
		core.api.drop_control(record.id)


static func _trial_states(entry: Dictionary, source: Dictionary, on: bool) -> Array:
	var unit: bool = source.kind == "unit"
	return entry.get("ids", [source.name if unit else str(entry.get("id"))]).map(func(id: String) -> Dictionary:
		return {"id": id, "state": ("active" if on else "inactive") if unit else ("running" if on else "exited"), "health": null, "restart": "no"})


static func key_of(source: Dictionary) -> String:
	if source.is_empty():
		return ""
	var path: String = source.path if source.get("path") else ""
	return "folder:%s:" % path if source.kind == "folder" else "%s:%s:%s" % [source.kind, path, source.name]


static func name_of(source: Dictionary) -> String:
	if source.is_empty():
		return ""
	if source.kind == "folder":
		return Hub.clean(source, "path")
	# У службы Compose имя состоит из проекта и службы, на табличке хватает службы.
	return Hub.clean(source, "name").get_slice("/", 1) if source.kind == "compose" else Hub.clean(source, "name")


## Имя для человека. Программа на Python или Node зовётся по своему файлу, когда сервер его сообщил.
func label(source: Dictionary) -> String:
	var own: String = Hub.clean(found(source), "name") if source and source.kind == "process" else ""
	return own if own else name_of(source)


func _apps() -> Array:
	return room.get("catalog", {}).get("apps", [])


## Запись каталога, на которую указывает источник. Пусто — её сейчас не видно.
func found(source: Dictionary) -> Dictionary:
	var index: Dictionary = _index.folders if _index and source.kind == "folder" else _index.sources if _index else _by_key(room.get("folders", []) if source.kind == "folder" else _apps() + room.get("catalog", {}).get("loose", []))
	var same: Array = index.get(key_of(source), [])
	if same.size() < 2:
		return same[0] if same else {}
	# Один ключ у реплик службы Compose и у одинаковых программ разных пользователей.
	var out: Dictionary = same[0].duplicate()
	if source.kind == "compose":
		var works := same.filter(func(part: Dictionary) -> bool: return part.state == "running").size()
		out.state = _worst(same)
		out.detail = "работает %d из %d" % [works, same.size()]
		out.ids = same.map(func(part: Dictionary) -> Variant: return part.id)
	else:
		out.state = "unknown"
		out.detail = "одинаковых совпадений: %d" % same.size()
	return out


static func _by_key(items: Array) -> Dictionary:
	var out := {}
	for item: Dictionary in items:
		for one: Dictionary in [item] + item.get("sources", []):
			out.get_or_add(one.key, []).append(one)
	return out


## Всё работает, только когда работают все части.
static func _worst(parts: Array) -> String:
	var states := parts.map(func(part: Dictionary) -> String: return part.state)
	for state: String in ["failed", "restarting", "changing", "unknown", "stopped", "running", "completed"]:
		if state in states:
			return state
	return "unknown"


## Раздел каталога, который не прочитался. Без него нельзя сказать, что источника больше нет.
func _section(kind: String) -> String:
	var name: String = {"compose": "docker", "container": "docker", "unit": "units", "process": "processes"}.get(kind, "")
	return room.get("catalog", {}).get(name, {}).get("status", "") if name else ""


## Строки живых стоек, из которых складывается нагрузка источника.
func _rows(source: Dictionary) -> Array:
	if source.kind == "unit":
		return [racks.services.rows.get(source.name, {})] if racks.services.status == "ok" else []
	if not source.kind in ["compose", "container"] or racks.docker.status != "ok":
		return []
	var entry := found(source)
	return entry.get("ids", [entry.get("id")]).map(func(id: Variant) -> Dictionary: return racks.docker.rows.get(id, {}))


## Копит историю нагрузки. Пропущенный замер остаётся пробелом на графике, а не нулём.
func _measure() -> void:
	var now := {}
	for item in goods_of(_looks):
		if item.source and view_of(item) == "load":
			var key := key_of(item.source)
			if now.has(key):
				continue
			# Процессы измеряются отдельно, их история приходит с показаниями.
			if item.source.kind == "process":
				if _loads.has(key):
					now[key] = _loads[key]
				continue
			var rows := _rows(item.source)
			var one: Dictionary = _loads.get(key, {"cpu": [], "memory": []})
			one.cpu = (one.cpu + [_sum(rows, func(row: Dictionary) -> Variant: return row.get("cpu_pct"))]).slice(-PAST)
			one.memory = (one.memory + [_sum(rows, func(row: Dictionary) -> Variant: return row.get("memory") if row.get("memory") != null else bytes_of(row.get("usage")))]).slice(-PAST)
			one.at = int(Time.get_unix_time_from_system())
			now[key] = one
	_loads = now


## Сумма по репликам. Не измерена хоть одна — сумма неизвестна.
static func _sum(rows: Array, read: Callable) -> Variant:
	var total := 0.0
	for row: Dictionary in rows:
		var part: Variant = read.call(row)
		if part == null:
			return null
		total += part
	return total if rows else null


## «32MiB» из docker stats в байтах.
static func bytes_of(text: Variant) -> Variant:
	if not text is String:
		return null
	for unit: Array in [["KiB", 1024.0], ["MiB", 1048576.0], ["GiB", 1073741824.0], ["TiB", 1099511627776.0], ["kB", 1e3], ["MB", 1e6], ["GB", 1e9], ["B", 1.0]]:
		if text.ends_with(unit[0]):
			var number: String = text.trim_suffix(unit[0])
			return number.to_float() * unit[1] if number.is_valid_float() else null
	return null


## Что можно подключить: {kind, name, path, title, note}. Папка самого проекта доступна и до чтения каталога.
func sources(kinds: Array, project_name := "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var add := func(kind: String, name: String, path: Variant, note: String) -> void:
		var one := {"kind": kind, "name": name, "path": path if path else "", "note": note}
		one.title = name_of(one)
		if kind in kinds and not out.any(func(item: Dictionary) -> bool: return key_of(item) == key_of(one)):
			out.append(one)
	var own: String = overview.find(project_name).get("path", "")
	if own:
		add.call("folder", own, own, "папка проекта")
	for app: Dictionary in _apps():
		add.call("app", app.name, app.path, app.path)
		for part: Dictionary in app.sources:
			add.call(part.kind, part.ref, part.path, "%s · %s" % [app.name, app.path])
		add.call("folder", app.path, app.path, app.name)
	for part: Dictionary in room.get("catalog", {}).get("loose", []):
		add.call(part.kind, part.ref, part.path, "без папки")
	for folder: Dictionary in room.get("folders", []):
		add.call("folder", folder.path, folder.path, "")
	return out


## Что умеет показать источник.
func views_of(source: Dictionary) -> PackedStringArray:
	var views := Widget.views(source.kind) if source else PackedStringArray()
	# Место в папке рисуется полосами или ёмкостью, выбор хранится у предмета и общий для всех.
	if views.has("space"):
		views.append("tank")
	return views


func view_of(item: Dictionary) -> String:
	var views := views_of(item.source)
	return item.view if item.view in views else (views[0] if views else "")


## Виджет предмета и связанная с ним запись, как их ждёт widgets/widget.gd.
func widget(id: String) -> Array:
	var item := good(id)
	if item.is_empty() or not item.source:
		return [{}, {}]
	var view := view_of(item)
	var title := label(item.source)
	var entry := found(item.source)
	var out := {"view": view, "title": title, "freshness": "waiting"}
	if view == "tank":
		view = "space"
		out.merge({"view": view, "style": "tank"}, true)
	if view == "load" and live():
		var load: Dictionary = _loads.get(key_of(item.source), {})
		if load:
			out.merge({"cpu_pct": load.cpu[-1], "memory": load.memory[-1], "cpu_history": load.cpu, "memory_history": load.memory, "measured_at": load.at})
			out.freshness = "fresh" if _fresh else "stale"
		if _section(item.source.kind) == "denied" or load.get("status") == "denied":
			return [{"view": view, "title": title, "freshness": "denied"}, {}]
		return [out, {}]
	if view == "log" and live():
		var log: Dictionary = _logs.get(key_of(item.source), {})
		if log:
			out.merge({"lines": log_lines(log.merged({"kind": item.source.kind})), "measured_at": log.measured_at if log.measured_at else null})
			out.freshness = "denied" if log.status == "denied" else ("fresh" if _fresh and log.status == "ok" else "stale")
		return [out, {}]
	if view in ["load", "log"]:
		for one: Dictionary in room.get("widgets", []):
			if one.view == view and one.title == title:
				return [one, {}]
		return [out, {}]
	if entry.is_empty():
		# Каталог прочитан, а источника в нём нет: это не ожидание, и это надо сказать.
		var section := _section(item.source.kind)
		if section == "denied":
			out.freshness = "denied"
		elif view == "state" and live() and section:
			var engine: String = {"unit": "systemd", "process": "список процессов"}.get(item.source.kind, "Docker")
			var why: String = {"ok": "на сервере не найден", "absent": engine + " на сервере нет"}.get(section, engine + " не отвечает")
			out.merge({"state": "unknown", "detail": why, "freshness": "fresh" if _fresh else "stale"}, true)
		return [out, {}]
	out.freshness = "denied" if entry.get("status") == "denied" else ("fresh" if status() == "fresh" else "stale")
	out.measured_at = entry.get("measured_at", room.get("catalog", {}).get("measured_at"))
	if view == "state":
		out.merge({"state": entry.state, "detail": entry.detail, "restarts": entry.get("restarts")})
	elif view == "space" and item.mark:
		entry = entry.duplicate()
		entry.limit = item.mark
	return [out, entry]


## Журнал строками для экрана: время, реплика, если их несколько, и текст. Пропуски названы словами.
static func log_lines(log: Dictionary) -> Array:
	var bias: int = Time.get_time_zone_from_system().bias * 60
	var today := Time.get_date_string_from_unix_time(int(Time.get_unix_time_from_system()) + bias)
	var names := {}
	for line: Dictionary in log.lines:
		if line.get("from"):
			names[line.from] = true
	var out := []
	for line: Dictionary in log.lines:
		if line.has("mark"):
			out.append("— контейнер создан заново —" if line.mark == "replaced" else "— часть строк пропущена —")
			continue
		var at := int(line.at) + bias
		var day := Time.get_date_string_from_unix_time(at)
		# У строк обычного файла своего времени нет, его может назвать только сам текст.
		var words: String = "" if not line.at else Time.get_time_string_from_unix_time(at) if day == today else "%s.%s %s" % [day.substr(8, 2), day.substr(5, 2), Time.get_time_string_from_unix_time(at).left(5)]
		out.append(words + ("  " + str(line.from) if names.size() > 1 else "") + ("  " if line.at else "") + str(line.text) + (" …" if line.cut else ""))
	if log.status in ["missing", "absent", "unavailable"]:
		out.append({"missing": "— на сервере не найден —", "absent": "— программа не пишет в файл журнала —" if log.get("kind") == "process" else "— журнала на сервере нет —", "unavailable": "— сервер не отдал журнал, повторим —"}[log.status])
	return out


## Для лампы стойки и полок шкафа: {state, fresh, level}. level меньше нуля — неизвестно.
func reading(id: String) -> Dictionary:
	var item := good(id)
	var out := {"state": "unknown", "fresh": status() == "fresh", "level": -1.0}
	var entry := found(item.source) if item and item.source else {}
	if entry.is_empty():
		return out
	if item.source.kind == "app":
		out.state = _worst(entry.sources)
	elif item.source.kind == "folder":
		var most: Variant = item.mark if item.mark else entry.get("limit")
		if not most and entry.get("disk"):
			most = entry.disk.total
		if entry.used != null and most:
			out.level = clampf(float(entry.used) / float(most), 0.0, 1.0)
	else:
		out.state = entry.state
	return out
