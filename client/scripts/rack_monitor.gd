extends RefCounted
## Один наблюдатель на SSH-сеанс. Виды читают последний снимок, сами к серверу не обращаются.
signal changed

const STATES := {
	"failed": "Сбой", "restarting": "Перезапуск", "changing": "Переход",
	"running": "Работает", "completed": "Завершено", "stopped": "Остановлено", "unknown": "Нет данных",
}
const LIMIT := 9
const HISTORY := 12

var services := _empty("A")
var docker := _empty("B")


static func _empty(prefix: String) -> Dictionary:
	return {"prefix": prefix, "status": "waiting", "rows": {}, "order": [], "slots": {},
		"time": "", "ms": 0, "cut": false}


func source(code: String) -> Dictionary:
	return docker if code.begins_with("B") else services


func take(report: Dictionary, ms := 0) -> void:
	if report.get("ms") != null:
		ms = report.ms
	var stamp := Time.get_time_string_from_system()
	_update(services, report.get("services", {}), ms, stamp)
	_update(docker, report.get("docker", {}), ms, stamp)
	changed.emit()


func stale() -> void:
	for group: Dictionary in [services, docker]:
		group.status = "lost"
	changed.emit()


func _update(group: Dictionary, data: Dictionary, ms: int, stamp: String) -> void:
	var previous: Dictionary = group.rows
	var fresh: bool = group.status == "ok"
	group.status = data.get("status", "unavailable")
	if group.status != "ok":
		return
	group.rows = data.rows
	group.cut = data.cut
	for id: String in group.rows:
		var item: Dictionary = group.rows[id]
		var old: Dictionary = previous.get(id, {})
		var events: Array = old.get("events", [])
		item.events = events
		var text: String = STATES[item.state] + " · " + item.detail
		if old.is_empty() or not fresh or old.state != item.state or old.detail != item.detail:
			events.push_front(stamp + "    " + text)
		elif item.get("restarts") != null and item.restarts != old.get("restarts"):
			events.push_front(stamp + "    Перезапусков · " + str(item.restarts))
		events.resize(mini(events.size(), HISTORY))
		# Накопленное время CPU в наносекундах. Сброс счётчика не равен нулевой нагрузке.
		if fresh and group.ms > 0 and ms > group.ms and item.get("cpu_ns") != null and old.get("cpu_ns") != null and item.cpu_ns >= old.cpu_ns:
			item.cpu_pct = float(item.cpu_ns - old.cpu_ns) / (ms - group.ms) / 10000.0
	group.time = stamp
	group.ms = ms
	group.order = group.rows.keys()
	group.order.sort_custom(func(a: String, b: String) -> bool:
		var x: Dictionary = group.rows[a]
		var y: Dictionary = group.rows[b]
		if x.state != y.state:
			return STATES.keys().find(x.state) < STATES.keys().find(y.state)
		return x.name < y.name if x.name != y.name else a < b)
	# Приоритет у сбоев. Остальные видимые объекты сохраняют номера при пересортировке.
	var top: Array = group.order.slice(0, LIMIT)
	for code: String in group.slots.keys():
		if not top.has(group.slots[code]):
			group.slots.erase(code)
	for id: String in top:
		if group.slots.find_key(id) != null:
			continue
		for n in LIMIT:
			var code := "%s%02d" % [group.prefix, n + 1]
			if not group.slots.has(code):
				group.slots[code] = id
				break


func demo() -> void:
	take({"services": {"status": "ok", "cut": false, "rows": {
		"nginx.service": {"name": "nginx.service", "state": "failed", "detail": "failed · exit-code", "restarts": 3},
		"postgresql.service": {"name": "postgresql.service", "state": "running", "detail": "active · running", "memory": 201326592, "cpu_pct": 4.5, "restarts": 0},
		"backup.service": {"name": "backup.service", "state": "stopped", "detail": "inactive · dead"},
	}}, "docker": {"status": "ok", "cut": false, "rows": {
		"demo-worker": {"name": "worker", "state": "restarting", "detail": "restarting"},
		"demo-api": {"name": "api", "state": "running", "detail": "running · healthy", "cpu_pct": 2.8, "usage": "48MiB"},
	}}})
