extends "res://scripts/world/room.gd"
## Участок дата-центра: два ряда стоек, холодный коридор, рабочее место, выход к лифту.
## Холодный коридор вдоль Z, лифт со стороны −Z.

const Rack := preload("res://scripts/world/rack.gd")
const DemoSource := preload("res://scripts/world/demo_source.gd")
const Workstation := preload("res://scripts/world/workstation.gd")

const LEFT := -4.6
const RIGHT := 4.6
const BACK := -6.0
const FRONT := 5.4
const CEILING := 3.5
const DOOR_HALF := 0.58
const DOOR_TOP := 2.16
const HALL_BACK := -9.0
const HALL_HALF := 1.7
const HALL_TOP := 2.7
## Дверь на лестницу в правой стене тамбура.
const STAIR_Z := -7.75

const RACK_X := 1.8
const RACK_COUNT := 9

const TEAL := Color(0.055, 0.40, 0.44)
const YELLOW := Color(0.83, 0.56, 0.07)
const VIOLET := Color(0.27, 0.22, 0.62)
const WHITE := Color(0.72, 0.74, 0.77)

## Ряд, место, поворот, наборы и цвета. Группы по три стойки: цвет защёлок помогает ориентироваться в ряду.
const PLAN := [
	["A", -RACK_X, -90.0, ["storage", "network", "web", "compute", "web", "compute", "storage", "empty", "storage"], [TEAL, TEAL, TEAL, YELLOW, YELLOW, YELLOW, VIOLET, VIOLET, VIOLET]],
	["B", RACK_X, 90.0, ["web", "compute", "storage", "web", "storage", "network", "compute", "web", "compute"], [VIOLET, VIOLET, VIOLET, TEAL, TEAL, TEAL, YELLOW, YELLOW, YELLOW]],
]

## Идентификатор → узел стойки.
var racks := {}

func _ready() -> void:
	spawns = {"start": [Vector3(0, 0, 3.75), 0.0], "lift": [Vector3(0, 0, HALL_BACK + 1.05), PI], "stairs": [Vector3(HALL_HALF - 0.75, 0, STAIR_Z), deg_to_rad(152.0)]}
	spots = [{"id": "lift", "kind": "places", "point": Vector3(0, 1.1, HALL_BACK), "reach": 1.35, "title": "Лифт", "note": "Выбрать этаж"},
		{"id": "stairs", "kind": "go", "place": LOBBY, "spawn": "stairs", "point": Vector3(HALL_HALF, 1.1, STAIR_Z), "reach": 1.25, "title": "Подняться в вестибюль", "note": "1 · главный этаж"}]
	_shell()
	var before := get_child_count()
	_hall()
	for k in range(before, get_child_count()):
		if not get_child(k).has_meta("zones"):
			get_child(k).set_meta("zones", 2)
	_rows()
	_overhead()
	_service()
	_lights()
	var desk := Workstation.new()
	desk.name = "Desk"
	desk.names = ["hall-desk"]
	desk.position = Vector3(-2.75, 0, BACK + 0.47)
	add_child(desk)
	desk.build(_solid)
	_desk_seat(desk)
	screens.append_array(desk.screens)
	_finish()
	if feeds:
		_projects()
		for id: String in racks:
			if spawns.has("rack:" + id):
				continue
			var rack: Rack = racks[id]
			rack.observe(feeds.racks)
			spots.append({"id": "rack:" + id, "kind": "racks", "code": str(rack.name),
				"point": rack.position - rack.basis.z * 0.62 + Vector3(0, 1.1, 0), "reach": 1.15,
				"title": "Стойка " + str(rack.name), "note": "Службы systemd" if str(rack.name).begins_with("A") else "Контейнеры Docker"})
		_screens_on({"hall-desk": ["shell", ""]})


## Стойка проекта ведёт в его комнату. Связь по ID стойки, а не по месту в ряду.
func _projects() -> void:
	if not feeds.known():
		return
	for item in feeds.overview.projects:
		if not racks.has(item.object):
			continue
		var rack: Node3D = racks[item.object]
		var out := -rack.basis.z
		spawns["rack:" + item.object] = [rack.position + out * 1.45, atan2(out.x, out.z)]
		spots.append({"id": "rack:" + item.object, "kind": "go", "place": PROJECT, "project": item.name, "spawn": "rack", "point": rack.position + out * 0.62 + Vector3(0, 1.1, 0), "reach": 1.25,
			"title": "Комната проекта " + item.name, "note": "%s · этаж %d" % [item.room, item.floor]})


