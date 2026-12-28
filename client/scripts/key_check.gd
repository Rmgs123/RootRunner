extends "res://scripts/sheet.gd"
## Знакомство с ключом сервера. Сохраняет его только человек, по умолчанию вход останавливается.
## Изменившийся ключ показан тревожно, вместе с прежним, и заменяется только после набранного слова.

## Ключ сохранён, вход можно продолжать.
signal trusted(id: String)
signal refused(id: String)

const Page := preload("res://scripts/page.gd")
const WORD := "заменить"
const ALARM := Color(1.0, 0.36, 0.28)

var core: RefCounted
var data := {}

var _title: Label
var _where: Label
var _what: Label
var _now: Label
var _now_title: Label
var _old: Label
var _old_box: Control
var _how: Label
var _ask: Control
var _word: LineEdit
var _yes: Button
var _no: Button
var _note: Label


func setup(who: Node, source: RefCounted) -> void:
	core = source
	_frame(who, 760)
	_title = line(column, 26, INK)
	_where = line(column, 20, INK)
	_what = line(column, 17, SOFT)
	var box := _print_box("Ключ, который показал сервер")
	_now_title = box[0]
	_now = box[1]
	box = _print_box("Ключ, который вы сохранили раньше")
	_old = box[1]
	_old_box = _old.get_parent().get_parent()
	_how = line(column, 17, SOFT)
	_ask = VBoxContainer.new()
	column.add_child(_ask)
	line(_ask, 17, INK, "Чтобы заменить сохранённый ключ, наберите слово «%s»." % WORD)
	_word = edit(_ask)
	_word.text_changed.connect(func(_text: String) -> void: _yes.disabled = not _agreed())
	_word.text_submitted.connect(func(_text: String) -> void: _accept())
	_note = line(column, 16, STOP)
	var last := row(column)
	_no = button(last, "Отмена", _back)
	_yes = button(last, "", _accept)
	button(last, "Скопировать отпечаток", func() -> void:
		DisplayServer.clipboard_set(plain(data.fingerprint))
		_note.text = "Отпечаток скопирован."
		_note.visible = true)


func _print_box(title: String) -> Array[Label]:
	var card := PanelContainer.new()
	card.add_theme_stylebox_override("panel", _box(Color(0.012, 0.017, 0.024), 6, 14))
	column.add_child(card)
	var inner := VBoxContainer.new()
	card.add_child(inner)
	var head := line(inner, 15, DIM, title)
	var value := line(inner, 23, INK)
	value.add_theme_font_override("font", Page.mono())
	return [head, value]


## SHA256:abcd… группами по четыре знака: так их легче сравнивать глазами и вслух.
static func groups(fingerprint: String) -> String:
	var clean := plain(fingerprint)
	var body := clean.get_slice(":", 1) if clean.contains(":") else clean
	var parts := PackedStringArray()
	for k in range(0, body.length(), 4):
		parts.append(body.substr(k, 4))
	return (clean.get_slice(":", 0) + "\n" if clean.contains(":") else "") + "  ".join(parts)


func changed() -> bool:
	return str(data.get("saved", "")) != ""


## name — имя записи, answer — событие host_key.
func show_key(name: String, answer: Dictionary) -> void:
	data = answer
	var alarm := changed()
	panel.add_theme_stylebox_override("panel", _alarm_box() if alarm else _box(BACK, 8, 22))
	_title.text = "Внимание: ключ сервера изменился" if alarm else "Первая встреча с сервером"
	_title.add_theme_color_override("font_color", ALARM if alarm else INK)
	var hop := int(data.get("hop", 0))
	_where.text = "%s · %s" % [plain(name), plain(data.get("node", ""))]
	_what.text = ("Промежуточный сервер, переход %d. " % hop if hop else "") + (
		"Сервер показал не тот ключ, который вы сохранили. Так бывает после переустановки системы — или когда вместо вашего сервера отвечает чужой. Вход остановлен, пароль и ключ никуда не отправлены." if alarm
		else "Ключ этого сервера ещё не сохранён. Сверьте его один раз: дальше клиент сам заметит подмену.")
	var kind := plain(data.get("algorithm", ""))
	_now_title.text = "Ключ, который показал сервер сейчас · %s" % kind
	_now.text = groups(data.fingerprint)
	_now.add_theme_color_override("font_color", ALARM if alarm else INK)
	_old_box.visible = alarm
	_old.text = groups(data.get("saved", ""))
	var file := "ed25519" if kind.contains("ed25519") else ("ecdsa" if kind.contains("ecdsa") else "rsa")
	_how.text = ("Узнайте у владельца сервера, менялся ли ключ, и сверьте новый отпечаток. Если не уверены — остановитесь." if alarm
		else "Как сверить: попросите отпечаток у владельца сервера или откройте консоль в панели хостинга и выполните там\nssh-keygen -lf /etc/ssh/ssh_host_%s_key.pub\nСовпасть должны все знаки." % file)
	_ask.visible = alarm
	_word.text = ""
	_yes.text = "Заменить ключ и войти" if alarm else "Совпадает, сохранить"
	_yes.disabled = alarm
	_no.text = "Остановиться" if alarm else "Отмена"
	_note.visible = false
	open(true)
	# Случайный Enter не должен сохранить ключ.
	_no.grab_focus()


static func _alarm_box() -> StyleBoxFlat:
	var box := _box(Color(0.13, 0.030, 0.026, 0.97), 8, 22)
	box.set_border_width_all(3)
	box.border_color = ALARM
	return box


func _agreed() -> bool:
	return not changed() or _word.text.strip_edges().to_lower() == WORD


func _accept() -> void:
	if not _agreed():
		return
	if not core.api.trust_host_key(data.id, int(data.get("hop", 0)), data.fingerprint):
		_note.text = "Ключ не сохранён: сервер успел показать другой. Остановитесь и начните вход заново."
		_note.visible = true
		_no.grab_focus()
		return
	open(false)
	trusted.emit(data.id)


func _back() -> void:
	open(false)
	refused.emit(data.id)
