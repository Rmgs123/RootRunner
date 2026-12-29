extends RefCounted
## Персонажи на этом компьютере. Папка устроена так: <папка>/<персонаж>/<скин>/profile.json.
## Файлы остаются у пользователя, в проект они не попадают. Папка и выбор запоминаются в настройках клиента.

const SCHEMA := "rootrunner.avatar.v1"
const NEUTRAL := {"id": "", "title": "Нейтральный", "skins": [{"id": "", "title": "Основной", "profile": "", "height": 0.0}]}

## Проверки подставляют свой файл, чтобы не трогать выбор пользователя.
static var path := "user://character.cfg"
## Искать ли папку characters рядом с программой. Проверки обходятся нейтральным персонажем.
static var nearby := true


## Название модели для других участников: персонаж/скин. Только простые знаки, поэтому выйти из папки персонажей по нему нельзя.
static var _plain := RegEx.create_from_string("^[A-Za-z0-9_-]{1,48}/[A-Za-z0-9_-]{1,48}\\z")


static func _config() -> ConfigFile:
	var file := ConfigFile.new()
	file.load(path)
	return file


static func _argument(name: String) -> String:
	var args := OS.get_cmdline_user_args()
	var at := args.find(name)
	return args[at + 1] if at >= 0 and at + 1 < args.size() else ""


## Относительный путь считается от корня репозитория, как и у профиля персонажа.
static func _full(where: String) -> String:
	if where.is_empty() or where.is_absolute_path():
		return where
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(where).simplify_path()


## Папка из --characters запоминается. Без неё берётся прошлая, затем characters рядом с программой, затем папка настроек клиента.
## Прошлая, которой больше нет, не мешает найти новую: программу могли распаковать в другое место.
static func folder() -> String:
	var given := _full(_argument("--characters"))
	var file := _config()
	if given:
		if given != file.get_value("character", "folder", ""):
			file.set_value("character", "folder", given)
			file.save(path)
		return given
	var own := ProjectSettings.globalize_path("user://characters")
	var beside := OS.get_executable_path().get_base_dir().path_join("characters") if OS.has_feature("template") else _full("characters")
	for where: String in [file.get_value("character", "folder", ""), beside if nearby else "", own]:
		if where and DirAccess.dir_exists_absolute(where):
			return where
	return own


## Все персонажи со скинами по алфавиту, нейтральный последним. Испорченный профиль пропускается.
static func list() -> Array[Dictionary]:
	var found := {}
	var home := folder()
	if not DirAccess.dir_exists_absolute(home):
		return [NEUTRAL]
	for who in DirAccess.get_directories_at(home):
		for look in DirAccess.get_directories_at(home.path_join(who)):
			var file := home.path_join(who).path_join(look).path_join("profile.json")
			if not FileAccess.file_exists(file):
				continue
			var json := JSON.new()
			if json.parse(FileAccess.get_file_as_string(file)) != OK:
				continue
			var data: Variant = json.data
			if not data is Dictionary or data.get("schema") != SCHEMA:
				continue
			var person: Dictionary = data.get("character", {})
			var skin: Dictionary = data.get("skin", {})
			if not found.has(who):
				found[who] = {"id": who, "title": str(person.get("title", who)), "skins": []}
			found[who].skins.append({"id": look, "title": str(skin.get("title", look)), "profile": file, "height": float(data.get("height", 0.0))})
	var out: Array[Dictionary] = []
	out.assign(found.values())
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.title.naturalnocasecmp_to(b.title) < 0)
	out.append(NEUTRAL)
	return out


## Только профиль из гардероба. У отдельного --character имена родительских папок могут быть личными.
static func word(profile: String) -> String:
	if profile.is_empty():
		return ""
	var full := _full(profile.replace("\\", "/")).simplify_path()
	var root := folder().replace("\\", "/").simplify_path().trim_suffix("/") + "/"
	if not full.begins_with(root) or not full.ends_with("/profile.json"):
		return ""
	var out := full.trim_prefix(root).trim_suffix("/profile.json")
	return out if _plain.search(out) else ""


## Профиль этой модели на своём компьютере, пусто — её здесь нет.
static func find(name: String, library := "") -> String:
	if _plain.search(name) == null:
		return ""
	var file := (library if library else folder()).path_join(name).path_join("profile.json")
	return file if FileAccess.file_exists(file) else ""


## Прошлый выбор: [персонаж, скин].
static func chosen() -> PackedStringArray:
	var file := _config()
	return [file.get_value("character", "who", ""), file.get_value("character", "skin", "")]


static func remember(who: String, skin: String) -> void:
	var file := _config()
	file.set_value("character", "who", who)
	file.set_value("character", "skin", skin)
	file.save(path)


## С кем запускаться: --character на один раз, иначе прошлый выбор.
static func first() -> String:
	var given := _argument("--character")
	if given:
		return given
	var pick := chosen()
	if pick[0].is_empty():
		return ""
	var file := folder().path_join(pick[0]).path_join(pick[1]).path_join("profile.json")
	return file if FileAccess.file_exists(file) else ""
