extends Node3D
## Общая основа комнат: стены со столкновениями, вывески, лампы, слои света и отражения.
## Метр на единицу, Y вверх. Комната описывает только свою планировку и предметы.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Surfaces := preload("res://scripts/world/surfaces.gd")
const Lamp := preload("res://scripts/world/lamp.gd")
const Mirror := preload("res://scripts/world/mirror.gd")
const Graphics := preload("res://scripts/graphics.gd")
const Display := preload("res://scripts/world/display.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Fit := preload("res://scripts/world/fit.gd")
const Furniture := preload("res://scripts/world/furniture.gd")

const HOME := "home"
const LOBBY := "lobby"
const SERVER := "server"
const PROJECT := "project"

## Слой персонажей: их освещают лампы любой комнаты, а в отражения комнаты они не попадают.
const PEOPLE := 3 << 18

## Слой комнаты. Свет без карт теней проходит сквозь стены, поэтому лампа освещает только свой слой.
## У соседних комнат слои должны различаться.
var zone := 0
## Рассеянный свет. Общий на сцену, его берёт main.gd при входе.
var ambient := Color(0.56, 0.64, 0.74)
## Точки входа: имя → [место, поворот].
var spawns := {}
## Места у предметов. Ключи id, kind, point, reach, title, note. kind: portal (ещё profile), go (ещё place, spawn и project),
## home, list, places — выбор этажа, screen (ещё screen), info — только сведения.
var spots: Array[Dictionary] = []

## Места для сидения. at — середина поверхности, yaw — куда смотрит сидящий, half — полуширина и полуглубина, back — есть спинка, soft — мягкое.
## Необязательные: floor — высота пола под местом, move и turn — сдвиг и поворот после посадки, chair — узел кресла, keys — клавиатура, via — проходы сбоку.
var seats: Array[Dictionary] = []
## Места, на которых сидят или к которым уже идут другие: номер → имя.
var taken := {}

## С какого расстояния лампы начинают гаснуть. В большом зале дальняя стена иначе темнеет.
var sight := 10.0

## Сохранённые серверы и запись, чей мир открыт. Задаёт main.gd до постройки.
var hub: RefCounted
## Ход подключения. Нужен только дому: там порталы его показывают.
var link: RefCounted
var target := {}
## Источники для экранов этого сервера и проект, если комната принадлежит проекту.
var feeds: Feeds
var project := ""

var screens: Array[Display] = []

## Предмет на другом уровне не предлагается, даже если стоит прямо над игроком или под ним.
const LEVEL := 2.0
const LEAFY := ["Leaves", "Greens", "Vines"]

## Экран, у которого кнопку питания нажали один раз. Второе нажатие закрывает оболочку.
var armed := ""

var _body: StaticBody3D


func _init() -> void:
	_body = StaticBody3D.new()
	_body.name = "Collision"
	add_child(_body)


## Ближайшее действие перед игроком. yaw — направление взгляда.
func spot_near(point: Vector3, yaw: float) -> Dictionary:
	var best := {}
	var least := INF
	var look := Vector2(-sin(yaw), -cos(yaw))
	for spot in spots:
		var to: Vector3 = spot.point - to_local(point)
		var flat := Vector2(to.x, to.z)
		var gap := flat.length()
		if absf(to.y) < LEVEL and gap < least and gap < float(spot.reach) and (gap < 0.45 or look.dot(flat / gap) > 0.55):
			least = gap
			best = spot
	return best


func _seat(at: Vector3, yaw: float, half: Vector2, more := {}) -> void:
	var seat := {"id": "seat:%d" % seats.size(), "at": at, "yaw": yaw, "half": half, "back": false, "soft": false, "title": "Сесть"}
	seat.merge(more, true)
	seats.append(seat)


## Ближайшее место. look — учитывать ли взгляд: подсказка появляется только у места перед игроком.
func seat_near(point: Vector3, yaw: float, look := true) -> Dictionary:
	var best := {}
	var least := 1.45
	var way := Vector2(-sin(yaw), -cos(yaw))
	for seat in seats:
		if taken.has(seat.id):
			continue
		var to: Vector3 = seat.at - to_local(point)
		var flat := Vector2(to.x, to.z)
		var gap := flat.length()
		if absf(to.y) < LEVEL and gap < least and (not look or gap < 0.5 or way.dot(flat / gap) > 0.6):
			least = gap
			best = seat
	return best


## Рабочее место с креслом. Кресло стоит боком, для посадки отъезжает и потом придвигается к столу.
func _desk_seat(desk: Node3D) -> void:
	var out: Transform3D = desk.transform
	_seat(out * Vector3(-0.10, 0.515, 0.90), desk.rotation.y, Vector2(0.245, 0.235), {"back": true, "chair": desk.chair, "chair_rest": desk.chair.transform,
		"move": out.basis * Vector3(0, 0, -0.37), "keys": out * Vector3(-0.10, 0.755, 0.17), "via": [out * Vector3(-0.92, 0, 0.78), out * Vector3(0.72, 0, 0.78)], "title": "Сесть за стол"})


## Диван или кресло: рисунок, преграда и места. Возвращает след на полу для Surfaces.ground.
func _couch(kit: Kit, at: Vector3, yaw: float, count: int, cloth: Color, wood := Furniture.WOOD, pillows := []) -> Rect2:
	var frame := Transform3D(Basis(Vector3.UP, yaw), at)
	Furniture.couch(kit, frame, count, cloth, wood, pillows)
	var width := Furniture.couch_width(count)
	_solid(frame * Vector3(0, 0.40, 0), Vector3(width, 0.80, Furniture.COUCH_DEEP)).rotation.y = yaw
	var wide := Furniture.place(count)
	for k in count:
		_seat(frame * Vector3((k - (count - 1) * 0.5) * wide, Furniture.COUCH_TOP, Furniture.COUCH_SEAT), yaw, Vector2(wide * 0.5, Furniture.COUCH_HALF),
			{"back": true, "soft": true, "title": "Сесть в кресло" if count == 1 else "Сесть на диван"})
	var size := (frame.basis * Vector3(width - 0.1, 0, Furniture.COUCH_DEEP - 0.1)).abs()
	return Rect2(at.x - size.x * 0.5, at.z - size.z * 0.5, size.x, size.z)


## Стулья вокруг круглого стола. Стул отъезжает навстречу и придвигается вместе с сидящим, как рабочее кресло.
func _chairs(table: Vector3, radius: float, count: int, turn: float, cloths: Array, wood := Furniture.WOOD) -> Array[Rect2]:
	var marks: Array[Rect2] = []
	for k in count:
		var yaw := turn + TAU * k / count
		# Лицом к столу: спинка снаружи.
		var frame := Transform3D(Basis(Vector3.UP, yaw), table)
		var kit := Kit.new()
		Furniture.chair(kit, cloths[k % cloths.size()], wood)
		var chair := Node3D.new()
		chair.name = "Chair%d" % seats.size()
		chair.transform = frame.translated_local(Vector3(0, 0, radius + 0.17))
		chair.add_child(kit.instance("Shape"))
		add_child(chair)
		_solid(chair.position + Vector3(0, 0.44, 0), Vector3(0.42, 0.88, 0.44)).rotation.y = yaw
		var out := radius + 0.66
		_seat(frame * Vector3(0, Furniture.CHAIR_TOP, out), yaw, Vector2(0.21, 0.20), {"back": true, "chair": chair, "chair_rest": chair.transform,
			"move": frame.basis * Vector3(0, 0, -0.36), "via": [frame * Vector3(-0.72, 0, out - 0.18), frame * Vector3(0.72, 0, out - 0.18)], "title": "Сесть на стул"})
		marks.append(Rect2(chair.position.x - 0.16, chair.position.z - 0.16, 0.32, 0.32))
	return marks


func _pouf(kit: Kit, at: Vector3, yaw: float, radius: float, cloth: Color, wood := Furniture.WOOD) -> Rect2:
	Furniture.pouf(kit, at, radius, cloth, wood)
	_round(at, radius, Furniture.POUF_TOP)
	_seat(at + Vector3(0, Furniture.POUF_TOP, 0), yaw, Vector2(radius, radius), {"title": "Сесть на пуф"})
	return Rect2(at.x - radius * 0.7, at.z - radius * 0.7, radius * 1.4, radius * 1.4)


## Экран, на который смотрит игрок с доступного расстояния. body — где стоит игрок, на уровне глаз.
func screen_aimed(eye: Transform3D, body: Vector3) -> Dictionary:
	for screen in screens:
		var key := screen.key_aimed(eye.origin, -eye.basis.z, body)
		if key:
			return _key_spot(screen, key)
	var best: Display = null
	var least := INF
	for screen in screens:
		var gap := screen.aim(eye.origin, -eye.basis.z, body)
		if gap < least:
			least = gap
			best = screen
	if best == null:
		return {}
	return _screen_spot(best)


## Источники, которые видны на этом экране, или null. Дома у каждого экрана свой сервер.
func feeds_at(_screen: String) -> Feeds:
	return feeds


## Кнопка питания или показа. Подсказка заранее говорит, что произойдёт.
func _key_spot(screen: Display, key: String) -> Dictionary:
	var from := feeds_at(screen.id)
	var spot := {"kind": key, "screen": screen.id, "id": "%s:%s:%s:%s" % [key, screen.id, screen.feed(), armed]}
	if key == "power":
		if from == null:
			spot.merge({"title": "Включить", "note": "Подключить сервер к этому экрану"})
		elif from.running(screen.id):
			spot.merge({"title": "Выключить? Нажмите ещё раз", "note": "Программы в этой оболочке остановятся"} if armed == screen.id else {"title": "Выключить", "note": "Закроет оболочку: " + from.title(screen.feed())})
		elif from.lit(screen.id):
			spot.merge({"title": "Выключить экран", "note": "Только у вас, у других картинка останется"})
		else:
			spot.merge({"title": "Включить", "note": "Откроет оболочку на сервере" if from.live() else "Откроет учебный терминал"})
		spot.id += str(from != null and from.lit(screen.id))
	elif from.shared.has(screen.id):
		spot.merge({"title": "Перестать показывать", "note": "Экран видят все в комнате, печатаете только вы"})
		spot.id += "on"
	elif from.shown.has(screen.feed()):
		spot.merge({"title": from.title(screen.feed()), "note": "Печатать может только владелец"})
		spot.kind = "info"
	else:
		spot.merge({"title": "Показать экран всем в комнате", "note": "Увидят всё, что на нём есть и появится. Печатать сможете только вы"})
	return spot


func _screen_spot(screen: Display) -> Dictionary:
	var good: Dictionary = feeds.good(screen.feed().trim_prefix("widget:"))
	if good and good.source and feeds.view_of(good) == "log":
		return {"id": "journal:%s:%d" % [good.id, good.get("revision", 0)], "kind": "journal", "good": good.id, "title": "Журнал · " + feeds.name_of(good.source), "note": "Экран · прочитать вблизи"}
	return {"id": "screen:%s:%s" % [screen.id, screen.feed()], "kind": "screen", "screen": screen.id, "title": feeds.title(screen.feed()), "note": "Экран · открыть или сменить"}


## Список серверов строками: для экрана на столе и для планшета дома.
func server_rows() -> Array:
	var rows := []
	if hub.problem:
		rows = [["Список не загружен: " + hub.problem, Color(1.0, 0.55, 0.35)]]
	elif hub.profiles.is_empty():
		rows = [["Серверов пока нет. Нажмите E, затем A.", Color(0.72, 0.80, 0.88)]]
	var listed: Array[Dictionary] = hub.listed()
	for k in mini(listed.size(), 8):
		var chosen: bool = listed[k].id == hub.selected
		rows.append([("> " if chosen else "  ") + listed[k].name, Color(1.0, 0.86, 0.62) if chosen else Color(0.72, 0.80, 0.88)])
	if listed.size() > 8:
		rows.append(["  ещё %d в списке" % (listed.size() - 8), Color(0.55, 0.62, 0.70)])
	return rows


## Экран в комнате. across — точек по ширине, columns — знаков в строке терминала.
func _screen(id: String, at: Vector3, yaw: float, area: Vector2, across: int, columns: int, rim := 0.025) -> Display:
	var screen := Display.new()
	screen.name = "Display_" + id
	screen.position = at
	screen.rotation.y = yaw
	add_child(screen)
	screen.setup(id, area, across, columns, rim)
	screens.append(screen)
	return screen


## Включает экраны комнаты. plan — что показать на ещё не занятых: источник или [программа, проект].
func _screens_on(plan: Dictionary) -> void:
	feeds.furnish(plan)
	for screen in screens:
		screen.bind(feeds)


## Проём, в который шагнул игрок, в виде места из spots. Пусто, если он в комнате.
func crossed(_point: Vector3) -> Dictionary:
	return {}


## Слои света и дальность видимости ламп для всего, что построено.
func _layers() -> void:
	for node: VisualInstance3D in find_children("*", "VisualInstance3D", true, false):
		if node is Light3D:
			if not node is Lamp:
				node.light_cull_mask = int(node.get_meta("zones", 1)) << zone | PEOPLE
				node.distance_fade_enabled = true
				node.distance_fade_begin = sight
				node.distance_fade_length = 3.0
		elif not node is ReflectionProbe:
			node.layers = int(node.get_meta("zones", 1)) << zone


## Отражения снимаются один раз, поэтому пол блестит без расчёта на каждый кадр.
func _mirror(center: Vector3, size: Vector3, captures: int, own: int) -> Mirror:
	var probe := Mirror.new()
	probe.setup(center, size, captures, own | PEOPLE)
	add_child(probe)
	return probe


func _solid(center: Vector3, size: Vector3) -> CollisionShape3D:
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	shape.position = center
	_body.add_child(shape)
	return shape


## Круглая преграда: колонна, кадка. base — центр основания.
func _round(base: Vector3, radius: float, height: float) -> void:
	var shape := CollisionShape3D.new()
	var drum := CylinderShape3D.new()
	drum.radius = radius
	drum.height = height
	shape.shape = drum
	shape.position = base + Vector3(0, height * 0.5, 0)
	_body.add_child(shape)


## Преграда только для камеры: персонаж проходит, а камера не заезжает в узкий проём.
func _veil(center: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 2
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = center
	add_child(body)


## Слой того, что видно: по нему камера от третьего лица не режет предметы без преграды. Персонажу он не мешает.
## Листья не входят: их много, и камера проходит между ними. Вызывает main.gd, когда комната стоит на месте.
func sights() -> void:
	add_child(skin_of(self))
	for screen in screens:
		screen.add_keys(feeds != null)
		light_up(screen)


## Тот же слой для одной ветки сцены. У расставленных предметов он свой и движется вместе с ними.
func skin_of(root: Node3D) -> StaticBody3D:
	var body := StaticBody3D.new()
	var apart: Node = get("goods")
	body.name = "Sights"
	body.collision_layer = 4
	body.collision_mask = 0
	for node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if apart and root == self and apart.is_ancestor_of(node):
			continue
		if node.mesh == null or not node.is_visible_in_tree() or str(node.name) in LEAFY or str(node.get_parent().name).begins_with("Chair"):
			continue
		# Одинаковые предметы делят одну сетку, поэтому и преграда для взгляда у них общая.
		if not node.mesh.has_meta("skin"):
			var made := node.mesh.create_trimesh_shape()
			if made == null:
				continue
			made.backface_collision = true
			node.mesh.set_meta("skin", made)
		var skin: Shape3D = node.mesh.get_meta("skin")
		var shape := CollisionShape3D.new()
		shape.shape = skin
		shape.transform = root.global_transform.affine_inverse() * node.global_transform
		body.add_child(shape)
	return body


## Предмет, поставленный после постройки, попадает в слой света своей комнаты.
func light_up(root: Node3D) -> void:
	for node: VisualInstance3D in root.find_children("*", "VisualInstance3D", true, false):
		if not node is Light3D:
			node.layers = 1 << zone


func _slab(center: Vector3, size: Vector3, material: Material, solid := true) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	node.mesh = mesh
	node.material_override = material
	node.position = center
	add_child(node)
	# Стены закрывают соседние комнаты: движок не рисует то, что за ними.
	var occluder := OccluderInstance3D.new()
	var block := BoxOccluder3D.new()
	block.size = size
	occluder.occluder = block
	occluder.position = center
	add_child(occluder)
	if solid:
		_solid(center, size)
	return node


func _sign(pos: Vector3, yaw: float, text: String, size: int, color: Color, pixel := 0.002, shaded := true) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.font_size = size
	label.pixel_size = pixel
	label.outline_size = 0
	label.modulate = color
	label.shaded = shaded
	label.double_sided = false
	label.position = pos
	label.rotation.y = yaw
	Fit.sharp(label)
	add_child(label)
	return label


## Надпись в системе координат kit.at: удобно для предметов у боковых стен.
func _sign_at(kit: Kit, pos: Vector3, text: String, size: int, color: Color, pixel := 0.002, shaded := true) -> Label3D:
	return _sign(kit.at * pos, kit.at.basis.get_euler().y, text, size, color, pixel, shaded)


## Служебная дверь с наличником и надписью над ней. at — низ проёма на плоскости стены, лицо по yaw.
func _door(kit: Kit, at: Vector3, yaw: float, title: String, leaf := Color(0.10, 0.36, 0.27), ink := Color(0.10, 0.36, 0.26)) -> void:
	kit.at = Transform3D(Basis(Vector3.UP, yaw), at)
	kit.paint(Color(0.62, 0.64, 0.66), 0.38, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.50, 1.05, 0.02), Vector3(0.08, 2.10, 0.06), 0.006)
	kit.box(Vector3(0, 2.12, 0.02), Vector3(1.08, 0.08, 0.06), 0.006)
	kit.paint(leaf, 0.45).box(Vector3(0, 1.04, 0.012), Vector3(0.91, 2.07, 0.03), 0.004)
	kit.paint(Color(0.68, 0.70, 0.72), 0.25, true).box(Vector3(-0.36, 1.02, 0.055), Vector3(0.05, 0.22, 0.03), 0.006)
	_sign_at(kit, Vector3(0, 2.33, 0.004), title, 84, ink, 0.0020)
	kit.at = Transform3D.IDENTITY


## Линейный светильник. ceiling — высота, от которой идут тросы, 0 — без тросов.
func _lamp(kit: Kit, pos: Vector3, size: Vector2, color: Color, energy: float, shadows: bool, ceiling := 0.0, lit := 1) -> void:
	kit.paint(Color(0.80, 0.82, 0.84), 0.4, true).box(pos + Vector3(0, 0.030, 0), Vector3(size.x + 0.03, 0.05, size.y + 0.03), 0.006)
	kit.paint(color, 0.95, false, Kit.GLOW).box(pos + Vector3(0, 0.003, 0), Vector3(size.x, 0.006, size.y))
	if ceiling > 0.0:
		kit.paint(Color(0.3, 0.31, 0.33), 0.4, true)
		var along := Vector3(1, 0, 0) if size.x > size.y else Vector3(0, 0, 1)
		for s: float in [-0.38, 0.38]:
			var p := pos + along * s * maxf(size.x, size.y)
			kit.cylinder(p + Vector3(0, 0.05, 0), Vector3(p.x, ceiling, p.z), 0.003, 6)
	var light := Lamp.new()
	light.setup(pos - Vector3(0, 0.01, 0), color, energy, shadows, lit << zone | PEOPLE)
	add_child(light)


## Кабельный лоток-лестница.
func _ladder(kit: Kit, a: Vector3, b: Vector3, width: float, color: Color) -> void:
	var dir := (b - a).normalized()
	var side := dir.cross(Vector3.UP)
	var length := a.distance_to(b)
	var mid := (a + b) * 0.5
	kit.paint(color, 0.42, true)
	var along := Vector3(absf(dir.x), absf(dir.y), absf(dir.z))
	var across := Vector3(absf(side.x), absf(side.y), absf(side.z))
	for s: float in [-1.0, 1.0]:
		kit.box(mid + side * s * width * 0.5, along * length + across * 0.014 + Vector3.UP * 0.075, 0.003)
	var count := int(length / 0.28)
	for k in count + 1:
		kit.box(a + dir * (0.03 + (length - 0.06) * k / count) + Vector3(0, -0.012, 0), across * width + along * 0.026 + Vector3.UP * 0.014)


## Двери лифта на стене z, лицом к +Z, с учётом kit.at. number — этаж на табло.
func _lift(kit: Kit, z: float, number: String, ink: Color, title := Vector2(1.18, 1.92), size := 96) -> void:
	var lift := z + 0.02
	kit.paint(Color(0.30, 0.31, 0.33), 0.4, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.62, 1.10, lift + 0.03), Vector3(0.12, 2.20, 0.10), 0.008)
	kit.box(Vector3(0, 2.24, lift + 0.03), Vector3(1.36, 0.16, 0.10), 0.008)
	kit.paint(Color(0.60, 0.62, 0.65), 0.28, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.2805, 1.08, lift + 0.015), Vector3(0.555, 2.14, 0.03), 0.003)
	kit.paint(Color(0.012, 0.014, 0.018), 0.15).box(Vector3(0, 2.24, lift + 0.082), Vector3(0.24, 0.10, 0.008), 0.002)
	kit.paint(Color(0.45, 0.47, 0.50), 0.3, true).box(Vector3(0.88, 1.12, lift), Vector3(0.11, 0.24, 0.03), 0.004)
	kit.paint(Color(1.0, 0.78, 0.42), 0.5, false, Kit.GLOW)
	kit.cylinder(Vector3(0.88, 1.15, lift + 0.014), Vector3(0.88, 1.15, lift + 0.020), 0.016, 20)
	_sign_at(kit, Vector3(0, 2.24, lift + 0.088), number, 72, Color(1.0, 0.70, 0.30), 0.001, false)
	_sign_at(kit, Vector3(title.x, title.y, z + 0.004), "ЛИФТ", size, ink, 0.0022)


