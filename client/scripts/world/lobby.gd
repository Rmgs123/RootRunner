extends "res://scripts/world/room.gd"
## Холл сервера: вестибюль главного этажа и общий пульт. Портал домой в стене +Z, напротив во всю стену телевизор,
## рядом мониторы разного размера, перед ним столы. Вдоль боковых стен двери проектов, слева лифт, справа лестница вниз.

const Portal := preload("res://scripts/world/portal.gd")
const ProjectDoor := preload("res://scripts/world/project_door.gd")
const Rack := preload("res://scripts/world/rack.gd")
const Workstation := preload("res://scripts/world/workstation.gd")

const HALF := 12.0
const BACK := -12.0
const FRONT := 12.5
const CEILING := 7.2
const NICHE := 0.5
## Сторона и место дверей: ближние к взгляду от портала занимаются первыми.
const DOORS := [Vector2(-1, 2.0), Vector2(1, 2.0), Vector2(-1, -2.2), Vector2(1, -2.2), Vector2(-1, 6.2), Vector2(1, 6.2), Vector2(-1, 10.2), Vector2(1, 10.2)]
## Проём лестницы в полу: x от входа до торца, z от стены до зала.
const PIT := Rect2(7.9, -11.7, 3.8, 1.5)
const PIT_FLOOR := -2.38
const LIFT_Z := -8.4
const DIRECTORY_Z := -5.35
const ROWS := 5
const TV := Vector2(14.0, 5.8)
## ID, середина, поворот, размер, точек по ширине, знаков в строке терминала.
const WALL := [["wall-1", Vector3(-8.85, 1.95, BACK), 0.0, Vector2(2.5, 1.41), 1280, 54], ["wall-2", Vector3(-8.85, 3.62, BACK), 0.0, Vector2(2.5, 1.41), 1280, 54],
	["wall-3", Vector3(-11.0, 2.30, BACK), 0.0, Vector2(1.35, 2.40), 720, 36], ["wall-4", Vector3(-8.85, 5.29, BACK), 0.0, Vector2(2.5, 1.41), 1280, 54],
	["wall-5", Vector3(9.6, 4.05, BACK), 0.0, Vector2(2.9, 1.63), 1280, 54], ["wall-6", Vector3(HALF, 1.95, -4.75), -PI * 0.5, Vector2(1.1, 1.96), 720, 36],
	["wall-7", Vector3(HALF, 2.05, -7.0), -PI * 0.5, Vector2(2.6, 1.46), 1280, 54]]
## Столы перед телевизором: x и имена двух мониторов.
const DESKS := [[-3.3, "desk-1", "desk-2"], [0.0, "desk-3", "desk-4"], [3.3, "desk-5", "desk-6"]]
const DESK_Z := -6.2
## Круглые скамьи с растениями по сторонам от прямого пути к телевизору.
const ISLES := [Vector3(-4.6, 0, 3.6), Vector3(4.6, 0, 3.6)]

const OAK := Color(0.60, 0.49, 0.36)
const STEEL := Color(0.30, 0.315, 0.335)
const DAY := Color(1.0, 0.97, 0.92)
const INK := Color(0.13, 0.17, 0.20)

var doors: Array[ProjectDoor] = []

var _rows: Array[Array] = []


func _ready() -> void:
	ambient = Color(0.80, 0.82, 0.84)
	sight = 40.0
	_shell()
	_portal()
	for k in ISLES.size():
		_isle(ISLES[k], 40 + k * 10)
	_transit()
	_wall()
	var before := get_child_count()
	_stairs()
	for k in range(before, get_child_count()):
		if not get_child(k).has_meta("zones"):
			get_child(k).set_meta("zones", 2)
	_railing()
	_rest()
	var soft := _lounge()
	_desks()
	_lights()
	for k in DOORS.size():
		var door := ProjectDoor.new()
		door.name = "Door%d" % (k + 1)
		door.position = Vector3(DOORS[k].x * HALF, 0, DOORS[k].y)
		door.rotation.y = -DOORS[k].x * PI * 0.5
		add_child(door)
		door.setup(k)
		doors.append(door)
	_layers()
	var marks: Array[Rect2] = [Rect2(-3.95, FRONT - 0.62, 1.9, 0.46), Rect2(2.05, FRONT - 0.62, 1.9, 0.46), Rect2(HALF - 0.66, -7.95, 0.46, 1.9)]
	for desk: Array in DESKS:
		marks.append(Rect2(desk[0] - 0.75, DESK_Z - 0.30, 1.5, 0.6))
	add_child(Surfaces.ground(marks + soft, 0.30, 0.42))
	var probe := _mirror(Vector3(0, CEILING * 0.5, (FRONT + BACK) * 0.5), Vector3(HALF * 2.0, CEILING, FRONT - BACK), 3 << zone, 1 << zone)
	probe.origin_offset = Vector3(0, 1.6 - CEILING * 0.5, 0.0)
	refresh()
	var deploy: Array[Dictionary] = []
	if feeds.known():
		deploy.assign(feeds.overview.projects)
	deploy.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.stage == "failed" and b.stage != "failed")
	_screens_on({"tv": Feeds.OVERVIEW, "wall-1": ["log", ""], "wall-2": Feeds.PROJECTS, "wall-3": ["top", ""], "wall-5": "deploy:" + deploy[0].name if deploy else Feeds.OFF,
		"desk-1": ["shell", ""], "desk-3": ["shell", ""], "desk-4": Feeds.OVERVIEW})


