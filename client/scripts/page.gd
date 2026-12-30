extends Control
## Содержимое экрана. Одинаково рисуется на экране в комнате и вблизи, меняется только размер.
## Берёт готовые сведения из feeds, сама ничего не запрашивает и не запускает.

const Feeds := preload("res://scripts/feeds.gd")
const Keys := preload("res://scripts/keys.gd")
const Terminal := preload("res://scripts/terminal.gd")
const LiveTerminal := preload("res://scripts/live_terminal.gd")
const Shown := preload("res://scripts/shown.gd")
const Overview := preload("res://scripts/overview.gd")
const Widget := preload("res://scripts/widgets/widget.gd")
const Fit := preload("res://scripts/world/fit.gd")

const BACK := Color(0.040, 0.058, 0.078)
const HEAD := Color(0.085, 0.118, 0.152)
const TRACK := Color(0.13, 0.17, 0.21)
const INK := Color(0.93, 0.95, 0.98)
const SOFT := Color(0.66, 0.73, 0.80)
const DIM := Color(0.50, 0.57, 0.65)
const CYAN := Color(0.36, 0.86, 0.94)
const AMBER := Color(1.0, 0.66, 0.30)
const GREEN := Color(0.42, 0.92, 0.68)
const TONE := {"fresh": CYAN, "stale": AMBER, "unknown": Color(0.68, 0.76, 0.94)}
const STEPS := ["Очередь", "Установка", "Проверка", "Готово"]
const REACHED := {"queued": 0, "applying": 1, "checking": 2, "healthy": 3, "failed": 2}

## Высота строки терминала в размерах букв. Рамки из псевдографики при этом почти смыкаются.
const LINE := 1.24

static var _mono: SystemFont
static var _widths := {}

var feeds: Feeds
var feed := Feeds.OFF
## Знаков в строке терминала.
var columns := 72
## Вблизи виден мигающий курсор и строка поиска назад.
var close := false
var cursor := true
## На сколько строк отлистано назад.
var back := 0
## Выделенные ячейки живого терминала: [первая, последняя] или пусто.
var selection: Array[Vector2i] = []
## Где на странице лежит сетка живого терминала и размер её ячейки. Заполняется при рисовании.
var grid := Rect2()
var cell := Vector2.ONE
## Своя надпись без источника: заголовок и строки [текст, цвет].
var note := {}
## Что написано на экране сейчас, по порядку рисования.
var said := PackedStringArray()


