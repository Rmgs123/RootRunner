extends RefCounted
## Что пользователь поставил дома: какой сервер показывает экран и куда ведёт свой портал. Хранит только ID записей.
## Само по себе это никуда не подключает: соединение начинает человек у экрана или портала.

signal changed

const PORTAL := "portal"
const SCREEN := "screen"

## Файл рядом со списком серверов. Пусто — раскладка живёт до закрытия программы.
var _path := ""
var _file := ConfigFile.new()


func open(path: String) -> void:
	_path = path
	if path:
		_file.load(path)


## Запись на этом месте или пусто.
func at(kind: String, slot: String) -> String:
	return str(_file.get_value(kind, slot, ""))


## Пустой id освобождает место.
func put(kind: String, slot: String, id: String) -> void:
	_file.set_value(kind, slot, id if id else null)
	_save()


## Запись удалили из списка: её места освобождаются.
func forget(id: String) -> void:
	for kind in _file.get_sections():
		for slot in _file.get_section_keys(kind):
			if at(kind, slot) == id:
				_file.set_value(kind, slot, null)
	_save()


func _save() -> void:
	if _path:
		_file.save(_path)
	changed.emit()
