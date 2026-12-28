extends "res://scripts/world/room.gd"
## Локальный холл: личная серверная до подключения. Порталы сохранённых серверов стоят вдоль стены −Z,
## слева рабочее место, справа диван, сзади полки и домашняя стойка.

const Gear := preload("res://scripts/world/gear.gd")
const Link := preload("res://scripts/link.gd")
const Portal := preload("res://scripts/world/portal.gd")
const Rack := preload("res://scripts/world/rack.gd")
const Workstation := preload("res://scripts/world/workstation.gd")
const CITY := preload("res://shaders/window.gdshader")
const WOOD := preload("res://shaders/wood.gdshader")

const LEFT := -3.4
const RIGHT := 3.4
const BACK := -2.8
const FRONT := 2.7
const CEILING := 3.1
## Толщина стены с порталами.
const NICHE := 0.5
const PITCH := 1.6
const SLOTS := 4

const WARM := Color(1.0, 0.88, 0.74)
const OAK := Color(0.53, 0.44, 0.34)
const STEEL := Color(0.11, 0.115, 0.125)
const ORANGE := Color(0.86, 0.42, 0.10)
const TEAL := Color(0.09, 0.33, 0.36)

## Вход клиента в библиотеку, задаёт main.gd.
var core: RefCounted
var portals: Array[Portal] = []
var desk: Workstation
## Подиум гардероба, см. wardrobe.gd.
var stand := {}
var _marks: Array[Rect2] = []


func _ready() -> void:
	ambient = Color(0.80, 0.73, 0.66)
	spawns = {"start": [Vector3(0.10, 0, 1.45), 0.0]}
	_shell()
	_portals()
	_furniture()
	_shelves()
	_wardrobe()
	_tray()
	_lights()
	desk = Workstation.new()
	desk.name = "Desk"
	desk.wood = OAK
	desk.position = Vector3(LEFT + 0.42, 0, 0.45)
	desk.rotation.y = PI * 0.5
	add_child(desk)
	desk.build(_solid)
	_desk_seat(desk)
	var gap := Vector3(RIGHT - 1.24, 0, 0)
	for s: float in [-1.0, 1.0]:
		_seat(Vector3(RIGHT - 0.49 - 0.187, 0.45, 0.35 + s * 0.30), PI * 0.5, Vector2(0.30, 0.237), {"back": true, "soft": true, "via": [gap + Vector3(0, 0, 0.35 - 1.25), gap + Vector3(0, 0, 0.35 + 1.25)], "title": "Сесть на диван"})
	# Два пуфа напротив дивана, спиной к проходу.
	var kit := Kit.new()
	for item: Array in [[-0.08, ORANGE * 0.80], [0.70, Color(0.66, 0.60, 0.50)]]:
		_marks.append(_pouf(kit, Vector3(0.68, 0, item[0]), -PI * 0.5, 0.22, item[1], OAK * 0.8))
	add_child(kit.instance("Poufs"))
	var rack := Rack.new()
	rack.position = Vector3(LEFT + 0.42, 0, FRONT - 0.62)
	add_child(rack)
	rack.setup("local", "ПК", "web", TEAL, 4)
	rack.set_state(Rack.RUNNING)
	_solid(rack.position + Vector3(0, Rack.HEIGHT * 0.5, 0), Vector3(Rack.WIDTH, Rack.HEIGHT, Rack.DEPTH))
	_layers()
	add_child(Surfaces.ground([Rect2(LEFT + 0.12, FRONT - 1.17, 0.6, 1.1), Rect2(0.42, FRONT - 0.34, 1.9, 0.34), Rect2(RIGHT - 0.92, -0.58, 0.86, 1.86)]))
	add_child(Surfaces.ground([Rect2(LEFT + 0.1, -0.35, 0.6, 1.6), Rect2(-2.47, 0.35, 0.40, 0.40), Rect2(-2.30, FRONT - 0.46, 0.24, 0.24), Rect2(-1.63, FRONT - 1.16, 0.96, 0.96)], 0.36, 0.5))
	add_child(Surfaces.ground(_marks, 0.22, 0.45))
	_mirror(Vector3(0, CEILING * 0.5, (FRONT + BACK) * 0.5), Vector3(RIGHT - LEFT, CEILING, FRONT - BACK), 1 << zone, 1 << zone)
	hub.changed.connect(refresh)
	hub.chosen.connect(refresh)
	if link:
		link.changed.connect(refresh)
	refresh()


