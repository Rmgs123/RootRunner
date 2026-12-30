extends "res://scripts/sheet.gd"
## Пакет RootRunner на сервере: установка, обновление, починка и удаление. Что изменится, согласие, ход по шагам, понятная ошибка и повтор.
## До согласия на сервере только читают сведения. Закрытая панель установку не прерывает.

## Агент установлен и отвечает.
signal installed(id: String)
## Пакет удалён, данные мира остались.
signal removed(id: String)

const LinkPanel := preload("res://scripts/link_panel.gd")
const STEPS := [["check", "Проверяем систему и права"], ["download", "Сервер скачивает пакет и сверяет контрольную сумму"], ["install", "Ставим программу и настройку SSH"], ["start", "Запускаем службу"],
	["verify", "Проверяем, что новые входы работают"]]
## Пакет с этого компьютера занимает то же место в списке, что и скачивание.
const UPLOAD := "Передаём пакет с этого компьютера"
const CHANGES := [["/opt/rootrunner", "сама программа, один файл"], ["rootrunner-agent", "системный пользователь и служба с этим именем"], ["/etc/ssh/sshd_config.d", "одна строка, чтобы входить в общий мир через SSH"],
	["/var/lib/rootrunner", "данные мира, остаются и после удаления"]]
const RIGHTS := "Нужны права root или sudo без пароля. Войдите под root или попросите администратора сервера, затем нажмите «Проверить снова»."
const LOST := "Связь прервалась раньше, чем пришёл итог. Начатую работу сервер сам закончит или вернёт всё как было. Войдите снова и проверьте."
## Причина → что случилось и что делать. Незнакомая причина показывается как есть.
const ERRORS := {
	"needs_root": RIGHTS,
	"unsupported_system": "Эта система не подходит. Нужна Ubuntu 22.04, 24.04 или 26.04 на x86-64 с systemd и её собственным sshd.",
	"no_space": "На сервере не хватает места: нужно хотя бы 64 МиБ в /opt и /var/lib. Освободите его и повторите.",
	"not_published": "Пакет для этой версии RootRunner ещё не опубликован. Поставить его можно будет после выпуска.",
	"newer": "На сервере стоит более новая версия. Обновите RootRunner на этом компьютере: старый агент может не прочитать мир нового.",
	"package": "Файл пакета на этом компьютере не читается, или рядом с ним нет файла .sha256.",
	"download": "Сервер не смог скачать пакет. Проверьте, есть ли с него выход к github.com, и повторите. Ничего не изменилось.",
	"upload": "Пакет не удалось передать на сервер. Проверьте место в /tmp и повторите. Ничего не изменилось.",
	"checksum": "Контрольная сумма не совпала: пакет повреждён или подменён. Он удалён, на сервере ничего не изменилось.",
	"wrong_version": "В пакете оказалась другая версия. Он удалён, на сервере ничего не изменилось.",
	"sshd_config": "Служба SSH не приняла настройку, всё возвращено как было. Проверьте в терминале: sshd -t",
	"service": "Служба агента не запустилась, всё возвращено как было. Подробности в терминале: journalctl -u rootrunner-agent -n 50",
	"occupied": "На сервере уже есть пользователь, папка или файл с такими именами, и создал их не RootRunner. Они не тронуты.",
	"busy": "На этом сервере уже идёт работа с пакетом. Дождитесь её конца и повторите.",
	"interrupted": LOST,
	"link_lost": LOST,
	"not_ready": "Сейчас соединение этого не позволяет. Войдите на сервер заново.",
	"failed": "Одна из команд на сервере не выполнилась, всё возвращено как было.",
	"timeout": "Сервер не ответил вовремя. Повторите.",
	"channel": "Сервер не дал открыть ещё один канал. Закройте лишние терминалы и повторите.",
}

var core: RefCounted
## "check" — узнаём, "ready" — ждём согласия, "run", "remove", "failed", "done", "gone".
var stage := ""

var _id := ""
var _user := ""
var _at := 0
## Согласие уже дано: ошибка относится к установке, а не к проверке.
var _agreed := false
var _where: Label
var _lead: Label
var _changes := VBoxContainer.new()
var _steps := VBoxContainer.new()
var _marks: Array[LinkPanel.Mark] = []
var _facts: Label
var _wrong: Label
var _yes: Button
var _drop: Button
var _no: Button
var _title: Label
var _about: Label
## Версия агента на сервере и та, что ставится.
var _installed := ""
var _release := ""
## Удаление подтверждают вторым нажатием.
var _sure := false


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 700)
	_title = _text("Установить RootRunner", 26, INK)
	column.add_child(_title)
	_where = line(column, 20, GO)
	_lead = line(column, 17, SOFT)
	_changes.add_theme_constant_override("separation", 6)
	column.add_child(_changes)
	_about = line(_changes, 17, INK)
	for item: Array in CHANGES:
		var strip := row(_changes, 14)
		var what := _text(item[0], 16, CHOSEN)
		what.custom_minimum_size.x = 210
		strip.add_child(what)
		line(strip, 16, SOFT, item[1]).size_flags_horizontal = SIZE_EXPAND_FILL
	line(_changes, 16, SOFT, "Другие настройки, файлы и службы не меняются. Действует для всех, кто входит на этот сервер через RootRunner.")
	_steps.add_theme_constant_override("separation", 8)
	column.add_child(_steps)
	for step: Array in STEPS:
		var strip := row(_steps, 12)
		_marks.append(LinkPanel.Mark.new())
		strip.add_child(_marks[-1])
		strip.add_child(_text(step[1], 17, SOFT))
	_facts = line(column, 16, SOFT)
	_wrong = line(column, 17, STOP)
	var last := row(column)
	_yes = primary(button(last, "", _go))
	_drop = button(last, "", _remove)
	_no = button(last, "", _back)
	core.install_changed.connect(_on_step)
	core.lost.connect(func(id: String) -> void:
		if id == _id and stage in ["check", "run", "remove"]:
			_fail("link_lost"))


