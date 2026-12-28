extends RefCounted
## Сохранённые серверы для показа. Только чтение и выбор: соединений, опросов и команд здесь нет.
## Настоящие записи хранит библиотека, см. core.gd. В учебном режиме их заменяет data/demo_profiles.json.

## Изменился набор записей или их порядок в списке.
signal changed
## Выбрана другая запись.
signal chosen

const SCHEMA := "rootrunner.hub-demo.v1"
const DEMO := "res://data/demo_profiles.json"
const STATES := ["fresh", "stale", "unknown"]
## Сколько секунд вход считается недавним.
const RECENT := 3600

## Записи в том порядке, в каком они сохранены. По нему расставлены порталы.
var profiles: Array[Dictionary] = []
## Почему список не прочитан. Пусто, если всё в порядке.
var problem := ""
## Устойчивый ID выбранной записи. Место в списке и название на выбор не влияют.
var selected := ""
var by_name := false
## Источник настоящих записей. Назначается до open().
var core: RefCounted

var _as_of := 0


## Записи настоящие, а не из учебного примера.
func live() -> bool:
	return core != null and core.live


func open(path := DEMO) -> bool:
	if live():
		if not core.profiles_changed.is_connected(_take):
			core.profiles_changed.connect(_take)
		_take()
		return problem.is_empty()
	if not FileAccess.file_exists(path):
		return _fail("файл не найден")
	return read(FileAccess.get_file_as_string(path))


func read(text: String) -> bool:
	var json := JSON.new()
	if json.parse(text) != OK:
		return _fail("файл повреждён")
	if not json.data is Dictionary:
		return _fail("неизвестный формат")
	var data: Dictionary = json.data
	var demo: Variant = data.get("demo")
	if clean(data, "schema") != SCHEMA or not demo is bool or not demo:
		return _fail("неизвестный формат")
	_as_of = _moment(clean(data, "as_of"))
	if _as_of == 0 or not data.get("profiles") is Array:
		return _fail("неполные данные")
	var found: Array[Dictionary] = []
	var ids := {}
	for item: Variant in data.profiles:
		if not item is Dictionary:
			return _fail("неполная запись")
		var id := clean(item, "id")
		if id.is_empty() or clean(item, "address").is_empty():
			return _fail("неполная запись")
		if ids.has(id):
			return _fail("две записи с одним ID")
		ids[id] = true
		var state := clean(item, "state")
		var checked := _moment(clean(item, "checked_at"))
		# Без времени проверки говорить о свежести нечего.
		if not state in STATES or checked == 0:
			state = "unknown"
		found.append({"id": id, "name": clean(item, "name"), "address": clean(item, "address"),
			"route": clean(item, "route"), "state": state, "checked": checked})
	profiles = found
	problem = ""
	if find(selected).is_empty():
		selected = profiles[0].id if profiles else ""
	changed.emit()
	return true


## Записи библиотеки. Свежесть говорит о последнем удачном входе.
func _take() -> void:
	var found: Array[Dictionary] = []
	for item: Dictionary in core.api.profiles():
		var ago := int(Time.get_unix_time_from_system()) - int(item.checked_at)
		found.append({"id": item.id, "name": clean(item, "name") if clean(item, "name") else clean(item, "host"), "address": clean(item, "address"), "route": clean(item, "route"),
			"state": "unknown" if item.checked_at == 0 else ("fresh" if ago < RECENT else "stale"), "checked": int(item.checked_at)})
	profiles = found
	problem = core.problem
	if find(selected).is_empty():
		selected = profiles[0].id if profiles else ""
	changed.emit()


func _fail(reason: String) -> bool:
	profiles = []
	problem = reason
	changed.emit()
	return false


## Имена и адреса приходят извне: управляющие и невидимые знаки не должны менять вид подписи.
static func clean(data: Dictionary, key: String) -> String:
	var value: Variant = data.get(key)
	if not value is String:
		return ""
	var out := ""
	for k in value.length():
		var code: int = value.unicode_at(k)
		if code < 32 or (code >= 0x7f and code < 0xa0) or (code >= 0x200b and code <= 0x200f) or (code >= 0x2028 and code <= 0x202e) or (code >= 0x2060 and code <= 0x206f) or code == 0xfeff:
			continue
		out += value[k]
	return out.strip_edges()


## Время UTC вида 2026-03-16T10:00:00Z, 0 — нет или непонятно.
static func _moment(text: String) -> int:
	var form := RegEx.create_from_string("^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$")
	return int(Time.get_unix_time_from_datetime_string(text.trim_suffix("Z"))) if form.search(text) else 0


func find(id: String) -> Dictionary:
	for profile in profiles:
		if profile.id == id:
			return profile
	return {}


## Порядок строк в списке. Порталы остаются на своих местах.
func listed() -> Array[Dictionary]:
	var rows := profiles.duplicate()
	if by_name:
		rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.name.naturalnocasecmp_to(b.name) < 0)
	return rows


func sort(value: bool) -> void:
	by_name = value
	changed.emit()


func select(id: String) -> void:
	if id != selected and not find(id).is_empty():
		selected = id
		chosen.emit()


func step(by: int) -> void:
	var rows := listed()
	for k in rows.size():
		if rows[k].id == selected:
			select(rows[clampi(k + by, 0, rows.size() - 1)].id)
			return


## Насколько свежи сведения. О доступности сервера прямо сейчас они не говорят.
func freshness(profile: Dictionary) -> String:
	if profile.state == "unknown":
		return "ещё не заходили" if live() else "ещё не проверяли"
	if live():
		return "заходили %s назад" % _ago(maxi(int(Time.get_unix_time_from_system()) - int(profile.checked), 0))
	var ago := _ago(maxi(_as_of - int(profile.checked), 0))
	return ("проверено %s назад" if profile.state == "fresh" else "данные устарели, проверка %s назад") % ago


static func _ago(seconds: int) -> String:
	if seconds < 60:
		return "%d с" % seconds
	if seconds < 3600:
		return "%d мин" % (seconds / 60)
	if seconds < 86400:
		return ("%d ч %d мин" % [seconds / 3600, seconds % 3600 / 60]) if seconds % 3600 >= 60 else "%d ч" % (seconds / 3600)
	return "%d дн" % (seconds / 86400)
