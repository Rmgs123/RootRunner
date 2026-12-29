extends RefCounted
## Путь от Home к серверу: что выбрано на терминале, какие узлы ответили и открыт ли портал. Картинки здесь нет,
## сцена только показывает это состояние. С настоящими серверами проверка пути и есть вход по нему, его ведёт link.gd:
## портал открыт, пока открыто само соединение. В учебном режиме исходы придуманы, сети и команд нет.

## Изменился выбор, ход проверки или её итог.
signal changed

const Link := preload("res://scripts/link.gd")
const Hub := preload("res://scripts/hub.gd")

const IDLE := ""
const CHECKING := "checking"
const OPEN := "open"
const FAILED := "failed"
const OK := "ok"
## Столько промежуточных узлов допускает ядро, все они помещаются на карте и в полу.
const MOST := 4
## Коротко о причине отказа. Подробное пояснение берётся из link.gd.
const SHORT := {"timeout": "не отвечает", "link_lost": "нет связи", "forward_failed": "не отвечает", "forward_denied": "не пускает дальше", "unknown_host_key": "ключ не сверен",
	"changed_host_key": "ключ изменился", "authentication_failed": "вход не принят", "secret_wrong": "пароль не подошёл", "identity": "ключ не открылся", "unsupported_key": "ключ не подходит",
	"unsupported_login": "нужен другой вход", "agent_unavailable": "агент молчит", "access_denied": "нет доступа в мир", "version_mismatch": "другая версия", "broken": "связь оборвалась",
	"channel": "сеанс не открыт", "profile": "запись неполная"}
## Почему из записей не складывается путь.
const PLANS := {"route_loop": "Один и тот же сервер встречается в пути дважды", "route_long": "Промежуточных серверов получается больше четырёх, вместе с собственным маршрутом первого",
	"route_key": "Ключ этого сервера лежит на его собственном промежуточном сервере, другим путём не войти", "profile": "Запись одного из серверов неполная"}

## Учебные исходы: запись → итоги попыток по порядку, последний повторяется.
const DEMO := {"home-archive": ["timeout", OK], "home-lab": ["changed_host_key"]}
## Сам отвечает, но дальше себя не пересылает.
const DEAD_END := ["home-relay"]
const PACE := 0.95
const PATIENCE := 2.4

## Черновик на терминале: промежуточные узлы по порядку и цель. Проверенный путь он не меняет.
var hops: Array[String] = []
var goal := ""
## Путь, который проверяют или уже проверили. Последняя запись — цель.
var chain: Array[String] = []
var phase := IDLE
var reason := ""
## Сколько узлов подряд ответило.
var passed := 0
## Номер проверки. Ответ прежней проверки новую не меняет.
var serial := 0
## Номер узла, на котором путь остановился. Имеет смысл только после отказа.
var fault := 0

var hub: Hub
## Настоящий вход. Назначается один раз, вместе с hub.
var link: Link:
	set(value):
		link = value
		link.changed.connect(_follow)
		link.stepped.connect(_follow)

## Узлы проверяемого пути: у цели и промежуточных записей может быть свой маршрут, поэтому их бывает больше, чем записей.
var _nodes: Array[Dictionary] = []
var _tries := {}
## Вход ждёт пароль или фразу ключа.
var _asking := false
var _left := 0.0


func live() -> bool:
	return link != null and link.live()


## Цель проверяемого или открытого пути.
func target() -> String:
	return chain[-1] if chain else ""


func cascade() -> bool:
	return _nodes.size() > 1


func pick(id: String) -> void:
	if goal != id:
		goal = id
		changed.emit()


## Добавляет промежуточный узел в конец черновика или убирает его. Ложь — места больше нет.
func toggle(id: String) -> bool:
	if id in hops:
		hops.erase(id)
	elif hops.size() < MOST:
		hops.append(id)
	else:
		return false
	changed.emit()
	return true


