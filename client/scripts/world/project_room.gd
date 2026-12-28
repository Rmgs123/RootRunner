extends "res://scripts/world/room.gd"
## Комната проекта: большой экран с этапами выпуска, рабочие места с терминалами, стойка в нише, место для разговора.
## Вход из вестибюля в стене +Z. Левая стена техническая: стойка и дверь к ней на инженерный этаж. Справа — соседний проект.

const Rack := preload("res://scripts/world/rack.gd")
const DemoSource := preload("res://scripts/world/demo_source.gd")
const ProjectDoor := preload("res://scripts/world/project_door.gd")
const Workstation := preload("res://scripts/world/workstation.gd")
const ServerRoom := preload("res://scripts/world/server_room.gd")

const HALF := 6.5
const BACK := -5.0
const FRONT := 5.0
const CEILING := 3.6
const ENTRY_X := 0.0
const RACK_DOOR_Z := 2.6
const NEXT_DOOR_Z := -2.3
## Ниша стойки в левой стене: середина, полуширина, высота, глубина.
const NICHE_Z := -1.3
const NICHE_HALF := 0.36
const NICHE_TOP := 2.2
const NICHE_DEEP := 1.2
## Большой экран по оси комнаты, справа колонка из двух мониторов той же общей высоты.
const MAIN := Vector2(4.4, 2.44)
const MAIN_Y := 2.2
const SIDE := Vector2(2.1, 1.14)
const SIDE_X := 3.95

const OAK := Color(0.52, 0.38, 0.25)
const STEEL := Color(0.30, 0.315, 0.335)
const DAY := Color(1.0, 0.95, 0.88)
const INK := Color(0.13, 0.17, 0.20)

var item := {}
var next := {}
var rack: Rack
var _marks: Array[Rect2] = []


func _ready() -> void:
	ambient = Color(0.82, 0.82, 0.81)
	sight = 18.0
	item = feeds.overview.find(project)
	var all := feeds.overview.projects
	if all.size() > 1:
		next = all[(all.find(item) + 1) % all.size()]
	spawns = {"start": [Vector3(ENTRY_X, 0, FRONT - 1.35), 0.0], "rack": [Vector3(-HALF + 1.2, 0, RACK_DOOR_Z), -PI * 0.5], "next": [Vector3(HALF - 1.2, 0, NEXT_DOOR_Z), PI * 0.5]}
	spots = [{"id": "lobby", "kind": "go", "place": LOBBY, "spawn": "door:" + project, "point": Vector3(ENTRY_X, 1.1, FRONT), "reach": 1.35, "title": "В вестибюль", "note": "1 · главный этаж"},
		{"id": "rack", "kind": "go", "place": SERVER, "spawn": "rack:" + str(item.get("object", "")), "point": Vector3(-HALF, 1.1, RACK_DOOR_Z), "reach": 1.35, "title": "На инженерный этаж" if feeds.live() else "К стойке проекта", "note": "−1 · инженерный этаж, зал 01"}]
	if next:
		spots.append({"id": "next", "kind": "go", "place": PROJECT, "project": next.name, "spawn": "next", "point": Vector3(HALF, 1.1, NEXT_DOOR_Z), "reach": 1.45, "title": "Соседний проект: " + next.name, "note": "%s · этаж %d" % [next.room, next.floor]})
	_shell()
	_doors()
	_niche()
	_work()
	_talk()
	_lights()
	_layers()
	add_child(Surfaces.ground([Rect2(-2.25, -2.55, 1.5, 0.6), Rect2(0.75, -2.55, 1.5, 0.6), Rect2(3.55, FRONT - 0.98, 2.1, 0.86), Rect2(HALF - 0.42, 0.55, 0.36, 1.7)] + _marks, 0.32, 0.46))
	_mirror(Vector3(0, CEILING * 0.5, 0), Vector3(HALF * 2.0, CEILING, FRONT - BACK), 1 << zone, 1 << zone)
	_screens_on({project + "/main": "deploy:" + project, project + "/files": "files:" + project, project + "/log": ["log", project], project + "/desk-1": ["shell", project], project + "/desk-3": Feeds.OVERVIEW, project + "/talk": Feeds.PROJECTS})