func _finish() -> void:
	# Тамбур занимает следующий слой.
	_layers()
	add_child(Surfaces.ground([
		Rect2(-RACK_X - Rack.DEPTH * 0.5, -Rack.WIDTH * RACK_COUNT * 0.5, Rack.DEPTH, Rack.WIDTH * RACK_COUNT),
		Rect2(RACK_X - Rack.DEPTH * 0.5, -Rack.WIDTH * RACK_COUNT * 0.5, Rack.DEPTH, Rack.WIDTH * RACK_COUNT),
		Rect2(-1.95, FRONT - 0.83, 3.9, 0.83), Rect2(RIGHT - 0.22, -4.35, 0.22, 0.9)]))
	add_child(Surfaces.ground([Rect2(-3.45, BACK + 0.22, 1.4, 0.5), Rect2(-3.06, BACK + 0.98, 0.40, 0.40)], 0.36, 0.5))
	_mirror(Vector3(0, CEILING * 0.5, (FRONT + BACK) * 0.5), Vector3(RIGHT - LEFT, CEILING, FRONT - BACK), 3 << zone, 1 << zone)
	_mirror(Vector3(0, HALL_TOP * 0.5, (BACK + HALL_BACK) * 0.5), Vector3(HALL_HALF * 2.0, HALL_TOP, BACK - HALL_BACK), 3 << zone, 2 << zone)


func _shell() -> void:
	var floor_mat := Surfaces.floor()
	var depth := FRONT - BACK
	var mid_z := (FRONT + BACK) * 0.5
	_slab(Vector3(0, -0.1, mid_z), Vector3(RIGHT - LEFT + 0.4, 0.2, depth + 0.4), floor_mat)
	var wall := Surfaces.wall()
	_slab(Vector3(LEFT - 0.1, CEILING * 0.5, mid_z), Vector3(0.2, CEILING, depth + 0.4), wall)
	_slab(Vector3(RIGHT + 0.1, CEILING * 0.5, mid_z), Vector3(0.2, CEILING, depth + 0.4), wall)
	_slab(Vector3(0, CEILING * 0.5, FRONT + 0.1), Vector3(RIGHT - LEFT, CEILING, 0.2), wall)
	# Задняя стена с проёмом. С другой стороны её освещает тамбур.
	var side := RIGHT - DOOR_HALF
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(s * (DOOR_HALF + side * 0.5), CEILING * 0.5, BACK - 0.1), Vector3(side, CEILING, 0.2), wall).set_meta("zones", 3)
	_slab(Vector3(0, (CEILING + DOOR_TOP) * 0.5, BACK - 0.1), Vector3(DOOR_HALF * 2.0, CEILING - DOOR_TOP, 0.2), wall).set_meta("zones", 3)
	var top := Surfaces.wall({"upper": Color(0.33, 0.35, 0.38), "panel": Vector2(2.4, 2.4), "base_rough": 0.85})
	_slab(Vector3(0, CEILING + 0.1, mid_z), Vector3(RIGHT - LEFT + 0.4, 0.2, depth + 0.4), top)

	var kit := Kit.new()
	kit.paint(Color(0.30, 0.32, 0.35), 0.8)
	for z: float in [-4.6, -2.3, 0.0, 2.3, 4.6]:
		kit.box(Vector3(0, CEILING - 0.11, z), Vector3(RIGHT - LEFT, 0.22, 0.12), 0.01)
	# Воздуховоды с фланцами.
	for s: float in [-1.0, 1.0]:
		kit.paint(Color(0.50, 0.52, 0.55), 0.42, true).cylinder(Vector3(s * 3.75, 3.02, BACK), Vector3(s * 3.75, 3.02, FRONT), 0.20, 28, false)
		for k in 8:
			var z := BACK + 0.7 + k * 1.45
			kit.paint(Color(0.42, 0.44, 0.47), 0.4, true).cylinder(Vector3(s * 3.75, 3.02, z - 0.015), Vector3(s * 3.75, 3.02, z + 0.015), 0.222, 28)
	# Плинтус.
	kit.paint(Color(0.05, 0.055, 0.06), 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (RIGHT - 0.012), 0.05, mid_z), Vector3(0.024, 0.10, depth), 0.004)
		kit.box(Vector3(s * (DOOR_HALF + 0.08 + (side - 0.08) * 0.5), 0.05, BACK + 0.012), Vector3(side - 0.08, 0.10, 0.024), 0.004)
	kit.box(Vector3(0, 0.05, FRONT - 0.012), Vector3(RIGHT - LEFT, 0.10, 0.024), 0.004)
	add_child(kit.instance("Structure"))

	_plan_board(Vector3(-4.05, 1.72, BACK))
	_sign(Vector3(-2.75, 2.42, BACK + 0.004), 0.0, "РАБОЧЕЕ МЕСТО", 64, Color(0.80, 0.83, 0.86), 0.0024)
	_sign(Vector3(2.7, 1.86, BACK + 0.004), 0.0, "ЗАЛ 01", 200, Color(0.86, 0.42, 0.10), 0.0036)
	_sign(Vector3(2.7, 1.42, BACK + 0.004), 0.0, "ряды A и B", 72, Color(0.80, 0.83, 0.86), 0.0024)