## record — запись сервера, на который ставим. Идущая установка того же сервера просто показывается снова.
func show_for(record: Dictionary) -> void:
	if record.get("id", "") != _id or not stage in ["run", "remove"]:
		_id = record.get("id", "")
		_user = str(record.get("address", "")).get_slice("@", 0)
		_where.text = "%s · %s" % [plain(record.get("name", "")), plain(record.get("address", ""))]
		_check()
	open(true)
	_no.grab_focus()


func _check() -> void:
	_at = 0
	_agreed = false
	_installed = ""
	_facts.text = "Проверяем систему и права…"
	_turn("check")
	core.api.install_check(_id)


func _turn(next: String) -> void:
	stage = next
	_sure = false
	var leaving := stage in ["remove", "gone"]
	_title.text = "RootRunner на сервере" if _installed or leaving else "Установить RootRunner"
	_about.text = "Что стоит на сервере" if _installed else "Что появится на сервере"
	_changes.visible = not _agreed and not leaving
	_steps.visible = _agreed
	_facts.visible = not _agreed and stage != "failed" and not leaving
	_wrong.visible = stage == "failed"
	_lead.text = {"run": "Окно можно закрыть, установка продолжится.", "done": "Готово. Входим заново, чтобы открыть общий мир." if core.live else "Готово. Включаем свет.",
		"remove": "Удаляем программу, службу и настройку SSH. Окно можно закрыть.", "gone": "Удалено. Данные мира остались в /var/lib/rootrunner."}.get(stage, "Установка не закончена." if _agreed
		else ("Работаем от имени пользователя %s. Пока вы не выбрали действие, на сервере ничего не меняется.%s" if _installed else "Ставится от имени пользователя %s. Пока вы не согласились, на сервере ничего не меняется.%s") % [plain(_user), (" После обновления или удаления" if _installed else " После установки") + " RootRunner войдёт заново, открытые терминалы начнутся сначала." if core.live else ""])
	_yes.text = ("Повторить" if _agreed else "Проверить снова") if stage == "failed" else ("Установить" if _installed.is_empty() else ("Поставить заново" if _installed == _release else "Обновить"))
	_drop.visible = _installed != "" and stage in ["ready", "failed"] and not _agreed
	_drop.text = "Удалить с сервера"
	_yes.disabled = stage == "check"
	_yes.visible = stage in ["check", "ready", "failed"]
	_no.text = "Закрыть" if _agreed or leaving or _installed else "Не сейчас"
	for k in _marks.size():
		var here := k == _at and stage in ["run", "failed"]
		_marks[k].state = 2 if k < _at or stage == "done" else (1 if here and stage == "run" else 0)
		_marks[k].queue_redraw()
		(_marks[k].get_parent().get_child(1) as Label).add_theme_color_override("font_color", (STOP if stage == "failed" else INK) if here else SOFT)


func _go() -> void:
	if stage == "failed" and not _agreed:
		_check()
	elif stage in ["ready", "failed"]:
		_at = 0
		_agreed = true
		_name_step(STEPS[1][1])
		_turn("run")
		core.api.install_agent(_id)
	_no.grab_focus()


func _name_step(text: String) -> void:
	(_marks[1].get_parent().get_child(1) as Label).text = text


func _remove() -> void:
	if not _sure:
		_sure = true
		_drop.text = "Точно удалить?"
		return
	_turn("remove")
	core.api.remove_agent(_id)
	_no.grab_focus()


func _on_step(data: Dictionary) -> void:
	if data.id != _id or not stage in ["check", "run", "remove"] or (data.step == "remove") != (stage == "remove"):
		return
	if stage == "remove":
		if data.error:
			_fail(data.error)
		elif data.done:
			_turn("gone")
			removed.emit(_id)
		return
	if stage == "check" and data.get("facts"):
		_read_facts(data.facts)
	if data.error:
		_step(data.step)
		_fail(data.error)
	elif stage == "check":
		if not data.done:
			return
		if not data.facts.get("root", true):
			_fail("needs_root")
			return
		_turn("ready")
		if visible:
			_yes.grab_focus()
	elif data.step == "verify" and data.done:
		_turn("done")
		installed.emit(_id)
	else:
		_step(data.step)
		_turn("run")


func _read_facts(facts: Dictionary) -> void:
	_installed = plain(facts.installed) if facts.get("installed") else ""
	_release = plain(facts.get("release", core.api.release()))
	_facts.text = "На сервере %s. " % plain(facts.get("system", "неизвестная система"))
	if _installed.is_empty():
		_facts.text += "Ставится версия %s." % _release
	elif _installed == _release:
		_facts.text += "Установлена версия %s, такая же, как у клиента." % _installed
	else:
		_facts.text += "Установлена версия %s, у клиента %s." % [_installed, _release]


## Сервер проверяет систему и сам, уже после передачи пакета, поэтому назад по списку не возвращаемся.
func _step(name: String) -> void:
	if name == "upload":
		_name_step(UPLOAD)
		name = "download"
	for k in STEPS.size():
		if STEPS[k][0] == name:
			_at = maxi(_at, k)


func _fail(reason: String) -> void:
	_wrong.text = ERRORS.get(reason, plain(reason))
	_turn("failed")
	if visible:
		_yes.grab_focus()


func _process(dt: float) -> void:
	if visible and stage == "run":
		_marks[_at].turn = fposmod(_marks[_at].turn + dt * 5.0, TAU)
		_marks[_at].queue_redraw()
