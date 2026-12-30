extends Node
## Расстановка предметов от первого лица. Предмет в руках — голограмма, она идёт за взглядом и ничего не меняет на сервере,
## пока человек её не поставит. Ставят и подключают предметы только редакторы, решает это агент.

const Stock := preload("res://scripts/world/stock.gd")
const Keys := preload("res://scripts/keys.gd")
const Words := preload("res://scripts/widgets/kit.gd")

## Шаг места и поворота.
const STEP := 0.1
const TURN := 15
const REACH := 9.0
const VIEWS := {"space": "Место в папке", "state": "Состояние", "load": "Нагрузка", "log": "Журнал", "app": "Приложение целиком"}
const ERRORS := {"denied": "Ставить предметы может только редактор этого сервера", "conflict": "Этот предмет только что изменил другой участник, посмотрите ещё раз",
	"full": "На сервере уже 384 предмета, больше нельзя", "missing": "Проекта или предмета на сервере уже нет", "invalid": "Сервер не принял предмет",
	"busy": "Сейчас идёт работа с пакетом RootRunner, повторите позже", "link_lost": "Связи с сервером нет, предмет не сохранён", "occupied": "Предмет уже подключён"}

var on := false
## Каталожная запись предмета в руках.
var pick := {}
## Предмет, который переносят. Пусто, если ставят новый.
var good := {}
var ghost: Node3D
var turn := 0
var ok := false
var why := ""

var _main: Node
var _third := false
## Что ставили в прошлый раз: каталог открывается на этом предмете.
var _last := ""
## Предмет, для которого открыто окно источников или предела, и каталог, который в нём уже показан.
var _asks := ""
var _shown := {}
var _was_fresh := true
## Предмет, который сейчас сохраняется, и что сделать после ответа.
var _waits := ""
var _then := Callable()
var _box := PhysicsShapeQueryParameters3D.new()


func setup(main: Node) -> void:
	_main = main
	_box.shape = BoxShape3D.new()
	_box.collision_mask = 1 | 8
	_main.hud.shelf.picked.connect(_on_picked)
	_main.hud.sources.picked.connect(_on_source)
	_main.hud.limit.saved.connect(func(limit: Variant) -> void: _change(func(_here: Dictionary) -> Dictionary: return {"mark": limit}))


## Почему здесь нельзя обставлять. Пусто — можно.
func refusal() -> String:
	if _main.place != _main.PROJECT or not "goods" in _main.room:
		return "Расставлять предметы можно в пустой комнате проекта"
	return "" if _main.room.feeds.may_build() else "Ставить предметы может редактор, когда есть связь с сервером"


func toggle() -> void:
	if on:
		leave()
		return
	var reason := refusal()
	if reason:
		_main.hud.say(reason, 3.0)
		return
	on = true
	_third = _main.player.camera.third
	_main.player.camera.third = false
	_main.player.stand()
	_main.room.mark(true)
	_main.room.feeds.kept.connect(_on_kept)


func leave() -> void:
	if not on:
		return
	_free()
	on = false
	for layer: Control in [_main.hud.shelf, _main.hud.sources, _main.hud.limit]:
		layer.open(false)
	_waits = ""
	_then = Callable()
	_main.player.camera.third = _third
	if is_instance_valid(_main.room) and "grid" in _main.room:
		_main.room.mark(false)
		_main.room.feeds.kept.disconnect(_on_kept)
	_main.hud.prompt({})


## Берёт предмет из каталога или с его места.
func take(entry: Dictionary, from := {}) -> void:
	_free()
	pick = entry
	good = from
	# Лицом к тому, кто ставит.
	turn = int(from.yaw) if from else posmod(roundi(rad_to_deg(_main.player.yaw) / TURN) * TURN, 360)
	ghost = Stock.ghost(entry.kind, entry.look)
	_main.room.add_child(ghost)
	_main.room.goods.lift(from.get("id", ""))
	tick()


func _free() -> void:
	if is_instance_valid(ghost):
		ghost.queue_free()
	ghost = null
	pick = {}
	good = {}
	if is_instance_valid(_main.room) and "goods" in _main.room:
		_main.room.goods.lift("")