static func mono() -> Font:
	if _mono == null:
		_mono = SystemFont.new()
		_mono.font_names = PackedStringArray(["Cascadia Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	return _mono


func _draw() -> void:
	said.clear()
	draw_rect(Rect2(Vector2.ZERO, size), BACK)
	if note:
		_note()
		return
	if feeds == null:
		return
	var kind := feed.get_slice(":", 0)
	var project := feeds.project(feed)
	var terminal := feeds.terminal(feed)
	if terminal is LiveTerminal or terminal is Shown:
		_live(terminal)
	elif terminal:
		_terminal(terminal)
	elif kind == Feeds.OVERVIEW:
		_overview()
	elif kind == Feeds.PROJECTS:
		_projects_page()
	elif kind == "widget" and feeds.has(feed):
		var data: Array = feeds.widget(feed.get_slice(":", 1))
		said.append_array(Widget.paint(self, Rect2(Vector2.ZERO, size), data[0], data[1]))
	elif kind == "deploy" and project:
		_deploy(project)
	elif kind == "files" and project:
		_files(project)
	else:
		_off()


func _say(text: String, at: Vector2, px: float, color: Color, width := 0.0, align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	var font := ThemeDB.fallback_font
	var tall := maxi(int(px), 6)
	if width > 0.0:
		tall = maxi(int(minf(px, px * 0.97 * width / maxf(Fit.measure(text, tall), 1.0))), int(px * 0.6))
		text = Fit.middle(text, tall, width)
	var wide := Fit.measure(text, tall)
	var x := at.x - (wide if align == HORIZONTAL_ALIGNMENT_RIGHT else (wide * 0.5 if align == HORIZONTAL_ALIGNMENT_CENTER else 0.0))
	said.append(text)
	draw_string(font, Vector2(x, at.y + px * 1.07), text, HORIZONTAL_ALIGNMENT_LEFT, -1, tall, color)


## Значок свежести: круг, заштрихованный круг, пустая рамка. Те же формы на порталах и в списке.
func _badge(c: Vector2, r: float, state: String) -> void:
	var tone: Color = TONE.get(state, TONE.unknown)
	if state == "fresh":
		draw_circle(c, r, tone, true, -1.0, true)
	elif state == "stale":
		draw_circle(c, r * 0.94, tone, false, r * 0.26, true)
		for k: float in [-0.5, 0.0, 0.5]:
			draw_line(c + Vector2(k - 0.6, k + 0.6) * r * 0.6, c + Vector2(k + 0.6, k - 0.6) * r * 0.6, tone, r * 0.2, true)
	else:
		draw_rect(Rect2(c - Vector2(r, r) * 0.86, Vector2(r, r) * 1.72), tone, false, r * 0.3)


func _ready_to_show() -> bool:
	return feeds.status() == "fresh"


func _off() -> void:
	var u := minf(size.y / 9.0, size.x / 11.0)
	_say("Экран выключен", Vector2(size.x * 0.5, size.y * 0.5 - u * 1.2), u, DIM, size.x * 0.9, HORIZONTAL_ALIGNMENT_CENTER)
	_say("E — выбрать, что показать", Vector2(size.x * 0.5, size.y * 0.5 + u * 0.3), u * 0.66, DIM, size.x * 0.9, HORIZONTAL_ALIGNMENT_CENTER)


## Широкий экран — три столбца, обычный — два, узкий — всё друг под другом.
func _overview() -> void:
	var shape := size.x / size.y
	if shape > 2.0:
		var u := size.y / 21.0
		var side := u * 1.5
		var wide := size.x - side * 2.0
		_identity(Vector2(side, side), wide * 0.33, u)
		_load(Vector2(side + wide * 0.365, side + u * 0.4), wide * 0.265, u * 1.18, 5.2)
		_list(Vector2(side + wide * 0.67, side + u * 0.4), wide * 0.33, u * 1.18, 5)
		for x: float in [0.345, 0.65]:
			draw_rect(Rect2(side + wide * x, side, u * 0.05, size.y - side * 2.0), TRACK)
	elif shape > 1.0:
		var u := size.y / 21.0
		var side := u * 1.4
		var wide := size.x - side * 2.0
		_identity(Vector2(side, side), wide * 0.52, u)
		_load(Vector2(side + wide * 0.58, side + u * 0.5), wide * 0.42, u)
	else:
		var u := minf(size.y / 42.0, size.x / 19.0)
		var wide := size.x - u * 2.4
		_identity(Vector2(u * 1.2, u * 1.2), wide, u)
		_load(Vector2(u * 1.2, u * 16.4), wide, u)
		_list(Vector2(u * 1.2, u * 31.6), wide, u, 3)


func _identity(at: Vector2, width: float, u: float) -> void:
	var state := feeds.status()
	var known := feeds.known()
	var overview := feeds.overview
	var name := str(feeds.record.get("name", ""))
	_say((name if name else "Без названия") if feeds.record else "Сервер не выбран", at, u * 2.4, INK, width)
	_say(feeds.record.get("address", ""), at + Vector2(0, u * 3.5), u * 1.25, Color(0.62, 0.82, 0.90), width)
	_badge(at + Vector2(u * 0.6, u * 6.55), u * 0.5, state)
	_say(feeds.words(), at + Vector2(u * 1.6, u * 5.8), u * 1.1, TONE.get(state, TONE.unknown), width - u * 1.6)
	var tone := INK if state == "fresh" else SOFT.darkened(0.15)
	if not known:
		_say("Проекты: нет данных", at + Vector2(0, u * 8.6), u * 1.2, DIM, width)
	elif overview.problem:
		_say("Проекты не загружены: " + overview.problem, at + Vector2(0, u * 8.6), u * 1.2, AMBER, width)
	else:
		_say("Проекты: %d" % overview.projects.size(), at + Vector2(0, u * 8.6), u * 1.2, tone, width)
		if overview.failed():
			_say("Не прошли проверку: %d" % overview.failed(), at + Vector2(0, u * 10.3), u, AMBER if state == "fresh" else AMBER.darkened(0.3), width)
	if known and overview.uptime_days >= 0:
		_say("Без перезагрузки %d дн" % overview.uptime_days if overview.uptime_days else "Без перезагрузки меньше дня", at + Vector2(0, u * 12.0), u, SOFT, width)
	_say(overview.system if feeds.live() else "Демо · показания вымышлены", at + Vector2(0, size.y - at.y - u * 2.7 if size.x > size.y else u * 13.5), u, SOFT if feeds.live() else AMBER, width)


## Подпись, под ней числа и полоса. step — расстояние между показателями.
func _load(at: Vector2, width: float, u: float, step := 5.0) -> void:
	var fresh := _ready_to_show()
	for key: String in Overview.GAUGES:
		var pair: Dictionary = feeds.overview.gauges.get(key, {}) if feeds.known() else {}
		_say(Overview.GAUGES[key][0], at, u * 0.95, SOFT, width)
		_say(Overview.pair_text(pair, key), at + Vector2(0, u * 1.25), u * 1.35, (INK if fresh else SOFT.darkened(0.15)) if pair else DIM, width)
		draw_rect(Rect2(at + Vector2(0, u * 3.2), Vector2(width, u * 0.55)), TRACK)
		if pair:
			draw_rect(Rect2(at + Vector2(0, u * 3.2), Vector2(width * clampf(pair.used / pair.total, 0.0, 1.0), u * 0.55)), CYAN if fresh else Color(0.34, 0.47, 0.54))
		at.y += u * step


## Проекты: комната, работающая версия, последняя попытка.
func _list(at: Vector2, width: float, u: float, most: int) -> void:
	var projects := feeds.overview.projects
	if not feeds.known() or feeds.overview.problem or projects.is_empty():
		_say("Нет данных о проектах" if not feeds.known() or feeds.overview.problem else "Проектов пока нет", at, u * 1.1, DIM, width)
		return
	var fresh := _ready_to_show()
	var fits := projects.size() if projects.size() <= most else most - 1
	for k in fits:
		var item := projects[k]
		_say(item.room, at, u * 1.1, AMBER if fresh else SOFT, u * 3.2)
		_say(item.name, at + Vector2(u * 3.6, 0), u * 1.1, INK if fresh else SOFT, width * 0.72 - u * 3.6)
		_say(item.active if item.active else "—", at + Vector2(width, 0), u * 1.1, INK if fresh else SOFT, width * 0.26, HORIZONTAL_ALIGNMENT_RIGHT)
		_say(Overview.attempt(item), at + Vector2(u * 3.6, u * 1.35), u * 0.82, _stage_tone(item, fresh), width - u * 3.6)
		at.y += u * 2.85
	if fits < projects.size():
		_say("и ещё %d" % (projects.size() - fits), at, u, SOFT, width)


func _stage_tone(item: Dictionary, fresh: bool) -> Color:
	var tone: Color = AMBER if item.stage == "failed" else (GREEN if item.stage == "healthy" else SOFT)
	return tone if fresh else tone.darkened(0.3)


func _header(text: String, u: float) -> void:
	draw_rect(Rect2(0, 0, size.x, u * 2.3), HEAD)
	_say(text, Vector2(u, u * 0.4), u * 1.15, INK, size.x * 0.52)
	_say(str(feeds.record.get("address", "")), Vector2(size.x - u, u * 0.5), u * 0.9, SOFT, size.x * 0.40, HORIZONTAL_ALIGNMENT_RIGHT)


func _projects_page() -> void:
	var u := minf(size.y / 20.0, size.x / 24.0)
	_header("Проекты", u)
	_list(Vector2(u * 1.2, u * 3.6), size.x - u * 2.4, u * 1.1, maxi(int((size.y - u * 4.0) / (u * 3.2)), 2))


## Этапы последней попытки. Работающая версия показана отдельно от неё.
func _deploy(item: Dictionary) -> void:
	var u := minf(size.y / 18.0, size.x / 26.0)
	var fresh := _ready_to_show()
	_header("Выпуск " + item.name, u)
	var left := u * 1.4
	var wide := size.x - left * 2.0
	_say("Комната %s · этаж %d" % [item.room, item.floor], Vector2(left, u * 3.1), u, SOFT, wide)
	_say("Работает %s" % item.active if item.active else "Работающая версия неизвестна", Vector2(left, u * 4.6), u * 1.7, INK if fresh else SOFT, wide)
	if item.release.is_empty() or not REACHED.has(item.stage):
		_say(Overview.attempt(item), Vector2(left, u * 8.0), u * 1.2, SOFT, wide)
		return
	_say("Последняя попытка: " + item.release + (" · " + item.when if item.get("when") else ""), Vector2(left, u * 7.6), u * 1.1, SOFT, wide)
	var y := u * 11.0
	var gap := wide / 4.0
	var done: int = REACHED[item.stage]
	for k in 4:
		var c := Vector2(left + gap * (k + 0.5), y)
		var failed: bool = item.stage == "failed" and k == 2
		var reached := k <= done
		var tone: Color = (AMBER if failed else (GREEN if k < done or item.stage == "healthy" else CYAN)) if reached else TRACK.lightened(0.15)
		if not fresh:
			tone = tone.darkened(0.25)
		if k < 3:
			draw_line(c + Vector2(u * 1.1, 0), c + Vector2(gap - u * 1.1, 0), tone if k < done else TRACK, u * 0.22)
		draw_circle(c, u * 0.95, tone, reached and not failed, -1.0 if reached and not failed else u * 0.2, true)
		if failed:
			for s: float in [-1.0, 1.0]:
				draw_line(c + Vector2(-0.4 * s, -0.4) * u, c + Vector2(0.4 * s, 0.4) * u, tone, u * 0.24, true)
		elif reached and (k < done or item.stage == "healthy"):
			draw_polyline(PackedVector2Array([c + Vector2(-0.42, 0.02) * u, c + Vector2(-0.1, 0.34) * u, c + Vector2(0.45, -0.34) * u]), BACK, u * 0.24, true)
		_say("Не прошла" if failed else STEPS[k], c + Vector2(0, u * 1.35), u * 0.95, tone if reached else DIM, gap * 0.94, HORIZONTAL_ALIGNMENT_CENTER)
	if size.y > u * 16.4:
		_say("Продолжает работать прежняя версия" if item.stage == "failed" and item.active else ("" if fresh else "Сведения устарели"), Vector2(left, u * 14.6), u, SOFT, wide)


## Папки проекта на сервере. По ним позже могут расставляться предметы в комнате.
func _files(item: Dictionary) -> void:
	var u := minf(size.y / 20.0, size.x / 26.0)
	if feeds.live():
		_header("Файлы " + item.name, u)
		var middle := size * 0.5
		var fold := Vector2(u * 4.4, u * 3.0)
		draw_rect(Rect2(middle - Vector2(fold.x * 0.5, fold.y + u * 1.6), Vector2(fold.x * 0.45, u * 0.7)), AMBER.darkened(0.15))
		draw_rect(Rect2(middle - Vector2(fold.x * 0.5, fold.y + u * 1.1), fold), AMBER.darkened(0.15))
		_say(item.path, middle + Vector2(0, u * 0.4), u * 1.4, INK, size.x - u * 2.4, HORIZONTAL_ALIGNMENT_CENTER)
		_say("Enter — открыть файлы" if close else Keys.name_of("interact") + " — подойти к экрану", middle + Vector2(0, u * 2.8), u, SOFT, size.x - u * 2.4, HORIZONTAL_ALIGNMENT_CENTER)
		return
	_header("Папки " + item.name, u)
	var tree := Terminal.tree(feeds.record, feeds.overview.projects)
	var root := "/srv/" + Terminal.folder(item.name)
	_say(root, Vector2(u * 1.2, u * 3.1), u * 1.1, SOFT, size.x - u * 2.4)
	var y := [u * 4.9]
	var branch := func(self_call: Callable, at: String, depth: int) -> void:
		for name: String in tree.get(at, []):
			if y[0] > size.y - u * 1.4:
				return
			var inner: String = at.path_join(name)
			var dir: bool = tree.get(inner) is Array
			var x := u * (1.4 + depth * 1.7)
			if dir:
				draw_rect(Rect2(x, y[0] + u * 0.30, u * 1.0, u * 0.72), AMBER.darkened(0.15))
				draw_rect(Rect2(x, y[0] + u * 0.14, u * 0.45, u * 0.2), AMBER.darkened(0.15))
			else:
				draw_rect(Rect2(x + u * 0.16, y[0] + u * 0.12, u * 0.68, u * 0.92), SOFT, false, u * 0.12)
			_say(name + (" → " + item.active if name == "current" and item.active else ""), Vector2(x + u * 1.5, y[0]), u * 0.98, INK if dir else SOFT, size.x - x - u * 2.6)
			y[0] += u * 1.5
			if dir:
				self_call.call(self_call, inner, depth + 1)
	branch.call(branch, root, 0)


func _note() -> void:
	var px := size.x / 35.0
	draw_rect(Rect2(0, 0, size.x, px * 1.7), HEAD)
	draw_string(mono(), Vector2(px * 0.9, px * 1.15), note.title, HORIZONTAL_ALIGNMENT_LEFT, size.x - px * 1.8, int(px * 0.82), SOFT)
	var tall := int(px * 1.18)
	var room := int((size.x - px * 1.8) / _advance(tall))
	var y := px * 3.4
	for row: Array in note.rows:
		var text: String = row[0]
		draw_string(mono(), Vector2(px * 0.9, y), text if text.length() <= room else text.left(room - 1) + "…", HORIZONTAL_ALIGNMENT_LEFT, -1, tall, row[1])
		y += tall * 1.5


## Ширина знака. Ширина строки округляется до целой точки, поэтому меряется длинная.
static func _advance(px: int) -> float:
	if not _widths.has(px):
		_widths[px] = mono().get_string_size("0".repeat(200), HORIZONTAL_ALIGNMENT_LEFT, -1, px).x / 200.0
	return _widths[px]


## Сколько столбцов и строк помещается на странице при таком размере букв.
func room_for(px: int) -> Vector2i:
	var box := _box(px)
	return Vector2i(maxi(int(box.size.x / _advance(px)), 20), maxi(int(box.size.y / (px * LINE)), 5))


func _box(px: float) -> Rect2:
	var side := px * 0.7
	var top := px * 0.95 * 2.3 + px * 0.25
	return Rect2(side, top, size.x - side * 2.0, size.y - top - px * 0.3)


## Ячейка под точкой страницы.
func cell_at(point: Vector2) -> Vector2i:
	var at := (point - grid.position) / cell
	var most := grid.size / cell
	return Vector2i(clampi(floori(at.x), 0, maxi(roundi(most.x) - 1, 0)), clampi(floori(at.y), 0, maxi(roundi(most.y) - 1, 0)))


## Экран настоящей оболочки. Сетка у неё одна для всех мониторов, поэтому здесь меняется только масштаб.
func _live(terminal: RefCounted) -> void:
	var state: Dictionary = terminal.state
	if state.is_empty():
		return
	var count := Vector2(state.columns, state.rows)
	# Шапка зависит от размера букв, поэтому он уточняется вторым шагом.
	var exact := size.y / 30.0
	for k in 3:
		var box := _box(exact)
		exact = minf(box.size.x / (count.x * _advance(100) / 100.0), box.size.y / (count.y * LINE))
	var px := maxi(ceili(exact - 0.01), 6)
	var shrink := minf(exact / px, 1.0)
	_header(terminal.title(), exact * 0.95)
	grid = Rect2(_box(exact).position, Vector2(count.x * _advance(px), count.y * px * LINE) * shrink)
	cell = grid.size / count
	var step := Vector2(_advance(px), px * LINE)
	draw_set_transform(grid.position, 0.0, Vector2(shrink, shrink))
	for y in terminal.rows.size():
		for run: Array in terminal.rows[y]:
			if run[4].a > 0.0:
				draw_rect(Rect2(run[0] * step.x, y * step.y, run[1] * step.x + 0.5, step.y + 0.5), run[4])
	if selection.size() == 2:
		_mark(selection[0], selection[1], int(count.x), step)
	var at: Vector2i = state.cursor
	# Закрашенный курсор обещает ввод, а на чужом экране его нет.
	var own := close and terminal is LiveTerminal
	var live: bool = terminal.lit()
	if live and state.cursor_on and state.offset == 0 and cursor:
		draw_rect(Rect2(at.x * step.x, at.y * step.y, step.x, step.y), GREEN if own else GREEN.darkened(0.25), own, -1.0 if own else 2.0)
	for y in terminal.rows.size():
		var line := ""
		for run: Array in terminal.rows[y]:
			var ink: Color = run[3] if live else run[3] * Color(1, 1, 1, 0.62)
			if own and live and cursor and state.cursor_on and state.offset == 0 and at == Vector2i(run[0], y) and run[1] == 1:
				ink = BACK
			draw_string(mono(), Vector2(run[0] * step.x, y * step.y + px * 1.03), run[2], HORIZONTAL_ALIGNMENT_LEFT, -1, px, ink)
			if run[5] & 1:
				draw_string(mono(), Vector2(run[0] * step.x + px * 0.035, y * step.y + px * 1.03), run[2], HORIZONTAL_ALIGNMENT_LEFT, -1, px, ink)
			if run[5] & 4:
				draw_rect(Rect2(run[0] * step.x, (y + 0.93) * step.y, run[1] * step.x, maxf(px * 0.06, 1.0)), ink)
			line = line.rpad(run[0]) + run[2]
		said.append(line)
	draw_set_transform(Vector2.ZERO)
	if feeds.is_shared(feed):
		_on_air(exact)
	var words: String = terminal.ending()
	var tone := AMBER
	if words.is_empty() and state.offset > 0:
		words = "отлистано на %d · Shift + PageDown — вниз" % state.offset
	elif words and close:
		words += " · Enter — открыть новую"
	if words:
		var tall := maxf(exact, size.y / 34.0)
		var wide := minf(Fit.measure(words, int(tall)) + tall * 1.6, size.x)
		draw_rect(Rect2(size.x - wide, size.y - tall * 1.9, wide, tall * 1.9), HEAD)
		_say(words, Vector2(size.x - tall * 0.8, size.y - tall * 1.75), tall, tone, wide - tall * 1.4, HORIZONTAL_ALIGNMENT_RIGHT)


## Этот экран видят другие. Рамка и слова, а не один цвет.
func _on_air(px: float) -> void:
	var edge := maxf(px * 0.16, 2.0)
	draw_rect(Rect2(Vector2.ONE * edge * 0.5, size - Vector2.ONE * edge), AMBER, false, edge)
	var words := "Экран видят все в комнате"
	var tall := maxf(px, size.y / 34.0)
	var wide := Fit.measure(words, int(tall)) + tall * 1.6
	draw_rect(Rect2(0, size.y - tall * 1.9, wide, tall * 1.9), AMBER)
	_say(words, Vector2(tall * 0.8, size.y - tall * 1.75), tall, BACK)


## Подсветка выделения построчно, как его копирует терминал.
func _mark(a: Vector2i, b: Vector2i, wide: int, step: Vector2) -> void:
	if b.y < a.y or (b.y == a.y and b.x < a.x):
		var other := a
		a = b
		b = other
	for y in range(a.y, b.y + 1):
		var from := a.x if y == a.y else 0
		var to := b.x if y == b.y else wide - 1
		draw_rect(Rect2(from * step.x, y * step.y, (to - from + 1) * step.x, step.y), Color(0.24, 0.42, 0.62))


## Разбивает куски строки по ширине экрана.
static func _wrap(row: Array, wide: int) -> Array:
	var out := [[]]
	var left := wide
	for part: Array in row:
		var text: String = part[0]
		while text.length() > left:
			out[-1].append([text.left(left), part[1]])
			text = text.substr(left)
			out.append([])
			left = wide
		out[-1].append([text, part[1]])
		left -= text.length()
	return out


func _terminal(terminal: Terminal) -> void:
	var side := size.x * 0.018
	var px := maxi(int((size.x - side * 2.0) / (columns * _advance(100) / 100.0)), 6)
	var step := px * 1.36
	var u := px * 0.95
	_header(terminal.title(), u)
	var wide := maxi(int((size.x - side * 2.0) / _advance(px)), 8)
	var rows := []
	for row: Array in terminal.lines:
		rows.append_array(_wrap(row, wide))
	if terminal.accepts():
		rows.append_array(_wrap(terminal.prompt() + [[terminal.input, INK]], wide))
	var top := u * 2.3 + px * 0.5
	var fits := maxi(int((size.y - top - px * 0.3) / step), 1)
	back = clampi(back, 0, maxi(rows.size() - fits, 0))
	var first := maxi(rows.size() - fits - back, 0)
	var y := top + px
	var x := side
	for k in range(first, mini(first + fits, rows.size())):
		x = side
		said.append("".join(rows[k].map(func(part: Array) -> String: return part[0])))
		for part: Array in rows[k]:
			draw_string(mono(), Vector2(x, y), part[0], HORIZONTAL_ALIGNMENT_LEFT, -1, px, part[1])
			x += part[0].length() * _advance(px)
		y += step
	if terminal.accepts() and back == 0 and cursor:
		draw_rect(Rect2(minf(x, size.x - side - px * 0.5), y - step - px * 0.82, px * 0.52, px * 1.04), GREEN if close else GREEN.darkened(0.25))
	if back:
		_say("отлистано на %d · PageDown — вниз" % back, Vector2(size.x - side, size.y - px * 1.5), px * 0.8, AMBER, 0.0, HORIZONTAL_ALIGNMENT_RIGHT)