func _shell() -> void:
	var depth := FRONT - BACK
	_slab(Vector3(0, -0.1, 0), Vector3(HALF * 2.0 + 0.4, 0.2, depth + 0.4), Surfaces.planks())
	var wall := Surfaces.wall({"upper": Color(0.80, 0.79, 0.76), "lower": Color(0.80, 0.79, 0.76), "split": -1.0, "panel": Vector2(9.0, 9.0), "base_rough": 0.88, "mottle": 0.25})
	var deep := Surfaces.wall({"upper": Color(0.20, 0.27, 0.31), "lower": Color(0.20, 0.27, 0.31), "split": -1.0, "panel": Vector2(1.625, 1.8), "base_rough": 0.8, "mottle": 0.25})
	_slab(Vector3(HALF + 0.1, CEILING * 0.5, 0), Vector3(0.2, CEILING, depth + 0.4), wall)
	# Левая стена с нишей под стойку.
	for run: Vector2 in [Vector2(-depth * 0.5 - 0.2, NICHE_Z - NICHE_HALF), Vector2(NICHE_Z + NICHE_HALF, depth * 0.5 + 0.2)]:
		_slab(Vector3(-HALF - 0.1, CEILING * 0.5, (run.x + run.y) * 0.5), Vector3(0.2, CEILING, run.y - run.x), wall)
	_slab(Vector3(-HALF - 0.1, (CEILING + NICHE_TOP) * 0.5, NICHE_Z), Vector3(0.2, CEILING - NICHE_TOP, NICHE_HALF * 2.0), wall)
	_slab(Vector3(0, CEILING * 0.5, FRONT + 0.1), Vector3(HALF * 2.0, CEILING, 0.2), wall)
	_slab(Vector3(0, CEILING * 0.5, BACK - 0.1), Vector3(HALF * 2.0, CEILING, 0.2), deep)
	_slab(Vector3(0, CEILING + 0.1, 0), Vector3(HALF * 2.0 + 0.4, 0.2, depth + 0.4), Surfaces.wall({"upper": Color(0.88, 0.88, 0.86), "panel": Vector2(1.2, 1.2), "base_rough": 0.9, "mottle": 0.2}))
	var kit := Kit.new()
	kit.paint(Color(0.26, 0.28, 0.30), 0.6)
	kit.box(Vector3(HALF - 0.012, 0.05, 0), Vector3(0.024, 0.10, depth), 0.004)
	for run: Vector2 in [Vector2(BACK, NICHE_Z - 1.0), Vector2(NICHE_Z + 1.0, FRONT)]:
		kit.box(Vector3(-HALF + 0.012, 0.05, (run.x + run.y) * 0.5), Vector3(0.024, 0.10, run.y - run.x), 0.004)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(0, 0.05, s * (FRONT - 0.012)), Vector3(HALF * 2.0, 0.10, 0.024), 0.004)
	# Ковёр под столами.
	kit.paint(Color(0.17, 0.215, 0.24), 0.95).box(Vector3(0, 0.004, -1.75), Vector3(5.8, 0.008, 3.1), 0.002)
	_flat(kit, "Structure")
	var c := Vector3(ENTRY_X, 2.98, FRONT - 0.03)
	_sign(c + Vector3(0, -0.14, 0), PI, "ВЕСТИБЮЛЬ", 84, INK, 0.0022)
	# Название — на свободной половине стены, мониторы по другую сторону от большого экрана.
	var name_label := _sign(Vector3(-4.4, 2.42, BACK + 0.004), 0.0, "", 190, Color(0.92, 0.95, 0.98), 0.0026)
	Fit.line(name_label, project, 3.0)
	var room_label := _sign(Vector3(-4.4, 1.94, BACK + 0.004), 0.0, "", 84, Color(1.0, 0.66, 0.30), 0.0026)
	Fit.line(room_label, "%s · этаж %d" % [item.get("room", "—"), item.get("floor", 0)], 3.0)


func _flat(kit: Kit, title: String) -> void:
	var node := kit.instance(title)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)


func _doors() -> void:
	var kit := Kit.new()
	_door(kit, Vector3(ENTRY_X, 0, FRONT), PI, "", Color(0.52, 0.40, 0.28))
	_door(kit, Vector3(-HALF, 0, RACK_DOOR_Z), PI * 0.5, "К СТОЙКЕ  −1", Color(0.10, 0.36, 0.27))
	_flat(kit, "Doors")
	var door := ProjectDoor.new()
	door.name = "NextDoor"
	door.position = Vector3(HALF, 0, NEXT_DOOR_Z)
	door.rotation.y = -PI * 0.5
	add_child(door)
	door.setup(feeds.overview.projects.find(next) if next else 0)
	door.bind(next, feeds.status())


