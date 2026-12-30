extends Node
## Рубильник комнаты. Сначала читает на сервере, что затронет действие, затем показывает это человеку и отправляет ровно одно
## подтверждённое действие. Перерисовка, отпущенный рычаг и повторный показ на сервер ничего не отправляют.

const Feeds := preload("res://scripts/feeds.gd")

## Состояния systemd и Docker словами виджетов.
const STATES := {"active": "running", "running": "running", "inactive": "stopped", "exited": "stopped", "created": "stopped", "paused": "stopped",
	"failed": "failed", "dead": "failed", "restarting": "restarting", "activating": "changing", "deactivating": "changing", "reloading": "changing", "refreshing": "changing", "removing": "changing"}
const HEALTH := {"healthy": "проверка здоровья пройдена", "starting": "проверка здоровья ещё идёт", "unhealthy": "проверка здоровья не пройдена"}
const RESTARTS := {"always": "всегда", "unless-stopped": "пока не остановят вручную", "on-failure": "после сбоя", "on-abnormal": "после сбоя", "on-abort": "после сбоя", "on-watchdog": "после сбоя", "on-success": "после обычного завершения"}
const NAMED := 8

var _main: Node
var _serial := 0
## Что сейчас открыто: {good, source, feeds}. Пусто — рубильник никто не трогает.
var _site := {}
var _about := {}
## Отправленное действие. Пусто, пока человек не подтвердил.
var _sent := ""


func setup(main: Node) -> void:
	_main = main
	main.hud.breaker.confirmed.connect(_on_confirmed)
	main.hud.breaker.closed.connect(_on_closed)


## Подошли к рубильнику и нажали E.
func ask(id: String) -> void:
	if _sent:
		_main.hud.say("Прошлое действие ещё выполняется, дождитесь итога", 3.0)
		return
	var feeds: RefCounted = _main.room.feeds
	var good: Dictionary = feeds.good(id)
	if good.is_empty() or not good.source:
		return
	if not feeds.may_build():
		_main.hud.say("Переключать может редактор этого сервера, когда есть связь", 3.0)
		return
	_serial += 1
	_site = {"good": id, "source": good.source, "feeds": feeds}
	_about = {}
	if not feeds.controlled.is_connected(_on_answer):
		feeds.controlled.connect(_on_answer)
	_main.hud.say("Читаем, что затронет рубильник", 0.8)
	feeds.plan(_serial, good.source)


func _on_answer(serial: int, done: bool, data: Dictionary) -> void:
	if serial != _serial or _site.is_empty():
		return
	if done:
		_finish(data)
		return
	# Пока сервер отвечал, человек мог уйти или открыть другое окно.
	if not _main.player.active or _main.hud.busy() or not is_instance_valid(_main.room) or _main.room.feeds != _site.feeds or not _lever():
		_forget()
		return
	if data.status != "ready":
		_about = _header([])
		_main.hud.breaker.show_result(refused(data.status, _site.source.kind), _about)
		_forget()
		return
	var by := {}
	for view: Dictionary in data.plans:
		by[view.action] = {"touches": touches(view), "warnings": warnings(view)}
	var first: Dictionary = data.plans[0]
	_about = _header(first.states)
	_about.merge({"user": first.login if first.login == first.user else "%s, выполняет %s" % [first.login, first.user], "root": first.needs_root, "actions": by.keys(), "by": by}, true)
	_main.hud.breaker.show_plan(_about)


func _header(states: Array) -> Dictionary:
	var record: Dictionary = _site.feeds.record
	var out := {"kind": _site.source.kind, "target": _site.source.name, "server": "%s · %s" % [record.name, record.get("address", "")], "user": str(record.get("address", "")).get_slice("@", 0)}
	if states:
		out.merge({"state": worst(states), "fresh": 0})
	return out


func _on_confirmed(action: String) -> void:
	if _site.is_empty():
		return
	_sent = action
	# Пока человек решал, предмет могли подключить к другому.
	if Feeds.key_of(_site.feeds.good(_site.good).get("source", {})) != Feeds.key_of(_site.source):
		_site.feeds.unplan()
		_finish({"status": "changed"})
		return
	_main.hud.breaker.show_progress(action)
	_site.feeds.pull(_serial, action)