## План зала: тот же порядок стоек, что и в рядах.
func _plan_board(pos: Vector3) -> void:
	var kit := Kit.new()
	kit.paint(Color(0.55, 0.57, 0.60), 0.4, true).box(pos + Vector3(0, 0, 0.012), Vector3(0.78, 0.98, 0.024), 0.005)
	kit.paint(Color(0.88, 0.89, 0.88), 0.55).box(pos + Vector3(0, 0, 0.0245), Vector3(0.74, 0.94, 0.003))
	var scale := 0.066
	var tones := {"A": [TEAL, YELLOW, VIOLET], "B": [VIOLET, TEAL, YELLOW]}
	for row: String in tones:
		var side := -1.0 if row == "A" else 1.0
		for k in RACK_COUNT:
			kit.paint(tones[row][k / 3], 0.6).box(pos + Vector3(side * RACK_X * scale, ((k + 0.5) * Rack.WIDTH - 3.0) * scale + 0.02, 0.027), Vector3(Rack.DEPTH, Rack.WIDTH - 0.08, 0.05) * scale)
	var ink := Color(0.12, 0.14, 0.17)
	var low := pos + Vector3(0, -5.7 * scale + 0.02, 0.027)
	kit.paint(ink, 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(pos + Vector3(s * RIGHT * scale, 0.02, 0.027), Vector3(0.006, 11.4 * scale, 0.002))
		kit.box(pos + Vector3(s * (RIGHT + DOOR_HALF) * 0.5 * scale, 5.7 * scale + 0.02, 0.027), Vector3((RIGHT - DOOR_HALF) * scale, 0.006, 0.002))
	kit.box(low, Vector3((RIGHT - LEFT) * scale, 0.006, 0.002))
	kit.paint(Color(0.05, 0.50, 0.28), 0.6).box(pos + Vector3(0, 5.7 * scale + 0.02, 0.027), Vector3(DOOR_HALF * 2.0 * scale, 0.012, 0.002))
	add_child(kit.instance("PlanBoard"))


## Выход: проём, открытая дверь, указатель, светлый тамбур с лифтом.
func _hall() -> void:
	var z0 := BACK - 0.2
	var mid := (z0 + HALL_BACK) * 0.5
	var depth := z0 - HALL_BACK
	var light_wall := Surfaces.wall({"upper": Color(0.74, 0.72, 0.68), "lower": Color(0.40, 0.42, 0.43), "stripe": Color(0.10, 0.52, 0.36)})
	var hall_floor := Surfaces.wall({"upper": Color(0.40, 0.40, 0.39), "panel": Vector2(0.6, 0.6), "base_rough": 0.38})
	_slab(Vector3(0, -0.1, (BACK - 0.2 + HALL_BACK) * 0.5), Vector3(HALL_HALF * 2.0, 0.2, depth), hall_floor)
	_slab(Vector3(0, HALL_TOP + 0.1, mid), Vector3(HALL_HALF * 2.0 + 0.4, 0.2, depth), light_wall)
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(s * (HALL_HALF + 0.1), HALL_TOP * 0.5, mid), Vector3(0.2, HALL_TOP, depth), light_wall)
	_slab(Vector3(0, HALL_TOP * 0.5, HALL_BACK - 0.1), Vector3(HALL_HALF * 2.0 + 0.4, HALL_TOP, 0.2), light_wall)

	var kit := Kit.new()
	var trim := Color(0.62, 0.64, 0.66)
	# Наличник проёма с обеих сторон.
	kit.paint(trim, 0.38, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (DOOR_HALF + 0.03), DOOR_TOP * 0.5, BACK - 0.1), Vector3(0.10, DOOR_TOP, 0.26), 0.008)
	kit.box(Vector3(0, DOOR_TOP + 0.02, BACK - 0.1), Vector3(DOOR_HALF * 2.0 + 0.16, 0.08, 0.26), 0.008)
	kit.box(Vector3(0, 0.004, BACK - 0.1), Vector3(DOOR_HALF * 2.0, 0.008, 0.26), 0.003)
	_lift(kit, HALL_BACK, "−1", Color(0.10, 0.36, 0.26))
	_door(kit, Vector3(HALL_HALF, 0, STAIR_Z), -PI * 0.5, "ЛЕСТНИЦА")
	# Наличник, дверь и указатель стоят на границе и освещаются с обеих сторон.
	var frame := kit.instance("ExitFrame")
	frame.set_meta("zones", 3)
	add_child(frame)
	if target:
		_address_board()

	# Полотно открыто внутрь тамбура.
	var leaf := Kit.new()
	var w := DOOR_HALF * 2.0 - 0.03
	leaf.paint(Color(0.10, 0.36, 0.27), 0.45).box(Vector3(w * 0.5, 1.06, 0), Vector3(w, 2.10, 0.045), 0.004)
	leaf.paint(Color(0.02, 0.025, 0.03), 0.08)
	for s: float in [-1.0, 1.0]:
		leaf.box(Vector3(w * 0.70, 1.52, s * 0.0235), Vector3(0.24, 0.62, 0.004), 0.001)
	leaf.paint(Color(0.68, 0.70, 0.72), 0.25, true)
	for s: float in [-1.0, 1.0]:
		leaf.tube(Kit.smooth([Vector3(0.14, 1.02, s * 0.022), Vector3(0.15, 1.02, s * 0.080), Vector3(w - 0.12, 1.02, s * 0.080), Vector3(w - 0.11, 1.02, s * 0.022)], 6), 0.014, 12)
		leaf.box(Vector3(w * 0.5, 0.16, s * 0.0235), Vector3(w - 0.04, 0.26, 0.004), 0.001)
	var door := leaf.instance("DoorLeaf")
	door.position = Vector3(-DOOR_HALF, 0, BACK - 0.235)
	door.rotation.y = deg_to_rad(94.0)
	door.set_meta("zones", 3)
	add_child(door)
	_solid(Vector3(-DOOR_HALF - 0.04, 1.06, BACK - 0.24 - w * 0.5), Vector3(0.10, 2.1, w))

	# Указатель выхода виден из прохода и с рабочего места.
	var sign_kit := Kit.new()
	var c := Vector3(0, 2.50, BACK + 0.24)
	sign_kit.paint(Color(0.10, 0.11, 0.12), 0.5, true)
	sign_kit.box(c, Vector3(0.86, 0.27, 0.07), 0.008)
	for s: float in [-1.0, 1.0]:
		sign_kit.cylinder(c + Vector3(s * 0.3, 0.13, 0), Vector3(s * 0.3, CEILING, c.z), 0.006, 8)
	sign_kit.paint(Color(0.02, 0.50, 0.24), 0.42, false, Kit.GLOW).box(c + Vector3(0, 0, 0.034), Vector3(0.82, 0.23, 0.006))
	_pictogram(sign_kit, c + Vector3(-0.27, 0, 0.040))
	var plate := sign_kit.instance("ExitSign")
	plate.set_meta("zones", 3)
	add_child(plate)
	_sign(c + Vector3(0.12, -0.004, 0.0415), 0.0, "ВЫХОД", 128, Color(1.0, 1.0, 1.0), 0.00105, false)