## Приводит порталы и экран к записям. Узлы не пересоздаются, соединения не открываются.
func refresh() -> void:
	var shown: Array[Dictionary] = []
	shown.assign(hub.profiles.slice(0, SLOTS))
	# Порталов меньше, чем записей: последний занимает выбранная в списке.
	var selected: Dictionary = hub.find(hub.selected)
	if selected and hub.profiles.size() > SLOTS and not selected in shown:
		shown[-1] = selected
	spots = [{"id": "list", "kind": "list", "point": Vector3(LEFT + 0.9, 1.1, 0.45), "reach": 1.25, "title": "Список серверов", "note": "Рабочее место"},
		{"id": "wardrobe", "kind": "wardrobe", "point": stand.at, "reach": 1.7, "title": "Гардероб", "note": "Сменить персонажа или скин"}]
	for k in SLOTS:
		var record: Dictionary = shown[k] if k < shown.size() else {}
		portals[k].bind(record, hub.freshness(record) if record else "")
		portals[k].set_chosen(record.get("id", "") == hub.selected)
		_show_link(portals[k])
		if record:
			var at := portals[k].position
			spots.append({"id": "portal:" + record.id, "kind": "portal", "profile": record.id, "point": at + Vector3(0, 1.1, 0), "reach": 1.45,
				"title": record.name if record.name else "Без названия", "note": "%s\n%s · %s" % [record.address, record.route, hub.freshness(record)]})
			spawns[record.id] = [at + Vector3(0, 0, 1.6), PI]
		elif k == shown.size() and hub.problem.is_empty():
			spots.append({"id": "add", "kind": "add", "point": portals[k].position + Vector3(0, 1.1, 0), "reach": 1.35, "title": "Добавить сервер", "note": "Портал появится здесь"})
	_write_screen()


## Ход подключения важнее давности сведений: пока он идёт, портал говорит о нём.
func _show_link(portal: Portal) -> void:
	if link == null or portal.profile.is_empty():
		return
	if link.target == portal.profile and link.pending():
		portal.show_state("linking", "подключаемся", link.progress())
	elif link.target == portal.profile and link.refused():
		portal.show_state("refused", Link.REASONS[link.reason][0])
	elif link.sessions.has(portal.profile):
		portal.show_state("linked", "подключено" if link.sessions[portal.profile] == Link.SHARED else "подключено, агента нет")


func _process(_dt: float) -> void:
	if link and link.pending():
		for portal in portals:
			if portal.profile == link.target:
				portal.set_progress(link.progress())


func _write_screen() -> void:
	desk.screens[0].write("Сохранённые серверы" + ("" if core and core.live else " · демо"), server_rows() + [["", Color.WHITE], ["Tab или E — открыть список", Color(0.36, 0.95, 0.66)]])


## Список серверов строками для экрана на столе и для планшета.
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


func crossed(point: Vector3) -> Dictionary:
	var at := to_local(point)
	# Плёнка держит, пока соединения нет: касание начинает подключение.
	if at.z > BACK + 0.26:
		return {}
	for k in portals.size():
		# Касание относится к месту, а не к записи: сменившаяся под рукой запись сама не подключает.
		if absf(at.x - portals[k].position.x) < Portal.HALF - 0.12:
			return {"id": "touch:%d" % k, "kind": "portal" if portals[k].profile else "", "profile": portals[k].profile}
	return {}


