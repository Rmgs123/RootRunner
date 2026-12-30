extends "res://scripts/sheet.gd"
## Проект на сервере: имя, комната, этаж и папка. Хранит их агент, поэтому список один для всех участников.
## Саму выкладку RootRunner не запускает: этапы сообщает скрипт на сервере.

const Sheet := preload("res://scripts/sheet.gd")
const ERRORS := {
	"denied": "Менять проекты может только редактор этого сервера.",
	"invalid": "Сервер не принял эти данные. Проверьте имя и путь.",
	"full": "На сервере уже наибольшее число проектов, 64.",
	"missing": "Такого проекта на сервере уже нет.",
	"busy": "Сейчас идёт работа с пакетом RootRunner. Повторите, когда она закончится.",
	"link_lost": "Связи с сервером нет, проект не сохранён.",
	"access_denied": "Доступ к миру этого сервера закрыт.",
}
const REPORT := "/opt/rootrunner/rootrunner-agent deploy %s ВЕРСИЯ ЭТАП"

var core: RefCounted

var _title: Label
var _where: Label
var _fields := {}
var _note: Label
var _problem: Label
var _yes: Button
var _drop: Button
var _server := ""
var _known := false
## Комната пустая, её обставляют сами. Готовая обстановка осталась у проектов, созданных раньше.
var _bare := true
var _style: Button
## Ждём ответа сервера об этом проекте.
var _waits := ""
var _sure := false


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 700)
	_title = _text("", 26, INK)
	column.add_child(_title)
	_where = line(column, 18, GO)
	for item: Array in [["name", "Имя", "shop-api"], ["room", "Комната", "101"], ["floor", "Этаж", "1"], ["path", "Папка на сервере", "/srv/shop-api"]]:
		var strip := row(column, 12)
		var label := _text(item[1], 17, SOFT)
		label.custom_minimum_size.x = 170
		strip.add_child(label)
		var one := edit(strip, item[2])
		one.text_changed.connect(func(_text: String) -> void: _touched())
		one.text_submitted.connect(func(_text: String) -> void: _save())
		_fields[item[0]] = one
	var strip := row(column, 12)
	var label := _text("Обстановка", 17, SOFT)
	label.custom_minimum_size.x = 170
	strip.add_child(label)
	_style = button(strip, "", func() -> void:
		_bare = not _bare
		_touched())
	_fields.name.max_length = 64
	_fields.floor.max_length = 4
	_note = line(column, 15, SOFT)
	_problem = line(column, 17, STOP)
	var last := row(column)
	_yes = primary(button(last, "Сохранить", _save))
	_drop = button(last, "", _remove)
	button(last, "Закрыть", _back)
	core.project_changed.connect(_on_answer)


## record — сервер, item — проект или пусто для нового.
func show_project(record: Dictionary, item := {}) -> void:
	_server = record.get("id", "")
	_known = not item.is_empty()
	_waits = ""
	_title.text = "Проект %s" % item.name if _known else "Новый проект"
	_where.text = "%s · %s" % [plain(record.get("name", "")), plain(record.get("address", ""))]
	for key: String in _fields:
		_fields[key].text = str(item.get(key, ""))
	_bare = item.get("bare", not _known)
	if not _known:
		_fields.floor.text = "1"
	_fields.name.editable = not _known
	_drop.visible = _known
	_touched()
	open(true)
	(_fields.room if _known else _fields.name).grab_focus()


func _touched() -> void:
	_sure = false
	_problem.visible = false
	_yes.disabled = _waits != ""
	_drop.disabled = _waits != ""
	_drop.text = "Убрать из RootRunner"
	_style.text = "Пустая комната, расставлю сам" if _bare else "Готовая обстановка"
	var name: String = _fields.name.text.strip_edges()
	_note.text = "Папку и файлы на сервере это не меняет. Этапы выпуска присылает ваш скрипт выкладки:\n" + REPORT % (plain(name) if name else "ИМЯ")


func _fail(words: String, field := "") -> void:
	_problem.text = words
	_problem.visible = true
	if field:
		_fields[field].grab_focus()


func _save() -> void:
	if _waits:
		return
	_touched()
	var data := {}
	for key: String in _fields:
		data[key] = _fields[key].text.strip_edges()
	if RegEx.create_from_string("^[A-Za-z0-9][A-Za-z0-9._/+:@-]{0,63}$").search(data.name) == null:
		_fail("Имя: латинские буквы, цифры и знаки . _ - / + : @, до 64 знаков. Первой идёт буква или цифра.", "name")
	elif data.room.is_empty():
		_fail("Укажите комнату: номер или короткое название.", "room")
	elif not data.floor.is_valid_int() or absi(data.floor.to_int()) > 99:
		_fail("Этаж — целое число от −99 до 99.", "floor")
	elif not data.path.begins_with("/") and not (_bare and data.path.is_empty()):
		_fail("Путь к папке начинается с /. Без папки может быть только пустая комната.", "path")
	else:
		data.floor = data.floor.to_int()
		data.bare = _bare
		_waits = data.name
		_touched()
		core.api.save_project(_server, data)


func _remove() -> void:
	if not _sure:
		_touched()
		_sure = true
		_drop.text = "Точно убрать? Файлы останутся"
		return
	_waits = _fields.name.text
	_touched()
	core.api.remove_project(_server, _waits)


func _on_answer(data: Dictionary) -> void:
	if data.id != _server or data.name != _waits:
		return
	_waits = ""
	_touched()
	if data.error:
		_fail(ERRORS.get(data.error, "Проект не сохранён: %s" % plain(data.error)))
	else:
		open(false)