## Над проёмом со стороны лифта: чей это мир. Первое, что видно после портала.
func _address_board() -> void:
	var c := Vector3(0, 2.46, BACK - 0.215)
	var kit := Kit.new()
	kit.paint(Color(0.125, 0.14, 0.165), 0.8).box(c, Vector3(1.9, 0.36, 0.03), 0.004)
	add_child(kit.instance("AddressBoard"))
	for row: Array in [[target.name, 0.075, 60, Color(0.95, 0.97, 1.0)], [target.address, -0.075, 40, Color(0.62, 0.82, 0.90)]]:
		var label := _sign(c + Vector3(0, row[1], -0.017), PI, "", row[2], row[3], 0.0015, false)
		Fit.line(label, row[0], 1.8)


## Идущий человек и проём.
func _pictogram(kit: Kit, c: Vector3) -> void:
	kit.paint(Color(1, 1, 1), 0.34, false, Kit.GLOW)
	var stroke := func(points: Array, r: float) -> void:
		var path := PackedVector3Array()
		for p: Vector2 in points:
			path.append(c + Vector3(p.x, p.y, -0.004))
		kit.tube(path, r, 8)
	stroke.call([Vector2(0.004, 0.066), Vector2(0.010, 0.068)], 0.0135)
	stroke.call([Vector2(0.000, 0.040), Vector2(-0.012, -0.008)], 0.0115)
	stroke.call([Vector2(-0.010, -0.006), Vector2(0.022, -0.030), Vector2(0.014, -0.070)], 0.0075)
	stroke.call([Vector2(-0.014, -0.006), Vector2(-0.026, -0.040), Vector2(-0.058, -0.052)], 0.0075)
	stroke.call([Vector2(0.002, 0.040), Vector2(0.030, 0.016), Vector2(0.050, 0.026)], 0.006)
	stroke.call([Vector2(-0.004, 0.040), Vector2(-0.036, 0.024), Vector2(-0.040, -0.004)], 0.006)
	stroke.call([Vector2(0.074, 0.078), Vector2(0.074, -0.078)], 0.005)


