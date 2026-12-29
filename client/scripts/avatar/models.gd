extends RefCounted
## Модели других участников. По сети приходит только название, сами файлы у каждого свои.
## Модель читается один раз в фоновом потоке, дальше каждый получает копию с общими сеткой и текстурами.

const Profile := preload("res://scripts/avatar/avatar_profile.gd")
const Roster := preload("res://scripts/avatar/roster.gd")

## Два полных набора видимых фигур на высоком уровне графики.
const LIMIT := 32

var library := ""
## Название → прочитанный образец. null — профиль есть, но не читается.
var _known := {}
var _task := -1
var _word := ""
var _reading: Profile


## Известно ли, как показать эту модель. Если ещё нет, начинает читать: по одной за раз.
func ready(word: String) -> bool:
	if word.is_empty() or _known.has(word):
		return true
	if _task >= 0:
		if not WorkerThreadPool.is_task_completed(_task):
			return false
		_finish()
		return ready(word)
	if library.is_empty():
		library = Roster.folder()
	var file := Roster.find(word, library)
	if file.is_empty():
		# Названия с сервера могут быть каждый раз новыми. Не копим промахи.
		return true
	_word = word
	_reading = Profile.new()
	_task = WorkerThreadPool.add_task(_reading.open.bind(file), false, "Модель участника")
	return false


func _finish() -> void:
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	if _reading.problem:
		push_warning("Модель участника не загружена: %s. Он показан нейтральным." % _reading.problem)
	if _known.size() >= LIMIT:
		var first: String = _known.keys()[0]
		if _known[first]:
			_known[first].scene.free()
		_known.erase(first)
	_known[_word] = null if _reading.problem else _reading
	_reading = null


## Копия для одного человека. null — показать нейтральную фигуру.
func take(word: String) -> Profile:
	var model: Profile = _known.get(word)
	return model.copy() if model else null


## Образцы не стоят в сцене, поэтому освобождаются здесь.
func forget() -> void:
	if _task >= 0:
		_finish()
	for model: Profile in _known.values():
		if model:
			model.scene.free()
	_known.clear()
	library = ""