## Стойка в нише повторяет ту, что стоит в зале под этим ID. Незнакомый ID — пустая стойка.
func _niche() -> void:
	rack = Rack.new()
	# Лицо стойки чуть глубже плоскости стены.
	rack.position = Vector3(-HALF - 0.04 - Rack.DEPTH * 0.5, 0, NICHE_Z)
	rack.rotation.y = -PI * 0.5
	add_child(rack)
	var look: Array = ServerRoom.look(item.object)
	if look.is_empty():
		look = [item.room, "empty", ServerRoom.TEAL]
	rack.setup(item.object, look[0], look[1], look[2], hash(look[0]))
	rack.set_state(Rack.UNKNOWN if feeds.live() else DemoSource.state_of(rack.object_id), feeds.status() == "stale")
	_solid(rack.position + Vector3(0, NICHE_TOP * 0.5, 0), Vector3(Rack.DEPTH + 0.04, NICHE_TOP, NICHE_HALF * 2.0))
	var dark := Surfaces.wall({"upper": Color(0.10, 0.11, 0.12), "lower": Color(0.10, 0.11, 0.12), "split": -1.0, "panel": Vector2(9.0, 9.0), "base_rough": 0.85})
	# Обшивка заходит внутрь проёма на толщину листа и закрывает торцы стены: в одной плоскости с ними она мерцала бы.
	var lining := 0.006
	var middle := -HALF - NICHE_DEEP * 0.5
	_slab(Vector3(middle - 0.1, -0.05, NICHE_Z), Vector3(NICHE_DEEP - 0.2, 0.1, NICHE_HALF * 2.0), dark, false)
	_slab(Vector3(middle, NICHE_TOP + 0.05 - lining, NICHE_Z), Vector3(NICHE_DEEP - 0.002, 0.1, NICHE_HALF * 2.0 - lining * 2.0), dark, false)
	_slab(Vector3(-HALF - NICHE_DEEP - 0.05, NICHE_TOP * 0.5, NICHE_Z), Vector3(0.1, NICHE_TOP, NICHE_HALF * 2.0 + 0.2), dark, false)
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(middle, NICHE_TOP * 0.5, NICHE_Z + s * (NICHE_HALF + 0.05 - lining)), Vector3(NICHE_DEEP - 0.002, NICHE_TOP - 0.002, 0.1), dark, false)
	# Деревянная панель вокруг ниши: стойка читается как встроенная мебель.
	var kit := Kit.new()
	kit.at = Transform3D(Basis(Vector3.UP, PI * 0.5), Vector3(-HALF, 0, NICHE_Z))
	kit.paint(OAK, 0.55)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (NICHE_HALF + 0.33), 1.35, 0.015), Vector3(0.62, 2.70, 0.03), 0.004)
	kit.box(Vector3(0, (NICHE_TOP + 2.70) * 0.5 + 0.0075, 0.015), Vector3(NICHE_HALF * 2.0 + 0.04, 2.70 - NICHE_TOP - 0.015, 0.03), 0.004)
	kit.paint(STEEL, 0.45, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (NICHE_HALF + 0.01), NICHE_TOP * 0.5, 0.02), Vector3(0.03, NICHE_TOP, 0.06), 0.004)
	kit.box(Vector3(0, NICHE_TOP + 0.01, 0.02), Vector3(NICHE_HALF * 2.0 + 0.05, 0.03, 0.06), 0.004)
	kit.paint(DAY, 0.7, false, Kit.GLOW).box(Vector3(0, NICHE_TOP - 0.014, -0.025), Vector3(NICHE_HALF * 2.0 - 0.08, 0.010, 0.02))
	_sign_at(kit, Vector3(0, 2.46, 0.033), "СТОЙКА ПРОЕКТА", 66, Color(0.96, 0.95, 0.92), 0.0016)
	_flat(kit, "Niche")
	var wash := OmniLight3D.new()
	wash.position = Vector3(-HALF + 0.75, 2.0, NICHE_Z)
	wash.light_color = DAY
	wash.light_energy = 0.7
	wash.light_specular = 0.1
	wash.omni_range = 2.6
	add_child(wash)


