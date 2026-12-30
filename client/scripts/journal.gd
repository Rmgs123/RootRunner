extends RefCounted
## Журнал одного источника вблизи: последние строки, новые по мере появления и более старые по просьбе.
## Отдаёт пачки в порядке показа, сами строки не хранит и на сервере ничего не меняет. Окно подключается к сигналам.

## {lines: [{at, stream, from, text, cut}], skipped, replaced, older}. Отметка относится к месту перед строками пачки.
signal arrived(batch: Dictionary)
## {status, partial, fresh, more, full, loading}. more — на сервере есть строки старше, full — память окна заполнена.
signal turned(state: Dictionary)
## Связь прервалась и вернулась: журнал читается с начала, прежние строки окну нужно забыть.
signal restarted

## Учебный журнал: столько строк «на сервере» и столько за один ответ.
const TRIAL := 900
const PAGE := 200

var _feeds: RefCounted
var _key := ""
## Номера строк, которые уже отданы: low включительно, high нет.
var _low := 0
var _high := 0
var _lost := false
var _state := {}


## Ложь — на экранах этой комнаты такого журнала нет или нет связи. Подключиться к сигналам нужно до вызова.
func open(feeds: RefCounted, source: Dictionary) -> bool:
	close()
	_feeds = feeds
	_key = feeds.key_of(source)
	if feeds.live():
		if not feeds.core.api.open_journal(feeds.record.id, _key):
			_key = ""
			return false
		feeds.core.journal_changed.connect(_on_news)
		feeds.core.world_changed.connect(_on_world)
		feeds.core.lost.connect(_on_lost)
	_turn({"status": "waiting"})
	if not feeds.live():
		_give.call_deferred(_key, false)
	return true


func close() -> void:
	if _key and _feeds.live():
		for pair: Array in [[_feeds.core.journal_changed, _on_news], [_feeds.core.world_changed, _on_world], [_feeds.core.lost, _on_lost]]:
			if pair[0].is_connected(pair[1]):
				pair[0].disconnect(pair[1])
		_feeds.core.api.close_journal(_feeds.record.id)
	_key = ""
	_low = 0
	_high = 0
	_lost = false
	_state = {}


func reading() -> bool:
	return _key != ""


## Человек дошёл до верха. Повторная просьба, пока сервер отвечает, ничего не добавляет.
func older() -> void:
	if not _key or _lost or not _state.get("more") or _state.get("loading"):
		return
	_turn(_state.merged({"loading": true}, true))
	if _feeds.live():
		_feeds.core.api.older_journal(_feeds.record.id)
	else:
		_give.call_deferred(_key, true)


func _on_news(id: String) -> void:
	if id != _feeds.record.id or not _key or _lost:
		return
	var data: Dictionary = _feeds.core.api.journal(id, _low, _high)
	if data.is_empty():
		return
	_low = data.low
	_high = data.high
	_send(data.older, true)
	_send(data.newer, false)
	_turn({"status": data.status if data.status else "waiting", "fresh": data.status == "ok", "more": data.more, "full": data.full, "loading": data.loading})


func _on_lost(id: String) -> void:
	if id == _feeds.record.id and _key and not _lost:
		_lost = true
		_turn({"status": "lost", "fresh": false})


func _on_world(id: String) -> void:
	if id != _feeds.record.id or not _key:
		return
	if _feeds.status() != "fresh":
		_on_lost(id)
	elif _lost and _feeds.core.api.open_journal(id, _key):
		_lost = false
		_low = 0
		_high = 0
		restarted.emit()
		_turn({"status": "waiting"})


## Отметки стоят между строками, поэтому делят ответ на пачки.
func _send(lines: Array, before: bool) -> void:
	var batches: Array[Dictionary] = []
	var batch := {"lines": [], "skipped": false, "replaced": false, "older": before}
	for line: Dictionary in lines:
		if line.has("mark"):
			if batch.lines:
				batches.append(batch)
				batch = {"lines": [], "skipped": false, "replaced": false, "older": before}
			batch[line.mark] = true
		else:
			batch.lines.append(line)
	if batch.lines or batch.skipped or batch.replaced:
		batches.append(batch)
	# Старые пачки ставятся сверху, поэтому последняя идёт первой.
	if before:
		batches.reverse()
	for one in batches:
		arrived.emit(one)


func _turn(state: Dictionary) -> void:
	_state = {"status": "ok", "partial": false, "fresh": true, "more": false, "full": false, "loading": false}.merged(state, true)
	turned.emit(_state)


func _give(key: String, before: bool) -> void:
	if key != _key:
		return
	var to := _low if before else TRIAL
	var from := maxi(to - PAGE, 0)
	var now := int(Time.get_unix_time_from_system())
	_low = from
	_high = TRIAL
	_send(range(from, to).map(func(n: int) -> Dictionary:
		return {"at": now - (TRIAL - n) * 7, "stream": "4" if n % 50 == 0 else "6", "from": null, "cut": false,
			"text": "повтор запроса через 2 с" if n % 50 == 0 else "GET /api/orders/%d 200" % n}), before)
	_turn({"more": from > 0})
