extends "res://scripts/sheet.gd"
## Кто сейчас на сервере и кому открыт его мир. Список людей виден каждому участнику.
## Доступ меняет тот, у кого на сервере есть root или sudo без пароля. Учётные записи RootRunner не создаёт и не удаляет.

## Пойти в комнату, где находится человек.
signal follow(place: String, project: String)

const People := preload("res://scripts/people.gd")
const ROLES := {"editor": "редактор", "viewer": "зритель", "": "доступа нет"}
const ERRORS := {
	"needs_root": "Доступом управляет root или пользователь с sudo без пароля. У вашей учётной записи этого права нет.",
	"no_account": "Такой учётной записи на сервере нет, или ей запрещён вход.",
	"yourself": "Свой доступ отсюда не меняют: иначе можно остаться снаружи.",
	"not_ready": "Сейчас соединение этого не позволяет. Войдите на сервер заново.",
	"service": "Служба агента не ответила. Доступ не изменился.",
	"busy": "На этом сервере идёт работа с пакетом RootRunner. Дождитесь её конца и повторите.",
	"channel": "Сервер не дал открыть ещё один канал. Закройте лишние терминалы и повторите.",
	"link_lost": "Связи с сервером нет. Откройте список ещё раз после входа, чтобы узнать, изменился ли доступ.",
	"interrupted": "Связь прервалась раньше, чем пришёл итог. Откройте список ещё раз, чтобы узнать, изменился ли доступ.",
	"timeout": "Сервер не ответил вовремя. Откройте список ещё раз, чтобы узнать, изменился ли доступ.",
	"failed": "Команда на сервере не выполнилась. Доступ не изменился.",
}

var core: RefCounted

var _record := {}
## Комната игрока словом протокола: к тем, кто рядом, идти не нужно.
var _here := ""
var _where: Label
var _title: Label
var _note: Label
var _rows := VBoxContainer.new()
var _problem: Label
var _access: Button
var _refresh_list: Button
var _back_to: Button
## Открыта страница доступа, а не список людей.
var _managing := false
var _accounts: Variant = null
## Ждём ответа сервера: номер учётной записи, −1 — чтение списка, null — ничего не ждём.
var _waits: Variant = null
## Кого готовы лишить доступа: нужно второе нажатие.
var _sure := -1
var _shown := ""


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 760)
	_title = _text("", 26, INK)
	column.add_child(_title)
	_where = line(column, 18, GO)
	_note = line(column, 16, SOFT)
	_rows.add_theme_constant_override("separation", 6)
	scroll(column, _rows, 420.0)
	_problem = line(column, 17, STOP)
	var last := row(column)
	_access = button(last, "Пригласить или изменить доступ", _manage)
	_refresh_list = button(last, "Обновить", _ask)
	_back_to = button(last, "К списку людей", _people)
	button(last, "Закрыть", open.bind(false))
	core.people_changed.connect(func(id: String) -> void:
		if visible and not _managing and id == _record.get("id", ""):
			_show_people())
	core.accounts_changed.connect(_on_accounts)
	core.lost.connect(func(id: String) -> void:
		if id == _record.get("id", "") and _waits != null:
			_waits = null
			_fail("link_lost"))


## record — сервер, на котором находится игрок, here — его комната.
func show_people(record: Dictionary, here: String) -> void:
	_record = record
	_here = here
	_where.text = "%s · %s" % [plain(record.get("name", "")), plain(record.get("address", ""))]
	_people()
	open(true)
	_access.grab_focus()


func _page(managing: bool) -> void:
	_managing = managing
	_title.text = "Кому открыт мир сервера" if managing else "Кто здесь"
	_access.visible = not managing
	_refresh_list.visible = managing
	_back_to.visible = managing
	_problem.visible = false
	_shown = ""
	_sure = -1


func _people() -> void:
	_page(false)
	_show_people()


## Повторные вести о движении строк не перестраивают: выбранная кнопка не теряет фокус.
func _show_people() -> void:
	var now: Dictionary = core.api.people(_record.id)
	_note.text = {"fresh": "Видны комната и факт работы в терминале. Текст терминала видят, только если вы сами показали экран.", "": "Ждём сведений от сервера…",
		"lost": "Сведения не обновляются: связь с агентом прервалась. Ниже то, что было известно.", "denied": "Доступ к общему миру этого сервера закрыт.",
		"full": "На сервере уже наибольшее число участников, список недоступен."}.get(now.state, "")
	var list: Array = now.people if now.state in ["fresh", "lost"] else []
	list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.you and not b.you if a.you != b.you else People.title(a).naturalnocasecmp_to(People.title(b)) < 0)
	var rows := list.map(func(person: Dictionary) -> Array: return [People.title(person) + (" · это вы" if person.you else ""),
		" · ".join(["вход: " + People.account(person), People.where(person), People.doing(person)].filter(func(word: String) -> bool: return word != "")),
		person.tint, person.place if not person.you and person.place != _here else ""])
	var said := str(rows)
	if said == _shown:
		return
	_shown = said
	_clear()
	for item: Array in rows:
		var strip := _card(People.colour(item[2]), item[0], item[1])
		if item[3]:
			button(strip, "Пойти туда", func() -> void:
				open(false)
				follow.emit((item[3] as String).get_slice(":", 0), (item[3] as String).get_slice(":", 1) if item[3].contains(":") else ""))
	if visible and get_viewport().gui_get_focus_owner() == null:
		_access.grab_focus()


