extends RefCounted
## Другие участники на сервере: как вас видят и какими словами о них сказать.
## Имя и цвет куртки хранятся на этом компьютере. Учётную запись подтверждает сервер, задать её здесь нельзя.

const NeutralBody := preload("res://scripts/avatar/neutral_body.gd")
const Hub := preload("res://scripts/hub.gd")

const LONGEST := 32
## По сети идёт номер, поэтому порядок не меняется: новые цвета добавляются в конец.
const COLOURS := [["Синяя", NeutralBody.JACKET], ["Рыжая", Color(0.62, 0.30, 0.16)], ["Зелёная", Color(0.16, 0.36, 0.24)], ["Бордовая", Color(0.42, 0.13, 0.17)],
	["Бирюзовая", Color(0.10, 0.40, 0.43)], ["Горчичная", Color(0.60, 0.46, 0.14)], ["Сиреневая", Color(0.37, 0.27, 0.52)], ["Светлая", Color(0.62, 0.64, 0.66)]]

## Проверки подставляют свой файл, чтобы не трогать выбор пользователя.
static var path := "user://people.cfg"


## {name, tint}. Пустое имя: другие видят учётную запись.
static func saved() -> Dictionary:
	var file := ConfigFile.new()
	file.load(path)
	return {"name": neat(str(file.get_value("me", "name", ""))), "tint": clampi(int(file.get_value("me", "tint", 0)), 0, COLOURS.size() - 1)}


static func keep(name: String, tint: int) -> void:
	var file := ConfigFile.new()
	file.set_value("me", "name", neat(name))
	file.set_value("me", "tint", tint)
	file.save(path)


## Имя без невидимых знаков: такое же правило у агента.
static func neat(name: String) -> String:
	return Hub.clean({"text": name}, "text").left(LONGEST).strip_edges()


static func colour(tint: int) -> Color:
	return COLOURS[posmod(tint, COLOURS.size())][1]


static func title(person: Dictionary) -> String:
	var name := neat(str(person.get("name", "")))
	return name if name else account(person)


static func account(person: Dictionary) -> String:
	return Hub.clean(person, "account")


static func where(person: Dictionary) -> String:
	var place: String = person.get("place", "")
	if place.begins_with("project:"):
		return "в комнате проекта " + Hub.clean({"text": place.trim_prefix("project:")}, "text")
	return {"lobby": "в вестибюле", "server": "на инженерном этаже"}.get(place, "не в комнатах сервера")


static func doing(person: Dictionary) -> String:
	if person.get("quiet", false):
		return "нет вестей, связь могла прерваться"
	return "работает в терминале" if person.get("terminal", false) else ""