func _shell() -> void:
	var mid_z := (FRONT + BACK) * 0.5
	var depth := FRONT - BACK
	var width := RIGHT - LEFT
	var wood := ShaderMaterial.new()
	wood.shader = WOOD
	wood.set_shader_parameter("grain_map", Surfaces._texture())
	_slab(Vector3(0, -0.1, mid_z - NICHE * 0.5), Vector3(width + 0.4, 0.2, depth + 0.4 + NICHE), wood)
	var wall := Surfaces.wall({"upper": Color(0.66, 0.63, 0.58), "lower": Color(0.17, 0.24, 0.27), "split": 0.98, "stripe_height": 0.035, "panel": Vector2(1.7, 3.2), "base_rough": 0.85})
	_slab(Vector3(LEFT - 0.1, CEILING * 0.5, mid_z), Vector3(0.2, CEILING, depth + 0.4), wall)
	_slab(Vector3(RIGHT + 0.1, CEILING * 0.5, mid_z), Vector3(0.2, CEILING, depth + 0.4), wall)
	_slab(Vector3(0, CEILING * 0.5, FRONT + 0.1), Vector3(width, CEILING, 0.2), wall)
	# Стена с проёмами порталов.
	var z := BACK - NICHE * 0.5
	var edge := LEFT
	for k in SLOTS + 1:
		var next := _portal_x(k) - Portal.HALF if k < SLOTS else RIGHT
		_slab(Vector3((edge + next) * 0.5, CEILING * 0.5, z), Vector3(next - edge, CEILING, NICHE), wall)
		edge = next + Portal.HALF * 2.0
	for k in SLOTS:
		_slab(Vector3(_portal_x(k), (CEILING + Portal.TOP) * 0.5, z), Vector3(Portal.HALF * 2.0, CEILING - Portal.TOP, NICHE), wall)
	_slab(Vector3(0, CEILING * 0.5, BACK - NICHE - 0.05), Vector3(width, CEILING, 0.1), Surfaces.wall({"upper": Color(0.03, 0.03, 0.035), "lower": Color(0.03, 0.03, 0.035)}))
	var top := Surfaces.wall({"upper": Color(0.66, 0.64, 0.60), "panel": Vector2(3.4, 1.8), "base_rough": 0.9})
	_slab(Vector3(0, CEILING + 0.1, mid_z), Vector3(width + 0.4, 0.2, depth + 0.4), top)

	var kit := Kit.new()
	kit.paint(OAK * 0.62, 0.7)
	for beam: float in [-1.55, 0.35, 2.05]:
		kit.box(Vector3(0, CEILING - 0.07, beam), Vector3(width, 0.14, 0.13), 0.012)
	kit.paint(Color(0.07, 0.075, 0.08), 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (RIGHT - 0.012), 0.05, mid_z), Vector3(0.024, 0.10, depth), 0.004)
	kit.box(Vector3(0, 0.05, FRONT - 0.012), Vector3(width, 0.10, 0.024), 0.004)
	add_child(kit.instance("Structure"))
	_window(Vector3(LEFT, 1.93, 0.45), Vector2(1.75, 0.92))


static func _portal_x(k: int) -> float:
	return (k - (SLOTS - 1) * 0.5) * PITCH


func _portals() -> void:
	for k in SLOTS:
		var portal := Portal.new()
		portal.name = "Portal%d" % (k + 1)
		portal.position = Vector3(_portal_x(k), 0, BACK)
		add_child(portal)
		portal.setup(_solid(portal.position + Vector3(0, Portal.TOP * 0.5, -0.10), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.10)), true)
		_veil(portal.position + Vector3(0, Portal.TOP * 0.5, -0.17), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.30))
		portals.append(portal)


## Окно на левой стене. Город нарисован шейдером и смещается при ходьбе.
func _window(c: Vector3, size: Vector2) -> void:
	var glass := MeshInstance3D.new()
	glass.name = "Window"
	var quad := QuadMesh.new()
	quad.size = size
	glass.mesh = quad
	var mat := ShaderMaterial.new()
	mat.shader = CITY
	glass.material_override = mat
	glass.position = c + Vector3(0.008, 0, 0)
	glass.rotation.y = PI * 0.5
	glass.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(glass)
	var kit := Kit.new()
	kit.paint(OAK * 0.8, 0.55)
	for s: float in [-1.0, 1.0]:
		kit.box(c + Vector3(0.025, 0, s * (size.x * 0.5 + 0.03)), Vector3(0.06, size.y + 0.12, 0.06), 0.006)
		kit.box(c + Vector3(0.025, s * (size.y * 0.5 + 0.03), 0), Vector3(0.06, 0.06, size.x), 0.006)
	kit.box(c + Vector3(0.018, 0, 0), Vector3(0.035, size.y, 0.035), 0.004)
	kit.box(c + Vector3(0.07, -size.y * 0.5 - 0.05, 0), Vector3(0.15, 0.03, size.x + 0.2), 0.006)
	add_child(kit.instance("WindowFrame"))


