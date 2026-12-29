extends RefCounted
## Всё, что можно вывести на экраны одного сервера: сводка, проекты, выпуски, папки, терминалы.
## Живёт дольше комнат: переход между ними не закрывает терминалы и не меняет, что на каком экране.

## Изменилось содержимое одного источника.
signal changed(feed: String)
## Изменился набор источников или раскладка по экранам.
signal arranged
## Агент прислал другой список проектов: пора обновить двери комнат.
signal rebuilt

const Overview := preload("res://scripts/overview.gd")
const RackMonitor := preload("res://scripts/rack_monitor.gd")
const Terminal := preload("res://scripts/terminal.gd")
const LiveTerminal := preload("res://scripts/live_terminal.gd")

const OFF := "off"
const OVERVIEW := "overview"
const PROJECTS := "projects"
const MOST := 24

var record := {}
var freshness := ""
var overview := Overview.new()
var racks := RackMonitor.new()
var _watching := false
## Учебные или настоящие терминалы, вид ввода и вывода у них общий.
var terminals: Array[RefCounted] = []
## Источник настоящих сведений. Назначается до open().
var core: RefCounted
var link: RefCounted

## Можно ли менять проекты на этом сервере.
var editable := false

## Агент хоть раз ответил, и его сведения сейчас обновляются.
var _seen := false
var _fresh := false
var _at := 0
## Экран → источник, выбранный пользователем или комнатой.
var _shown := {}
var _count := 0


func open(entry: Dictionary, words: String) -> void:
	record = entry
	freshness = words
	if live():
		core.world_changed.connect(_on_world)
		core.racks_changed.connect(_on_racks)
		core.lost.connect(_on_lost)
		_on_world(record.id)
	else:
		overview.open()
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


func live() -> bool:
	return core != null and core.live


## Агент прислал новые сведения.
func _on_world(id: String) -> void:
	if id != record.get("id", ""):
		return
	var world: Dictionary = core.api.world(id)
	if _watching and not _fresh and world.fresh:
		core.api.watch_racks(id)
	_fresh = world.fresh
	if not _fresh:
		racks.stale()
		_refresh()
		return
	var plan := func(item: Dictionary) -> Array: return [item.name, item.room, item.floor, item.active, item.stage]
	var before := overview.projects.map(plan)
	overview.read_live(world.machine, world.projects)
	editable = world.editable
	_seen = true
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
	for screen: String in _shown:
		changed.emit(_shown[screen])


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
	return null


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
	if item == null:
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
	var feed: String = _shown.get(screen, OFF)
	return feed if feed == OFF or has(feed) else OFF


func show(screen: String, feed: String) -> void:
	_shown[screen] = feed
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
