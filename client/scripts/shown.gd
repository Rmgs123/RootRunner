extends RefCounted
## Экран другого участника на мониторе этой комнаты. Только картинка: печатать сюда нельзя, оболочка остаётся у владельца.
## Для страницы выглядит как терминал: те же state, rows, title() и ending().

signal changed

const Hub := preload("res://scripts/hub.gd")
const People := preload("res://scripts/people.gd")

var id := ""
## Монитор, на котором показывают. У всех в комнате он один и тот же.
var screen := ""
## Номер участника из списка людей на сервере.
var by := 0
var project := ""
var state := {}
var rows: Array[Array] = []
var owner := "Участник"
## От владельца давно нет вестей: картинка могла устареть.
var quiet := false

var _core: RefCounted
var _server := ""
var _revision := -1
var _wait := 0.0


func setup(core: RefCounted, record: Dictionary, data: Dictionary, name: String) -> void:
	_core = core
	_server = record.id
	id = name
	by = data.by
	screen = data.screen
	_ask()


func hear(data: Dictionary) -> void:
	var next: Dictionary = _core.api.show_rows(_server, by, screen, _revision)
	if next.is_empty():
		return
	state = data
	state.offset = 0
	if next.full:
		rows.clear()
	rows.resize(state.rows)
	for k: int in next.rows:
		rows[k] = next.rows[k]
	_revision = next.revision
	changed.emit()


func title() -> String:
	var own := Hub.clean(state, "title").left(60)
	return "%s показывает%s" % [owner, ": " + own if own else " терминал"]


func accepts() -> bool:
	return false


## Яркая картинка: вести от владельца идут.
func lit() -> bool:
	return not quiet


func ending() -> String:
	return "%s: нет вестей, картинка могла устареть" % owner if quiet else ""


func tick(dt: float) -> void:
	_wait -= dt
	if _wait <= 0.0:
		_ask()


func _ask() -> void:
	_wait = 1.0
	var was := [owner, quiet]
	quiet = true
	var all: Dictionary = _core.api.people(_server)
	for person: Dictionary in all.people:
		if int(person.id) == by:
			owner = People.title(person)
			quiet = person.quiet or all.state != "fresh"
	if was != [owner, quiet]:
		changed.emit()
