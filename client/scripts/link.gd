extends RefCounted
## Подключение к выбранному серверу. События даёт библиотека, см. core.gd. В учебном режиме исходы придуманы и сети нет.
## Фазы и причины отказа названы так же, как в core/src/connection.rs и bridge/src/engine.rs.

## Изменилась фаза попытки или набор открытых соединений.
signal changed
## Соединение готово, можно переходить. Приходит один раз на запрос.
signal ready(id: String)
## Для входа нужен пароль или фраза ключа: {id, hop, node, what, wrong}. Ответ — answer(), отказ — cancel().
signal secret_needed(data: Dictionary)
## Открытое соединение оборвалось. Комната и последние строки терминалов остаются.
signal broken(id: String)
## Ещё один узел пути принял вход, их число — в passed.
signal stepped

const CONNECTING := "connecting"
const CHECKING := "checking_agent"
const LOADING := "awaiting_snapshot"
## Вход ждёт пароль или фразу ключа.
const ASKING := "asking"
const BASIC := "basic"
const SHARED := "shared"
const BLOCKED := "blocked"
const INTERRUPTED := "interrupted"

## Что происходит и чего ждём, по порядку.
const STEPS := [[CONNECTING, "Соединяемся, проверяем ключ сервера и входим"], [CHECKING, "Узнаём, есть ли на сервере агент RootRunner"], [LOADING, "Получаем общий мир"]]

## Причина → заголовок, пояснение, есть ли смысл повторить сразу.
const REASONS := {
	"timeout": ["Сервер не ответил", "За отведённое время ответа не было. Сервер может быть выключен или недоступен из этой сети.", true],
	"link_lost": ["Связи с сервером нет", "Соединение не открылось или оборвалось до входа. Проверьте адрес, порт и сеть этого компьютера. На сервере ничего не запущено.", true],
	"broken": ["Связь с сервером оборвалась", "Терминалы этого сервера остановлены, последние строки можно прочитать. Команды, которые шли в них, могли завершиться.", true],
	"identity": ["Ключ входа не открылся", "Файл не найден, повреждён, другого вида или фраза к нему не подошла. Проверьте путь к ключу в записи сервера.", true],
	"unsupported_key": ["Такой ключ входа не поддерживается", "Подойдут Ed25519, ECDSA и RSA в форматах OpenSSH, PEM и PuTTY. Другой ключ можно указать в записи сервера.", false],
	"unsupported_login": ["Серверу нужен другой способ входа", "Он просит одноразовый код или не принимает выбранный в записи способ. Проверьте, вход по ключу или по паролю там разрешён.", false],
	"profile": ["Запись сервера неполная", "Откройте её и проверьте адрес, пользователя и способ входа.", false],
	"secret_wrong": ["Пароль или фраза не подошли", "Нажмите Enter, чтобы ввести заново. После нескольких ошибок сервер может на время закрыть вход.", true],
	"channel": ["Сервер отказал в сеансе", "Вход есть, но сервер не дал открыть сеанс. Возможно, их уже слишком много.", true],
	"unknown_host_key": ["Ключ сервера ещё не сохранён", "Сверьте отпечаток с владельцем сервера и сохраните его в профиле. До этого вход не выполняется.", false],
	"changed_host_key": ["Ключ сервера изменился", "Вход остановлен. Так бывает после переустановки или при подмене сервера. Узнайте новый отпечаток у владельца, прежде чем менять сохранённый.", false],
	"authentication_failed": ["Сервер не принял ключ или пароль", "Проверьте пользователя и способ входа в записи сервера.", true],
	"forward_failed": ["До следующего сервера не дойти", "Промежуточный сервер вас впустил, но сам не смог соединиться со следующим. Проверьте, что тот включён, а его адрес и порт верны с точки зрения промежуточного сервера.", true],
	"route_loop": ["Сервер встречается в пути дважды", "Уберите повтор на главном терминале или в маршруте записи.", false],
	"route_long": ["Путь слишком длинный", "Промежуточных серверов может быть не больше четырёх, вместе с собственным маршрутом первого из них.", false],
	"route_key": ["Этим путём ключ не достать", "Ключ сервера лежит на его собственном промежуточном сервере. Войдите маршрутом из записи.", false],
	"forward_denied": ["Промежуточный сервер не пропускает дальше", "До него вы дошли, но пересылка на конечный сервер там запрещена.", true],
	"destination_login": ["На конечный сервер войти не удалось", "Промежуточный сервер пройден. Ошибка на последнем участке.", true],
	"agent_unavailable": ["Агент RootRunner не отвечает", "Вход на сервер есть, но агент установлен и молчит, поэтому мир не открыт. Пакет можно поставить заново, данные мира сохранятся.", true],
	"access_denied": ["Нет доступа к миру этого сервера", "Вход на сервер есть, но эту учётную запись ещё не пригласили. Попросите того, кто управляет сервером: в меню M он откроет «Кто здесь» и выдаст доступ. Если у вас самих есть sudo, доступ можно открыть отсюда.", true],
	"version_mismatch": ["Версии клиента и агента не совпадают", "Пока они разные, мир не открывается. Более старый агент можно обновить прямо отсюда.", true],
}

