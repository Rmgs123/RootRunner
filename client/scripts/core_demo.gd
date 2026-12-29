extends RefCounted
## Учебная замена библиотеки: те же методы и события, что у RootRunnerCore, всё вымышлено и живёт в памяти.
## Нужна проверкам, показу без сети и работе над сценой без сборки Rust.

const HOST_KEY := "SHA256:demoDemoDemoDemoDemoDemoDemoDemoDemoDemoDem"
## Те же вымышленные серверы, что показывает hub.gd.
const SERVERS := "res://data/demo_profiles.json"
## Учебные исходы входа: запись → итог попыток по порядку, последний повторяется.
const OUTCOMES := {"profile-build": ["basic"], "profile-archive": ["timeout", "shared"]}
const CARDS := [
	{"id": "services.service-status", "title": "Проверить службу", "command": "systemctl status nginx", "explanation": "Показывает, работает ли служба, и последние строки её журнала.", "expect": "active (running) — служба работает.", "requires": "", "source": "", "label": "Учебный пример", "example": "● nginx.service\n     Active: active (running)", "read": "Смотрите на строку Active.", "caution": ""},
	{"id": "storage.disk-free", "title": "Сколько места на дисках", "command": "df -h", "explanation": "Показывает занятое и свободное место.", "expect": "Столбец Use% — доля занятого.", "requires": "", "source": "", "label": "Учебный пример", "example": "/dev/sda1   30G  2G  28G   7% /", "read": "Важнее всего строка с /.", "caution": ""},
	{"id": "storage.dir-size", "title": "Что занимает место в каталоге", "command": "du -xh --max-depth=1 /var", "explanation": "Складывает размеры каталогов внутри выбранного.", "expect": "Строка на каждый каталог и общий итог в конце.", "requires": "Для чужих каталогов нужен sudo.", "source": "", "label": "Учебный пример", "example": "1.2G    /var/log\n4.0G    /var/lib\n5.4G    /var", "read": "Последняя строка — сумма.", "caution": "На большом диске работает долго."},
	{"id": "services.journal", "title": "Почему служба не запускается", "command": "journalctl -u nginx -n 50 --no-pager", "explanation": "Показывает последние 50 строк журнала службы.", "expect": "Сообщения со временем, новые внизу.", "requires": "Чтение журнала: группа systemd-journal или sudo.", "source": "", "label": "Учебный пример", "example": "10:24:05 web nginx[812]: bind() to 0.0.0.0:80 failed\n10:24:05 web systemd[1]: nginx.service: Failed", "read": "Причина обычно в первой строке перед Failed.", "caution": ""},
]
## Шаги установки и сколько секунд идёт каждый.
const INSTALL := [["check", 0.4], ["download", 1.3], ["install", 0.6], ["start", 0.4], ["verify", 0.4]]

## Для проверок: пароль, который подходит (пусто — любой), ключ, который покажет сервер, права и ошибка установки [шаг, причина].
## Пароль промежуточного сервера, без которого не узнать ключ дальнего. Пусто — такого сервера нет.
var gate := ""
var password := ""
var shown_key := HOST_KEY
var root := true
var trouble := []
## На чём остановить вход: [сколько узлов ответит, причина]. Пусто — вход идёт до конца.
var halt := []

var _tries := {}
## Записи, на которых пакет уже стоит.
var _ready_on := {}
var _events: Array[Dictionary] = []
var _saved: Array[Dictionary] = []
var _next := 1
## Отложенные события: [когда, событие].
var _later: Array[Array] = []


func open(_dir: String) -> String:
	adopt(SERVERS)
	return ""


