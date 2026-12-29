extends "res://scripts/sheet.gd"
## Окно закрывают, а копирование ещё идёт. Без вопроса копия оборвалась бы, а на её месте остался бы временный файл.

## Можно закрывать программу.
signal leave

## Сколько ждать уборки временных файлов. Дольше держать окно нельзя: связи может уже не быть.
const TIDY := 5000

var core: RefCounted

var _title: Label
var _what: Label
var _wait: Button
var _stop: Button
var _waiting := false
## Когда попросили остановить. 0 — не просили.
var _since := 0


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 640)
	_title = line(column, 26, INK)
	_what = line(column, 17, SOFT)
	var last := row(column)
	_wait = button(last, "Дождаться и закрыть", func() -> void:
		_waiting = true
		_write())
	_stop = button(last, "Остановить и закрыть", stop)
	button(last, "Не закрывать", _back)


## Копирование, которое ещё не закончилось: идёт, ждёт решения или убирает за собой.
func unfinished() -> Array:
	return core.api.transfers().filter(func(item: Dictionary) -> bool: return item.active or item.busy or item.stuck > 0) if core.live else []


## Просьба закрыть окно. Повторная просьба, пока лист открыт, значит «закрыть, не дожидаясь».
func ask() -> void:
	if unfinished().is_empty():
		leave.emit()
	elif visible:
		stop()
	else:
		_waiting = false
		_since = 0
		open(true)
		_write()
		(_wait if _wait.visible else _stop).grab_focus()
		if not unfinished().any(func(item: Dictionary) -> bool: return item.active or item.stuck > 0):
			stop()


## Останавливает копирование и убирает за ним временные файлы.
func stop() -> void:
	if _since:
		return
	_since = Time.get_ticks_msec()
	for item: Dictionary in unfinished():
		core.api.transfer_do(item.id, "cancel")
	_write()


func _back() -> void:
	# Уже остановленное не вернуть, поэтому закрытие доводится до конца.
	if not _since:
		open(false)


func _process(_dt: float) -> void:
	if not visible:
		return
	var left := unfinished()
	if _since:
		if left.is_empty() or Time.get_ticks_msec() - _since > TIDY:
			leave.emit()
	elif left.is_empty():
		if core.api.transfers().any(func(item: Dictionary) -> bool: return item.failed > 0):
			# Не всё скопировалось: человек должен это увидеть, а не найти потом.
			open(false)
			player.get_parent().hud.say("Скопировано не всё. Подробности — в окне «Файлы», клавиша %s" % Keys.name_of("files"), 6.0)
		else:
			leave.emit()
	else:
		_write()


func _write() -> void:
	var left := unfinished()
	var stuck := left.any(func(item: Dictionary) -> bool: return item.stuck > 0 and not item.active)
	_title.text = "Останавливаем копирование…" if _since else ("Закроется само, когда файлы скопируются" if _waiting and not stuck else "Копирование ещё не закончено")
	var said := PackedStringArray()
	for item: Dictionary in left:
		said.append("%s → %s: %s" % [plain(item.from), plain(item.to), "%d%%" % int(100.0 * float(item.done) / maxf(float(item.total), 1.0)) if not item.files or item.active else plain(item.files[0].note)])
	if stuck:
		said.append("Само оно не продолжится: решение — в окне «Файлы», клавиша %s." % Keys.name_of("files"))
	elif not _since:
		said.append("Если остановить, недописанные файлы будут убраны, а уже готовые останутся.")
	_what.text = "\n".join(said)
	_wait.visible = not stuck and not _waiting and not _since
	_stop.visible = _since == 0