func _clear() -> void:
	for node in _rows.get_children():
		_rows.remove_child(node)
		node.queue_free()


func _card(color: Color, title: String, note: String) -> HBoxContainer:
	var card := PanelContainer.new()
	mark(card, false)
	(card.get_theme_stylebox("panel") as StyleBoxFlat).border_color = color.lightened(0.15)
	_rows.add_child(card)
	var strip := row(card)
	var words := VBoxContainer.new()
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.add_theme_constant_override("separation", 1)
	strip.add_child(words)
	line(words, 19, INK, title)
	line(words, 15, SOFT, note)
	return strip


func _manage() -> void:
	_page(true)
	_accounts = null
	_clear()
	_ask()
	_refresh_list.grab_focus()


func _ask() -> void:
	if _waits != null:
		return
	_waits = -1
	_problem.visible = false
	_show_accounts()
	core.api.accounts(_record.id)


func _change(uid: int, role: String) -> void:
	if _waits != null:
		return
	if role.is_empty() and _sure != uid:
		_sure = uid
		_show_accounts()
		return
	_waits = uid
	_sure = -1
	_problem.visible = false
	_show_accounts()
	core.api.set_access(_record.id, uid, role)


func _fail(reason: String) -> void:
	_problem.text = ERRORS.get(reason, "Доступ не изменился: %s" % plain(reason))
	_problem.visible = true
	_show_accounts()


func _on_accounts(data: Dictionary) -> void:
	if data.id != _record.get("id", "") or _waits == null or data.uid != _waits:
		return
	_waits = null
	var before: Variant = _accounts
	if data.list is Array:
		_accounts = data.list
	if data.error:
		_fail(data.error)
		return
	_show_accounts()
	if data.uid >= 0 and before is Array:
		for item: Dictionary in _accounts:
			if item.uid == data.uid:
				_note.text = _told(plain(item.name), item.role)


## Что теперь делать приглашённому: сервер показывает мир только новым входам.
func _told(name: String, role: String) -> String:
	if role.is_empty():
		return "%s больше не видит мир этого сервера. Вход по SSH и файлы остались как были." % name
	var address: String = plain(_record.get("address", "")).get_slice("@", 1)
	return "Готово: %s — %s. Человек добавляет в RootRunner сервер %s, пользователь %s, и входит своим ключом. Если вход уже открыт, нужно выйти и войти заново." % [name, ROLES[role], address, name]


func _show_accounts() -> void:
	if not _managing:
		return
	var focus := get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	var kept := focus.name if focus and _rows.is_ancestor_of(focus) else &""
	_clear()
	_refresh_list.disabled = _waits != null
	if _accounts == null:
		_note.text = "Читаем учётные записи сервера…" if _waits != null else ""
	else:
		_note.text = ("Меняем доступ…" if _waits != null and _waits >= 0 else "Редактор меняет список проектов, зритель только смотрит. Терминалы и файлы у каждого под его учётной записью.") \
			+ "\nНужного человека нет в списке? Сначала заведите ему учётную запись: sudo adduser ИМЯ"
	for item: Dictionary in _accounts if _accounts is Array else []:
		var name := plain(item.name)
		var strip := _card(GO if item.role else Color(0.10, 0.12, 0.15), name if name else "учётная запись удалена, номер %d" % item.uid, ROLES.get(item.role, "") + (" · это вы" if item.you else ""))
		if item.you:
			continue
		var add := func(words: String, role: String) -> void:
			var one := button(strip, words, _change.bind(item.uid, role))
			one.name = "Access%d%s" % [item.uid, role]
			one.disabled = _waits != null
		if item.role.is_empty():
			add.call("Пригласить", "editor")
			add.call("Только смотреть", "viewer")
		else:
			if name:
				add.call("Сделать зрителем" if item.role == "editor" else "Сделать редактором", "viewer" if item.role == "editor" else "editor")
			add.call("Точно забрать?" if _sure == item.uid else "Забрать доступ", "")
	if kept:
		var same := _rows.find_child(kept, true, false) as Button
		if same and not same.disabled:
			same.grab_focus()
	if visible and (get_viewport().gui_get_focus_owner() == null):
		(_back_to if _refresh_list.disabled else _refresh_list).grab_focus()


func _back() -> void:
	if _managing:
		_people()
		_access.grab_focus()
	else:
		open(false)


func _input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.is_action_pressed("people"):
		get_viewport().set_input_as_handled()
		open(false)
		return
	super(event)