## Подсказка на этот кадр. Заодно ведёт голограмму за взглядом.
func tick() -> Dictionary:
	if refusal():
		leave()
		return {}
	if ghost:
		_follow()
		return {"id": "ghost:%s:%s" % [pick.title, why], "kind": "build", "do": "put", "title": "Поставить: " + pick.title if ok else why,
			"note": "Колесо или R — повернуть, Esc — убрать из рук"}
	var id: String = _main.room.goods.aimed(_main.player.camera.global_transform, _main.player.get_rid())
	var here: Dictionary = _main.room.feeds.good(id)
	if here:
		return {"id": "good:%s:%d" % [id, here.revision], "kind": "build", "do": "menu", "good": id, "title": title_of(here), "note": "Подключить, передвинуть или убрать"}
	return {"id": "build", "kind": "build", "do": "shelf", "title": "Поставить предмет", "note": "Наведите на стоящий, чтобы изменить. %s — закончить" % Keys.name_of("build")}


func title_of(item: Dictionary) -> String:
	var name: String = Stock.find(item.kind, item.look).get("title", "Неизвестный предмет")
	return "%s · %s" % [name, _main.room.feeds.name_of(item.source)] if item.source else name + " · не подключён" if Stock.find(item.kind, item.look).get("binds") else name


func _follow() -> void:
	var player: CharacterBody3D = _main.player
	var room: Node3D = _main.room
	var eye: Transform3D = player.camera.global_transform
	var ray := PhysicsRayQueryParameters3D.create(eye.origin, eye.origin - eye.basis.z * REACH, 1, [player.get_rid()])
	var hit := room.get_world_3d().direct_space_state.intersect_ray(ray)
	var size := Stock.footprint(pick.kind, pick.look)
	var to: Vector3 = hit.position if hit else eye.origin - eye.basis.z * 3.0
	why = ""
	if pick.on == "wall":
		if hit.is_empty() or absf(hit.normal.y) > 0.1 or hit.collider.has_meta("item"):
			why = "Наведите на стену"
			ghost.position = to
		else:
			var side := (hit.normal as Vector3).cross(Vector3.UP).abs()
			turn = posmod(roundi(rad_to_deg(atan2(hit.normal.x, hit.normal.z))), 360)
			ghost.position = to - side * to + side * to.snapped(Vector3.ONE * STEP)
			ghost.position.y = snappedf(to.y, STEP)
	else:
		if hit and hit.normal.y < 0.5:
			# Взгляд упёрся в стену: предмет встаёт к ней вплотную, а не внутрь.
			var out := Basis(Vector3.UP, deg_to_rad(turn)).inverse() * (hit.normal as Vector3)
			to += hit.normal * (absf(out.x) * size.size.x * 0.5 + absf(out.z) * size.size.z * 0.5 + 0.03)
		ghost.position = Vector3(snappedf(to.x, STEP), 0, snappedf(to.z, STEP))
		if hit and hit.normal.y < 0.5:
			ghost.position = Vector3(to.x if absf(hit.normal.x) > 0.5 else ghost.position.x, 0, to.z if absf(hit.normal.z) > 0.5 else ghost.position.z)
	ghost.rotation.y = deg_to_rad(turn)
	if why.is_empty():
		why = _blocked(size)
	ok = why.is_empty()
	Stock.tint_ghost(ghost, ok)
	room.grid.material_override.set_shader_parameter("focus", ghost.position)


## Что мешает поставить предмет сюда.
func _blocked(size: AABB) -> String:
	var gap := 0.02
	var box := AABB(size.position + Vector3(gap, gap, gap), size.size - Vector3.ONE * gap * 2.0)
	(_box.shape as BoxShape3D).size = box.size
	_box.transform = ghost.global_transform * Transform3D(Basis.IDENTITY, box.get_center())
	for hit: Dictionary in _main.room.get_world_3d().direct_space_state.intersect_shape(_box, 8):
		if hit.collider == _main.player:
			return "Вы стоите на этом месте"
		if hit.collider.collision_layer == 8:
			return "Здесь проход к двери"
		return "Место занято" if hit.collider.has_meta("item") else "Не помещается"
	return ""


