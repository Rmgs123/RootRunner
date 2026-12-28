extends RefCounted
## Учебный терминал. Команды разбираются здесь и никуда не отправляются: ни процессов, ни соединений, ни файлов компьютера.
## Экран показывает строки и передаёт клавиши. Настоящая сессия сможет занять место этого класса.

signal changed

const Overview := preload("res://scripts/overview.gd")

const PROGRAMS := {"shell": "оболочка", "top": "процессы", "log": "журнал"}
const LIMIT := 400
const LONGEST := 400
const INK := Color(0.82, 0.87, 0.92)
const DIM := Color(0.52, 0.59, 0.67)
const GREEN := Color(0.36, 0.95, 0.66)
const CYAN := Color(0.40, 0.82, 0.96)
const AMBER := Color(0.98, 0.70, 0.32)

const HELP := [["ls, cd, cat, pwd", "папки и файлы примера"], ["uptime, free, df", "нагрузка машины"], ["docker ps", "проекты и версии"], ["whoami, hostname", "кто и где"], ["echo, history, clear", "остальное"]]
## Доля нагрузки у каждого процесса, в сумме единица.
const LOAD := [["api", 0.31, 0.22], ["web", 0.22, 0.17], ["postgres", 0.20, 0.34], ["nginx", 0.09, 0.05], ["containerd", 0.08, 0.10], ["journald", 0.06, 0.08], ["sshd", 0.04, 0.04]]
const EVENTS := ["GET /health 200, 3 мс", "GET /api/items 200, 18 мс", "очередь пуста", "POST /api/items 201, 42 мс", "кэш обновлён", "GET /api/items/7 304, 2 мс", "проверка базы: в порядке", "GET /favicon.ico 404, 1 мс"]

var id := ""
var number := 1
var program := "shell"
## Проект, к которому относится терминал. Пусто — вся машина.
var project := ""
## Строка — список кусков [текст, цвет].
var lines: Array = []
var input := ""

var _record := {}
var _overview: Overview
var _where := ""
var _history := PackedStringArray()
var _recall := 0
var _wait := 0.0
var _clock := 10 * 3600 + 24 * 60
var _beat := 0


func setup(record: Dictionary, overview: Overview) -> void:
	_record = record
	_overview = overview
	_where = "/srv/" + folder(project) if project and program == "shell" else "/home/" + user()
	lines = []
	match program:
		"shell":
			_out("Учебный терминал: команды разбираются здесь и на сервер не уходят.", AMBER)
			_out("help — что можно попробовать", DIM)
		"log":
			if _live():
				for k in 14:
					_event()
			else:
				_out(_reason(), AMBER)
		"top":
			_processes()


func title() -> String:
	return "Терминал %d · %s" % [number, PROGRAMS[program]] + (" · " + project if project else "")


func accepts() -> bool:
	return program == "shell"


func user() -> String:
	var name := str(_record.get("address", "")).get_slice("@", 0)
	return name if name else "demo"


func host() -> String:
	var address := str(_record.get("address", ""))
	return address.get_slice("@", 1).get_slice(".", 0).get_slice(":", 0) if address.contains("@") else "server"


func prompt() -> Array:
	var home := "/home/" + user()
	return [["%s@%s" % [user(), host()], GREEN], [":", DIM], ["~" + _where.trim_prefix(home) if (_where + "/").begins_with(home + "/") else _where, CYAN], ["$ ", DIM]]


## Папка проекта в примере: demo/api → demo-api.
static func folder(name: String) -> String:
	return name.replace("/", "-")


## Пример дерева сервера. Массив — папка, строка — файл.
static func tree(record: Dictionary, projects: Array[Dictionary]) -> Dictionary:
	var name := str(record.get("address", "")).get_slice("@", 0)
	var home := "/home/" + (name if name else "demo")
	var out := {"/": ["etc", "home", "srv"], "/etc": ["hostname"], "/etc/hostname": str(record.get("address", "server")).get_slice("@", 1).get_slice(":", 0),
		"/home": [home.get_file()], home: ["заметки.txt"], home + "/заметки.txt": "Это вымышленный сервер. Здесь можно пробовать команды без последствий.", "/srv": []}
	for item in projects:
		var at := "/srv/" + folder(item.name)
		out["/srv"].append(folder(item.name))
		out[at] = ["compose.yaml", "current", "releases"]
		out[at + "/compose.yaml"] = "services:\n  %s:\n    image: %s:%s" % [item.name.get_file(), item.name, item.active if item.active else "неизвестно"]
		out[at + "/current"] = item.active if item.active else "неизвестно"
		var made := []
		for release: String in [item.active, item.release]:
			if release and not release in made:
				made.append(release)
				out[at + "/releases/" + release.replace("/", "-")] = ["app.tar", "manifest.json"]
		out[at + "/releases"] = made
	return out


func type(text: String) -> void:
	if not accepts():
		return
	for k in text.length():
		if text.unicode_at(k) >= 32 and text.unicode_at(k) != 127 and input.length() < LONGEST:
			input += text[k]
	changed.emit()


func press(key: String) -> void:
	if not accepts():
		return
	match key:
		"enter":
			_echo(input)
			var text := input.strip_edges()
			input = ""
			if text:
				_history.append(text)
				_run(text)
			_recall = _history.size()
		"back":
			input = input.left(-1)
		"cancel":
			_echo(input + "^C")
			input = ""
		"clear":
			lines = []
		"up", "down":
			if _history.is_empty():
				return
			_recall = clampi(_recall + (-1 if key == "up" else 1), 0, _history.size())
			input = _history[_recall] if _recall < _history.size() else ""
	changed.emit()