func _furniture() -> void:
	var kit := Kit.new()
	# Диван у правой стены смотрит в комнату.
	var at := Vector3(RIGHT - 0.49, 0, 0.35)
	var fabric := Color(0.20, 0.33, 0.37)
	kit.at = Transform3D(Basis(Vector3.UP, PI * 0.5), at)
	kit.paint(STEEL, 0.5, true)
	for sx: float in [-0.84, 0.84]:
		for sz: float in [-0.34, 0.34]:
			kit.cylinder(Vector3(sx, 0, sz), Vector3(sx, 0.12, sz), 0.020, 10)
	kit.paint(fabric * 0.8, 0.95)
	kit.soft(Vector3(0, 0.205, 0), Vector3(1.90, 0.17, 0.86), 0.025)
	kit.soft(Vector3(0, 0.50, 0.375), Vector3(1.90, 0.60, 0.13), 0.062)
	for s: float in [-1.0, 1.0]:
		kit.soft(Vector3(s * 0.865, 0.40, 0), Vector3(0.17, 0.44, 0.86), 0.08)
	kit.paint(fabric, 0.95)
	for s: float in [-1.0, 1.0]:
		kit.soft(Vector3(s * 0.388, 0.365, -0.075), Vector3(0.765, 0.17, 0.70), 0.06)
	for s: float in [-1.0, 1.0]:
		kit.at = Transform3D(Basis(Vector3.UP, PI * 0.5), at) * Transform3D(Basis(Vector3.RIGHT, 0.16), Vector3(s * 0.388, 0.64, 0.195))
		kit.soft(Vector3.ZERO, Vector3(0.755, 0.42, 0.24), 0.10)
	for item: Array in [[0.665, ORANGE * 0.85, 0.42, 0.10], [-0.67, Color(0.72, 0.66, 0.56), -0.45, -0.12]]:
		kit.at = Transform3D(Basis(Vector3.UP, PI * 0.5), at) * Transform3D(Basis(Vector3.UP, item[2]) * Basis(Vector3.RIGHT, 0.32) * Basis(Vector3.BACK, item[3]), Vector3(item[0], 0.60, 0.0))
		kit.paint(item[1], 0.95).soft(Vector3.ZERO, Vector3(0.31, 0.31, 0.11), 0.054)
	kit.at = Transform3D.IDENTITY
	_solid(at + Vector3(0, 0.40, 0), Vector3(0.88, 0.80, 1.90))
	# Столик: кружка и книги.
	var table := Vector3(1.62, 0, 0.35)
	kit.paint(OAK, 0.5).box(table + Vector3(0, 0.40, 0), Vector3(0.52, 0.035, 0.95), 0.006)
	kit.paint(OAK * 0.75, 0.6).box(table + Vector3(0, 0.15, 0), Vector3(0.44, 0.02, 0.85), 0.004)
	kit.paint(STEEL, 0.45, true)
	for sx: float in [-0.22, 0.22]:
		for sz: float in [-0.43, 0.43]:
			kit.box(table + Vector3(sx, 0.20, sz), Vector3(0.025, 0.40, 0.025), 0.003)
	var mug := table + Vector3(-0.10, 0.4175, -0.24)
	kit.paint(ORANGE, 0.35).cylinder(mug, mug + Vector3(0, 0.09, 0), 0.040, 24)
	kit.paint(Color(0.08, 0.04, 0.02), 0.15).cylinder(mug + Vector3(0, 0.0901, 0), mug + Vector3(0, 0.0905, 0), 0.036, 20)
	kit.paint(ORANGE, 0.35).tube(Kit.smooth([mug + Vector3(0, 0.072, -0.038), mug + Vector3(0, 0.066, -0.064), mug + Vector3(0, 0.032, -0.064), mug + Vector3(0, 0.022, -0.038)], 5), 0.006, 8)
	for k in 3:
		kit.at = Transform3D(Basis(Vector3.UP, [0.12, -0.10, 0.30][k]), table + Vector3(0.04, 0.4175 + 0.013 + k * 0.026, 0.20))
		kit.paint([Color(0.12, 0.30, 0.34), Color(0.70, 0.64, 0.55), Color(0.44, 0.13, 0.11)][k], 0.75).box(Vector3.ZERO, Vector3(0.17, 0.025, 0.24), 0.003)
	kit.at = Transform3D.IDENTITY
	_solid(table + Vector3(0, 0.21, 0), Vector3(0.52, 0.42, 0.95))
	# Торшер в углу за диваном.
	var lamp := Vector3(RIGHT - 0.40, 0, 1.72)
	kit.paint(STEEL, 0.4, true)
	kit.cylinder(lamp, lamp + Vector3(0, 0.022, 0), 0.15, 28)
	kit.cylinder(lamp, lamp + Vector3(0, 1.42, 0), 0.011, 10)
	kit.paint(Color(1.0, 0.72, 0.42), 0.62, false, Kit.GLOW).cylinder(lamp + Vector3(0, 1.38, 0), lamp + Vector3(0, 1.66, 0), 0.17, 28)
	kit.paint(STEEL, 0.4, true)
	for y: float in [1.38, 1.66]:
		kit.cylinder(lamp + Vector3(0, y - 0.006, 0), lamp + Vector3(0, y + 0.006, 0), 0.174, 28)
	_solid(lamp + Vector3(0, 0.8, 0), Vector3(0.30, 1.6, 0.30))
	# Ковёр лежит вровень с полом, о него нельзя запнуться.
	for item: Array in [[Vector2(1.30, 1.50), Color(0.16, 0.22, 0.24)], [Vector2(1.22, 1.42), Color(0.62, 0.54, 0.44)], [Vector2(1.16, 1.36), Color(0.30, 0.38, 0.39)]]:
		var h: Vector2 = item[0]
		var y: float = 0.0012 + 0.0008 * (1.30 - h.x) / 0.08
		kit.paint(item[1], 0.97).quad(Vector3(0.85 - h.x, y, 0.35 - h.y), Vector3(0.85 + h.x, y, 0.35 - h.y), Vector3(0.85 + h.x, y, 0.35 + h.y), Vector3(0.85 - h.x, y, 0.35 + h.y), Vector3.UP)
	_plant(kit, Vector3(-2.18, 0, FRONT - 0.34), 0.9, 11)
	_solid(Vector3(-2.18, 0.45, FRONT - 0.34), Vector3(0.34, 0.9, 0.34))
	_posters(kit)
	add_child(kit.instance("Furniture"))