## Комнатное растение: стебли и сложенные вдоль листья. Без горшка растёт из общей кадки на высоте 0,27 от at.
func _plant(kit: Kit, at: Vector3, scale: float, seed_value: int, pot := true) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	if pot:
		kit.paint(Color(0.74, 0.70, 0.64), 0.6).cylinder(at, at + Vector3(0, 0.28, 0) * scale, 0.15 * scale, 24)
		kit.paint(Color(0.07, 0.045, 0.03), 0.95).cylinder(at + Vector3(0, 0.281, 0) * scale, at + Vector3(0, 0.283, 0) * scale, 0.135 * scale, 20)
	for k in 13:
		var turn := k * 2.4 + rng.randf_range(-0.3, 0.3)
		var out := Vector3(cos(turn), 0, sin(turn))
		var reach := rng.randf_range(0.10, 0.27) * scale
		var rise := rng.randf_range(0.40, 0.92) * scale
		var root := at + Vector3(0, 0.27, 0) * scale + out * 0.04 * scale
		var joint := root + Vector3(0, rise * 0.75, 0) + out * reach * 0.5
		kit.paint(Color(0.16, 0.30, 0.13), 0.7).tube(Kit.smooth([root, root + Vector3(0, rise * 0.4, 0) + out * reach * 0.12, joint], 3), 0.006 * scale, 5, false)
		var tip := joint + out * 0.24 * scale + Vector3(0, rng.randf_range(-0.06, 0.12), 0) * scale
		var side := out.cross(Vector3.UP) * 0.075 * scale
		var mid := joint.lerp(tip, 0.42)
		kit.paint(Color(0.13, 0.34, 0.15).lerp(Color(0.26, 0.44, 0.17), rng.randf()), 0.55)
		for s: float in [-1.0, 1.0]:
			var edge := mid + side * s + Vector3(0, 0.028, 0) * scale
			var n := (tip - joint).cross(edge - joint).normalized()
			n = n if n.y > 0.0 else -n
			kit.quad(joint, edge, tip, mid, n)
			kit.quad(joint, edge, tip, mid, -n)