## Другой набор вымышленных серверов вместо прежнего.
func adopt(path: String) -> void:
	_saved.clear()
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if data is Dictionary:
		for item: Dictionary in data.profiles:
			var place := (item.address as String).get_slice("@", 1)
			var jump := (item.route as String).get_slice(" ", 1) if (item.route as String).begins_with("Через ") else ""
			_saved.append({"id": item.id, "name": item.name, "host": place.get_slice(":", 0), "port": int(place.get_slice(":", 1)), "user": (item.address as String).get_slice("@", 0), "auth": "key",
				"key_file": "C:/keys/demo", "fingerprint": HOST_KEY, "checked_at": 0, "address": item.address, "route": item.route,
				"via": [{"host": jump, "port": 22, "user": "demo", "auth": "key", "key_file": "C:/keys/demo", "fingerprint": HOST_KEY}] if jump else []})


func release() -> String:
	return "0.0.0-demo"


func poll() -> Array:
	var now := Time.get_ticks_msec()
	while _later and _later[0][0] <= now:
		_events.append(_later.pop_front()[1])
	var out := _events
	_events = []
	return out


func _say(event: Dictionary, after := 0.0) -> void:
	_later.append([Time.get_ticks_msec() + int(after * 1000.0), event])
	_later.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])


func profiles() -> Array:
	return _saved.duplicate(true)


func refresh_profiles() -> void:
	pass


func save_profile(data: Dictionary) -> Dictionary:
	var nodes: Array = [data] + data.get("via", [])
	for hop in nodes.size():
		var node: Dictionary = nodes[hop]
		for field: Array in [["host", "Нужен адрес сервера: имя или IP, без пробелов"], ["user", "Нужно имя пользователя на сервере, без пробелов"]]:
			var word := str(node.get(field[0], ""))
			if word.is_empty() or word.contains(" ") or word.contains("@"):
				return {"field": field[0], "hop": hop, "error": field[1]}
		if int(node.get("port", 22)) < 1 or int(node.get("port", 22)) > 65535:
			return {"field": "port", "hop": hop, "error": "Порт от 1 до 65535"}
		if node.get("auth", "key") == "key" and not str(node.get("key_file", "")).is_absolute_path():
			return {"field": "key_file", "hop": hop, "error": "Укажите полный путь к файлу ключа"}
		if node.get("auth") == "key_on_jump" and (nodes.size() == 1 or not str(node.get("key_file", "")).begins_with("/")):
			return {"field": "key_file", "hop": hop, "error": "Нужен полный путь к ключу на последнем промежуточном сервере"}
	var record := {"auth": "key", "key_file": "", "via": [], "checked_at": 0}
	record.merge(data.duplicate(true), true)
	record.port = int(data.get("port", 22))
	record.address = "%s@%s:%d" % [record.user, record.host, record.port]
	record.route = "напрямую" if record.via.is_empty() else "через " + " → ".join(record.via.map(func(node: Dictionary) -> String: return node.host))
	var old := _find(data.get("id", ""))
	# Отпечаток принадлежит адресу: форма его не задаёт.
	record.fingerprint = old.get("fingerprint", "") if old and old.host == record.host and old.port == record.port else ""
	if old:
		_saved[_saved.find(old)] = record
	else:
		record.id = "demo-%d" % _next
		_next += 1
		_saved.append(record)
	_say({"kind": "profiles"})
	return {"id": record.id}


func remove_profile(id: String) -> bool:
	for k in _saved.size():
		if _saved[k].id == id:
			_saved.remove_at(k)
			_say({"kind": "profiles"})
			return true
	return false


func _find(id: String) -> Dictionary:
	for record in _saved:
		if record.id == id:
			return record
	return {}


## Путь из записей, как в библиотеке: первый сервер идёт своим маршрутом, дальше только выбранные.
func plan_route(id: String, hops := PackedStringArray()) -> Dictionary:
	var out := []
	for k in hops.size() + 1:
		var record := _find(hops[k] if k < hops.size() else id)
		if record.is_empty():
			return {"error": "profile", "nodes": []}
		if k == 0:
			for node: Dictionary in record.via:
				out.append({"record": "", "host": node.host, "address": "%s@%s:%d" % [node.user, node.host, node.port]})
		out.append({"record": record.id, "host": record.host, "address": record.address})
	for k in out.size():
		out[k].hop = k + 1 if k < out.size() - 1 else 0
		if out.slice(0, k).any(func(node: Dictionary) -> bool: return node.address == out[k].address):
			return {"error": "route_loop", "nodes": []}
	return {"error": "route_long", "nodes": []} if out.size() > 5 else {"error": "", "nodes": out}


