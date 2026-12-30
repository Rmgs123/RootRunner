extends "res://scripts/sheet.gd"
## Пароль или фраза ключа на одну попытку входа. Не сохраняется и не попадает в журнал, поле очищается сразу после отправки.

## Значение живёт только в этом вызове.
signal given(text: String)
signal refused

var _title: Label
var _who: Label
var _why: Label
var _wrong: Label
var _strip: HBoxContainer
var _field: LineEdit
var _yes: Button


func setup(who: Node) -> void:
	_frame(who, 560)
	_title = line(column, 26, INK)
	_who = line(column, 20, GO)
	_why = line(column, 16, SOFT)
	_wrong = line(column, 17, STOP)
	_strip = row(column)
	var eye := button(_strip, "Показать, пока нажато", func() -> void: pass)
	eye.button_down.connect(_reveal.bind(true))
	eye.button_up.connect(_reveal.bind(false))
	eye.focus_exited.connect(_reveal.bind(false))
	var last := row(column)
	_yes = primary(button(last, "Войти", _send))
	button(last, "Отмена", _back)


## node — user@host:port, what — password или passphrase, wrong — прошлый ответ не подошёл.
func ask(name: String, node: String, what: String, hop := 0, wrong := false) -> void:
	var phrase := what == "passphrase"
	_title.text = "Фраза ключа" if phrase else "Пароль"
	_who.text = plain(node)
	_why.text = ("%s%s На диск не записывается, действует до отключения. Если сервер открыт для ИИ — до закрытия доступа или выхода из программы." % [
		"Файл ключа для этого входа защищён фразой. Она остаётся на вашем компьютере." if phrase else "Сервер «%s» просит пароль этого пользователя." % plain(name),
		" Это промежуточный сервер, переход %d." % hop if hop else ""])
	_wrong.text = "Фраза не подошла. Проверьте раскладку и Caps Lock." if phrase else "Сервер не принял пароль. Проверьте раскладку и Caps Lock."
	_wrong.visible = wrong
	_wipe()
	_field = edit(_strip)
	_strip.move_child(_field, 0)
	_field.secret = true
	_field.secret_character = "•"
	_field.context_menu_enabled = false
	_field.text_changed.connect(func(text: String) -> void: _yes.disabled = text.is_empty())
	_field.text_submitted.connect(func(_text: String) -> void: _send())
	open(true)
	_field.grab_focus()


func _send() -> void:
	if _field == null or _field.text.is_empty():
		return
	var text := _field.text
	open(false)
	given.emit(text)


func _reveal(value: bool) -> void:
	if _field:
		_field.secret = not value


## Поле удаляется целиком: иначе набранное вернулось бы через отмену ввода.
func _wipe() -> void:
	_yes.disabled = true
	if _field:
		_field.text = ""
		_strip.remove_child(_field)
		_field.queue_free()
		_field = null


func _leaving() -> void:
	_wipe()


func _back() -> void:
	open(false)
	refused.emit()