## Три картины над диваном: схема сети, гора и такт сигнала.
func _posters(kit: Kit) -> void:
	var x := RIGHT - 0.012
	for k in 3:
		var c := Vector3(x, 1.72, -0.35 + k * 0.70)
		kit.paint(STEEL, 0.5).box(c, Vector3(0.024, 0.74, 0.54), 0.004)
		kit.paint([Color(0.09, 0.24, 0.27), Color(0.80, 0.73, 0.62), Color(0.13, 0.135, 0.16)][k], 0.8).box(c - Vector3(0.0125, 0, 0), Vector3(0.002, 0.70, 0.50))
		var p := func(u: float, v: float) -> Vector3: return c + Vector3(-0.0145, v, u)
		if k == 0:
			var nodes := [Vector2(0, 0.20), Vector2(-0.13, 0.02), Vector2(0.10, 0.04), Vector2(-0.16, -0.18), Vector2(-0.03, -0.20), Vector2(0.15, -0.17)]
			for link: Vector2i in [Vector2i(0, 1), Vector2i(0, 2), Vector2i(1, 3), Vector2i(1, 4), Vector2i(2, 5)]:
				kit.paint(Color(0.72, 0.82, 0.82), 0.7).tube(PackedVector3Array([p.call(nodes[link.x].x, nodes[link.x].y), p.call(nodes[link.y].x, nodes[link.y].y)]), 0.004, 6)
			for q in nodes.size():
				kit.paint(ORANGE if q == 0 else Color(0.88, 0.90, 0.86), 0.7).cylinder(p.call(nodes[q].x, nodes[q].y), p.call(nodes[q].x, nodes[q].y) - Vector3(0.006, 0, 0), 0.030 if q == 0 else 0.020, 18)
		elif k == 1:
			var sun: Vector3 = p.call(0.09, 0.15)
			kit.paint(ORANGE, 0.8).cylinder(sun, sun - Vector3(0.001, 0, 0), 0.062, 28)
			for hill: Array in [[-0.09, 0.10, Color(0.35, 0.45, 0.46)], [0.10, -0.03, Color(0.17, 0.29, 0.31)]]:
				var peak: Vector3 = p.call(hill[0], hill[1])
				var deep := Vector3(0.0015 if hill[0] > 0.0 else 0.0008, 0, 0)
				var a: Vector3 = p.call(maxf(hill[0] - 0.24, -0.25), -0.35) - deep
				var b: Vector3 = p.call(minf(hill[0] + 0.24, 0.25), -0.35) - deep
				kit.paint(hill[2], 0.8).quad(a, peak - deep, b, a.lerp(b, 0.5), Vector3.LEFT)
		else:
			for row in 3:
				var pts := PackedVector3Array()
				var y := 0.17 - row * 0.17
				for q in 9:
					var high := 0.09 if [0b01101001, 0b00110110, 0b01011011][row] >> q & 1 else 0.0
					pts.append(p.call(-0.19 + q * 0.0475, y + high - 0.045))
					pts.append(p.call(-0.19 + (q + 1) * 0.0475 - 0.0005, y + high - 0.045))
				for q in pts.size() - 1:
					kit.paint([Color(0.35, 0.82, 0.80), ORANGE, Color(0.82, 0.84, 0.86)][row], 0.7).tube(PackedVector3Array([pts[q], pts[q + 1]]), 0.0045, 5)