func act(spot: Dictionary) -> void:
	if not on or _waits:
		return
	var feeds: RefCounted = _main.room.feeds
	var here: Dictionary = feeds.good(spot.get("good", ""))
	match spot.do:
		"shelf":
			_shelf()
		"put":
			_put()
		"menu":
			_menu(here)
		"move":
			if here:
				take(Stock.find(here.kind, here.look), here)
		"sources":
			_sources(here)
		"limit":
			_limit(here)
		"unbind":
			_save(here, {"source": {}, "view": "auto", "mark": null})
		"views":
			_views(here.get("id", ""))
		"view":
			_save(here, {"view": spot.view})
		"drop":
			drop(here)


func _shelf() -> void:
	_main.hud.shelf.show_shelf(Stock.groups(), _last)


func _on_picked(kind: String, look: String) -> void:
	# Пока каталог был открыт, связь или право могли пропасть.
	if on and not refusal():
		_last = kind + "/" + look
		take(Stock.find(kind, look))


func _menu(here: Dictionary) -> void:
	if here.is_empty():
		return
	var entry := Stock.find(here.kind, here.look)
	var out: Array[Dictionary] = []
	if entry.get("binds"):
		out.append({"do": "sources", "sign": "⇄", "title": "Подключить к другому" if here.source else "Подключить", "note": "Сейчас: " + _main.room.feeds.name_of(here.source) if here.source else "Приложение, контейнер, служба или папка"})
	if here.source and here.kind == "screen" and here.source.kind == "folder":
		var tank: bool = _main.room.feeds.view_of(here) == "tank"
		out.append({"do": "view", "view": "space" if tank else "tank", "sign": "▤", "title": "Показать полосами" if tank else "Показать ёмкостью", "note": "Сейчас: ёмкость" if tank else "Сейчас: полосы"})
	elif here.source and here.kind == "screen" and _main.room.feeds.views_of(here.source).size() > 1:
		out.append({"do": "views", "sign": "▤", "title": "Что показывать", "note": VIEWS.get(_main.room.feeds.view_of(here), "")})
	if here.source and here.source.kind == "folder":
		out.append({"do": "limit", "sign": "!", "title": "Предел папки", "note": "Предупредить после " + Words.fmt_bytes(here.mark) if here.mark else "Не задан"})
	if entry:
		out.append({"do": "move", "sign": "✥", "title": "Передвинуть", "note": "Подключение сохранится"})
	if here.source:
		out.append({"do": "unbind", "sign": "○", "title": "Отключить", "note": "Предмет останется, на сервере ничего не остановится"})
	out.append({"do": "drop", "sign": "×", "title": "Убрать предмет", "note": "На сервере ничего не остановится и не удалится"})
	for item in out:
		item.kind = "build"
		item.good = here.id
	_main.hud.places.show_items(title_of(here), out)


func _sources(here: Dictionary) -> void:
	if here.is_empty():
		return
	var feeds: RefCounted = _main.room.feeds
	var used := {}
	for one: Dictionary in feeds.goods:
		var key: String = feeds.key_of(one.source)
		if key and one.id != here.id and not one.project in used.get(key, []):
			used[key] = used.get(key, []) + [one.project]
	_asks = here.id
	_shown = feeds.room
	_was_fresh = feeds.status() == "fresh"
	_main.hud.sources.show_sources(feeds.room, {"title": "К чему подключить", "binds": Stock.find(here.kind, here.look).get("binds", []), "current": here.source,
		"used": used, "project_path": feeds.overview.find(_main.project).get("path", ""), "fresh": _was_fresh})


## Пока окно открыто, сервер читается дальше, и список в нём обновляется вместе с комнатой.
func _process(_dt: float) -> void:
	if not on or not _main.hud.sources.visible or not "goods" in _main.room:
		return
	var feeds: RefCounted = _main.room.feeds
	var fresh: bool = feeds.status() == "fresh"
	if fresh != _was_fresh or not is_same(_shown, feeds.room):
		_shown = feeds.room
		_was_fresh = fresh
		_main.hud.sources.update_room(feeds.room, fresh)