func shorten() -> void:
	if hops:
		hops.pop_back()
		changed.emit()


func draft() -> Array[String]:
	var out := hops.duplicate()
	out.append(goal)
	return out


## Записи изменились. Удалённых серверов в черновике не остаётся.
func prune() -> void:
	var gone := func(id: String) -> bool: return hub.find(id).is_empty()
	if (goal and gone.call(goal)) or hops.any(gone):
		hops.assign(hops.filter(func(id: String) -> bool: return not gone.call(id)))
		goal = "" if gone.call(goal) else goal
		changed.emit()


## Узлы по порядку: {record, title}. У проверяемого пути — его, иначе у черновика. record пуст у сервера, которого нет в списке.
func nodes() -> Array[Dictionary]:
	return _nodes if phase != IDLE else _plan(draft())


func _plan(ids: Array[String]) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if live() and ids[-1]:
		for node: Dictionary in _ask(ids).nodes:
			out.append({"record": node.record, "title": _name(node.record) if node.record else Hub.clean(node, "host")})
	if out.is_empty():
		for id in ids:
			out.append({"record": id, "title": _name(id) if id else ""})
	return out


func _ask(ids: Array[String]) -> Dictionary:
	return link.core.api.plan_route(ids[-1], PackedStringArray(ids.slice(0, -1)))


## Почему черновик нельзя проверить. Пусто, если можно.
func trouble() -> String:
	if goal.is_empty():
		return "Цель не выбрана"
	if goal in hops:
		return "Этот сервер уже стоит в пути промежуточным"
	if not live():
		return ""
	if link.sessions.has(goal) and link.ways.get(goal, []) != hops:
		return "К этому серверу уже открыто соединение другим путём. Чтобы сменить путь, сначала отключитесь"
	var error: String = _ask(draft()).error
	return PLANS.get(error, "Такой путь не собрать") if error else ""


## Проверить черновик. Тот же путь, который уже проверяют или открыли, заново не запускается.
func request() -> bool:
	if trouble():
		return false
	if chain == draft() and phase in [CHECKING, OPEN]:
		return true
	_begin(draft())
	if live():
		changed.emit()
		link.request(goal, hops)
		_follow()
	else:
		_wait()
		changed.emit()
	return true


func _begin(ids: Array[String]) -> void:
	serial += 1
	chain = ids
	_nodes = _plan(ids)
	passed = 0
	reason = ""
	phase = CHECKING
	_asking = false


## Персонаж ушёл на сервер не через главный портал: по возвращении портал ведёт туда же.
func adopt(id: String) -> void:
	var ids: Array[String] = []
	ids.assign(link.ways.get(id, []))
	ids.append(id)
	if chain == ids and phase == OPEN:
		return
	_begin(ids)
	_open()
	changed.emit()


func _open() -> void:
	passed = _nodes.size()
	reason = ""
	phase = OPEN


## Сбрасывает путь. Портал закрывается, уже открытые соединения остаются. Незаконченный вход прекращается.
func cancel() -> void:
	var stop := live() and _mine() and (link.pending() or link.refused())
	serial += 1
	chain = []
	_nodes = []
	passed = 0
	reason = ""
	phase = IDLE
	if stop:
		link.cancel()
	changed.emit()


## Относится ли нынешняя попытка входа к этому пути: к той же цели можно идти и другой дорогой.
func _mine() -> bool:
	return chain.size() > 0 and link.target == chain[-1] and link.hops == chain.slice(0, -1)