## Большой экран, экран папок, журнал и два рабочих места по два монитора.
func _work() -> void:
	_screen(project + "/main", Vector3(0, MAIN_Y, BACK + 0.07), 0.0, MAIN, 1920, 100, 0.035)
	var rise := (MAIN.y - SIDE.y) * 0.5
	_screen(project + "/files", Vector3(SIDE_X, MAIN_Y + rise, BACK + 0.06), 0.0, SIDE, 1280, 54)
	_screen(project + "/log", Vector3(SIDE_X, MAIN_Y - rise, BACK + 0.06), 0.0, SIDE, 1280, 54)
	_screen(project + "/talk", Vector3(-4.0, 1.75, FRONT - 0.06), PI, Vector2(2.2, 1.24), 1280, 54)
	_screen(project + "/side", Vector3(HALF - 0.06, 1.85, 1.4), -PI * 0.5, Vector2(1.6, 0.9), 1120, 46)
	for k in 2:
		var desk := Workstation.new()
		desk.name = "Desk%d" % (k + 1)
		desk.names = [project + "/desk-%d" % (k * 2 + 1), project + "/desk-%d" % (k * 2 + 2)]
		desk.lamp = false
		desk.wood = OAK
		desk.position = Vector3(-1.5 + k * 3.0, 0, -2.25)
		add_child(desk)
		desk.build(_solid)
		_desk_seat(desk)
		screens.append_array(desk.screens)


