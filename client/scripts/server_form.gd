extends "res://scripts/sheet.gd"
## Запись сервера: новая или существующая. Проверяет и хранит её библиотека, форма показывает её ответ у нужного поля.
## Пароля здесь нет: его спрашивают при входе.

signal saved(id: String)
signal access_wanted(id: String)
var access: Button

const Sheet := preload("res://scripts/sheet.gd")
const MOST := 4
const TITLE := 132.0
const WAYS := [["key", "Файл ключа"], ["password", "Пароль"], ["key_on_jump", "Ключ на последнем переходе"]]

var core: RefCounted

var _title: Label
var _name: LineEdit
var _hop: Hop
var _fold: Button
var _far := VBoxContainer.new()
var _jumps: Array[Hop] = []
var _list := VBoxContainer.new()
var _more: Button
var _problem: Label
var _hint: Label
var _id := ""
var _before := ""
var _sure := false


## Поля одного узла: сам сервер или переход к нему.
class Hop extends VBoxContainer:
	signal touched
	## Выбран вход ключом, который лежит на последнем переходе.
	signal far_key

	var host: LineEdit
	var port: LineEdit
	var user: LineEdit
	var key_file: LineEdit
	var auth := "key"

	var _ways := {}
	var _key_row: Control
	var _key_title: Label
	var _pick: Button
	var _note: Label
	var _errors := {}
	var _length := 0

	## last — конечный сервер: только для него ключ может лежать на переходе.
	func _init(last: bool) -> void:
		add_theme_constant_override("separation", 8)
		var line := field("host", "Адрес")
		host = Sheet.edit(line, "server.example.com или user@host:22")
		host.text_changed.connect(_pasted)
		host.focus_exited.connect(_split)
		line.add_child(Sheet._text("Порт", 17, Sheet.SOFT))
		port = Sheet.edit(line)
		port.size_flags_horizontal = Control.SIZE_FILL
		port.custom_minimum_size.x = 92
		port.max_length = 5
		_errors.port = _errors.host
		user = Sheet.edit(field("user", "Пользователь"), "имя на сервере")
		line = Sheet.row(self, 8)
		line.add_child(_caption("Вход"))
		var group := ButtonGroup.new()
		for way: Array in WAYS:
			if way[0] == "key_on_jump" and not last:
				continue
			var one := Sheet.button(line, way[1], func() -> void: choose(way[0]))
			one.toggle_mode = true
			one.button_group = group
			_ways[way[0]] = one
		line = field("key_file", "Файл ключа")
		_key_row = line.get_parent()
		_key_title = line.get_child(0)
		key_file = Sheet.edit(line, "полный путь к закрытому ключу")
		_pick = Sheet.button(line, "Выбрать…", _browse)
		_note = Sheet._text("", 15, Sheet.DIM)
		_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_note.custom_minimum_size.x = 100
		var under := MarginContainer.new()
		under.add_theme_constant_override("margin_left", int(TITLE) + 10)
		under.add_child(_note)
		add_child(under)
		for one: LineEdit in [host, port, user, key_file]:
			one.text_changed.connect(func(_text: String) -> void:
				clear_errors()
				touched.emit())
		put({})

	static func _caption(text: String) -> Label:
		var label := Sheet._text(text, 17, Sheet.SOFT)
		label.custom_minimum_size.x = TITLE
		return label

	## Строка «название — поле» и место для ошибки под ней.
	func field(name: String, title: String) -> HBoxContainer:
		var block := VBoxContainer.new()
		block.add_theme_constant_override("separation", 2)
		add_child(block)
		var line := Sheet.row(block)
		line.add_child(_caption(title))
		var wrong := Sheet._text("", 15, Sheet.STOP)
		wrong.visible = false
		var under := MarginContainer.new()
		under.add_theme_constant_override("margin_left", int(TITLE) + 10)
		under.add_child(wrong)
		block.add_child(under)
		_errors[name] = wrong
		return line

	func put(data: Dictionary) -> void:
		host.text = Sheet.plain(data.get("host", ""))
		port.text = str(int(data.get("port", 22)))
		user.text = Sheet.plain(data.get("user", ""))
		key_file.text = Sheet.plain(data.get("key_file", ""))
		_length = host.text.length()
		clear_errors()
		choose(data.get("auth", "key"), true)

	func read() -> Dictionary:
		return {"host": host.text.strip_edges(), "port": int(port.text) if port.text.is_valid_int() else 0, "user": user.text.strip_edges(), "auth": auth,
			"key_file": "" if auth == "password" else key_file.text.strip_edges()}

	func choose(way: String, quiet := false) -> void:
		auth = way if _ways.has(way) else "key"
		_ways[auth].set_pressed_no_signal(true)
		_key_row.visible = auth != "password"
		_key_title.text = "Файл ключа" if auth == "key" else "Путь к ключу"
		key_file.placeholder_text = "полный путь к закрытому ключу" if auth == "key" else "/home/user/.ssh/id_ed25519"
		_pick.visible = auth == "key"
		_note.text = {"key": "Если ключ защищён фразой, клиент спросит её при входе.", "password": "Пароль не сохраняется. Клиент спросит его при входе.",
			"key_on_jump": "Ключ лежит на последнем промежуточном сервере. Этот сервер видит содержимое сессии."}[auth]
		if not quiet:
			clear_errors()
			touched.emit()
			if auth == "key_on_jump":
				far_key.emit()

	func show_error(name: String, text: String) -> bool:
		if not _errors.has(name):
			return false
		_errors[name].text = text
		_errors[name].visible = true
		(get(name) as LineEdit).grab_focus()
		return true

	func clear_errors() -> void:
		for label: Label in _errors.values():
			label.visible = false

	## Вставленный целиком адрес раскладывается по полям сразу, набранный — когда поле покинули.
	func _pasted(text: String) -> void:
		var jump := text.length() - _length
		_length = text.length()
		if jump > 1:
			_split()

	func _split() -> void:
		var parts := address(host.text)
		if parts.host == host.text:
			return
		host.text = parts.host
		host.caret_column = host.text.length()
		_length = host.text.length()
		if parts.user:
			user.text = parts.user
		if parts.port:
			port.text = parts.port
		touched.emit()

	func _browse() -> void:
		var from := key_file.text.get_base_dir() if key_file.text else keys_folder()
		if not DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
			return
		DisplayServer.file_dialog_show("Файл закрытого ключа", from, "", true, DisplayServer.FILE_DIALOG_MODE_OPEN_FILE, PackedStringArray(), func(done: bool, paths: PackedStringArray, _filter: int) -> void:
			if done and paths:
				key_file.text = paths[0]
				clear_errors()
				touched.emit()
				key_file.grab_focus())

	static func keys_folder() -> String:
		return OS.get_environment("USERPROFILE" if OS.has_feature("windows") else "HOME").path_join(".ssh")

	## user@host:port, ssh://…, [IPv6]:port и строка команды ssh → части. Пароль из адреса отбрасывается.
	static func address(text: String) -> Dictionary:
		var out := {"user": "", "host": Sheet.plain(text), "port": ""}
		var rest: String = out.host.trim_prefix("ssh://").trim_suffix("/")
		var words := rest.split(" ", false)
		if words.size() > 1 and words[0] == "ssh":
			rest = ""
			var k := 1
			while k < words.size():
				if words[k] in ["-p", "-l"] and k + 1 < words.size():
					out["port" if words[k] == "-p" else "user"] = words[k + 1]
					k += 1
				elif not words[k].begins_with("-"):
					rest = words[k]
				k += 1
		var at := rest.rfind("@")
		if at >= 0:
			out.user = rest.left(at).get_slice(":", 0)
			rest = rest.substr(at + 1)
		if rest.begins_with("[") and rest.contains("]"):
			var tail := rest.get_slice("]", 1)
			rest = rest.substr(1).get_slice("]", 0)
			if tail.begins_with(":"):
				out.port = tail.substr(1)
		elif rest.count(":") == 1:
			out.port = rest.get_slice(":", 1)
			rest = rest.get_slice(":", 0)
		if rest.is_empty() or (out.port and not out.port.is_valid_int()):
			return {"user": "", "host": text, "port": ""}
		out.host = rest
		return out


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 800)
	_title = _text("", 26, INK)
	column.add_child(_title)
	var form := VBoxContainer.new()
	form.add_theme_constant_override("separation", 10)
	_hop = Hop.new(true)
	var line := row(form)
	line.add_child(Hop._caption("Название"))
	_name = edit(line, "как показать в списке и на портале")
	_name.max_length = 80
	form.add_child(_hop)
	form.add_child(gap(2))
	_fold = button(form, "", func() -> void:
		_far.visible = not _far.visible
		if _far.visible and _jumps.is_empty():
			_add({})
		_caption())
	_fold.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_far.add_theme_constant_override("separation", 10)
	form.add_child(_far)
	Sheet.line(_far, 15, DIM, "Клиент пройдёт их по порядку сверху вниз и с последнего попадёт на сервер.")
	_list.add_theme_constant_override("separation", 10)
	_far.add_child(_list)
	_more = button(_far, "+ Ещё один переход", func() -> void: _add({}).host.grab_focus())
	_more.size_flags_horizontal = SIZE_SHRINK_BEGIN
	# Поля не прижаты к полосе прокрутки.
	var inset := MarginContainer.new()
	inset.add_theme_constant_override("margin_right", 14)
	inset.add_child(form)
	scroll(column, inset, 610.0)
	_problem = Sheet.line(column, 16, STOP)
	var last := row(column)
	button(last, "Сохранить", _save)
	button(last, "Отмена", _back)
	access = button(last, "Доступ ИИ…", func() -> void: access_wanted.emit(_id))
	access.visible = false
	_hint = _text("", 15, SOFT)
	_hint.size_flags_horizontal = SIZE_EXPAND_FILL
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	last.add_child(_hint)
	_hop.touched.connect(_touched)
	_hop.far_key.connect(func() -> void:
		_far.visible = true
		if _jumps.is_empty():
			_add({})
		_caption())
	_name.text_changed.connect(func(_text: String) -> void: _touched())
	for one: LineEdit in [_name, _hop.host, _hop.port, _hop.user, _hop.key_file]:
		one.text_submitted.connect(func(_text: String) -> void: _save())