## Приводит двери и указатель к сведениям. Узлы не пересоздаются.
func refresh() -> void:
	var state := feeds.status()
	var known := feeds.known()
	var projects: Array[Dictionary] = []
	if known:
		projects = feeds.overview.projects
	var turn := Vector3(-HALF, 1.1, LIFT_Z)
	spawns = {"start": [Vector3(0, 0, 9.9), 0.0], "lift": [Vector3(-HALF + 1.25, 0, LIFT_Z), -PI * 0.5], "stairs": [Vector3(PIT.position.x - 0.9, 0, PIT.get_center().y), PI * 0.5]}
	spots = [{"id": "home", "kind": "home", "point": Vector3(0, 1.1, FRONT), "reach": 1.5, "title": "Вернуться домой", "note": "Личная серверная"},
		{"id": "lift", "kind": "places", "point": turn, "reach": 1.5, "title": "Лифт", "note": "Выбрать этаж"},
		{"id": "stairs", "kind": "go", "place": SERVER, "spawn": "stairs", "point": Vector3(PIT.position.x + 0.2, 1.1, PIT.get_center().y), "reach": 1.4, "title": "Спуститься на инженерный этаж", "note": "−1 · зал 01"}]
	for k in doors.size():
		var item: Dictionary = projects[k] if k < projects.size() else {}
		doors[k].bind(item, state)
		if item:
			spawns["door:" + item.name] = [doors[k].position - Vector3(DOORS[k].x * 1.25, 0, 0), DOORS[k].x * PI * 0.5]
			spots.append({"id": "door:" + item.name, "kind": "go", "place": PROJECT, "project": item.name, "spawn": "start", "point": doors[k].position + Vector3(0, 1.1, 0), "reach": 1.9,
				"title": "Войти: %s · %s" % [item.room, item.name], "note": "%s\n%s" % ["Работает " + item.active if item.active else "Работающая версия неизвестна", feeds.Overview.attempt(item)]})
	_directory(projects, known)


## Этажи сверху вниз. Проекты этажа в одной строке.
func _directory(projects: Array[Dictionary], known: bool) -> void:
	var floors := {1: ["Вы здесь"], -1: ["Инженерный этаж, зал 01"]}
	for item in projects:
		if not floors.has(item.floor):
			floors[item.floor] = []
		floors[item.floor].append("%s %s" % [item.room, item.name])
	var order := floors.keys()
	order.sort()
	order.reverse()
	for k in ROWS:
		var number := ""
		var text := ""
		if k < order.size():
			number = str(order[k]).replace("-", "−")
			text = " · ".join(floors[order[k]])
		if k == ROWS - 1 and order.size() > ROWS:
			number = "…"
			text = "ещё этажей: %d" % (order.size() - ROWS + 1)
		Fit.line(_rows[k][0], number, 0.30)
		Fit.line(_rows[k][1], text, 1.44)
	if not known:
		Fit.line(_rows[ROWS - 1][1], "Проекты: нет данных", 1.44)


func crossed(point: Vector3) -> Dictionary:
	var at := to_local(point)
	if at.z > FRONT + 0.06 and absf(at.x) < Portal.HALF:
		return {"kind": "home"}
	if at.x > PIT.position.x - 0.12 and at.x < PIT.position.x + 0.9 and at.z < PIT.end.y:
		return {"kind": "go", "place": SERVER, "spawn": "stairs"}
	return {}


