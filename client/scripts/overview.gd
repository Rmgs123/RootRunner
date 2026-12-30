extends RefCounted
## Сведения о машине для холла сервера: нагрузка и проекты. Только чтение.
## В учебном режиме данные берутся из вымышленных примеров в data/.

const Hub := preload("res://scripts/hub.gd")
const PROJECTS := "res://data/demo_projects.json"
const MACHINE := "res://data/demo_machine.json"
const PROJECTS_SCHEMA := "rootrunner.deploy-demo.v1"
const MACHINE_SCHEMA := "rootrunner.machine-demo.v0"

const STAGES := {"queued": "ждёт очереди", "applying": "устанавливается", "checking": "проверяется", "healthy": "прошла проверку", "failed": "не прошла проверку"}
## Показатель → подпись и единица.
const GAUGES := {"cpu": ["Процессор", "ядер"], "memory": ["Память", "ГиБ"], "disk": ["Диск", "ГиБ"]}

## Ключи: name, floor, room, object, active, release, stage. object — ID стойки. release пуст, если попыток не было.
var projects: Array[Dictionary] = []
## Почему проекты не показаны. Пусто, если всё в порядке.
var problem := ""
## Показатель → {used, total}. Нет ключа — нет данных.
var gauges := {}
## −1 — неизвестно.
var uptime_days := -1
## Имя машины и система, только у настоящего сервера.
var system := ""


func open() -> void:
	read_projects(FileAccess.get_file_as_string(PROJECTS))
	read_machine(FileAccess.get_file_as_string(MACHINE))


## Сведения агента: байты превращаются в гибибайты, проекты уже в нужном виде.
func read_live(machine: Dictionary, items: Array) -> void:
	gauges = {}
	const GIB := 1073741824.0
	for item: Array in [["cpu", "cpu_used", "cores", 1.0], ["memory", "memory_used", "memory_total", GIB], ["disk", "disk_used", "disk_total", GIB]]:
		var used := _number(machine.get(item[1]), -1.0)
		var total := _number(machine.get(item[2]), -1.0)
		if used >= 0.0 and total > 0.0:
			gauges[item[0]] = {"used": used / item[3], "total": total / item[3]}
	var seconds := _number(machine.get("uptime"), -1.0)
	uptime_days = int(seconds / 86400.0) if seconds >= 0.0 else -1
	system = " · ".join([Hub.clean(machine, "hostname"), Hub.clean(machine, "os")].filter(func(part: String) -> bool: return part != ""))
	projects = []
	for item: Dictionary in items:
		var stage := Hub.clean(item, "stage")
		projects.append({"name": Hub.clean(item, "name"), "floor": int(_number(item.get("floor"), 1.0)), "room": Hub.clean(item, "room"), "object": "", "active": Hub.clean(item, "active"), "release": Hub.clean(item, "release"),
			"stage": stage if STAGES.has(stage) else "unknown", "path": Hub.clean(item, "path"), "bare": item.get("bare") == true, "when": _clock(item.get("changed_at"))})
	problem = ""


## Когда был последний отчёт: сегодня — время, раньше — ещё и день.
static func _clock(seconds: Variant) -> String:
	if not (seconds is int or seconds is float) or seconds <= 0:
		return ""
	var bias: int = Time.get_time_zone_from_system().bias * 60
	var text := Time.get_datetime_string_from_unix_time(int(seconds) + bias, true)
	var today := Time.get_date_string_from_unix_time(int(Time.get_unix_time_from_system()) + bias)
	return text.substr(11, 5) if text.begins_with(today) else "%s.%s %s" % [text.substr(8, 2), text.substr(5, 2), text.substr(11, 5)]


func read_projects(text: String) -> bool:
	projects = []
	var data := _demo(text, PROJECTS_SCHEMA)
	if not data.get("projects") is Array:
		problem = "неизвестный формат"
		return false
	var found: Array[Dictionary] = []
	var names := {}
	for item: Variant in data.projects:
		var name := Hub.clean(item, "project") if item is Dictionary else ""
		if name.is_empty() or names.has(name) or Hub.clean(item, "room").is_empty():
			problem = "неполная запись"
			return false
		names[name] = true
		var last: Dictionary = item.last if item.get("last") is Dictionary else {}
		var stage := Hub.clean(last, "stage")
		found.append({"name": name, "floor": int(_number(item.get("floor"), 0.0)), "room": Hub.clean(item, "room"), "object": Hub.clean(item, "object"), "active": Hub.clean(item, "active"),
			"release": Hub.clean(last, "release"), "stage": stage if STAGES.has(stage) else "unknown", "bare": item.get("bare") == true})
	projects = found
	problem = ""
	return true


## Показатель без чисел или с невозможными числами остаётся неизвестным, остальные видны.
func read_machine(text: String) -> void:
	gauges = {}
	var data := _demo(text, MACHINE_SCHEMA)
	for key: String in GAUGES:
		var pair: Variant = data.get(key)
		if pair is Dictionary:
			var used := _number(pair.get("used"), -1.0)
			var total := _number(pair.get("total"), -1.0)
			if used >= 0.0 and total > 0.0:
				gauges[key] = {"used": used, "total": total}
	uptime_days = int(_number(data.get("uptime_days"), -1.0))


static func _demo(text: String, schema: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(text) != OK or not json.data is Dictionary:
		return {}
	var demo: Variant = json.data.get("demo")
	return json.data if Hub.clean(json.data, "schema") == schema and demo is bool and demo else {}


static func _number(value: Variant, fallback: float) -> float:
	return float(value) if (value is float or value is int) and is_finite(value) else fallback


## Чем кончилась последняя попытка выпуска. Работающая версия от неё не зависит.
static func attempt(project: Dictionary) -> String:
	if project.release.is_empty():
		return "Новых версий ещё не ставили"
	return "%s %s" % [project.release, STAGES.get(project.stage, "— итог неизвестен")]


func find(name: String) -> Dictionary:
	for item in projects:
		if item.name == name:
			return item
	return {}


static func pair_text(pair: Dictionary, key: String) -> String:
	return "%s из %s %s" % [_short(pair.used), _short(pair.total), GAUGES[key][1]] if pair else "нет данных"


static func _short(value: float) -> String:
	return ("%.1f" % value).replace(".", ",") if value < 100.0 and absf(value - roundf(value)) > 0.04 else "%d" % roundi(value)


func failed() -> int:
	return projects.filter(func(p: Dictionary) -> bool: return p.stage == "failed").size()