## Стеллаж у стены за спиной: книги, запасное железо, коробки.
func _shelves() -> void:
	var c := Vector3(1.37, 0, FRONT - 0.18)
	var kit := Kit.new()
	var levels := [0.10, 0.52, 0.94, 1.36, 1.78]
	kit.paint(STEEL, 0.5, true)
	for s: float in [-1.0, 1.0]:
		for z: float in [-0.14, 0.14]:
			kit.box(c + Vector3(s * 0.94, 0.95, z), Vector3(0.03, 1.90, 0.03), 0.003)
	kit.paint(OAK, 0.55)
	for y: float in levels:
		kit.box(c + Vector3(0, y, 0), Vector3(1.90, 0.028, 0.32), 0.004)
	var rng := RandomNumberGenerator.new()
	rng.seed = 27
	var covers := [Color(0.12, 0.30, 0.34), Color(0.70, 0.64, 0.55), Color(0.44, 0.13, 0.11), Color(0.20, 0.22, 0.27), Color(0.72, 0.42, 0.13), Color(0.24, 0.34, 0.22)]
	for run: Array in [[2, -0.90, 13], [3, 0.12, 15], [1, 0.42, 9]]:
		var x: float = run[1]
		for k in int(run[2]):
			var thick := rng.randf_range(0.026, 0.050)
			var tall := rng.randf_range(0.21, 0.30)
			kit.paint(covers[rng.randi() % covers.size()], 0.8).box(c + Vector3(x + thick * 0.5, levels[run[0]] + 0.014 + tall * 0.5, -0.02), Vector3(thick - 0.002, tall, 0.19), 0.003)
			x += thick
	# Запасные блоки лежат лицом в комнату.
	for item: Array in [["switch", 1, -0.62, 0.0], ["patch", 1, -0.62, 0.05], ["server", 2, 0.28, 0.0], ["storage", 2, 0.28, 0.05], ["server", 0, 0.55, 0.0]]:
		var h: float = Gear.UNITS[item[0]] * Gear.U
		var y: float = levels[item[1]] + 0.014 + item[3]
		kit.paint(Gear.STEEL * 0.7, 0.5, true).box(c + Vector3(item[2], y + h * 0.5, 0.01), Vector3(0.440, h - 0.002, 0.27), 0.002)
		kit.at = Transform3D(Basis.IDENTITY, c + Vector3(item[2], y, -0.115))
		Gear.draw(kit, item[0], false, rng)
		kit.at = Transform3D.IDENTITY
	for item: Array in [[0, -0.66, Color(0.50, 0.38, 0.25)], [0, -0.22, Color(0.26, 0.30, 0.33)], [4, -0.60, Color(0.50, 0.38, 0.25)]]:
		var box := c + Vector3(item[1], levels[item[0]] + 0.014, 0)
		kit.paint(item[2], 0.85).box(box + Vector3(0, 0.12, 0), Vector3(0.38, 0.24, 0.27), 0.008)
		kit.paint(Color(0.82, 0.80, 0.74), 0.8).box(box + Vector3(0, 0.13, -0.1355), Vector3(0.13, 0.07, 0.002))
	_plant(kit, c + Vector3(0.55, levels[4] + 0.014, 0), 0.5, 5)
	var shelves := kit.instance("Shelves")
	# Тень самих полок ложится на корешки зубцами, под стеллажом хватает затемнения пола.
	shelves.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(shelves)
	_solid(c + Vector3(0, 0.95, 0), Vector3(1.92, 1.90, 0.34))
	_sign(Vector3(-1.15, 2.52, FRONT - 0.004), PI, "ЛИЧНАЯ СЕРВЕРНАЯ", 84, Color(0.22, 0.17, 0.12), 0.0016)
	_sign(Vector3(-1.15, 2.37, FRONT - 0.004), PI, "rootrunner · home", 56, Color(0.62, 0.30, 0.08), 0.0014)


