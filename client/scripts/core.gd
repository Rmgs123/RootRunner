extends RefCounted
## Единственный вход клиента в библиотеку Rust. Методы и события описаны в bridge/README.md.
## Библиотека загружается вместе с клиентом. Без неё и с ключом --demo работает учебная замена с теми же методами.

## Список серверов изменился.
signal profiles_changed
## Сервер показал ключ: {id, hop, node, algorithm, fingerprint, saved, error}.
signal host_key(data: Dictionary)
## Ход входа: {id, serial, event, …}.
signal link_event(data: Dictionary)
## Ещё один узел пути принял вход: {id, serial, passed, total}.
signal node_passed(data: Dictionary)
## Открытое соединение оборвалось.
signal lost(id: String)
signal terminal_changed(term: String)
signal terminal_ended(term: String, reason: String)
## Ход установки пакета: {id, step, done, error, facts}.
signal install_changed(data: Dictionary)
## Агент сообщил новые сведения о машине или проектах.
signal world_changed(id: String)
signal racks_changed(id: String)
## Прочитан каталог сервера или место в папках.
signal room_changed(id: String)
## Итог правки проекта: {id, name, error}.
signal project_changed(data: Dictionary)
## Итог правки предмета в комнате: {id, item, error}.
signal item_changed(data: Dictionary)
## Рубильник: планы действий или, при done, итог. Поля id, serial, done, data.
signal control_answered(data: Dictionary)
## Новое показание экрана: журнал или нагрузка процесса. key — ключ источника.
signal reading_changed(id: String, key: String)
## Журнал, открытый вблизи: новые строки, более старые или другое состояние.
signal journal_changed(id: String)
signal files_changed(data: Dictionary)
## Кто-то пришёл на сервер, ушёл или сдвинулся.
signal people_changed(id: String)
## Изменилось то, что другие показывают в комнате, где вы стоите.
signal shows_changed(id: String)
## Учётные записи сервера с доступом: {id, uid, error, list}.
signal accounts_changed(data: Dictionary)

const NATIVE := "RootRunnerCore"
## Библиотека и её описание появляются вместе, их кладёт bridge/build.py.
const LIBRARY := "res://bin/rootrunner.gdextension"
const Demo := preload("res://scripts/core_demo.gd")

## Объект библиотеки или его учебная замена.
var native: RefCounted
var duplicate_instance := false
var api: RefCounted
## Настоящие соединения. Ложь — всё вымышлено.
var live := false
## Почему библиотека не работает. Пусто, если всё в порядке.
var problem := ""


func open(demo := false, dir := "user://", desktop := false) -> void:
	if (not demo or desktop) and not ClassDB.class_exists(NATIVE) and FileAccess.file_exists(LIBRARY):
		GDExtensionManager.load_extension(LIBRARY)
	live = not demo and ClassDB.class_exists(NATIVE)
	if (live or desktop) and ClassDB.class_exists(NATIVE):
		native = ClassDB.instantiate(NATIVE)
		if desktop:
			var first: int = native.first_instance(ProjectSettings.globalize_path(dir), demo)
			if first == 0:
				duplicate_instance = true
				return
			if first < 0:
				problem = "не удалось занять каталог данных. Проверьте права на него"
				live = false
	api = native if live else Demo.new()
	if not demo and not live and not problem:
		problem = "библиотека RootRunner не собрана или не загрузилась"
	var reason: String = api.open(ProjectSettings.globalize_path(dir))
	if reason:
		problem = reason


## Раздаёт события. Вызывается раз в кадр.
func detach_scene() -> void:
	for sig: Dictionary in get_signal_list():
		for conn: Dictionary in get_signal_connection_list(sig.name):
			disconnect(sig.name, conn.callable)


func tick() -> void:
	for event: Dictionary in api.poll():
		match event.kind:
			"profiles":
				profiles_changed.emit()
			"host_key":
				host_key.emit(event)
			"link":
				link_event.emit(event)
			"node":
				node_passed.emit(event)
			"lost":
				lost.emit(event.id)
			"terminal":
				terminal_changed.emit(event.term)
			"terminal_end":
				terminal_ended.emit(event.term, event.reason)
			"install":
				install_changed.emit(event)
			"world":
				world_changed.emit(event.id)
			"racks":
				racks_changed.emit(event.id)
			"room":
				room_changed.emit(event.id)
			"project":
				project_changed.emit(event)
			"item":
				item_changed.emit(event)
			"reading":
				reading_changed.emit(event.id, event.key)
			"journal":
				journal_changed.emit(event.id)
			"control":
				control_answered.emit(event)
			"files":
				files_changed.emit(event)
			"people":
				people_changed.emit(event.id)
			"shows":
				shows_changed.emit(event.id)
			"accounts":
				accounts_changed.emit(event)
