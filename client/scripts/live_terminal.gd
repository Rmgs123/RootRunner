extends RefCounted
## Настоящая оболочка на сервере. Держит последний экран и передаёт ввод, сеть и разбор вывода идут в библиотеке.
## Экранов у одного терминала может быть много, оболочка и размер у него одни. Последние строки остаются и после обрыва.

signal changed

const Hub := preload("res://scripts/hub.gd")
const PROGRAMS := {"shell": "оболочка"}
const START := Vector2i(80, 24)
const ENDS := {"closed": "Оболочка завершена", "link_lost": "Связь оборвалась, это последние строки", "channel": "Сервер не дал открыть ещё один терминал", "timeout": "Сервер не ответил"}

var id := ""
var number := 1
var program := "shell"
var project := ""
## Имя терминала в библиотеке. Пусто — оболочки нет.
var term := ""
## Кто и где: пользователь, адрес и порт. Видно до любого ввода.
var address := ""
var state := {}
## Строка экрана → куски [столбец, ширина, текст, цвет, фон, признаки].
var rows: Array[Array] = []
## Вставка из нескольких строк ждёт решения. Число строк, 0 — ничего не ждёт.
var pasting := 0

## Экран открыт вблизи: здесь важен отклик. Остальные подождут кадр-другой.
var near := false
## Сюда уже печатали. Такой терминал чужой показ с монитора не вытесняет.
var used := false

## Кадр, в котором уже читали какой-нибудь дальний терминал.
static var _busy := -1

var _behind := false
var _last := -1000
var _core: RefCounted
var _server := ""
var _revision := -1


func setup(core: RefCounted, record: Dictionary) -> bool:
	_core = core
	_server = record.id
	address = record.address
	_core.terminal_changed.connect(_on_changed)
	_core.terminal_ended.connect(_on_ended)
	return start()


## Новая оболочка на месте прежней. Ложь — соединения нет или терминалов уже слишком много.
func start() -> bool:
	var size := Vector2i(state.columns, state.rows) if state else START
	var opened: String = _core.api.terminal_open(_server, size.x, size.y)
	if opened.is_empty():
		return false
	if term:
		_core.api.terminal_close(term)
	term = opened
	used = false
	pasting = 0
	_revision = -1
	_read()
	return true


func stop() -> void:
	_core.api.terminal_close(term)


func title() -> String:
	var own := Hub.clean(state, "title").left(60)
	return "Терминал %d%s" % [number, " · " + own if own else ""]


func accepts() -> bool:
	return state.get("alive", false)


func lit() -> bool:
	return accepts()


## Что случилось с оболочкой. Пусто, пока она работает.
func ending() -> String:
	return "" if accepts() else ENDS.get(state.get("reason", ""), "Терминал остановлен")


func _on_changed(name: String) -> void:
	if name == term:
		_behind = true
		_catch_up()


## Поток вывода читается не чаще, чем его видно, и дальние терминалы — по одному за кадр. Иначе несколько потоков разом роняют кадр.
func _catch_up() -> void:
	var now := Time.get_ticks_msec()
	var frame := Engine.get_process_frames()
	if now - _last < (16 if near else 60) or (not near and frame == _busy):
		return
	if not near:
		_busy = frame
	_last = now
	_read()


func _on_ended(name: String, reason: String) -> void:
	if name == term:
		pasting = 0
		_read()
		# После нового входа библиотека прежних оболочек уже не помнит, последний экран остаётся здесь.
		state.alive = false
		state.reason = reason
		changed.emit()


func _read() -> void:
	_behind = false
	var next: Dictionary = _core.api.terminal_rows(term, _revision)
	if next.is_empty():
		return
	state = _core.api.terminal_state(term)
	if next.full:
		rows.clear()
	rows.resize(state.rows)
	for k: int in next.rows:
		rows[k] = next.rows[k]
	_revision = next.revision
	changed.emit()


func type(text: String) -> void:
	used = true
	_core.api.terminal_text(term, text)


## code — имя клавиши или один знак. mods: 1 — Shift, 2 — Alt, 4 — Ctrl.
func press(code: String, mods := 0) -> void:
	used = true
	_core.api.terminal_key(term, code, mods)


## Одна строка уходит сразу и без Enter. Остальное ждёт confirm().
func paste(text: String) -> bool:
	used = true
	var plan: Dictionary = _core.api.terminal_paste(term, text)
	pasting = plan.lines if plan.ok and plan.confirm else 0
	changed.emit()
	return plan.ok


func confirm(yes: bool) -> void:
	pasting = 0
	_core.api.terminal_paste_confirm(term, yes)
	changed.emit()


func fit(size: Vector2i) -> void:
	if accepts() and size != Vector2i(state.columns, state.rows):
		_core.api.terminal_resize(term, size.x, size.y)


## Больше нуля — назад по истории.
func scroll(lines: int) -> void:
	_core.api.terminal_scroll(term, lines)


func select(from: Vector2i, to: Vector2i) -> String:
	return _core.api.terminal_select(term, from, to)


func tick(_dt: float) -> void:
	if _behind:
		_catch_up()