## Гардероб: подиум с подсветкой, где примеряют персонажа, и вешалка рядом.
func _wardrobe() -> void:
	var c := Vector3(-1.15, 0, FRONT - 0.68)
	var kit := Kit.new()
	var glow := StandardMaterial3D.new()
	kit.paint(Color(0.10, 0.12, 0.14), 0.55).cylinder(c, c + Vector3(0, 0.085, 0), 0.50, 56)
	kit.paint(OAK, 0.5).cylinder(c + Vector3(0, 0.085, 0), c + Vector3(0, 0.10, 0), 0.47, 56)
	# Щит за спиной со световыми полосами.
	kit.paint(Color(0.11, 0.15, 0.17), 0.85).box(Vector3(c.x, 1.10, FRONT - 0.025), Vector3(1.24, 2.20, 0.05), 0.008)
	kit.paint(OAK * 0.8, 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(c.x + s * 0.64, 1.10, FRONT - 0.04), Vector3(0.05, 2.24, 0.08), 0.006)
	kit.box(Vector3(c.x, 2.23, FRONT - 0.04), Vector3(1.33, 0.05, 0.08), 0.006)
	# Штанга с одеждой слева от подиума.
	var rail := Vector3(c.x + 0.98, 0, FRONT - 0.30)
	kit.paint(STEEL, 0.45, true)
	for s: float in [-1.0, 1.0]:
		kit.tube(PackedVector3Array([rail + Vector3(s * 0.22, 0.03, 0), rail + Vector3(s * 0.22, 1.50, 0)]), 0.011, 10)
		kit.box(rail + Vector3(s * 0.22, 0.015, 0), Vector3(0.03, 0.03, 0.40), 0.004)
	kit.tube(PackedVector3Array([rail + Vector3(-0.25, 1.50, 0), rail + Vector3(0.25, 1.50, 0)]), 0.011, 10)
	var tones := [Color(0.62, 0.20, 0.12), Color(0.82, 0.80, 0.74), Color(0.14, 0.28, 0.42), Color(0.24, 0.34, 0.22), Color(0.72, 0.42, 0.13)]
	for k in tones.size():
		var x := -0.15 + k * 0.075
		var long: float = [0.72, 0.58, 0.80, 0.62, 0.70][k]
		kit.paint(STEEL, 0.4, true).tube(Kit.smooth([rail + Vector3(x, 1.514, 0), rail + Vector3(x, 1.47, 0), rail + Vector3(x, 1.44, 0)], 3), 0.003, 6)
		kit.paint(tones[k], 0.95)
		kit.box(rail + Vector3(x, 1.42 - long * 0.5, 0), Vector3(0.034, long, 0.30), 0.014)
		for s: float in [-1.0, 1.0]:
			kit.at = Transform3D(Basis(Vector3.RIGHT, s * 0.16), rail + Vector3(x, 1.18, s * 0.175))
			kit.box(Vector3.ZERO, Vector3(0.028, 0.44, 0.085), 0.012)
			kit.at = Transform3D.IDENTITY
	var node := kit.instance("Wardrobe")
	add_child(node)
	glow.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	glow.albedo_color = Color(1.0, 0.86, 0.66)
	var strips := Kit.new()
	for s: float in [-1.0, 1.0]:
		strips.paint(Color.WHITE, 0.5).box(Vector3(c.x + s * 0.575, 1.12, FRONT - 0.062), Vector3(0.022, 1.96, 0.012), 0.002)
	strips.cylinder(c + Vector3(0, 0.030, 0), c + Vector3(0, 0.052, 0), 0.508, 56)
	var lit := strips.instance("WardrobeGlow")
	lit.material_override = glow
	lit.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(lit)
	var light := OmniLight3D.new()
	light.position = c + Vector3(0.25, 1.75, -0.75)
	light.light_color = Color(1.0, 0.88, 0.74)
	light.light_energy = 0.55
	light.light_specular = 0.1
	light.omni_range = 2.4
	add_child(light)
	_round(c, 0.50, 1.2)
	_solid(rail + Vector3(0, 0.75, 0), Vector3(0.56, 1.50, 0.42))
	stand = {"at": c + Vector3(0, 0.10, 0), "yaw": 0.0, "eye": c + Vector3(-0.42, 1.18, -3.75), "aim": c + Vector3(0.52, 0.98, 0)}