static func _id(row: String, k: int) -> String:
	return ("rack-left" if row == "A" else "rack-right") if k == RACK_COUNT / 2 else "%s%02d" % [row, k + 1]


## Код, набор и цвет стойки с этим ID, чтобы в комнате проекта стояла такая же. Пусто — такой нет.
static func look(id: String) -> Array:
	for row: Array in PLAN:
		for k in RACK_COUNT:
			if _id(row[0], k) == id:
				return ["%s%02d" % [row[0], k + 1], row[3][k], row[4][k]]
	return []


func _rows() -> void:
	var ends := Kit.new()
	for row: Array in PLAN:
		for k in RACK_COUNT:
			var code := "%s%02d" % [row[0], k + 1]
			var id := _id(row[0], k)
			var rack := Rack.new()
			rack.position = Vector3(row[1], 0, (RACK_COUNT / 2 - k) * Rack.WIDTH)
			rack.rotation.y = deg_to_rad(row[2])
			add_child(rack)
			rack.setup(id, code, row[3][k], row[4][k], hash(code))
			rack.set_state(Rack.UNKNOWN if feeds and feeds.live() else DemoSource.state_of(id))
			racks[id] = rack
		_solid(Vector3(row[1], Rack.HEIGHT * 0.5, 0), Vector3(Rack.DEPTH, Rack.HEIGHT, Rack.WIDTH * RACK_COUNT))
		_sign(Vector3(row[1] * 0.99, 2.33, 2.86), 0.0, "РЯД " + row[0], 96, Color(0.92, 0.95, 1.0), 0.0016)
		# Светлые торцевые панели с буквой ряда видны из любого конца зала.
		var end := Rack.WIDTH * RACK_COUNT * 0.5
		for s: float in [-1.0, 1.0]:
			ends.paint(Color(0.34, 0.38, 0.43), 0.55).box(Vector3(row[1], 1.05, s * (end + 0.007)), Vector3(1.0, 1.94, 0.012), 0.004)
			_sign(Vector3(row[1], 1.36, s * (end + 0.0145)), 0.0 if s > 0.0 else PI, row[0], 256, Color(0.88, 0.45, 0.13), 0.0030)
	add_child(ends.instance("RowEnds"))


