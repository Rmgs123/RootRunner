extends RefCounted
## Эмоции: из каких частей лица складывается каждая. Части названы в профиле модели, см. MODELS.md.
## Новая эмоция — строка в LIST и рецепт в MIX, модели пересобирать не нужно.

## Порядок и названия для колеса, по девять на страницу.
const LIST := [["smile", "Улыбка"], ["joy", "Радость"], ["laugh", "Смех"], ["wink", "Подмигнуть"], ["surprise", "Удивление"],
	["sad", "Грусть"], ["angry", "Злость"], ["shy", "Смущение"], ["smug", "Самодовольство"],
	["grin", "Ухмылка"], ["tongue", "Показать язык"], ["shock", "Испуг"], ["cry", "Плач"], ["shout", "Крик"],
	["doubt", "Недоверие"], ["worry", "Растерянность"], ["firm", "Решимость"], ["sleepy", "Сонливость"]]
const MIX := {
	"smile": {"eyes_smile": 1.0, "brows_joy": 0.7, "mouth_love": 1.0, "ears_love": 0.6},
	"joy": {"eyes_smile": 0.6, "brows_up": 0.45, "mouth_laugh": 1.0, "ears_joy": 0.6},
	"laugh": {"eyes_joy": 1.0, "brows_joy": 1.0, "mouth_open": 1.0, "ears_joy": 1.0},
	"wink": {"wink": 1.0, "brows_joy": 0.6, "mouth_smirk": 1.0, "ears_up": 0.5},
	"surprise": {"eyes_wide": 1.0, "brows_up": 1.0, "mouth_gasp": 0.8, "ears_up": 1.0},
	"sad": {"eyes_sad": 1.0, "brows_sad": 1.0, "mouth_sad": 1.0, "ears_sad": 0.8},
	"angry": {"eyes_angry": 1.0, "brows_angry": 1.0, "mouth_pout": 1.0, "ears_angry": 1.0},
	"shy": {"eyes_love": 1.0, "eyes_half": 0.35, "brows_love": 1.0, "mouth_worry": 0.5, "ears_down": 0.7},
	"smug": {"eyes_half": 0.45, "brows_smug": 1.0, "mouth_smug": 1.0, "ears_up": 0.6},
	"grin": {"eyes_firm": 0.6, "brows_smug": 0.8, "mouth_grin": 1.0, "ears_alert": 0.4},
	"tongue": {"eyes_joy": 1.0, "brows_joy": 0.8, "mouth_tongue": 1.0, "ears_side": 0.3},
	"shock": {"eyes_shock": 1.0, "brows_worry": 1.0, "mouth_shock": 1.0, "ears_angry": 0.7},
	"cry": {"blink": 1.0, "brows_sad": 1.0, "mouth_worry": 1.0, "ears_sad": 1.0},
	"shout": {"eyes_angry": 1.0, "brows_firm": 1.0, "mouth_shout": 1.0, "ears_angry": 0.8},
	"doubt": {"eyes_flat": 1.0, "brows_flat": 1.0, "mouth_flat": 0.8, "ears_side": 0.6},
	"worry": {"eyes_worry": 1.0, "brows_worry": 1.0, "mouth_worry": 0.7, "ears_down": 0.6},
	"firm": {"eyes_firm": 1.0, "brows_firm": 0.8, "mouth_pout": 0.6, "ears_alert": 0.6},
	"sleepy": {"eyes_half": 1.0, "brows_flat": 0.6, "mouth_talk": 0.35, "ears_down": 1.0},
	"shut": {"blink": 1.0}}
## Сколько секунд держится. Остальные — пока не выбрана другая.
const TIME := {"wink": 1.5}
## Глаза уже закрыты, моргать нечем.
const SHUT := ["blink", "wink", "eyes_joy", "eyes_squint"]
## Скорость перехода: лицо меняется примерно за пятую долю секунды.
const PACE := 13.0


## Части и доли для этого лица. Если у чужой модели вместо частей одно готовое выражение с таким именем, берётся оно.
static func mix(name: String, parts: Dictionary) -> Dictionary:
	if name.is_empty():
		return {}
	if parts.has(name) and name != "wink":
		return {name: 1.0}
	var out := {}
	for part: String in MIX.get(name, {}):
		if parts.has(part) and MIX[name][part] > 0.0:
			out[part] = MIX[name][part]
	return out


static func title(name: String) -> String:
	for item: Array in LIST:
		if item[0] == name:
			return item[1]
	return ""
