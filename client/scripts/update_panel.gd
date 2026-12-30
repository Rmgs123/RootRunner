extends "res://scripts/sheet.gd"
## Новая версия: что вышло, ход загрузки и последний вопрос перед перезапуском. Само ничего не скачивает и не закрывает.

signal check_wanted
signal download_wanted
signal cancel_wanted
signal install_wanted
signal page_wanted

const Kit := preload("res://scripts/widgets/kit.gd")

var updater: Node

var _title: Label
var _what: Label
var _note: Label
var _bar := ProgressBar.new()
var _go: Button
var _page: Button
var _later: Button
var _act := Callable()
var _shown := ""
## Окно открылось без просьбы: Enter мог предназначаться миру, поэтому под ним только «Позже».
var _unasked := false
## Что закроется вместе с программой: {copies, terminals, sessions}.
var _about := {}


func setup(who: Node) -> void:
	_frame(who, 640)
	_title = line(column, 26, INK)
	_what = line(column, 17, SOFT)
	_bar.show_percentage = false
	_bar.custom_minimum_size.y = 10
	_bar.add_theme_stylebox_override("background", _box(Color(0.145, 0.159, 0.181), 4, 0))
	_bar.add_theme_stylebox_override("fill", _box(GO, 4, 0))
	column.add_child(_bar)
	_note = line(column, 15, AMBER)
	var last := row(column)
	_go = primary(button(last, "", func() -> void: _act.call()))
	_page = button(last, "Что нового", func() -> void: page_wanted.emit())
	_later = button(last, "Позже", _back)


## Что пропадёт при закрытии. Пустая строка — ничего.
static func losses(about: Dictionary) -> String:
	var said := PackedStringArray()
	if about.get("copies", []):
		said.append("прервётся копирование файлов: %d" % about.copies.size())
	if about.get("terminals", 0) > 0:
		said.append("закроются терминалы: %d" % about.terminals)
	if about.get("sessions", 0) > 0:
		said.append("отключится ИИ: %d" % about.sessions)
	return ", ".join(said)


func show_update(source: Node, about: Dictionary, unasked := false) -> void:
	updater = source
	_unasked = unasked
	_shown = ""
	update(about)
	open(true)
	_focus()


func update(about: Dictionary) -> void:
	_about = about
	if updater == null:
		return
	if updater.state == "loading":
		_bar.max_value = maxf(updater.total, 1.0)
		_bar.value = updater.done
		_what.text = "Скачано %s%s. Окно можно закрыть, загрузка продолжится." % [Kit.fmt_bytes(updater.done), " из " + Kit.fmt_bytes(updater.total) if updater.total else ""]
	var lost := losses(about) if updater.state == "ready" else ""
	var key := "%s|%s|%s" % [updater.state, updater.problem, lost]
	if key == _shown:
		return
	_shown = key
	_write(lost)
	if visible:
		_focus()


func _write(lost: String) -> void:
	_bar.visible = updater.state == "loading"
	_page.visible = updater.offered() and updater.state in ["found", "ready"]
	_note.text = ""
	_later.text = "Позже"
	match updater.state:
		"checking":
			_title.text = "Проверяем обновления…"
			_what.text = "Спрашиваем GitHub о последнем выпуске."
			_offer("")
			_later.text = "Закрыть"
		"none":
			_title.text = "Обновлений нет"
			_what.text = "У вас последняя версия, %s." % plain(updater.current)
			_offer("")
			_later.text = "Закрыть"
		"found":
			_title.text = "Вышла RootRunner %s" % updater.version
			_note.text = "Общий мир сервера открывается только при одинаковых версиях. При входе RootRunner предложит обновить пакет на сервере, другим участникам понадобится та же версия."
			if updater.can_install():
				_what.text = "У вас %s. Программа скачает установщик с GitHub, закроется и откроется уже новой. Серверы и настройки сохранятся." % plain(updater.current)
				_offer("Обновить", download_wanted.emit)
			else:
				_page.hide()
				_what.text = "У вас %s, распакованная из архива. Такая копия сама себя не заменяет. Скачайте установщик на странице выпуска, серверы и настройки он сохранит." % plain(updater.current)
				_offer("Открыть страницу выпуска", page_wanted.emit)
		"loading":
			_title.text = "Скачиваем RootRunner %s" % updater.version
			_offer("Отменить загрузку", cancel_wanted.emit)
			_later.text = "Скрыть"
		"proving":
			_title.text = "Проверяем файл…"
			_what.text = "Сверяем сумму установщика с записанной в выпуске."
			_offer("")
			_later.text = "Скрыть"
		"ready":
			_title.text = "RootRunner %s готова к установке" % updater.version
			_what.text = "Программа закроется, обновится и откроется снова."
			if lost:
				_note.text = "При этом %s." % lost
			_offer("Закрыть и установить", install_wanted.emit)
		"failed":
			_title.text = "Обновление не удалось" if updater.offered() else "Не удалось проверить обновления"
			_what.text = updater.problem
			_offer("Повторить", (download_wanted if updater.offered() and updater.can_install() else check_wanted).emit)
			_later.text = "Закрыть"
	_note.visible = _note.text != ""


func _offer(text: String, act := Callable()) -> void:
	_act = act
	_go.text = text
	_go.visible = text != ""


## Отмена загрузки и закрытие с потерями не стоят под Enter.
func _focus() -> void:
	(_later if not _go.visible or _unasked and updater.state == "found" or updater.state == "loading" or _note.visible and updater.state == "ready" else _go).grab_focus()