func _shell() -> void:
	var mid := (FRONT + BACK) * 0.5
	var depth := FRONT - BACK
	var stone := Surfaces.wall({"upper": Color(0.64, 0.62, 0.585), "panel": Vector2(1.4, 1.4), "base_rough": 0.24, "mottle": 0.6})
	# Пол вокруг проёма лестницы.
	for r: Rect2 in [Rect2(-HALF - 0.2, PIT.end.y, HALF * 2.0 + 0.4, FRONT + NICHE - PIT.end.y), Rect2(-HALF - 0.2, BACK - 0.2, HALF + 0.2 + PIT.position.x, PIT.end.y - BACK + 0.2),
			Rect2(PIT.position.x, BACK - 0.2, HALF + 0.2 - PIT.position.x, PIT.position.y - BACK + 0.2), Rect2(PIT.end.x, PIT.position.y, HALF + 0.2 - PIT.end.x, PIT.size.y)]:
		_slab(Vector3(r.get_center().x, -0.1, r.get_center().y), Vector3(r.size.x, 0.2, r.size.y), stone)
	# Над ступенями стоять можно: переход срабатывает на верхней.
	_solid(Vector3(PIT.get_center().x, -0.05, PIT.get_center().y), Vector3(PIT.size.x, 0.1, PIT.size.y))
	var wall := Surfaces.wall({"upper": Color(0.86, 0.85, 0.82), "lower": Color(0.86, 0.85, 0.82), "split": -1.0, "panel": Vector2(2.0, 1.5), "base_rough": 0.85, "mottle": 0.25})
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(s * (HALF + 0.1), CEILING * 0.5, mid), Vector3(0.2, CEILING, depth + 0.4), wall)
		_slab(Vector3(s * (HALF + Portal.HALF) * 0.5, CEILING * 0.5, FRONT + NICHE * 0.5), Vector3(HALF - Portal.HALF, CEILING, NICHE), wall)
	_slab(Vector3(0, (CEILING + Portal.TOP) * 0.5, FRONT + NICHE * 0.5), Vector3(Portal.HALF * 2.0, CEILING - Portal.TOP, NICHE), wall)
	_slab(Vector3(0, Portal.TOP * 0.5, FRONT + NICHE + 0.05), Vector3(Portal.HALF * 2.0 + 0.4, Portal.TOP + 0.4, 0.1), Surfaces.wall({"upper": Color(0.03, 0.03, 0.035), "lower": Color(0.03, 0.03, 0.035)}))
	_slab(Vector3(0, CEILING * 0.5, BACK - 0.1), Vector3(HALF * 2.0, CEILING, 0.2), wall)
	_slab(Vector3(0, CEILING + 0.1, mid), Vector3(HALF * 2.0 + 0.4, 0.2, depth + 0.4), Surfaces.wall({"upper": Color(0.90, 0.90, 0.88), "panel": Vector2(3.5, 3.5), "base_rough": 0.9, "mottle": 0.2}))

	var kit := Kit.new()
	# Балки, плинтус, колонны.
	kit.paint(Color(0.80, 0.80, 0.78), 0.85)
	for z: float in [-9.5, -3.4, 0.0, 4.2, 12.0]:
		kit.box(Vector3(0, CEILING - 0.16, z), Vector3(HALF * 2.0, 0.32, 0.26), 0.02)
	kit.paint(Color(0.26, 0.28, 0.30), 0.6)
	var columns := Kit.new()
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (HALF - 0.012), 0.06, mid), Vector3(0.024, 0.12, depth), 0.004)
		kit.box(Vector3(s * (HALF + Portal.HALF + 0.1) * 0.5, 0.06, FRONT - 0.012), Vector3(HALF - Portal.HALF - 0.1, 0.12, 0.024), 0.004)
	for s: float in [-1.0, 1.0]:
		for z: float in [-5.2, 1.6, 8.2]:
			var foot := Vector3(s * 7.9, 0, z)
			columns.paint(Color(0.80, 0.79, 0.76), 0.75).cylinder(foot, foot + Vector3(0, CEILING, 0), 0.23, 32, false)
			columns.paint(Color(0.26, 0.28, 0.30), 0.5, true).cylinder(foot, foot + Vector3(0, 0.12, 0), 0.245, 32)
			columns.paint(OAK, 0.55).cylinder(foot + Vector3(0, 0.12, 0), foot + Vector3(0, 2.4, 0), 0.238, 32, false)
			_round(foot, 0.25, CEILING)
	# Светлые матовые окна над дверями.
	for spot: Vector2 in DOORS:
		var c := Vector3(spot.x * (HALF - 0.01), 5.25, spot.y)
		kit.paint(Color(0.86, 0.93, 1.0), 0.23, false, Kit.GLOW).box(c, Vector3(0.012, 1.6, 3.2))
		kit.paint(STEEL, 0.5, true)
		for s: float in [-1.0, 1.0]:
			kit.box(c + Vector3(0, s * 0.83, 0), Vector3(0.08, 0.06, 3.32), 0.008)
			kit.box(c + Vector3(0, 0, s * 1.63), Vector3(0.08, 1.6, 0.06), 0.008)
		kit.box(c, Vector3(0.05, 1.6, 0.05), 0.006)
	_thin(kit, "Structure")
	add_child(columns.instance("Columns"))