## Кабельные трассы над рядами и два перехода через проход.
func _overhead() -> void:
	var kit := Kit.new()
	var white := Color(0.78, 0.80, 0.82)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4120
	var z0 := -3.2
	var z1 := 3.2
	for s: float in [-1.0, 1.0]:
		var x := s * RACK_X
		_ladder(kit, Vector3(x, 2.40, z0), Vector3(x, 2.40, z1), 0.46, white)
		for z: float in [-2.9, -1.0, 1.0, 2.9]:
			kit.paint(Color(0.55, 0.57, 0.60), 0.4, true)
			for e: float in [-1.0, 1.0]:
				kit.cylinder(Vector3(x + e * 0.25, 2.34, z), Vector3(x + e * 0.25, CEILING, z), 0.006, 6)
			kit.box(Vector3(x, 2.345, z), Vector3(0.58, 0.03, 0.04), 0.003)
	for z: float in [-1.8, 1.8]:
		_ladder(kit, Vector3(-RACK_X - 0.2, 2.62, z), Vector3(RACK_X + 0.2, 2.62, z), 0.34, white)
		kit.paint(Color(0.55, 0.57, 0.60), 0.4, true)
		for x: float in [-0.75, 0.75]:
			for e: float in [-1.0, 1.0]:
				kit.cylinder(Vector3(x, 2.57, z + e * 0.19), Vector3(x, CEILING, z + e * 0.19), 0.006, 6)
			kit.box(Vector3(x, 2.572, z), Vector3(0.04, 0.03, 0.44), 0.003)

	var tones := [Color(0.06, 0.32, 0.72), Color(0.06, 0.32, 0.72), Color(0.86, 0.40, 0.06), Color(0.12, 0.13, 0.14), Color(0.70, 0.73, 0.75), Color(0.06, 0.50, 0.42)]
	for s: float in [-1.0, 1.0]:
		var x := s * RACK_X
		# Продольные жгуты.
		for k in 15:
			var lane := -0.18 + (k % 8) * 0.050
			var lift := 0.0 if k < 8 else 0.019
			var r := rng.randf_range(0.0075, 0.0105)
			var pts := []
			for q in 9:
				pts.append(Vector3(x + lane + rng.randf_range(-0.010, 0.010), 2.415 + r + lift + rng.randf_range(0.0, 0.006), lerpf(z0 + 0.02, z1 - 0.02, q / 8.0)))
			kit.paint(tones[k % tones.size()], 0.6).tube(Kit.smooth(pts, 2), r, 4, false)
		# Спуски в стойки у передней кромки: их видно из прохода.
		for k in RACK_COUNT:
			var z := (k - RACK_COUNT / 2) * Rack.WIDTH
			for j in 5:
				var zz := z - 0.10 + j * 0.05 + rng.randf_range(-0.008, 0.008)
				var front := x - s * 0.30
				kit.paint(tones[(k + j) % tones.size()], 0.6)
				kit.tube(Kit.smooth([
					Vector3(x - s * 0.06, 2.45, zz + 0.12), Vector3(x - s * 0.20, 2.47 + rng.randf_range(0.0, 0.02), zz + 0.03),
					Vector3(front, 2.40 + rng.randf_range(-0.01, 0.02), zz), Vector3(front - s * 0.015, 2.24, zz + rng.randf_range(-0.02, 0.02)),
					Vector3(front, 2.085, zz)], 2), 0.0076, 4, false)
			kit.paint(Color(0.05, 0.05, 0.055), 0.8).box(Vector3(x - s * 0.30, 2.106, z), Vector3(0.09, 0.016, 0.30), 0.004)
	for z: float in [-1.8, 1.8]:
		for k in 9:
			var lane := -0.12 + (k % 6) * 0.048
			var pts := []
			for q in 9:
				var t := q / 8.0
				var sag := 0.0 if absf(t - 0.5) < 0.45 else -0.17
				pts.append(Vector3(lerpf(-RACK_X, RACK_X, t), 2.645 + (0.018 if k > 5 else 0.0) + sag + rng.randf_range(0.0, 0.006), z + lane + rng.randf_range(-0.008, 0.008)))
			kit.paint(tones[(k * 2 + 1) % tones.size()], 0.6).tube(Kit.smooth(pts, 2), 0.0088, 4, false)
	# Жёлтый лоток оптики вдоль кромки ряда.
	var fibre := Color(0.95, 0.66, 0.05)
	for s: float in [-1.0, 1.0]:
		var x := s * 1.17
		kit.paint(fibre, 0.5)
		kit.box(Vector3(x, 2.285, 0), Vector3(0.12, 0.008, z1 - z0), 0.002)
		for e: float in [-1.0, 1.0]:
			kit.box(Vector3(x + e * 0.058, 2.325, 0), Vector3(0.006, 0.085, z1 - z0), 0.002)
		for k in 6:
			var z := -2.7 + k * 1.08
			kit.box(Vector3(x, 2.32, z), Vector3(0.136, 0.10, 0.05), 0.004)
			kit.paint(Color(0.55, 0.57, 0.60), 0.4, true).box(Vector3(x + s * 0.18, 2.33, z), Vector3(0.24, 0.018, 0.024), 0.002)
			kit.paint(fibre, 0.5)
	var trays := kit.instance("Overhead")
	# Тени десятков тонких кабелей дают только полосатый узор.
	trays.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(trays)