func _on_source(source: Dictionary) -> void:
	var clean := {"kind": source.kind, "name": source.name, "path": source.path if source.get("path") else ""}
	_change(func(here: Dictionary) -> Dictionary:
		# Предел относится к одной папке и к другой не переходит.
		var same: bool = _main.room.feeds.key_of(here.source) == _main.room.feeds.key_of(clean)
		return {} if same else {"source": clean, "view": "auto", "mark": null}, _views.bind(_asks))


func _limit(here: Dictionary) -> void:
	if here.is_empty() or here.source.get("kind") != "folder":
		return
	_asks = here.id
	var found: Dictionary = _main.room.feeds.found(here.source)
	_main.hud.limit.show_limit(found if found else {"path": here.source.path}, here.mark)


## Правка из окна. Пока оно было открыто, предмет могли изменить или убрать, а связь — пропасть.
func _change(edit: Callable, then := Callable()) -> void:
	var reason := refusal()
	var here: Dictionary = {} if reason else _main.room.feeds.good(_asks)
	if not on or here.is_empty():
		_main.hud.say(reason if reason else "Этого предмета уже нет", 3.0)
		return
	var what: Dictionary = edit.call(here)
	if what:
		_save(here, what, then)


func _views(id: String) -> void:
	var here: Dictionary = _main.room.feeds.good(id)
	# У папки показание одно, её вид переключается прямо в меню экрана.
	if here.is_empty() or not here.source or here.kind != "screen" or here.source.kind == "folder":
		return
	var views: PackedStringArray = _main.room.feeds.views_of(here.source)
	if views.size() < 2:
		return
	var out: Array[Dictionary] = []
	for view in views:
		out.append({"kind": "build", "do": "view", "good": id, "view": view, "title": VIEWS[view], "note": "", "sign": "▤"})
	_main.hud.places.show_items("Что показывать", out)


func _put() -> void:
	if not ghost or not ok:
		_main.hud.say(why, 1.6)
		return
	var fresh := good.is_empty()
	var item := good if good else {"id": "i%08x%08x" % [randi(), randi()], "project": _main.project, "kind": pick.kind, "look": pick.look, "view": "auto", "source": {}, "mark": null, "revision": 0}
	var binds: bool = not pick.binds.is_empty()
	var id: String = item.id
	_save(item, {"at": ghost.position, "yaw": turn}, (func() -> void:
		_free()
		if fresh and binds:
			_sources(_main.room.feeds.good(id))) as Callable)


## Отправляет предмет целиком. then выполняется, когда сервер принял правку и прислал её обратно.
func _save(item: Dictionary, change: Dictionary, then := Callable()) -> void:
	if item.is_empty():
		return
	var edit := item.duplicate()
	edit.merge(change, true)
	edit.base = item.revision
	_waits = item.id
	_then = then
	_main.room.feeds.put(edit)


func drop(here: Dictionary) -> void:
	if here.is_empty():
		return
	_waits = here.id
	_then = Callable()
	_main.room.feeds.take(here.id, here.revision)


func _on_kept(id: String, error: String) -> void:
	if id != _waits:
		return
	_waits = ""
	var then := _then
	_then = Callable()
	if error:
		_main.hud.say(ERRORS.get(error, "Предмет не сохранён: " + error), 3.0)
		_free()
	elif then.is_valid():
		then.call()


func _unhandled_input(event: InputEvent) -> void:
	if not on or not _main.player.active:
		return
	var used := true
	if event.is_action_pressed("ui_cancel") or (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT):
		if ghost:
			_free()
		else:
			leave()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		act(tick())
	elif ghost and event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		_spin(1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else -1)
	elif ghost and event is InputEventKey and event.pressed and event.physical_keycode == KEY_R:
		_spin(-1 if event.shift_pressed else 1)
	elif event.is_action_pressed("toggle_view"):
		_main.hud.say("Расстановка идёт от первого лица")
	else:
		used = false
	if used:
		get_viewport().set_input_as_handled()


func _spin(way: int) -> void:
	turn = posmod(turn + way * TURN, 360)