## Плоские и тонкие детали теней не отбрасывают: их край на стене шёл бы зубцами.
func _thin(kit: Kit, title: String) -> void:
	var node := kit.instance(title)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)


func _portal() -> void:
	var portal := Portal.new()
	portal.name = "HomePortal"
	portal.position = Vector3(0, 0, FRONT)
	portal.rotation.y = PI
	add_child(portal)
	portal.setup(_solid(portal.position + Vector3(0, Portal.TOP * 0.5, 0.10), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.10)))
	portal.lead_home()
	_veil(portal.position + Vector3(0, Portal.TOP * 0.5, 0.17), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.30))


## Круглая скамья с кадкой.
func _isle(at_floor: Vector3, seed_value: int) -> void:
	var kit := Kit.new()
	kit.paint(Color(0.42, 0.42, 0.41), 0.42).cylinder(at_floor + Vector3(0, -0.01, 0), at_floor + Vector3(0, 0.002, 0), 2.25, 64)
	kit.paint(Color(0.20, 0.21, 0.22), 0.7).cylinder(at_floor, at_floor + Vector3(0, 0.38, 0), 1.32, 48, false)
	kit.paint(OAK, 0.5).cylinder(at_floor + Vector3(0, 0.38, 0), at_floor + Vector3(0, 0.45, 0), 1.55, 56)
	kit.paint(Color(0.80, 0.78, 0.74), 0.7).cylinder(at_floor + Vector3(0, 0.45, 0), at_floor + Vector3(0, 0.76, 0), 0.98, 48)
	kit.paint(Color(0.07, 0.045, 0.03), 0.95).cylinder(at_floor + Vector3(0, 0.761, 0), at_floor + Vector3(0, 0.764, 0), 0.90, 40)
	for k in 7:
		var turn := k * TAU / 6.0
		var at := at_floor + (Vector3.ZERO if k == 6 else Vector3(cos(turn), 0, sin(turn)) * 0.58)
		var scale := 0.95 if k == 6 else 0.66 + 0.07 * (k % 3)
		_plant(kit, at + Vector3(0, 0.76 - 0.27 * scale, 0), scale, seed_value + k, false)
	add_child(kit.instance("Isle%d" % seed_value))
	_round(at_floor, 1.55, 0.45)
	for k in 6:
		var turn := (k + 0.5) * TAU / 6.0
		_seat(at_floor + Vector3(cos(turn), 0, sin(turn)) * 1.30 + Vector3(0, 0.45, 0), atan2(-cos(turn), -sin(turn)), Vector2(0.30, 0.25), {"wide": true, "title": "Сесть на скамью"})
	_round(at_floor, 1.0, 1.3)