## Обслуживаемые проходы за рядами: охлаждение, щит, лотки на стенах.
func _service() -> void:
	var kit := Kit.new()
	var shell := Color(0.60, 0.62, 0.645)
	for s: float in [-1.0, 1.0]:
		var c := Vector3(s * 1.05, 0.98, FRONT - 0.43)
		kit.paint(shell, 0.5).box(c, Vector3(1.8, 1.96, 0.80), 0.012)
		kit.paint(Color(0.20, 0.21, 0.23), 0.6).box(c + Vector3(0, -0.93, -0.01), Vector3(1.78, 0.10, 0.80), 0.004)
		for k in 2:
			var x := c.x + (k - 0.5) * 0.88
			kit.paint(Color(0.30, 0.31, 0.33), 0.6, false, Kit.LOUVER).quad(Vector3(x - 0.38, 0.22, c.z - 0.401), Vector3(x + 0.38, 0.22, c.z - 0.401),
					Vector3(x + 0.38, 1.34, c.z - 0.401), Vector3(x - 0.38, 1.34, c.z - 0.401), Vector3.FORWARD)
			kit.paint(Color(0.45, 0.47, 0.50), 0.3, true).box(Vector3(x + 0.40, 1.0, c.z - 0.41), Vector3(0.018, 0.20, 0.022), 0.004)
		kit.paint(Color(0.014, 0.018, 0.022), 0.2).box(c + Vector3(0, 0.66, -0.402), Vector3(0.36, 0.17, 0.010), 0.003)
		_solid(c, Vector3(1.8, 1.96, 0.80))
		var screen := _sign(c + Vector3(0, 0.66, -0.409), PI, "21,5 °C\nохлаждение", 40, Color(0.45, 0.85, 1.0), 0.0011, false)
		screen.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Электрощит на правой стене и огнетушитель у выхода.
	var panel := Vector3(RIGHT - 0.11, 1.25, -3.9)
	kit.paint(shell * 0.95, 0.5).box(panel, Vector3(0.22, 1.5, 0.9), 0.008)
	kit.paint(Color(0.95, 0.74, 0.08), 0.6).box(panel + Vector3(-0.112, 0.42, 0), Vector3(0.004, 0.16, 0.18), 0.001)
	kit.paint(Color(0.4, 0.42, 0.45), 0.3, true).box(panel + Vector3(-0.118, 0.0, 0.36), Vector3(0.02, 0.14, 0.03), 0.004)
	_solid(panel, Vector3(0.22, 1.5, 0.9))
	kit.paint(Color(0.55, 0.57, 0.60), 0.4, true)
	for k in 4:
		kit.cylinder(Vector3(RIGHT - 0.10, 2.0, -4.2 + k * 0.2), Vector3(RIGHT - 0.10, CEILING, -4.2 + k * 0.2), 0.022, 12)
	for s: float in [-1.0, 1.0]:
		for k in 3:
			kit.cylinder(Vector3(s * (RIGHT - 0.05), 2.62 + k * 0.07, BACK), Vector3(s * (RIGHT - 0.05), 2.62 + k * 0.07, FRONT), 0.018, 10, false)
	var fire := Vector3(1.05, 0.0, BACK + 0.13)
	kit.paint(Color(0.72, 0.05, 0.04), 0.28).cylinder(fire + Vector3(0, 0.32, 0), fire + Vector3(0, 0.78, 0), 0.075, 24)
	kit.cylinder(fire + Vector3(0, 0.78, 0), fire + Vector3(0, 0.83, 0), 0.045, 20)
	kit.paint(Color(0.06, 0.06, 0.065), 0.5)
	kit.box(fire + Vector3(0, 0.87, 0.01), Vector3(0.03, 0.07, 0.10), 0.006)
	kit.tube(Kit.smooth([fire + Vector3(0.02, 0.85, 0.03), fire + Vector3(0.11, 0.80, 0.05), fire + Vector3(0.10, 0.55, 0.05), fire + Vector3(0.085, 0.42, 0.04)], 6), 0.011, 8)
	_solid(fire + Vector3(0, 0.55, 0), Vector3(0.18, 0.7, 0.2))
	add_child(kit.instance("Service"))
	_sign(Vector3(LEFT + 0.004, 1.95, 3.9), PI * 0.5, "ТЁПЛЫЙ КОРИДОР", 72, Color(0.80, 0.83, 0.86), 0.0024)