## Живые программы обновляются раз в пару секунд. Устаревшие и неизвестные сведения стоят на месте.
func tick(dt: float) -> void:
	if program == "shell" or not _live():
		return
	_wait -= dt
	if _wait > 0.0:
		return
	_wait = 2.0 if program == "top" else 1.4 + fmod(_beat * 0.77, 1.6)
	if program == "top":
		_processes()
	else:
		_event()
	changed.emit()


func _live() -> bool:
	return _record.get("state", "unknown") == "fresh"


func _reason() -> String:
	return "Сведения устарели, новых записей нет." if _record.get("state", "unknown") == "stale" else "Сведений о сервере ещё нет."


func _out(text: String, color := INK) -> void:
	for row in text.split("\n"):
		_add([[row, color]])


func _add(row: Array) -> void:
	lines.append(row)
	if lines.size() > LIMIT:
		lines = lines.slice(lines.size() - LIMIT)


func _echo(text: String) -> void:
	_add(prompt() + [[text, INK]])


func _run(text: String) -> void:
	var words := text.split(" ", false)
	var rest := " ".join(words.slice(1))
	var files := tree(_record, _overview.projects)
	match words[0]:
		"help":
			for row: Array in HELP:
				_add([[row[0].rpad(24), CYAN], [row[1], DIM]])
		"clear":
			lines = []
		"pwd":
			_out(_where)
		"ls":
			var at := _path(rest)
			if not files.has(at):
				_out("ls: нет такой папки: " + rest, AMBER)
			elif files[at] is Array:
				var row := []
				for name: String in files[at]:
					row.append([name + "   ", CYAN if files.get(at.path_join(name)) is Array else INK])
				_add(row if row else [["пусто", DIM]])
			else:
				_out(at.get_file())
		"cd":
			var at := _path(rest if rest else "~")
			if files.get(at) is Array:
				_where = at
			else:
				_out("cd: нет такой папки: " + rest, AMBER)
		"cat":
			var body: Variant = files.get(_path(rest))
			if body is String and rest:
				_out(body)
			else:
				_out("cat: нет такого файла: " + rest, AMBER)
		"whoami":
			_out(user())
		"hostname":
			_out(host())
		"echo":
			_out(rest)
		"history":
			for k in _history.size():
				_out("%4d  %s" % [k + 1, _history[k]])
		"uptime":
			_out("без перезагрузки %d дн, занято %s" % [_overview.uptime_days, _pair("cpu")] if _known() and _overview.uptime_days >= 0 else "нет данных")
		"free":
			_out("Память: " + _pair("memory"))
		"df":
			_out("/       " + _pair("disk"))
		"docker":
			if rest != "ps":
				_out("В примере есть только docker ps.", AMBER)
			elif _known() and _overview.projects:
				_add([["ПРОЕКТ".rpad(20) + "ВЕРСИЯ", DIM]])
				for item in _overview.projects:
					_out(item.name.rpad(20) + (item.active if item.active else "неизвестно"))
			else:
				_out("нет данных")
		_:
			_out("Учебный терминал не знает команду «%s». Список — help" % words[0].left(40), AMBER)


func _path(text: String) -> String:
	var at := text.strip_edges()
	if at == "~" or at.begins_with("~/"):
		at = "/home/" + user() + at.substr(1)
	elif not at.begins_with("/"):
		at = _where.path_join(at) if at else _where
	var parts := []
	for part in at.split("/", false):
		if part == "..":
			parts.pop_back()
		elif part != ".":
			parts.append(part)
	return "/" + "/".join(parts)


func _known() -> bool:
	return _record.get("state", "unknown") != "unknown"


func _pair(key: String) -> String:
	return Overview.pair_text(_overview.gauges.get(key, {}) if _known() else {}, key)


## Сумма по процессам всегда равна нагрузке со сводки: соседи обмениваются малой долей.
func _processes() -> void:
	lines = []
	if not _known():
		_out(_reason(), AMBER)
		return
	_add([["Процессор  ", DIM], [_pair("cpu"), INK]])
	_add([["Память     ", DIM], [_pair("memory"), INK]])
	if not _live():
		_out(_reason(), AMBER)
	_out("")
	_add([["  PID  ИМЯ            ЯДРА    ГиБ", DIM]])
	var cores: float = _overview.gauges.get("cpu", {}).get("used", 0.0)
	var memory: float = _overview.gauges.get("memory", {}).get("used", 0.0)
	_beat += 1
	for k in LOAD.size():
		var item: Array = LOAD[k]
		var other := k ^ 1
		var swing := 0.018 * sin(_beat * 1.7 + (k >> 1) * 2.0) * (1.0 if k & 1 else -1.0) if other < LOAD.size() else 0.0
		_add([["%5d  " % (812 + k * 137), DIM], [item[0].rpad(13), CYAN if k < 2 else INK], ["%6s %6s" % [("%.2f" % (cores * (item[1] + swing))).replace(".", ","), ("%.1f" % (memory * item[2])).replace(".", ",")], INK]])


func _event() -> void:
	_beat += 1
	_clock += 1 + _beat % 3
	var from: String = project.get_file() if project else ["api", "web", "nginx"][_beat * 7 % 3]
	var text: String = EVENTS[_beat * 5 % EVENTS.size()]
	_add([["%02d:%02d:%02d  " % [_clock / 3600 % 24, _clock / 60 % 60, _clock % 60], DIM], [from.rpad(7), CYAN], [text, AMBER if text.contains(" 404") else INK]])