## Лифт на рейках в левой стене и указатель этажей рядом. Указатель вниз — над лестницей.
func _transit() -> void:
	var kit := Kit.new()
	var side := Basis(Vector3.UP, PI * 0.5)
	kit.at = Transform3D(side, Vector3(-HALF, 0, LIFT_Z))
	# Рейки: шаг крупный, вдали не рябит.
	kit.paint(Color(0.20, 0.17, 0.14), 0.8).box(Vector3(0, CEILING * 0.5, 0.004), Vector3(3.6, CEILING, 0.008))
	kit.paint(OAK, 0.6)
	for k in 18:
		var x := -1.7 + k * 0.20
		var low := 3.0 if absf(x) < 1.55 else 0.0
		kit.box(Vector3(x, (CEILING + low) * 0.5, 0.030), Vector3(0.13, CEILING - low, 0.045), 0.008)
	kit.paint(Color(0.80, 0.79, 0.76), 0.6).box(Vector3(0, 1.5, 0.006), Vector3(3.1, 3.0, 0.012))
	kit.paint(STEEL, 0.45, true).box(Vector3(0, 3.0, 0.05), Vector3(3.2, 0.06, 0.09), 0.008)
	_lift(kit, 0.012, "1", INK, Vector2(0, 2.65), 150)
	kit.at = Transform3D(side, Vector3(-HALF + 0.03, 1.85, DIRECTORY_Z))
	kit.paint(Color(0.115, 0.13, 0.155), 0.75).box(Vector3.ZERO, Vector3(2.0, 1.5, 0.05), 0.012)
	kit.paint(Color(0.86, 0.42, 0.10), 0.6).box(Vector3(0, 0.44, 0.026), Vector3(1.8, 0.012, 0.002))
	_sign_at(kit, Vector3(0, 0.58, 0.028), "ЭТАЖИ", 72, Color(0.95, 0.97, 1.0), 0.0019, false)
	for k in ROWS:
		var row := []
		for item: Array in [[-0.88, 76, Color(1.0, 0.70, 0.30)], [-0.54, 58, Color(0.86, 0.90, 0.94)]]:
			var label := _sign_at(kit, Vector3(item[0], 0.28 - k * 0.215, 0.028), "", item[1], item[2], 0.0021, false)
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			row.append(label)
		_rows.append(row)
	kit.at = Transform3D.IDENTITY
	var way := Vector3(PIT.position.x + 1.55, 2.55, BACK + 0.03)
	kit.paint(Color(0.115, 0.13, 0.155), 0.75).box(way, Vector3(2.9, 0.62, 0.05), 0.012)
	kit.paint(Color(1.0, 0.70, 0.30), 0.30, false, Kit.GLOW)
	for line: Array in [[Vector3(-1.32, 0.17, 0.03), Vector3(-1.02, -0.13, 0.03)], [Vector3(-1.02, -0.16, 0.03), Vector3(-1.02, 0.06, 0.03)], [Vector3(-0.99, -0.13, 0.03), Vector3(-1.23, -0.13, 0.03)]]:
		kit.cylinder(way + line[0], way + line[1], 0.017, 8)
	var title := _sign(way + Vector3(-0.82, 0.10, 0.028), 0.0, "ИНЖЕНЕРНЫЙ ЭТАЖ", 74, Color(0.95, 0.97, 1.0), 0.0021, false)
	var note := _sign(way + Vector3(-0.82, -0.12, 0.028), 0.0, "−1 · зал 01", 56, Color(0.70, 0.78, 0.84), 0.0021, false)
	for label: Label3D in [title, note]:
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	Fit.line(title, title.text, 2.15)
	_thin(kit, "Transit")


## Телевизор на тёмной панели и мониторы вокруг него.
func _wall() -> void:
	var kit := Kit.new()
	kit.paint(Color(0.24, 0.255, 0.275), 0.85).box(Vector3(0, CEILING * 0.5, BACK + 0.02), Vector3(TV.x + 0.6, CEILING, 0.04))
	kit.paint(Color(0.26, 0.28, 0.30), 0.6)
	for run: Vector2 in [Vector2(-HALF, -TV.x * 0.5 - 0.3), Vector2(TV.x * 0.5 + 0.3, PIT.position.x)]:
		kit.box(Vector3((run.x + run.y) * 0.5, 0.06, BACK + 0.012), Vector3(run.y - run.x, 0.12, 0.024), 0.004)
	_thin(kit, "WallPanel")
	_screen("tv", Vector3(0, 4.12, BACK + 0.10), 0.0, TV, 3200, 96, 0.05)
	for item: Array in WALL:
		var out := Basis(Vector3.UP, item[2]).z
		_screen(item[0], item[1] + out * 0.06, item[2], item[3], item[4], item[5])


func _desks() -> void:
	for item: Array in DESKS:
		var desk := Workstation.new()
		desk.name = "Desk_" + item[1]
		desk.names = [item[1], item[2]]
		desk.lamp = false
		desk.wood = OAK
		desk.position = Vector3(item[0], 0, DESK_Z)
		add_child(desk)
		desk.build(_solid)
		_desk_seat(desk)
		screens.append_array(desk.screens)