func _lights() -> void:
	var kit := Kit.new()
	var cool := Color(0.86, 0.93, 1.0)
	# Подвесные светильники над проходом.
	for z: float in [2.75, 0.0, -2.75]:
		_lamp(kit, Vector3(0, 2.92, z), Vector2(0.14, 1.7), cool, 3.2, true, CEILING)
	_lamp(kit, Vector3(-2.4, 2.92, -4.55), Vector2(1.7, 0.14), cool, 2.6, true, CEILING)
	_lamp(kit, Vector3(2.5, 2.92, -4.55), Vector2(1.7, 0.14), cool, 2.0, false, CEILING)
	_lamp(kit, Vector3(0, 2.92, 4.35), Vector2(1.7, 0.14), cool, 1.4, false, CEILING)
	for s: float in [-1.0, 1.0]:
		_lamp(kit, Vector3(s * 3.1, 2.78, -0.6), Vector2(0.10, 1.2), Color(1.0, 0.80, 0.58), 1.2, false, CEILING)
	_lamp(kit, Vector3(0.1, HALL_TOP - 0.02, -7.6), Vector2(1.2, 0.5), Color(1.0, 0.88, 0.72), 3.4, false, 0.0, 2)
	add_child(kit.instance("Lamps"))
	# Отражённый свет под потолком: иначе перекрытие и трассы проваливаются в чёрное.
	for item: Array in [[Vector3(0, 3.18, 2.75), 0.34], [Vector3(0, 3.18, -0.2), 0.34], [Vector3(0, 3.18, -4.4), 0.40],
			[Vector3(-4.1, 1.9, 1.7), 0.55], [Vector3(4.1, 1.9, 1.7), 0.55], [Vector3(-4.1, 1.9, -2.2), 0.45], [Vector3(4.1, 1.9, -2.2), 0.45]]:
		var fill := OmniLight3D.new()
		fill.position = item[0]
		fill.light_color = Color(0.72, 0.84, 1.0)
		fill.light_energy = item[1]
		fill.light_specular = 0.0
		fill.omni_range = 4.2
		fill.omni_attenuation = 1.2
		add_child(fill)
	var lobby := OmniLight3D.new()
	lobby.position = Vector3(0, 2.0, -7.5)
	lobby.light_color = Color(1.0, 0.88, 0.72)
	lobby.light_energy = 0.45
	lobby.light_specular = 0.0
	lobby.omni_range = 3.2
	lobby.set_meta("zones", 2)
	add_child(lobby)
	# Тёплая полоса света из открытой двери.
	var spill := Lamp.new()
	spill.setup(Vector3(0, 2.25, -7.4), Color(1.0, 0.86, 0.68), 2.4, false, 1 << zone)
	spill.look_at_from_position(spill.position, Vector3(0, 0, -4.7))
	spill.spot_angle = 17.0
	spill.spot_angle_attenuation = 1.0
	add_child(spill)
	var exit := OmniLight3D.new()
	exit.position = Vector3(0, 2.42, BACK + 0.62)
	exit.light_color = Color(0.20, 1.0, 0.52)
	exit.light_energy = 0.12
	exit.omni_range = 1.9
	add_child(exit)