## record — запись библиотеки. Пустая — новый сервер.
func edit_record(record := {}) -> void:
	_id = record.get("id", "")
	access.visible = not _id.is_empty() and access_wanted.has_connections()
	_title.text = "Изменить сервер" if _id else "Новый сервер"
	_name.text = plain(record.get("name", ""))
	_hop.put(record)
	if _id.is_empty() and core.live:
		for name: String in ["id_ed25519", "id_ecdsa", "id_rsa"]:
			if FileAccess.file_exists(Hop.keys_folder().path_join(name)):
				_hop.key_file.text = Hop.keys_folder().path_join(name)
				break
	for jump in _jumps:
		_list.remove_child(jump)
		jump.queue_free()
	_jumps.clear()
	for node: Dictionary in record.get("via", []):
		_add(node)
	_far.visible = not _jumps.is_empty()
	_caption()
	_before = JSON.stringify(_read())
	_touched()
	open(true)
	(_hop.host if _id.is_empty() else _name).grab_focus()


func _add(node: Dictionary) -> Hop:
	var jump := Hop.new(false)
	var line := Sheet.row(jump)
	jump.move_child(line, 0)
	var number := _text("", 17, AMBER)
	number.name = "Number"
	number.size_flags_horizontal = SIZE_EXPAND_FILL
	line.add_child(number)
	button(line, "Убрать", func() -> void:
		_jumps.erase(jump)
		_list.remove_child(jump)
		jump.queue_free()
		_caption()
		_touched()
		_fold.grab_focus())
	jump.set_meta("number", number)
	_list.add_child(jump)
	_jumps.append(jump)
	jump.put(node)
	jump.touched.connect(_touched)
	for one: LineEdit in [jump.host, jump.port, jump.user, jump.key_file]:
		one.text_submitted.connect(func(_text: String) -> void: _save())
	_caption()
	return jump