## Шахта лестницы. Внизу видны настоящие стойки, поэтому понятно, куда она ведёт.
func _stairs() -> void:
	var far := HALF + 1.6
	var length := far - PIT.position.x
	var middle := (far + PIT.position.x) * 0.5
	var wall := Surfaces.wall({"upper": Color(0.50, 0.52, 0.54), "lower": Color(0.50, 0.52, 0.54), "split": -9.0, "panel": Vector2(1.4, 1.2), "base_rough": 0.8})
	for z: float in [PIT.position.y - 0.05, PIT.end.y + 0.05]:
		_slab(Vector3(middle, PIT_FLOOR * 0.5 - 0.1, z), Vector3(length, -PIT_FLOOR - 0.2, 0.1), wall, false)
	_slab(Vector3(far + 0.05, PIT_FLOOR * 0.5 - 0.1, PIT.get_center().y), Vector3(0.1, -PIT_FLOOR - 0.2, PIT.size.y + 0.2), wall, false)
	_slab(Vector3(middle, PIT_FLOOR - 0.05, PIT.get_center().y), Vector3(length, 0.1, PIT.size.y + 0.2), Surfaces.wall({"upper": Color(0.34, 0.35, 0.36), "panel": Vector2(0.6, 0.6), "base_rough": 0.5}), false)
	var kit := Kit.new()
	var steps := 14
	var rise := -PIT_FLOOR / steps
	for k in steps:
		var top := -rise * k
		var c := Vector3(PIT.position.x + 0.27 * (k + 0.5), top - rise * 0.5, PIT.get_center().y)
		# Верхняя ступень вровень с полом сливалась бы с ним, поэтому первая уже ниже.
		kit.paint(Color(0.56, 0.55, 0.53), 0.7).box(c - Vector3(0, rise * 0.5 + 0.02, 0), Vector3(0.27, rise, PIT.size.y))
		kit.paint(Color(0.86, 0.42, 0.10), 0.7).box(c + Vector3(0.115, -0.019, 0), Vector3(0.035, 0.004, PIT.size.y - 0.1))
	kit.paint(STEEL, 0.4, true).tube(PackedVector3Array([Vector3(PIT.position.x + 0.1, 0.88, PIT.position.y + 0.09), Vector3(PIT.position.x + 3.8, PIT_FLOOR + 0.92, PIT.position.y + 0.09), Vector3(PIT.position.x + 4.4, PIT_FLOOR + 0.92, PIT.position.y + 0.09)]), 0.022, 10)
	_thin(kit, "Stairs")
	for k in 2:
		var rack := Rack.new()
		rack.position = Vector3(far - Rack.DEPTH * 0.5, PIT_FLOOR, PIT.get_center().y + (k - 0.5) * 0.66)
		rack.rotation.y = PI * 0.5
		add_child(rack)
		rack.setup("pit-%d" % k, "AB"[k] + "01", "web" if k else "compute", Color(0.055, 0.40, 0.44), 3 + k)
		if feeds:
			rack.observe(feeds.racks)
			spots.append({"id": "rack:" + str(rack.name), "kind": "racks", "code": str(rack.name),
				"point": rack.position - rack.basis.z * 0.62 + Vector3(0, 1.1, 0), "reach": 1.1,
				"title": "Стойка " + str(rack.name), "note": "Контейнеры Docker" if k else "Службы systemd"})
		for part in rack.get_children():
			part.set_meta("zones", 2)
	for item: Array in [[Vector3(PIT.position.x + 1.2, -0.05, PIT.get_center().y), Color(1.0, 0.95, 0.88), 0.55, 3.0], [Vector3(far - 1.75, PIT_FLOOR + 1.75, PIT.get_center().y), Color(0.74, 0.92, 1.0), 1.5, 3.6]]:
		_glow(item[0], item[1], item[2], item[3]).set_meta("zones", 2)


## Стеклянное ограждение проёма.
func _railing() -> void:
	var glass := StandardMaterial3D.new()
	glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass.albedo_color = Color(0.62, 0.78, 0.82, 0.16)
	glass.roughness = 0.25
	glass.metallic_specular = 0.3
	var kit := Kit.new()
	kit.paint(OAK, 0.5)
	kit.box(Vector3(PIT.get_center().x, 1.06, PIT.end.y + 0.05), Vector3(PIT.size.x + 0.1, 0.05, 0.07), 0.012)
	kit.box(Vector3(PIT.end.x + 0.05, 1.06, PIT.get_center().y), Vector3(0.07, 0.05, PIT.size.y + 0.17), 0.012)
	kit.paint(STEEL, 0.45, true)
	kit.box(Vector3(PIT.get_center().x, 0.03, PIT.end.y + 0.05), Vector3(PIT.size.x + 0.1, 0.06, 0.05), 0.006)
	kit.box(Vector3(PIT.end.x + 0.05, 0.03, PIT.get_center().y), Vector3(0.05, 0.06, PIT.size.y + 0.1), 0.006)
	for x: float in [PIT.position.x - 0.02, PIT.get_center().x, PIT.end.x + 0.05]:
		kit.box(Vector3(x, 0.53, PIT.end.y + 0.05), Vector3(0.04, 1.02, 0.05), 0.006)
	_thin(kit, "Railing")
	for item: Array in [[Vector3(PIT.get_center().x, 0.55, PIT.end.y + 0.05), Vector3(PIT.size.x, 0.96, 0.012)], [Vector3(PIT.end.x + 0.05, 0.55, PIT.get_center().y), Vector3(0.012, 0.96, PIT.size.y)]]:
		var pane := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = item[1]
		pane.mesh = mesh
		pane.material_override = glass
		pane.position = item[0]
		pane.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(pane)
		_solid(item[0], Vector3(maxf(item[1].x, 0.08), 1.1, maxf(item[1].z, 0.08)))
	# Дальше второй ступени не пройти, даже с разбега.
	_solid(Vector3(PIT.position.x + 1.0, 0.6, PIT.get_center().y), Vector3(0.1, 1.2, PIT.size.y))