## Кабели от домашней стойки ко всем порталам.
func _tray() -> void:
	var kit := Kit.new()
	var white := Color(0.66, 0.64, 0.60)
	var y := 2.86
	var x0 := LEFT + 0.30
	var z0 := BACK + 0.26
	_ladder(kit, Vector3(x0, y, FRONT - 0.5), Vector3(x0, y, z0 - 0.15), 0.30, white)
	_ladder(kit, Vector3(x0 - 0.15, y, z0), Vector3(RIGHT - 0.2, y, z0), 0.30, white)
	var tones := [Color(0.06, 0.32, 0.72), Color(0.86, 0.40, 0.06), Color(0.06, 0.50, 0.42), Color(0.70, 0.73, 0.75)]
	for k in SLOTS:
		for j in 2:
			# Дорожки не пересекаются ни на повороте, ни у порталов.
			var lane := -0.09 + (k * 2 + j) * 0.026
			var high := y + 0.022
			var x := _portal_x(k) + 0.36 + j * 0.05
			kit.paint(tones[k], 0.6).tube(Kit.bend([Vector3(x0 + lane, 2.10, FRONT - 0.75), Vector3(x0 + lane, 2.60, FRONT - 0.72), Vector3(x0 + lane, high, FRONT - 0.95),
				Vector3(x0 + lane, high, 0.4), Vector3(x0 + lane, high, z0 + 0.35), Vector3(x0 + 0.22 + lane, high, z0 + lane), Vector3(maxf(x - 0.5, x0 + 0.5 + lane), high, z0 + lane),
				Vector3(x - 0.10, high, z0 + lane), Vector3(x, high - 0.05, BACK + 0.09), Vector3(x, 2.70, BACK + 0.05)], 0.14), 0.0085, 6, false)
	var node := kit.instance("Tray")
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)


func _lights() -> void:
	var kit := Kit.new()
	_lamp(kit, Vector3(0, 2.62, -1.0), Vector2(1.9, 0.12), WARM, 2.5, true, CEILING)
	_lamp(kit, Vector3(0.2, 2.62, 1.25), Vector2(1.5, 0.12), WARM, 2.1, true, CEILING)
	add_child(kit.instance("Lamps"))
	# Торшер, отражённый свет под потолком и окно.
	for item: Array in [[Vector3(RIGHT - 0.40, 1.60, 1.70), Color(1.0, 0.74, 0.48), 0.95, 3.2], [Vector3(-1.9, 2.15, -1.3), WARM, 0.42, 4.2], [Vector3(1.9, 2.15, -1.3), WARM, 0.42, 4.2],
			[Vector3(-1.7, 2.15, 1.3), WARM, 0.34, 4.2], [Vector3(1.5, 2.15, 1.3), WARM, 0.34, 4.2],
			[Vector3(LEFT + 0.5, 1.95, 0.45), Color(0.45, 0.58, 0.95), 0.22, 1.8]]:
		var light := OmniLight3D.new()
		light.position = item[0]
		light.light_color = item[1]
		light.light_energy = item[2]
		light.light_specular = 0.15
		light.omni_range = item[3]
		light.omni_attenuation = 1.2
		add_child(light)