## Настоящий вход изменился.
func _follow() -> void:
	if not live() or phase == IDLE:
		return
	var before := [phase, passed, reason, fault, _asking]
	_asking = _mine() and link.phase == Link.ASKING
	if _mine() and link.pending():
		phase = CHECKING
		passed = mini(link.passed, _nodes.size())
		reason = ""
	elif _mine() and link.refused():
		phase = FAILED
		reason = link.reason
		var at := link.stop - 1 if link.stop > 0 else _nodes.size() - 1
		fault = clampi(at, 0, _nodes.size() - 1)
		# Не пустил дальше тот, кто сам вход принял.
		passed = _nodes.size() if reason == "broken" else mini(link.passed if link.passed >= 0 else at + int(reason == "forward_denied"), _nodes.size())
	elif link.sessions.has(chain[-1]) and link.ways.get(chain[-1], []) == chain.slice(0, -1):
		_open()
	elif phase == OPEN:
		# Соединения больше нет, а новой попытки к нему не было: связь оборвалась.
		phase = FAILED
		reason = "broken"
		fault = _nodes.size() - 1
	elif phase == CHECKING:
		# Вход отменили или начали другой. Причина отказа, наоборот, остаётся на терминале.
		cancel()
		return
	if before != [phase, passed, reason, fault, _asking]:
		changed.emit()


## Учебный ответ очередного узла: OK или причина отказа. number — номер проверки, к которой он относится.
func report(number: int, event: String) -> bool:
	if number != serial or phase != CHECKING:
		return false
	if event != OK:
		reason = event
		phase = FAILED
		fault = passed - int(event == "forward_denied")
	else:
		passed += 1
		if passed == chain.size():
			phase = OPEN
		else:
			_wait()
	changed.emit()
	return true


func tick(dt: float) -> void:
	if live() or phase != CHECKING:
		return
	_left -= dt
	if _left <= 0.0:
		var id := chain[passed]
		var event := _outcome()
		if event != "forward_denied":
			_tries[id] = _tries.get(id, 0) + 1
		report(serial, event)


func _wait() -> void:
	_left = PATIENCE if _outcome() == "timeout" else PACE


func _outcome() -> String:
	if passed > 0 and chain[passed - 1] in DEAD_END:
		return "forward_denied"
	var plan: Array = DEMO.get(chain[passed], [OK])
	return plan[mini(_tries.get(chain[passed], 0), plan.size() - 1)]


## Запись узла, на котором путь остановился: не ответил сам или не пустил дальше.
func culprit() -> String:
	return _nodes[fault].record if phase == FAILED else ""


## Состояние узла k: wait, checking, ok или failed.
func state(k: int) -> String:
	if phase == IDLE:
		return "wait"
	if phase == FAILED and k == fault:
		return "failed"
	if k < passed:
		return "ok"
	return "checking" if k == passed and phase == CHECKING else "wait"


func word(k: int) -> String:
	return SHORT.get(reason, "ошибка") if state(k) == "failed" else {"wait": "ждёт", "checking": "проверяем", "ok": "ответил"}[state(k)]


## Что с путём, одной строкой.
func summary() -> String:
	match phase:
		CHECKING:
			if _asking:
				return "Для входа нужен ваш ответ"
			if passed >= _nodes.size():
				return "Все узлы ответили, открываем сервер"
			return "Проверяем: %s, узел %d из %d" % [_nodes[passed].title, passed + 1, _nodes.size()]
		OPEN:
			return "Путь проверен, можно идти в портал"
		FAILED:
			return "%s: %s. Портал закрыт" % [_nodes[fault].title, SHORT.get(reason, "ошибка")]
	return "Путь не проверен" if goal else "Цель не выбрана"


## Подробное пояснение отказа.
func advice() -> String:
	return Link.REASONS[reason][1] if phase == FAILED and Link.REASONS.has(reason) else ""


func _name(id: String) -> String:
	var title: String = hub.find(id).get("name", "") if hub else ""
	return title if title else "без названия"


## HOME → узлы → цель. checked — проверяемый путь, иначе черновик.
func title(checked := false) -> String:
	var words := ["HOME"]
	for node in (_nodes if checked else _plan(draft())):
		words.append(node.title if node.title else "?")
	return " → ".join(words)