## Скамьи и растения у стен.
func _rest() -> void:
	var kit := Kit.new()
	for at: Vector3 in [Vector3(-3.0, 0, FRONT - 0.39), Vector3(3.0, 0, FRONT - 0.39), Vector3(-6.6, 0, FRONT - 0.39), Vector3(6.6, 0, FRONT - 0.39)]:
		kit.paint(Color(0.80, 0.79, 0.76), 0.7)
		for s: float in [-0.7, 0.7]:
			kit.box(at + Vector3(s, 0.20, 0), Vector3(0.10, 0.40, 0.40), 0.01)
		kit.paint(OAK, 0.5).box(at + Vector3(0, 0.43, 0), Vector3(1.9, 0.06, 0.46), 0.012)
		_solid(at + Vector3(0, 0.23, 0), Vector3(1.9, 0.46, 0.46))
		for s: float in [-0.45, 0.45]:
			_seat(at + Vector3(s, 0.46, 0), 0.0, Vector2(0.42, 0.23), {"wide": true, "title": "Сесть на скамью"})
	var seed_value := 60
	for at: Vector3 in [Vector3(-4.8, 0, FRONT - 0.42), Vector3(4.8, 0, FRONT - 0.42), Vector3(-1.45, 0, FRONT - 0.42), Vector3(1.45, 0, FRONT - 0.42), Vector3(HALF - 0.42, 0, -8.6), Vector3(-HALF + 0.42, 0, -10.75)]:
		_plant(kit, at, 1.5, seed_value)
		_round(at, 0.26, 1.2)
		seed_value += 1
	# Скамья под монитором у правой стены.
	var at := Vector3(HALF - 0.43, 0, -7.0)
	kit.paint(Color(0.80, 0.79, 0.76), 0.7)
	for s: float in [-0.7, 0.7]:
		kit.box(at + Vector3(0, 0.20, s), Vector3(0.40, 0.40, 0.10), 0.01)
	kit.paint(OAK, 0.5).box(at + Vector3(0, 0.43, 0), Vector3(0.46, 0.06, 1.9), 0.012)
	_solid(at + Vector3(0, 0.23, 0), Vector3(0.46, 0.46, 1.9))
	for s: float in [-0.45, 0.45]:
		_seat(at + Vector3(0, 0.46, s), PI * 0.5, Vector2(0.42, 0.23), {"wide": true, "title": "Сесть на скамью"})
	add_child(kit.instance("Rest"))