func _finish(data: Dictionary) -> void:
	var about := _about.duplicate()
	if data.status == "done":
		about.merge(_header(data.states), true)
		about.user = _about.user
	else:
		about.state = "unknown"
		about.fresh = "unknown"
	var panel: Control = _main.hud.breaker
	var result := refused(data.status, _site.source.kind) if data.status == "unavailable" else {"kind": data.status, "detail": detail(data)}
	var here: bool = panel.visible or not _main.hud.busy()
	var title: String = panel.RESULT_INFO.get(result.kind, panel.RESULT_INFO.unknown).title
	var name: String = Feeds.name_of(_site.source)
	_sent = ""
	# Закрытое окно само не возвращается, а удачный итог не требует внимания.
	if panel.visible or (here and data.status != "done"):
		panel.show_result(result, about)
	else:
		_main.hud.say("%s: %s" % [name, title.to_lower()], 4.0)
	_forget()


func _on_closed() -> void:
	# Окно можно закрыть, пока действие выполняется: итог всё равно придёт.
	if _site and not _sent:
		_site.feeds.unplan()
		_forget()


func _forget() -> void:
	var lever := _lever()
	if lever:
		lever.throw("", 0.0)
	_site = {}
	_sent = ""


func _lever() -> Node3D:
	if _site.is_empty() or not is_instance_valid(_main.room) or not "goods" in _main.room:
		return null
	var node: Node3D = _main.room.goods.node_of(_site.good)
	return node.lever() if node else null


## Рычаг на стене идёт вместе с рычагом в окне.
func _process(_dt: float) -> void:
	if _site.is_empty() or not (_main.hud.breaker.visible or _sent):
		return
	var lever := _lever()
	if lever:
		lever.throw(_sent if _sent else _main.hud.breaker.selected_action(), 1.0 if _sent else _main.hud.breaker.lever_position())


# --- Слова

static func worst(states: Array) -> String:
	return Feeds._worst(states.map(func(one: Dictionary) -> Dictionary: return {"state": STATES.get(one.state, "unknown")}))


static func _short(id: String) -> String:
	return id.left(12) if id.length() == 64 else id


static func _some(names: Array) -> String:
	return ", ".join(names.slice(0, NAMED)) + (" и ещё %d" % (names.size() - NAMED) if names.size() > NAMED else "")


static func touches(view: Dictionary) -> Array:
	var docker: bool = view.autostart == null
	var out: Array = view.states.slice(0, NAMED).map(func(one: Dictionary) -> String:
		return ("Контейнер " if docker else "Служба ") + _short(one.id) + (" · " + HEALTH[one.health] if one.health else ""))
	if view.states.size() > NAMED:
		out.append("И ещё контейнеров: %d" % (view.states.size() - NAMED))
	return out


static func warnings(view: Dictionary) -> Array:
	var out := []
	if view.dependents:
		out.append(("Вместе с ней остановятся: " if view.action == "stop" else "Вместе с ней перезапустятся или остановятся: ") + _some(view.dependents))
	if view.action == "stop":
		if view.triggered_by:
			out.append("Может запуститься снова сама, её включает: " + _some(view.triggered_by))
		var rules := {}
		for one: Dictionary in view.states:
			if one.restart == "always" or one.restart == "unless-stopped":
				rules[RESTARTS[one.restart]] = true
		if view.autostart:
			out.append("После перезагрузки сервера запустится снова")
		elif rules and view.autostart == null:
			out.append("Автоперезапуск Docker: " + ", ".join(rules.keys()))
	elif view.autostart == false:
		out.append("После перезагрузки сервера сама не запустится")
	return out


## Отказ ещё до показа плана: на сервере точно ничего не изменилось.
static func refused(status: String, kind: String) -> Dictionary:
	if status in ["unknown", "timeout", "failed"]:
		return {"kind": "unsent", "detail": "Сервер не ответил, что затронет рубильник."}
	if status == "unavailable":
		return {"kind": "unsent", "detail": "Docker на сервере не отвечает. Состояние контейнеров сейчас неизвестно."}
	if status == "changed":
		return {"kind": "unsent", "detail": "Описание службы на сервере изменили, но не перечитали: нужна команда systemctl daemon-reload." if kind == "unit" else "Состав контейнеров менялся во время чтения. Попробуйте ещё раз."}
	return {"kind": status, "detail": ""}


static func detail(data: Dictionary) -> String:
	if data.status == "failed":
		return "Код завершения: %d" % int(data.code)
	if data.status != "done":
		return ""
	var works := 0
	var ill := []
	for one: Dictionary in data.states:
		works += int(STATES.get(one.state) == "running")
		if one.health and one.health != "healthy":
			ill.append(HEALTH[one.health])
	var out := "Работает" if works == data.states.size() else ("Остановлено" if works == 0 else "")
	if data.states.size() > 1:
		out = "Работает %d из %d" % [works, data.states.size()]
	return out + ("\n" + "\n".join(ill) if ill else "")