## Высокий стол с табуретами, диван со столиком, стеллаж и растения.
func _talk() -> void:
	var kit := Kit.new()
	var cloth := Color(0.30, 0.36, 0.38)
	var c := Vector3(4.6, 0, FRONT - 0.55)
	kit.paint(cloth, 0.95)
	kit.soft(c + Vector3(0, 0.24, 0), Vector3(2.1, 0.28, 0.86), 0.07)
	kit.soft(c + Vector3(0, 0.56, 0.26), Vector3(2.1, 0.52, 0.34), 0.10)
	for s: float in [-1.0, 1.0]:
		kit.soft(c + Vector3(s * 0.96, 0.42, 0), Vector3(0.18, 0.36, 0.86), 0.07)
		kit.paint(cloth.lightened(0.06), 0.95).soft(c + Vector3(s * 0.43, 0.42, -0.08), Vector3(0.84, 0.14, 0.66), 0.06)
		kit.paint(cloth, 0.95)
	_solid(c + Vector3(0, 0.41, 0), Vector3(2.1, 0.82, 0.86))
	for s: float in [-1.0, 1.0]:
		_seat(c + Vector3(s * 0.43, 0.49, -0.16), 0.0, Vector2(0.40, 0.25), {"back": true, "soft": true, "via": [c + Vector3(-1.35, 0, -0.75), c + Vector3(1.35, 0, -0.75)], "title": "Сесть на диван"})
	var t := Vector3(4.6, 0, FRONT - 2.0)
	kit.paint(OAK, 0.5).cylinder(t + Vector3(0, 0.38, 0), t + Vector3(0, 0.41, 0), 0.42, 40)
	kit.paint(STEEL, 0.45, true).cylinder(t, t + Vector3(0, 0.38, 0), 0.035, 16)
	kit.cylinder(t, t + Vector3(0, 0.02, 0), 0.24, 32)
	_round(t, 0.42, 0.42)
	# Кресла у столика лицом друг к другу: разговор на четверых.
	for s: float in [-1.0, 1.0]:
		_marks.append(_couch(kit, t + Vector3(s * 1.36, 0, -0.28), s * PI * 0.5, 1, Color(0.58, 0.35, 0.20) if s < 0.0 else cloth.lightened(0.10), OAK * 0.8))
	var high := Vector3(-3.4, 0, 1.7)
	kit.paint(OAK, 0.5).cylinder(high + Vector3(0, 0.96, 0), high + Vector3(0, 1.00, 0), 0.48, 44)
	kit.paint(STEEL, 0.45, true).cylinder(high, high + Vector3(0, 0.96, 0), 0.045, 18)
	kit.cylinder(high, high + Vector3(0, 0.025, 0), 0.30, 32)
	_round(high, 0.48, 1.00)
	for k in 3:
		var turn := 0.5 + k * TAU / 3.0
		var stool := high + Vector3(cos(turn), 0, sin(turn)) * 0.80
		kit.paint(Color(0.80, 0.36, 0.07) if k == 0 else Color(0.20, 0.27, 0.31), 0.7).cylinder(stool + Vector3(0, 0.62, 0), stool + Vector3(0, 0.68, 0), 0.17, 28)
		kit.paint(STEEL, 0.45, true).cylinder(stool, stool + Vector3(0, 0.62, 0), 0.022, 12)
		kit.cylinder(stool, stool + Vector3(0, 0.02, 0), 0.19, 28)
		# Подножка: с высокого табурета ноги не достают до пола.
		kit.tube(PackedVector3Array(range(25).map(func(n: int) -> Vector3: return stool + Vector3(cos(n * TAU / 24.0) * 0.14, 0.24, sin(n * TAU / 24.0) * 0.14))), 0.009, 8)
		_seat(stool + Vector3(0, 0.68, 0), PI * 0.5 - turn + PI * 0.5, Vector2(0.17, 0.17), {"turn": -PI * 0.5, "title": "Сесть на табурет"})
		_round(stool, 0.18, 0.68)
	# Низкий стеллаж у правой стены: папки и коробки.
	var shelf := Vector3(HALF - 0.24, 0, 1.4)
	kit.paint(OAK, 0.55)
	for y: float in [0.04, 0.46, 0.88]:
		kit.box(shelf + Vector3(0, y, 0), Vector3(0.36, 0.03, 1.7), 0.004)
	for z: float in [-0.835, 0.0, 0.835]:
		kit.box(shelf + Vector3(0, 0.46, z), Vector3(0.36, 0.86, 0.03), 0.004)
	var tones := [Color(0.06, 0.42, 0.46), Color(0.80, 0.36, 0.07), Color(0.72, 0.70, 0.64), Color(0.22, 0.34, 0.60)]
	for row in 2:
		for k in 14:
			var z := -0.74 + k * 0.108 + (0.04 if k > 6 else 0.0)
			if (k * 5 + row * 3) % 7 == 0:
				continue
			kit.paint(tones[(k * 3 + row) % 4], 0.7).box(shelf + Vector3(-0.02, 0.06 + row * 0.42 + 0.15, z), Vector3(0.26, 0.30, 0.075), 0.006)
	_solid(shelf + Vector3(0, 0.45, 0), Vector3(0.36, 0.90, 1.7))
	for plant: Array in [[Vector3(2.9, 0, FRONT - 0.45), 1.4, 70], [Vector3(HALF - 0.45, 0, BACK + 0.45), 1.5, 71], [Vector3(-1.9, 0, FRONT - 0.42), 1.3, 72]]:
		_plant(kit, plant[0], plant[1], plant[2])
		_round(plant[0], 0.24, 1.1)
	add_child(kit.instance("Talk"))


func _lights() -> void:
	var kit := Kit.new()
	for item_at: Array in [[Vector3(-1.5, 3.28, -1.7), true], [Vector3(1.5, 3.28, -1.7), true], [Vector3(-3.4, 3.28, 2.2), false], [Vector3(0.2, 3.28, 2.4), true], [Vector3(4.4, 3.28, 2.4), false], [Vector3(4.6, 3.28, -2.0), false]]:
		_lamp(kit, item_at[0], Vector2(1.9, 0.14), DAY, 2.5, item_at[1], CEILING)
	_flat(kit, "Lamps")
	for at: Array in [[Vector3(-4.7, 2.7, 1.4), 0.9, 4.8], [Vector3(4.7, 2.7, 1.0), 0.9, 4.8], [Vector3(0, 2.9, 2.9), 0.9, 4.6], [Vector3(0, 2.9, -1.6), 0.8, 4.8], [Vector3(-4.4, 2.3, BACK + 1.4), 0.7, 3.4], [Vector3(4.4, 2.3, BACK + 1.6), 0.7, 3.6], [Vector3(0, 2.0, BACK + 1.4), 0.4, 3.6]]:
		var fill := OmniLight3D.new()
		fill.position = at[0]
		fill.light_color = Color(0.94, 0.96, 1.0)
		fill.light_energy = at[1]
		fill.light_specular = 0.05
		fill.omni_range = at[2]
		add_child(fill)