## Слева диван и кресла с видом на телевизор, справа два столика со стульями. Середина зала и подходы к дверям свободны.
func _lounge() -> Array[Rect2]:
	var kit := Kit.new()
	var marks: Array[Rect2] = []
	var c := Vector3(-5.15, 0, -1.25)
	Furniture.rug(kit, c, Vector2(2.15, 1.75), [Color(0.17, 0.22, 0.25), Color(0.52, 0.50, 0.45), Color(0.27, 0.34, 0.36)])
	marks.append(_couch(kit, c + Vector3(0, 0, 1.30), 0.0, 3, Color(0.22, 0.33, 0.37), OAK * 0.75, [Color(0.76, 0.38, 0.12), Color(0.74, 0.69, 0.60)]))
	marks.append(_couch(kit, c + Vector3(-1.62, 0, -0.35), -PI * 0.5, 1, Color(0.60, 0.35, 0.18), OAK * 0.75))
	marks.append(_couch(kit, c + Vector3(1.62, 0, -0.35), PI * 0.5, 1, Color(0.62, 0.59, 0.53), OAK * 0.75))
	var t := c + Vector3(0, 0, -0.20)
	kit.paint(OAK, 0.5).box(t + Vector3(0, 0.385, 0), Vector3(1.10, 0.035, 0.56), 0.010)
	kit.paint(OAK * 0.75, 0.6).box(t + Vector3(0, 0.16, 0), Vector3(1.0, 0.02, 0.46), 0.004)
	kit.paint(STEEL, 0.45, true)
	for sx: float in [-0.50, 0.50]:
		for sz: float in [-0.23, 0.23]:
			kit.box(t + Vector3(sx, 0.185, sz), Vector3(0.028, 0.37, 0.028), 0.003)
	_solid(t + Vector3(0, 0.20, 0), Vector3(1.10, 0.40, 0.56))
	marks.append(Rect2(t.x - 0.5, t.z - 0.22, 1.0, 0.44))
	Furniture.cup(kit, t + Vector3(-0.34, 0.4025, 0.10), Color(0.86, 0.84, 0.78))
	for k in 3:
		kit.at = Transform3D(Basis(Vector3.UP, [0.10, -0.16, 0.24][k]), t + Vector3(0.26, 0.4025 + 0.010 + k * 0.020, 0.0))
		kit.paint([Color(0.12, 0.30, 0.34), Color(0.72, 0.68, 0.60), Color(0.72, 0.36, 0.12)][k], 0.75).box(Vector3.ZERO, Vector3(0.21, 0.018, 0.28), 0.003)
	kit.at = Transform3D.IDENTITY
	var tones := [Color(0.22, 0.33, 0.37), Color(0.60, 0.35, 0.18), Color(0.62, 0.59, 0.53)]
	for item: Array in [[Vector3(4.15, 0, -2.55), 0.0], [Vector3(6.05, 0, -0.35), PI * 0.25]]:
		var at: Vector3 = item[0]
		Furniture.round_table(kit, at, 0.44, 0.745, OAK, STEEL)
		_round(at, 0.44, 0.745)
		marks.append(Rect2(at.x - 0.2, at.z - 0.2, 0.4, 0.4))
		marks.append_array(_chairs(at, 0.44, 4, item[1], tones, OAK * 0.75))
		Furniture.cup(kit, at + Vector3(0.16, 0.745, 0.12), Color(0.86, 0.84, 0.78))
	Furniture.cup(kit, Vector3(4.02, 0.745, -2.72), Color(0.76, 0.38, 0.12))
	add_child(kit.instance("Lounge"))
	return marks


func _glow(at: Vector3, color: Color, energy: float, reach: float) -> OmniLight3D:
	var light := OmniLight3D.new()
	light.position = at
	light.light_color = color
	light.light_energy = energy
	light.light_specular = 0.1
	light.omni_range = reach
	light.omni_attenuation = 1.0
	add_child(light)
	return light


## Девять потолочных панелей и отражённый свет у стен. Тени дают отдельные узкие светильники:
## у широких под таким потолком край тени был бы грубым.
func _lights() -> void:
	var kit := Kit.new()
	for x: float in [-7.6, 0.0, 7.6]:
		for z: float in [-6.5, 2.1, 8.6]:
			var c := Vector3(x, CEILING - 0.03, z)
			kit.paint(Color(0.62, 0.64, 0.66), 0.5, true).box(c, Vector3(5.2, 0.06, 2.4), 0.01)
			kit.paint(DAY, 0.30, false, Kit.GLOW).box(c - Vector3(0, 0.031, 0), Vector3(5.06, 0.006, 2.26))
			var light := Lamp.new()
			light.setup(c - Vector3(0, 0.05, 0), DAY, 3.0, false, 1 << zone | PEOPLE)
			light.spot_range = 13.0
			light.distance_fade_begin = sight
			add_child(light)
	for x: float in [-3.8, 3.8]:
		for z: float in [-3.4, 5.6]:
			var key := Lamp.new()
			key.cone = 52.0
			key.cone_shadow = 52.0
			key.setup(Vector3(x, CEILING - 0.1, z), DAY, 3.2, true, 1 << zone | PEOPLE)
			key.spot_range = 10.5
			key.distance_fade_begin = sight
			key.distance_fade_shadow = 18.0
			add_child(key)
	_thin(kit, "Panels")
	for s: float in [-1.0, 1.0]:
		for z: float in [-8.0, -0.4, 7.4]:
			_glow(Vector3(s * 9.6, 4.0, z), Color(0.95, 0.97, 1.0), 1.0, 8.0)
	_glow(Vector3(0, 4.6, 9.0), DAY, 0.8, 7.5)
	# Отсвет телевизора на полу и столах.
	_glow(Vector3(0, 3.6, BACK + 2.2), Color(0.56, 0.80, 0.95), 0.7, 7.0)
