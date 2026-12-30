extends RefCounted
## Клавиши мира: какие есть, какие выбрал пользователь и как их назвать в подсказке.
## Сами действия описаны в project.godot. Хранится только то, что изменено.

const LIST := [["move_forward", "Идти вперёд"], ["move_back", "Идти назад"], ["move_left", "Идти влево"], ["move_right", "Идти вправо"],
	["move_fast", "Бег"], ["crouch", "Присесть"], ["sit", "Сесть или встать"], ["interact", "Действие рядом"], ["toggle_view", "Первое или третье лицо"],
	["gestures", "Колесо действий"], ["moods", "Колесо эмоций"], ["server_list", "Список серверов"], ["places", "Куда пойти"], ["go_home", "Домой"],
	["tablet", "Планшет"], ["files", "Файлы"], ["people", "Кто на сервере"], ["build", "Расставить предметы"], ["inventory", "Инвентарь"], ["cycle_graphics", "Графика"], ["toggle_hints", "Подсказки, справочник"]]
## Работают и во время набора текста, поэтому буквы им не подходят.
const ALWAYS := ["cycle_graphics", "toggle_hints"]
## Заняты самой программой: выход, подтверждение, списки, взгляд, быстрые действия 1–9, сочетания экрана.
const TAKEN := [KEY_ESCAPE, KEY_ENTER, KEY_KP_ENTER, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9,
	KEY_U, KEY_ALT, KEY_META, KEY_MENU, KEY_BACKSPACE, KEY_DELETE, KEY_CAPSLOCK, KEY_NUMLOCK, KEY_SCROLLLOCK, KEY_PRINT, KEY_PAUSE]
const NAMES := {KEY_CTRL: "Ctrl", KEY_SPACE: "Пробел", KEY_PAGEUP: "PageUp", KEY_PAGEDOWN: "PageDown", KEY_COMMA: ",", KEY_PERIOD: ".", KEY_SLASH: "/", KEY_BACKSLASH: "\\",
	KEY_SEMICOLON: ";", KEY_APOSTROPHE: "'", KEY_BRACKETLEFT: "[", KEY_BRACKETRIGHT: "]", KEY_MINUS: "−", KEY_EQUAL: "=", KEY_QUOTELEFT: "`"}

## Проверки подставляют свой файл, чтобы не трогать выбор пользователя.
static var path := "user://keys.cfg"


static func title(action: String) -> String:
	for item: Array in LIST:
		if item[0] == action:
			return item[1]
	return action


static func code(action: String) -> Key:
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			return event.physical_keycode
	return KEY_NONE


## Подпись клавиши по её месту: раскладка на неё не влияет.
static func name_of(action: String) -> String:
	return label(code(action))


static func label(key: Key) -> String:
	return NAMES.get(key, OS.get_keycode_string(key))


static func usual(action: String) -> Key:
	for event: InputEvent in ProjectSettings.get_setting("input/" + action).events:
		if event is InputEventKey:
			return event.physical_keycode
	return KEY_NONE


## Почему клавишу нельзя отдать действию. Пустая строка — можно.
static func why_not(action: String, key: Key) -> String:
	if key == KEY_NONE:
		return "Эта клавиша не распознана"
	if key in TAKEN:
		return "%s занята самой программой" % label(key)
	if action in ALWAYS and (key < KEY_F1 or key > KEY_F12):
		return "«%s» работает и во время набора текста, поэтому здесь подходят только F1–F12" % title(action)
	return ""


## Назначает клавишу. Прежний хозяин получает взамен освободившуюся. Возвращает {ok, text}.
static func assign(action: String, key: Key) -> Dictionary:
	var why := why_not(action, key)
	if why:
		return {"ok": false, "text": why}
	var before := code(action)
	if before == key:
		return {"ok": true, "text": "Клавиша та же: %s" % label(key)}
	var text := "%s: теперь %s" % [title(action), label(key)]
	for item: Array in LIST:
		if item[0] != action and code(item[0]) == key:
			why = why_not(item[0], before)
			if why:
				return {"ok": false, "text": "%s занята: %s. Поменять их местами нельзя" % [label(key), item[1]]}
			_put(item[0], before)
			text += ". «%s» переехало на %s" % [item[1], label(before)]
			break
	_put(action, key)
	_save()
	return {"ok": true, "text": text}


static func reset() -> void:
	for item: Array in LIST:
		_put(item[0], usual(item[0]))
	_save()


static func changed() -> bool:
	return LIST.any(func(item: Array) -> bool: return code(item[0]) != usual(item[0]))


## Читает выбор пользователя. Испорченный или неоднозначный файл не оставит без управления: тогда действуют обычные клавиши.
static func restore() -> void:
	var file := ConfigFile.new()
	var chosen := {}
	var read := file.load(path) == OK
	for item: Array in LIST:
		var key: Variant = file.get_value("keys", item[0], 0) if read else 0
		chosen[item[0]] = int(key) if key is int and why_not(item[0], key).is_empty() else int(usual(item[0]))
	var seen := {}
	for key: int in chosen.values():
		seen[key] = true
	for item: Array in LIST:
		_put(item[0], (chosen[item[0]] if seen.size() == LIST.size() else int(usual(item[0]))) as Key)


static func _put(action: String, key: Key) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = key
	event.device = -1
	InputMap.action_erase_events(action)
	InputMap.action_add_event(action, event)


static func _save() -> void:
	var file := ConfigFile.new()
	for item: Array in LIST:
		if code(item[0]) != usual(item[0]):
			file.set_value("keys", item[0], int(code(item[0])))
	file.save(path)