## Причины, при которых соединение остаётся открытым: пакет на сервере можно обновить, починить или поставить заново под своей записью.
const REPAIR := ["agent_unavailable", "version_mismatch", "access_denied"]

## Учебные исходы: запись → исходы попыток по порядку, последний повторяется.
const DEMO := {"profile-build": [BASIC], "profile-archive": ["timeout", SHARED]}
const PACE := {CONNECTING: 1.1, CHECKING: 0.55, LOADING: 0.65}
const PATIENCE := 2.6

## Запись текущей попытки. Пусто — ничего не происходит.
var target := ""
var phase := ""
var reason := ""
## Промежуточные записи текущей попытки по порядку. Пусто — маршрут самой записи.
var hops: Array[String] = []
## Каким путём открыто соединение: запись → промежуточные записи.
var ways := {}
## Сколько узлов подряд приняло вход в этой попытке, вместе с целью.
var passed := 0
## Узел, о котором говорит отказ: 0 — цель, дальше промежуточные по порядку. Незнакомый ключ находят раньше входа, поэтому это не всегда следующий за ответившими.
var stop := 0
## Секунд с начала попытки.
var elapsed := 0.0
## Открытые соединения: запись → BASIC или SHARED.
var sessions := {}
## Номер попытки. Ответ прежней попытки не меняет новую.
var serial := 0
## Исход вместо учебного по умолчанию, для показа и проверок.
var forced := ""
## Источник настоящих событий.
var core: RefCounted:
	set(value):
		core = value
		core.link_event.connect(_on_event)
		core.node_passed.connect(_on_node)
		core.lost.connect(_on_lost)

## Узел → пароль или фраза для текущей попытки. После неё здесь ничего не остаётся.
var _secrets := {}

## Серверы, где пакет поставлен или удалён, а новый вход ещё впереди: идёт другая попытка.
var _renewals: Array[String] = []

var _tries := {}
var _left := 0.0


func pending() -> bool:
	return phase in [CONNECTING, CHECKING, LOADING, ASKING]


func live() -> bool:
	return core != null and core.live


func refused() -> bool:
	return phase in [BLOCKED, INTERRUPTED]


func can_retry() -> bool:
	return refused() and REASONS[reason][2]


## Просьба подключиться. Повтор той же цели до исхода ничего не меняет, другая цель отменяет прежнюю.
## by — промежуточные записи. Без них работает собственный маршрут записи.
func request(id: String, by: Array[String] = []) -> void:
	if id.is_empty() or (pending() and target == id and hops == by):
		return
	if target != id or hops != by:
		_release()
	hops = by.duplicate()
	_secrets = {}
	_begin(id)


## Прекращает попытку или закрывает соединение, которое ждало починки агента.
func _release() -> void:
	if not live():
		return
	if pending():
		core.api.cancel(target)
	elif repairable():
		core.api.disconnect_from(target)


func repairable() -> bool:
	return live() and refused() and reason in REPAIR


## Пакет поставлен или удалён. Нужен новый вход: sshd показывает агента только новым соединениям. Пароль второй раз не спрашивается.
func installed(id: String) -> void:
	if not live():
		if sessions.has(id):
			sessions[id] = SHARED
			changed.emit()
		return
	if pending():
		if target != id and not id in _renewals:
			_renewals.append(id)
		return
	if target != id:
		_release()
		hops.assign(ways.get(id, []))
	sessions.erase(id)
	_secrets = {}
	passed = 0
	serial += 1
	target = id
	reason = ""
	elapsed = 0.0
	_enter(CONNECTING)
	core.api.renew(id, serial)


func _begin(id: String) -> void:
	serial += 1
	target = id
	reason = ""
	elapsed = 0.0
	passed = 0
	stop = 0
	if sessions.has(id):
		_done(id)
		return
	_enter(CONNECTING)
	if live():
		core.api.connect_to(id, serial, _secrets, PackedStringArray(hops))


func retry() -> void:
	if can_retry():
		again()


## Повтор той же цели после того, как пользователь убрал причину отказа: сверил ключ сервера или поправил запись.
func again() -> void:
	if target:
		phase = ""
		request(target, hops)


## Ключ сервера подтверждён: вход продолжается с тем, что уже ввели.
func resume() -> void:
	if refused() and target:
		_begin(target)


## Узнать ключ сервера. Уже введённый пароль нужен, если этот сервер стоит за другим.
func ask_host_key() -> void:
	core.api.ask_host_key(target, _secrets, PackedStringArray(hops))