func ask_host_key(id: String, secrets: Dictionary, _hops := PackedStringArray()) -> void:
	var record := _find(id)
	if gate and secrets.get(1, "") != gate:
		_say({"kind": "host_key", "id": id, "hop": 1, "node": "gate@jump.example.invalid:22", "algorithm": "", "fingerprint": "", "saved": "",
			"error": "authentication_failed" if secrets.has(1) else "secret_required", "what": "password"}, 0.3)
		return
	var saved: String = record.get("fingerprint", "")
	_say({"kind": "host_key", "id": id, "hop": 0, "node": record.get("address", ""), "algorithm": "ssh-ed25519", "fingerprint": shown_key if saved != shown_key else "",
		"saved": saved if saved != shown_key else "", "error": "" if record else "link_lost"}, 0.5)


func trust_host_key(id: String, _hop: int, fingerprint: String) -> bool:
	var record := _find(id)
	if record.is_empty() or fingerprint != shown_key:
		return false
	record.fingerprint = fingerprint
	_say({"kind": "profiles"})
	return true


func connect_to(id: String, serial: int, secrets: Dictionary, hops := PackedStringArray()) -> void:
	cancel(id)
	var record := _find(id)
	var say := func(event: String, after: float, more := {}) -> void:
		var out := {"kind": "link", "id": id, "serial": serial, "event": event}
		out.merge(more)
		_say(out, after)
	if record.get("fingerprint", "") != shown_key:
		say.call("changed_host_key" if record.get("fingerprint", "") else "unknown_host_key", 0.3)
		return
	if record.auth == "password" and (not secrets.has(0) or (password and secrets[0] != password)):
		if secrets.has(0):
			say.call("authentication_failed", 0.3)
		else:
			say.call("secret_required", 0.3, {"hop": 0, "node": record.address, "what": "password"})
		return
	var way := plan_route(id, hops)
	if way.error:
		say.call(way.error, 0.0)
		return
	var total: int = way.nodes.size()
	for k in (halt[0] if halt else total):
		_say({"kind": "node", "id": id, "serial": serial, "passed": k + 1, "total": total}, 1.05 * (k + 1) / total)
	if halt:
		# Не пустил дальше тот, кто ответил последним. В остальных случаях причина в следующем узле.
		var at: int = halt[0] + int(halt[1] != "forward_denied")
		say.call(halt[1], 1.1, {"hop": at if at < total else 0})
		return
	var plan: Array = OUTCOMES.get(id, ["basic" if id.begins_with("demo-") else "shared"])
	var goal: String = "shared" if _ready_on.has(id) else plan[mini(_tries.get(id, 0), plan.size() - 1)]
	_tries[id] = _tries.get(id, 0) + 1
	if goal != "basic" and goal != "shared":
		say.call(goal, 2.6)
		return
	say.call("checking_agent", 1.1)
	if goal == "shared":
		say.call("awaiting_snapshot", 1.65)
	say.call(goal, 2.3 if goal == "shared" else 1.65)


## Отменяет только вход этой записи, остальные события идут дальше.
func cancel(id: String) -> void:
	_later = _later.filter(func(item: Array) -> bool: return item[1].id != id if item[1].kind in ["link", "node", "host_key"] else true)


func disconnect_from(_id: String) -> void:
	pass


func guide_search(query: String, _place: String, limit: int) -> Array:
	return CARDS.filter(func(card: Dictionary) -> bool: return query.is_empty() or (card.title + card.command).to_lower().contains(query.to_lower())).slice(0, limit)


