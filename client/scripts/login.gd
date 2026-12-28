extends RefCounted
## Что при входе решает человек: ключ сервера, пароль и фраза ключа. Сам вход и секреты попытки ведёт link.gd.
## Ответ библиотеки разбирается, только если он относится к текущей попытке.

const Hub := preload("res://scripts/hub.gd")
const Link := preload("res://scripts/link.gd")
const KeyCheck := preload("res://scripts/key_check.gd")
const SecretPrompt := preload("res://scripts/secret_prompt.gd")
const KEYS := ["unknown_host_key", "changed_host_key"]

## Короткое сообщение внизу экрана.
signal said(text: String)

var core: RefCounted
var link: Link
var hub: Hub
var key: KeyCheck
var secret: SecretPrompt

var _hop := 0
## Попытка, для которой узнаём ключ, и та, для которой его уже спрашивали сами.
var _serial := -1
var _seen := -1


func setup(source: RefCounted, state: Link, records: Hub, key_sheet: KeyCheck, secret_sheet: SecretPrompt) -> void:
	core = source
	link = state
	hub = records
	key = key_sheet
	secret = secret_sheet
	core.host_key.connect(_on_key)
	link.changed.connect(_on_link)
	if link.has_signal("secret_needed"):
		link.connect("secret_needed", _on_secret)
	key.trusted.connect(func(_id: String) -> void: _resume())
	key.refused.connect(func(_id: String) -> void: _stop("Вход отменён, ключ сервера не сохранён"))
	secret.given.connect(func(text: String) -> void: link.call("answer", _hop, text))
	secret.refused.connect(func() -> void: _stop("Вход отменён"))


## Незнакомый ключ показывается сразу. Изменившийся — только по просьбе из панели подключения.
func _on_link() -> void:
	if core.live and link.refused() and link.reason == KEYS[0] and _seen != link.serial:
		_seen = link.serial
		check_key.call_deferred()


## Узнать ключ сервера и показать его для сверки.
func check_key() -> void:
	if not link.refused() or not link.reason in KEYS or _serial == link.serial:
		return
	_serial = link.serial
	link.ask_host_key()


func _on_key(data: Dictionary) -> void:
	if data.id != link.target or _serial != link.serial:
		return
	_serial = -1
	if data.error and link.key_failed(data):
		return
	if data.error:
		said.emit("Ключ сервера не получен: %s" % str(Link.REASONS.get(data.error, ["нет ответа"])[0]).to_lower())
	elif str(data.fingerprint).is_empty():
		_resume()
	else:
		key.show_key(_name(), data)


func _on_secret(data: Dictionary) -> void:
	if data.id != link.target:
		return
	_hop = int(data.get("hop", 0))
	secret.ask(_name(), data.get("node", ""), data.get("what", "password"), _hop, data.get("wrong", false))


func _name() -> String:
	return hub.find(link.target).get("name", "")


## Повторить вход к той же цели после исправления причины.
func again() -> void:
	_serial = -1
	if link.has_method("again"):
		link.call("again")
	else:
		link.phase = ""
		link.request(link.target)


func _resume() -> void:
	_serial = -1
	link.resume()


func _stop(words: String) -> void:
	_serial = -1
	link.cancel()
	said.emit(words)