## Ключ не получен. Если для него нужен пароль промежуточного сервера, спрашиваем его, и вход идёт сначала.
func key_failed(data: Dictionary) -> bool:
	if data.id != target or not refused():
		return false
	if data.error == "secret_required":
		reason = ""
		phase = ASKING
		changed.emit()
		secret_needed.emit({"id": data.id, "hop": data.hop, "node": data.node, "what": data.what, "wrong": false})
		return true
	if _secrets and data.error in ["authentication_failed", "identity"]:
		_secrets = {}
		reason = "secret_wrong"
		stop = data.hop
		passed = -1
		changed.emit()
		return true
	# До сервера не дошли вовсе: дело не в ключе, и сверять пока нечего.
	if reason == "unknown_host_key" and REASONS.has(data.error):
		_secrets = {}
		reason = data.error
		stop = data.hop
		# За ключом дошли до этого узла, значит, все перед ним впустили.
		passed = -1
		phase = INTERRUPTED if reason in ["timeout", "link_lost", "forward_failed"] else BLOCKED
		changed.emit()
		return true
	return false


## Пароль или фраза, которых ждёт вход.
func answer(hop: int, value: String) -> void:
	if phase == ASKING:
		_secrets[hop] = value
		phase = ""
		_begin(target)


## Отмена ожидания или закрытие сообщения об отказе. Открытые соединения не затрагивает.
func cancel() -> void:
	_release()
	_secrets = {}
	serial += 1
	target = ""
	phase = ""
	reason = ""
	changed.emit()


## Явное завершение. Без него соединение живёт и после ухода домой.
func close(id: String) -> void:
	if live():
		core.api.disconnect_from(id)
	if sessions.erase(id):
		changed.emit()


func _on_node(data: Dictionary) -> void:
	if data.serial == serial and data.id == target and pending():
		passed = data.passed
		stepped.emit()


func _on_event(data: Dictionary) -> void:
	if data.serial != serial or data.id != target or not pending():
		return
	if data.event == "secret_required":
		phase = ASKING
		changed.emit()
		secret_needed.emit({"id": data.id, "hop": data.hop, "node": data.node, "what": data.what, "wrong": false})
		return
	var known := _secrets.size() > 0
	stop = data.get("hop", 0)
	# С ключом сервера ещё разбираются: за промежуточным сервером с паролем его без пароля не узнать, и вход потом продолжится.
	if not data.event in [CHECKING, LOADING, "unknown_host_key", "changed_host_key"]:
		_secrets = {}
	report(serial, data.event)
	if known and data.event in ["authentication_failed", "identity"]:
		reason = "secret_wrong"
		changed.emit()


func _on_lost(id: String) -> void:
	if not sessions.erase(id):
		return
	if not pending():
		target = id
		hops.assign(ways.get(id, []))
		stop = 0
		reason = "broken"
		phase = INTERRUPTED
	changed.emit()
	broken.emit(id)


## Событие источника. В учебной версии его шлёт tick, с ядром — мост. number — номер попытки, к которой оно относится.
func report(number: int, event: String) -> bool:
	if number != serial or not pending():
		return false
	if event in [CHECKING, LOADING]:
		_enter(event)
	elif event in [BASIC, SHARED]:
		sessions[target] = event
		ways[target] = hops.duplicate()
		_done(target)
	else:
		reason = event if REASONS.has(event) else "link_lost"
		phase = INTERRUPTED if reason in ["timeout", "link_lost", "forward_failed"] else BLOCKED
		changed.emit()
	return true


func tick(dt: float) -> void:
	if _renewals and not pending():
		installed(_renewals.pop_front())
	if not pending() or phase == ASKING:
		return
	elapsed += dt
	if live():
		return
	_left -= dt
	if _left > 0.0:
		return
	var goal := _goal()
	match phase:
		CONNECTING:
			report(serial, CHECKING if goal in [BASIC, SHARED, "agent_unavailable", "access_denied", "version_mismatch"] else _finish(goal))
		CHECKING:
			report(serial, LOADING if goal == SHARED else _finish(goal))
		LOADING:
			report(serial, _finish(goal))


func _goal() -> String:
	if forced:
		return forced
	var plan: Array = DEMO.get(target, [SHARED])
	return plan[mini(_tries.get(target, 0), plan.size() - 1)]


func _finish(goal: String) -> String:
	_tries[target] = _tries.get(target, 0) + 1
	return goal


func _enter(next: String) -> void:
	phase = next
	_left = PATIENCE if next == CONNECTING and _goal() == "timeout" else PACE[next]
	changed.emit()


func _done(id: String) -> void:
	phase = ""
	target = ""
	changed.emit()
	ready.emit(id)


## Доля пройденных шагов, для рисунка на портале.
func progress() -> float:
	for k in STEPS.size():
		if STEPS[k][0] == phase:
			if live():
				return (k + 1.0 - exp(-elapsed * 0.7)) / STEPS.size()
			return (k + clampf(1.0 - _left / PACE[phase], 0.0, 0.92)) / STEPS.size()
	return 0.0