func guide_card(id: String) -> Dictionary:
	for card: Dictionary in CARDS:
		if card.id == id:
			return card
	return {}


func guide_topics() -> Array:
	return [["services", "Службы"], ["storage", "Диски и место"]].map(func(topic: Array) -> Dictionary:
		return {"id": topic[0], "title": topic[1], "cards": CARDS.filter(func(card: Dictionary) -> bool: return card.id.begins_with(topic[0]))})


func install_check(id: String) -> void:
	_say({"kind": "install", "id": id, "step": "check", "done": true, "error": "", "facts": {"system": "Ubuntu 24.04", "root": root, "installed": release() if _ready_on.has(id) else "", "release": release()}}, 0.4)


func install_agent(id: String) -> void:
	var at := 0.0
	for item: Array in INSTALL:
		_say({"kind": "install", "id": id, "step": item[0], "done": false, "error": "", "facts": {}}, at)
		at += item[1]
		if trouble and trouble[0] == item[0]:
			_say({"kind": "install", "id": id, "step": item[0], "done": false, "error": trouble[1], "facts": {}}, at)
			return
	_ready_on[id] = true
	_say({"kind": "install", "id": id, "step": "verify", "done": true, "error": "", "facts": {}}, at)


func remove_agent(id: String) -> void:
	_ready_on.erase(id)
	_say({"kind": "install", "id": id, "step": "remove", "done": true, "error": "", "facts": {}}, 0.6)


func world(_id: String) -> Dictionary:
	return {"machine": {}, "projects": [], "editable": false, "fresh": false}


func terminal_open(_id: String, _columns: int, _rows: int) -> String:
	return ""

## Что о себе рассказал клиент и вымышленные соседи. Проверки меняют neighbours, crowd_state и staff.
var said := {}
var crowd_state := "fresh"
var neighbours: Array[Dictionary] = [
	{"id": 7, "account": "anna", "you": false, "quiet": false, "name": "Анна", "tint": 1, "place": "lobby", "terminal": false,
		"stance": {"at": Vector3(-0.9, 0, 4.6), "yaw": 2.7, "look": Vector2(2.7, 0), "low": false, "typing": false, "seat": -1, "sat": false, "act": "", "acts": 0, "model": "", "mood": ""}},
	{"id": 9, "account": "deploy", "you": false, "quiet": false, "name": "Олег", "tint": 4, "place": "server", "terminal": true, "stance": {}}]
var staff: Array[Dictionary] = [{"uid": 1000, "name": "demo", "role": "editor", "you": true}, {"uid": 1001, "name": "anna", "role": "editor", "you": false},
	{"uid": 1002, "name": "deploy", "role": "viewer", "you": false}, {"uid": 1003, "name": "maria", "role": "", "you": false}]
## Ошибка вместо ответа на вопрос о доступе.
var access_error := ""


func here(id: String, about: Dictionary) -> void:
	if not said.has(id):
		stir(id)
	said[id] = about


func people(id: String) -> Dictionary:
	if not said.has(id):
		return {"state": "", "people": []}
	var me: Dictionary = {"id": 8, "account": "demo", "you": true, "quiet": false}
	me.merge(said[id])
	me.stance = {}
	return {"state": crowd_state, "people": [me] + neighbours.duplicate(true)}


## Соседи изменились: клиент узнаёт об этом так же, как от настоящей библиотеки.
func stir(id: String) -> void:
	_say({"kind": "people", "id": id})


func accounts(id: String) -> void:
	_say({"kind": "accounts", "id": id, "uid": -1, "error": access_error, "list": null if access_error else staff.duplicate(true)}, 0.3)


func set_access(id: String, uid: int, role: String) -> void:
	if access_error.is_empty():
		for item in staff:
			if item.uid == uid:
				item.role = role
	_say({"kind": "accounts", "id": id, "uid": uid, "error": access_error, "list": staff.duplicate(true)}, 0.4)