func _caption() -> void:
	for k in _jumps.size():
		_jumps[k].get_meta("number").text = "Переход %d%s" % [k + 1, " · первый от вашего компьютера" if k == 0 else ""]
	_fold.text = "%s   Через другие серверы: %s" % ["▾" if _far.visible else "▸", str(_jumps.size()) if _jumps else "нет"]
	_more.visible = _jumps.size() < MOST


func _touched() -> void:
	_sure = false
	_problem.visible = false
	_hint.text = "Tab  следующее поле    Enter  сохранить    Esc  закрыть"
	_hint.add_theme_color_override("font_color", SOFT)


func _read() -> Dictionary:
	var out := _hop.read()
	out.name = _name.text.strip_edges()
	out.via = _jumps.map(func(jump: Hop) -> Dictionary: return jump.read())
	return out


func _save() -> void:
	for hop: Hop in [_hop] + _jumps:
		hop._split()
		hop.clear_errors()
	_touched()
	var data := _read()
	if data.name.is_empty():
		data.name = data.host
	if _id:
		data.id = _id
	var answer: Dictionary = core.api.save_profile(data)
	if answer.has("id"):
		open(false)
		saved.emit(answer.id)
		return
	var hop := int(answer.get("hop", 0))
	var words := plain(answer.get("error", "Запись не сохранена"))
	if hop > 0:
		_far.visible = true
		_caption()
	var target: Hop = _hop if hop == 0 or hop > _jumps.size() else _jumps[hop - 1]
	if answer.get("field") == "name":
		_name.grab_focus()
	if not target.show_error(answer.get("field", ""), words):
		_problem.text = words
		_problem.visible = true


## Несохранённый ввод не пропадает от одного случайного нажатия.
func _back() -> void:
	if _sure or JSON.stringify(_read()) == _before:
		open(false)
		return
	_sure = true
	_hint.text = "Есть несохранённые изменения. Esc ещё раз — закрыть без них."
	_hint.add_theme_color_override("font_color", STOP)
