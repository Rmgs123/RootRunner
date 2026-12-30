extends "res://scripts/world/room.gd"
## Home: ангар с двумя уровнями, обстановкой и деревом, которое обнимает главный портал. С него начинается работа.
## Терминал выбирает путь, route.gd его проверяет, а комната показывает: загораются линия и дерево, портал раскрывается.
## На столах и большом экране открыты терминалы разных серверов, у стены стоят свои порталы. Что где стоит, помнит home_plan.gd.
## На оси −Z вход, терминал и портал. Слева кухня за стеной, справа гостиная за рейками, над ними второй уровень с мостом.

const Portal := preload("res://scripts/world/portal.gd")
const Rack := preload("res://scripts/world/rack.gd")
const Workstation := preload("res://scripts/world/workstation.gd")
const Gate := preload("res://scripts/world/main_gate.gd")
const Greenery := preload("res://scripts/world/greenery.gd")
const Decor := preload("res://scripts/world/decor.gd")
const Route := preload("res://scripts/route.gd")
const RouteLine := preload("res://scripts/world/route_line.gd")
const RouteScreen := preload("res://scripts/world/route_screen.gd")
const Plan := preload("res://scripts/home_plan.gd")
const Link := preload("res://scripts/link.gd")
const Keys := preload("res://scripts/keys.gd")
const Footing := preload("res://scripts/world/footing.gd")
const CITY := preload("res://shaders/window.gdshader")

const HANGAR := "hangar"
const HALF := 12.0
const DEEP := 8.0
## Свод: высота у стен и в середине.
const EAVE := 5.9
const RIDGE := 8.4
const PARTS := 16
## Второй уровень: верх пола и низ перекрытия, край крыльев по x и по z, край моста.
const DECK := 3.2
const UNDER := 3.0
const WING := 5.4
const EDGE := 2.0
const BRIDGE := 6.2
## Лестницы: ширина прохода 1,1 м. Левая идёт вдоль стены кухни к −X, правая вдоль стены к +Z.
const WAY := 1.1
## На сколько опора лестницы уже ступеней с открытой стороны.
const SLIP := 0.25
const LEFT_RUN := Vector2(-5.2, -10.3)
const RIGHT_RUN := Vector2(-3.5, 2.0)
const RIGHT_X := 11.15
const STEPS := 18
## Помост портала: середина, радиус верхней площадки и нижней ступени, высота. Кольцо стоит на GATE_Z.
const STAGE := Vector3(0, 0, -6.3)
const STAGE_IN := 2.35
const STAGE_OUT := 2.95
const STAGE_HIGH := 0.30
const GATE_Z := -6.6
## Терминал: место и наклон экрана от вертикали.
const CONSOLE := Vector3(0, 0, 1.0)
const LEAN := deg_to_rad(38.0)
const HEARTH := Vector3(8.0, 0, -2.0)
## Линия пути в полу: от площадки терминала до нижней ступени.
const ROAD := Vector2(-0.98, -3.35)
## Свои порталы: места вдоль дальней стены и плоскость их проёмов.
const OWN: Array[float] = [6.1, 7.7, 9.3]
const OWN_Z := -7.42

const WARM := Color(1.0, 0.86, 0.70)
const OAK := Color(0.53, 0.42, 0.30)
const STEEL := Color(0.20, 0.205, 0.215)
const ORANGE := Color(0.86, 0.42, 0.10)
const TEAL := Color(0.09, 0.33, 0.36)
const CREAM := Color(0.70, 0.64, 0.54)

## Высоты, на которых ходят. По ним проверка поверхностей расставляет точки обзора.
var decks := [0.0, DECK]
## Состояние пути. Задаёт main.gd, оно живёт дольше комнаты.
var route: Route
## Что стоит на экранах и в своих порталах, тоже живёт дольше комнаты.
var plan: Plan
## Источники серверов: запись → feeds.gd. feeds_of создаёт недостающий.
var sources := {}
var feeds_of := Callable()
var portals: Array[Portal] = []
## Подиум гардероба, см. wardrobe.gd.
var stand := {}

## Где ступени: по ним походка ставит стопы.
var footing := Footing.new()

var _ring: Gate
var _road := RouteLine.new()
var _map := RouteScreen.new()
var _veins: MeshInstance3D
var _lanterns: MeshInstance3D
var _leaves: MeshInstance3D
var _halo: OmniLight3D
var _crown: OmniLight3D
var _plate: Label3D
var _barrier: CollisionShape3D
## Показанное: свет на линии в метрах, доля света в дереве и в кольце, раскрытие. Догоняет состояние, само его не меняет.
var _lit := 0.0
var _tree_lit := 0.0
var _ring_lit := 0.0
var _spread := 0.0
## Раскладка, которая сейчас лежит в полу, и номер показанной проверки.
var _hops := -1
var _seen := -1


func _ready() -> void:
	ambient = Color(1.0, 0.90, 0.80)
	sight = 40.0
	spawns = {"start": [Vector3(0, 0, 7.1), 0.0], "kitchen": [Vector3(-6.6, 0, 3.6), PI * 0.5], "lounge": [Vector3(6.2, 0, 3.0), -PI * 0.5],
		"upper": [Vector3(-7.5, DECK, 2.9), 0.0], "bridge": [Vector3(0, DECK, 7.0), 0.0], "gate": [Vector3(0, STAGE_HIGH, -5.0), PI]}
	_shell()
	_decks()
	_railings()
	_stairs()
	_gate()
	_console()
	_work()
	_own()
	_hearth()
	_workshop()
	_entry()
	_overhead()
	_greens()
	_upper()
	_lights()
	_zoned(2, func() -> void:
		_kitchen()
		_lounge())
	_partitions()
	_layers()
	var probe := _mirror(Vector3(0, RIDGE * 0.5, 0), Vector3(HALF * 2.0, RIDGE, DEEP * 2.0), 3 << zone, 3 << zone)
	probe.origin_offset = Vector3(0, 1.6 - RIDGE * 0.5, 0)
	if route == null:
		route = Route.new()
		route.hub = hub
	if plan == null:
		plan = Plan.new()
	route.changed.connect(_follow)
	hub.changed.connect(_follow)
	_follow()
	hub.changed.connect(refresh)
	plan.changed.connect(refresh)
	link.changed.connect(refresh)
	refresh()
	_settle()


## Состояние пути изменилось: новая раскладка линии, экран, табличка, преграда и подсказки.
func _follow() -> void:
	var nodes := route.nodes()
	if nodes.size() - 1 != _hops:
		_hops = nodes.size() - 1
		var steps := []
		for k in 3:
			var y := STAGE_HIGH * (k + 1) / 3.0 + 0.005
			var from := STAGE.z + lerpf(STAGE_OUT, STAGE_IN, k * 0.5)
			var to := STAGE.z + lerpf(STAGE_OUT, STAGE_IN, (k + 1) * 0.5) if k < 2 else GATE_Z + 0.33
			steps.append([Vector3(0, y, from - 0.005), Vector3(0, y, to + 0.005)])
		_road.lay(_hops, ROAD.x, ROAD.y, steps)
		_lit = 0.0
	# Новая проверка начинает линию с начала, даже если узлов столько же.
	if _seen != route.serial:
		_seen = route.serial
		_lit = 0.0
	var states := range(_hops).map(func(k: int) -> String: return route.state(k))
	_road.show_stops(states, range(_hops).map(func(k: int) -> String: return nodes[k].title))
	_map.draw(route, hub, ROAD.x, ROAD.y, _road.marks[-1])
	var goal: String = hub.find(route.target()).get("name", "") if route.phase != Route.IDLE else ""
	Fit.line(_plate, {Route.IDLE: "ПУТЬ НЕ ВЫБРАН", Route.CHECKING: "ПРОВЕРЯЕМ ПУТЬ  %d / %d" % [mini(route.passed + 1, nodes.size()), nodes.size()],
		Route.OPEN: goal + ("  ·  через %d %s" % [_hops, "узел" if _hops == 1 else "узла"] if _hops else "  ·  напрямую"), Route.FAILED: "ПУТЬ НЕ ПРОЙДЕН"}[route.phase], 2.3)
	_plate.modulate = {Route.IDLE: Color(0.70, 0.80, 0.86), Route.CHECKING: Color(0.62, 0.92, 1.0), Route.OPEN: Color(0.50, 0.98, 0.76), Route.FAILED: Color(1.0, 0.55, 0.32)}[route.phase]
	_paint()
	_guard()


## Пройти можно только через раскрытый портал. Преграда возвращается сразу, как путь перестал быть проверенным.
func _guard() -> void:
	var free := passable()
	_barrier.set_deferred("disabled", free)
	var notes := {Route.IDLE: "Выберите путь на терминале", Route.CHECKING: "Идёт проверка пути", Route.OPEN: "Раскрывается", Route.FAILED: "Подробности на терминале"}
	spots.clear()
	spots.append({"id": "console:" + route.summary(), "kind": "route", "point": CONSOLE + Vector3(0, 1.2, 0), "reach": 2.1, "title": "Главный терминал", "note": route.summary()})
	spots.append({"id": "gate:%s:%s" % [route.phase, free], "kind": "gate" if free else "info", "point": Vector3(0, 1.4, GATE_Z), "reach": 2.0,
		"title": "Войти: " + str(hub.find(route.target()).get("name", "")) if free else "Портал закрыт", "note": route.title(true) if free else notes[route.phase]})
	spots.append({"id": "wardrobe", "kind": "wardrobe", "point": stand.at, "reach": 1.7, "title": "Гардероб", "note": "Сменить персонажа или скин"})
	for k in portals.size():
		var record: Dictionary = hub.find(portals[k].profile)
		spots.append({"id": "own:%d:%s:%s" % [k, portals[k].profile, portals[k].state], "kind": "own", "slot": k, "point": portals[k].position + Vector3(0, 1.1, 0), "reach": 1.45,
			"title": record.name if record else "Свободное место", "note": "%s\n%s" % [record.address, record.route] if record else "Поставить портал к серверу"})


## Приводит экраны и свои порталы к записям, раскладке и соединениям. Само ничего не подключает.
func refresh() -> void:
	for k in portals.size():
		var id := plan.at(Plan.PORTAL, str(k))
		var record: Dictionary = hub.find(id)
		portals[k].bind(record, hub.freshness(record) if record else "")
		if record.is_empty():
			continue
		if link.target == id and link.pending():
			portals[k].show_state("linking", "подключаемся", link.progress())
		elif link.target == id and link.refused():
			portals[k].show_state("refused", Link.REASONS[link.reason][0])
		elif link.sessions.has(id):
			portals[k].show_state("linked", "подключено" if link.sessions[id] == Link.SHARED else "подключено, агента нет")
	for screen in screens:
		var id := plan.at(Plan.SCREEN, screen.id)
		var record: Dictionary = hub.find(id)
		var soft := Color(0.72, 0.80, 0.88)
		var hint := [["", soft], ["%s — " % Keys.name_of("interact") + ("подключить" if record else "выбрать сервер"), Color(0.36, 0.95, 0.66)]]
		if record.is_empty():
			screen.write("Свободный экран", [["Здесь может быть терминал", soft], ["любого вашего сервера.", soft]] + hint)
		elif shows(screen.id):
			screen.bind(feeds_of.call(id))
		elif link.target == id and link.pending():
			screen.write(record.name, [[record.address, soft], ["Подключаемся…", Color(0.36, 0.90, 1.0)]])
		elif link.target == id and link.refused():
			screen.write(record.name, [[record.address, soft], [Link.REASONS[link.reason][0], Color(1.0, 0.55, 0.35)]] + hint)
		else:
			screen.write(record.name, [[record.address, soft], ["Не подключён", soft]] + hint)
	_guard()


## Экран показывает свой сервер: соединение есть или от прежнего остались последние строки.
func shows(screen: String) -> bool:
	var id := plan.at(Plan.SCREEN, screen)
	return not hub.find(id).is_empty() and (link.sessions.has(id) or (sources.has(id) and sources[id].terminal(sources[id].on(screen)) != null))


func feeds_at(screen: String) -> Feeds:
	var id := plan.at(Plan.SCREEN, screen)
	return sources[id] if shows(screen) and sources.has(id) else null


func _screen_spot(screen: Display) -> Dictionary:
	var id := plan.at(Plan.SCREEN, screen.id)
	var record: Dictionary = hub.find(id)
	var on := shows(screen.id)
	return {"id": "screen:%s:%s:%s:%s" % [screen.id, id, on, screen.feed()], "kind": "desk", "screen": screen.id, "title": record.name if record else "Свободный экран",
		"note": sources[id].title(screen.feed()) if on and sources.has(id) else ("Не подключён" if record else "Выбрать сервер")}


func passable() -> bool:
	return route.phase == Route.OPEN and _spread > 0.93


## Комнату построили заново, а путь прежний: всё сразу стоит как есть, без повторного показа.
func _settle() -> void:
	var on := 1.0 if route.phase == Route.OPEN else 0.0
	_lit = _goal()
	_tree_lit = on
	_ring_lit = on
	_spread = on
	_paint()
	_guard()


## Докуда путь подтверждён, в метрах линии.
func _goal() -> float:
	return _road.marks[route.passed - 1] if route.passed > 0 else 0.0


func _process(dt: float) -> void:
	var before := [_lit, _tree_lit, _ring_lit, _spread]
	var was := passable()
	_lit = move_toward(_lit, _goal(), dt * 5.0)
	# Свет идёт по порядку: линия, дерево, кольцо, лепестки. Гаснет всё вместе и быстрее.
	var on := route.phase == Route.OPEN and is_equal_approx(_lit, _goal())
	_tree_lit = move_toward(_tree_lit, 1.0 if on else 0.0, dt / (1.3 if on else 0.6))
	_ring_lit = move_toward(_ring_lit, 1.0 if on and _tree_lit > 0.35 else 0.0, dt / (0.9 if on else 0.5))
	_spread = move_toward(_spread, 1.0 if on and _ring_lit >= 1.0 else 0.0, dt / (1.4 if on else 0.45))
	if before != [_lit, _tree_lit, _ring_lit, _spread]:
		_paint()
	if was != passable():
		_guard()


func _paint() -> void:
	var mode := 1 if route.phase == Route.CHECKING else (2 if route.phase == Route.FAILED else 0)
	var next := _road.marks[mini(route.passed, _road.marks.size() - 1)] if mode else 0.0
	_road.shine(_lit, next, mode, _hops > 0)
	_map.shine(_lit, next, mode, _hops > 0)
	_veins.set_instance_shader_parameter("reach", _tree_lit * 6.2)
	_veins.set_instance_shader_parameter("relay", 1.0 if _hops > 0 else 0.0)
	_lanterns.set_instance_shader_parameter("reach", _tree_lit * 1.1)
	_leaves.set_instance_shader_parameter("lit", smoothstep(0.5, 1.0, _tree_lit))
	_ring.set_charge(_ring_lit)
	_ring.set_hops(maxi(_hops, 0))
	_ring.set_spread(_spread)
	_halo.light_energy = 1.5 + 1.2 * _ring_lit + 2.0 * _spread
	_crown.light_energy = 2.6 * _tree_lit
	_crown.visible = _tree_lit > 0.0


func crossed(point: Vector3) -> Dictionary:
	var at := to_local(point)
	if passable() and at.z < GATE_Z + 0.45 and absf(at.x) < 1.3 and at.y < 1.0:
		return {"id": "gate", "kind": "gate"}
	for k in portals.size():
		if portals[k].profile and at.z < OWN_Z + 0.26 and absf(at.x - OWN[k]) < Portal.HALF - 0.12 and at.y < 1.0:
			return {"id": "own:%d" % k, "kind": "own", "slot": k, "touch": true}
	return {}


static func roof(x: float) -> float:
	return RIDGE - (RIDGE - EAVE) * pow(x / HALF, 2.0)


## Всё, что построит make, освещают только лампы этих зон: 1 — зал и второй уровень, 2 — под перекрытием.
func _zoned(zones: int, make: Callable) -> void:
	var before := get_child_count()
	make.call()
	for k in range(before, get_child_count()):
		get_child(k).set_meta("zones", zones)


func _seat(at: Vector3, yaw: float, half: Vector2, more := {}) -> void:
	super(at, yaw, half, more.merged({"floor": DECK if at.y > DECK else 0.0}))


func _quiet(kit: Kit, title: String) -> MeshInstance3D:
	var node := kit.instance(title)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


func _shell() -> void:
	var stone := Surfaces.wall({"upper": Color(0.40, 0.385, 0.365), "panel": Vector2(3.0, 3.0), "base_rough": 0.34})
	_slab(Vector3(0, -0.1, (EDGE - DEEP - 0.2) * 0.5), Vector3(HALF * 2.0 + 0.4, 0.2, DEEP + EDGE + 0.2), stone)
	_slab(Vector3(0, -0.1, (EDGE + DEEP + 0.2) * 0.5), Vector3(WING * 2.0, 0.2, DEEP - EDGE + 0.2), stone)
	var wall := Surfaces.wall({"upper": Color(0.62, 0.57, 0.50), "lower": Color(0.16, 0.27, 0.30), "split": 1.10, "stripe_height": 0.04, "panel": Vector2(1.5, 3.0), "base_rough": 0.85})
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(s * (HALF + 0.1), EAVE * 0.5, 0), Vector3(0.2, EAVE, DEEP * 2.0 + 0.4), wall)
	# Торцы повторяют свод, свод набран полосами.
	var ends := Kit.new()
	var top := Kit.new()
	for k in PARTS:
		var a := -HALF + HALF * 2.0 * k / PARTS
		var b := -HALF + HALF * 2.0 * (k + 1) / PARTS
		for s: float in [-1.0, 1.0]:
			ends.quad(Vector3(a, 0, s * DEEP), Vector3(b, 0, s * DEEP), Vector3(b, roof(b), s * DEEP), Vector3(a, roof(a), s * DEEP), Vector3(0, 0, -s))
		var slope := Vector3(roof(b) - roof(a), a - b, 0).normalized()
		top.quad(Vector3(a, roof(a), -DEEP), Vector3(b, roof(b), -DEEP), Vector3(b, roof(b), DEEP), Vector3(a, roof(a), DEEP), slope)
		var mid := Vector3((a + b) * 0.5, (roof(a) + roof(b)) * 0.5, 0)
		_solid(mid - slope * 0.1, Vector3(Vector2(b - a, roof(b) - roof(a)).length() + 0.1, 0.2, DEEP * 2.0)).rotation.z = atan2(roof(b) - roof(a), b - a)
	for s: float in [-1.0, 1.0]:
		_solid(Vector3(0, RIDGE * 0.5, s * (DEEP + 0.1)), Vector3(HALF * 2.0, RIDGE, 0.2))
	_quiet(ends, "Ends").material_override = wall
	_quiet(top, "Roof").material_override = Surfaces.wall({"upper": Color(0.50, 0.46, 0.41), "panel": Vector2(0.75, 4.0), "base_rough": 0.7})

	var kit := Kit.new()
	for z: float in [-6.4, -3.7, -0.4, 2.7, 5.6]:
		# Арка из двух поясов с раскосами: главный признак ангара.
		var high := PackedVector3Array()
		var low := PackedVector3Array()
		for k in PARTS + 1:
			var x := -11.8 + 23.6 * k / PARTS
			high.append(Vector3(x, roof(x) - 0.12, z))
			low.append(Vector3(x, roof(x) - 0.50, z))
		kit.paint(STEEL, 0.5, true).tube(high, 0.05, 8)
		kit.tube(low, 0.04, 8)
		for k in PARTS:
			kit.cylinder(high[k], low[k + 1], 0.016, 6, false)
			kit.cylinder(low[k], high[k], 0.016, 6, false)
		# В кухне и гостиной опоры спрятаны в стену: иначе они перекрывают полки и экран.
		var foot := DECK if z > EDGE else 0.0
		for s: float in [-1.0, 1.0]:
			kit.box(Vector3(s * 11.9, (EAVE + foot) * 0.5, z), Vector3(0.18, EAVE - foot, 0.20), 0.01)
	for x: float in [-8.0, -4.0, 4.0, 8.0]:
		kit.box(Vector3(x, roof(x) - 0.06, 0), Vector3(0.08, 0.10, DEEP * 2.0 - 0.02), 0.006)
	# Ворота ангара за спиной у входа.
	kit.paint(Color(0.20, 0.23, 0.25), 0.6)
	for k in 5:
		kit.box(Vector3(0, 0.29 + k * 0.56, DEEP - 0.05), Vector3(4.6, 0.54, 0.08), 0.02)
	kit.paint(ORANGE, 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 2.42, 1.45, DEEP - 0.07), Vector3(0.16, 2.90, 0.14), 0.01)
	_quiet(kit, "Frame")
	# Большое окно под сводом над порталом и окна второго уровня.
	_window(Vector3(0, 5.75, -DEEP), 0.0, Vector2(9.0, 2.5), 6)
	for s: float in [-1.0, 1.0]:
		_window(Vector3(s * HALF, 4.75, 4.15), -s * PI * 0.5, Vector2(2.3, 1.2), 2)
	_window(Vector3(-HALF, 2.6, -5.05), PI * 0.5, Vector2(2.2, 1.5), 2)


func _window(c: Vector3, yaw: float, size: Vector2, panes: int) -> void:
	var frame := Transform3D(Basis(Vector3.UP, yaw), c)
	var glass := MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = size
	glass.mesh = quad
	var mat := ShaderMaterial.new()
	mat.shader = CITY
	glass.material_override = mat
	glass.transform = frame.translated_local(Vector3(0, 0, 0.012))
	glass.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(glass)
	var kit := Kit.new()
	kit.at = frame
	kit.paint(STEEL, 0.5, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(0, s * (size.y * 0.5 + 0.04), 0.04), Vector3(size.x + 0.16, 0.08, 0.10), 0.006)
	for k in panes + 1:
		kit.box(Vector3((float(k) / panes - 0.5) * size.x, 0, 0.035), Vector3(0.06, size.y, 0.07), 0.006)
	_quiet(kit, "WindowFrame")


## Крылья над кухней и гостиной, мост над входом, площадка левой лестницы.
func _decks() -> void:
	var wood := Surfaces.planks()
	var under := Surfaces.wall({"upper": Color(0.50, 0.42, 0.33), "panel": Vector2(1.2, 6.0), "base_rough": 0.8})
	for r: Rect2 in [Rect2(-HALF, EDGE, HALF - WING, DEEP - EDGE), Rect2(WING, EDGE, HALF - WING, DEEP - EDGE), Rect2(-WING, BRIDGE, WING * 2.0, DEEP - BRIDGE),
			Rect2(-HALF, EDGE - WAY, HALF + LEFT_RUN.y, WAY)]:
		var c := r.get_center()
		_slab(Vector3(c.x, DECK - 0.07, c.y), Vector3(r.size.x, 0.14, r.size.y), wood)
		_slab(Vector3(c.x, UNDER + 0.03, c.y), Vector3(r.size.x, 0.06, r.size.y), under, false).set_meta("zones", 3)
	var kit := Kit.new()
	kit.paint(STEEL, 0.5, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (WING - 0.03), 3.08, (EDGE + BRIDGE) * 0.5 - 0.03), Vector3(0.06, 0.26, BRIDGE - EDGE), 0.004)
	kit.box(Vector3(0, 3.08, BRIDGE - 0.03), Vector3(WING * 2.0 - 0.12, 0.26, 0.06), 0.004)
	# Колонны под мостом стоят по сторонам от входа.
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 3.4, UNDER * 0.5, BRIDGE + 0.12), Vector3(0.16, UNDER, 0.16), 0.01)
		_solid(Vector3(s * 3.4, UNDER * 0.5, BRIDGE + 0.12), Vector3(0.16, UNDER, 0.16))
	_quiet(kit, "Beams")


## Перила вдоль отрезка. Высота одна, концы могут лежать на разной высоте.
func _rail(kit: Kit, a: Vector3, b: Vector3) -> void:
	var length := a.distance_to(b)
	var count := maxi(roundi(length / 1.1), 1)
	kit.paint(STEEL, 0.45, true)
	for k in count + 1:
		var p := a.lerp(b, float(k) / count)
		kit.cylinder(p, p + Vector3(0, 1.02, 0), 0.018, 8)
	for h: float in [0.28, 0.52, 0.76]:
		kit.cylinder(a + Vector3(0, h, 0), b + Vector3(0, h, 0), 0.008, 6)
	kit.paint(OAK, 0.5).cylinder(a + Vector3(0, 1.04, 0), b + Vector3(0, 1.04, 0), 0.030, 12)
	var shape := _solid((a + b) * 0.5 + Vector3(0, 0.6, 0), Vector3(0.06, 1.2, length))
	shape.basis = Basis.looking_at((b - a).normalized())


func _railings() -> void:
	var kit := Kit.new()
	var y := DECK
	var inset := 0.09
	_rail(kit, Vector3(LEFT_RUN.y, y, EDGE + inset), Vector3(-WING - inset, y, EDGE + inset))
	_rail(kit, Vector3(-WING - inset, y, EDGE + inset), Vector3(-WING - inset, y, BRIDGE + inset))
	_rail(kit, Vector3(-WING - inset, y, BRIDGE + inset), Vector3(WING + inset, y, BRIDGE + inset))
	_rail(kit, Vector3(WING + inset, y, BRIDGE + inset), Vector3(WING + inset, y, EDGE + inset))
	_rail(kit, Vector3(WING + inset, y, EDGE + inset), Vector3(RIGHT_X - WAY * 0.5, y, EDGE + inset))
	_rail(kit, Vector3(-HALF + 0.1, y, EDGE - WAY + 0.05), Vector3(LEFT_RUN.y, y, EDGE - WAY + 0.05))
	_quiet(kit, "Railings")


## Идёт персонаж по ровному наклону, поэтому камера не дёргается, а стопы встают на ступени: их знает footing.
func _flight(kit: Kit, low: Vector3, high: Vector3, open_side: float) -> void:
	var flat := Vector3(high.x - low.x, 0, high.z - low.z)
	var run := flat.length()
	var way := flat / run
	var side := way.cross(Vector3.UP)
	var rise := (high.y - low.y) / STEPS
	var tread := run / STEPS
	var turn := Basis(Vector3.UP, atan2(-way.x, -way.z))
	for k in STEPS:
		kit.at = Transform3D(turn, low + way * tread * (k + 0.5) + Vector3(0, rise * (k + 1), 0))
		kit.paint(OAK, 0.55).box(Vector3(0, -0.030, 0), Vector3(WAY - 0.10, 0.05, tread + 0.03), 0.006)
		kit.paint(ORANGE, 0.6).box(Vector3(0, -0.0035, tread * 0.5 - 0.03), Vector3(WAY - 0.16, 0.005, 0.025))
	footing.flight(low, high, STEPS, WAY)
	kit.at = Transform3D.IDENTITY
	kit.paint(STEEL, 0.5, true)
	for s: float in [-1.0, 1.0]:
		var out := side * s * (WAY * 0.5 - 0.025)
		for h: float in [-0.10, -0.02, 0.06]:
			kit.cylinder(low + out + Vector3(0, h + 0.05, 0), high + out + Vector3(0, h - 0.05, 0), 0.022, 8)
	var slope := (high - low).normalized()
	# Наклон проходит через середины ступеней и сходится с полом внизу и вверху заподлицо. Дальше середины верхней ступени пол уже ровный.
	# Со стороны без перил опора уже: иначе персонаж стоял бы на краю капсулы, а его ноги — в воздухе.
	var ledge := side * open_side * SLIP * 0.5
	var ramp := _solid((low + high) * 0.5 - way * tread * 0.5 + ledge, Vector3(WAY - SLIP, 0.12, low.distance_to(high)))
	ramp.basis = Basis.looking_at(slope)
	ramp.position -= ramp.basis.y * 0.06
	_solid(high - way * tread * 0.25 - Vector3(0, 0.06, 0) + ledge, Vector3(WAY - SLIP, 0.12, tread * 0.5)).basis = turn
	var out := side * open_side * (WAY * 0.5 - 0.04)
	_rail(kit, low + out + way * 0.15 + Vector3(0, 0.1, 0), high + out)


func _stairs() -> void:
	var kit := Kit.new()
	var z := EDGE - WAY * 0.5
	_flight(kit, Vector3(LEFT_RUN.x, 0, z), Vector3(LEFT_RUN.y, DECK, z), 1.0)
	_flight(kit, Vector3(RIGHT_X, 0, RIGHT_RUN.x), Vector3(RIGHT_X, DECK, RIGHT_RUN.y), -1.0)
	add_child(kit.instance("Stairs"))


## Помост, кольцо портала, дерево над ним и путь в полу от терминала.
func _gate() -> void:
	var kit := Kit.new()
	var steps := 3
	for k in steps:
		var r := lerpf(STAGE_OUT, STAGE_IN, float(k) / (steps - 1))
		var y := STAGE_HIGH * (k + 1) / steps
		kit.paint(Color(0.30, 0.285, 0.27), 0.55).cylinder(STAGE + Vector3(0, y - STAGE_HIGH / steps, 0), STAGE + Vector3(0, y - 0.018, 0), r - 0.02, 96)
		kit.paint(OAK, 0.5).cylinder(STAGE + Vector3(0, y - 0.018, 0), STAGE + Vector3(0, y, 0), r, 96)
		kit.paint(WARM, 0.42, false, Kit.GLOW).cylinder(STAGE + Vector3(0, y - 0.034, 0), STAGE + Vector3(0, y - 0.024, 0), r - 0.012, 96)
	# Площадка перед кольцом: тёмный камень и круговая насечка.
	kit.paint(Color(0.15, 0.17, 0.18), 0.35).cylinder(STAGE + Vector3(0, STAGE_HIGH, 0), STAGE + Vector3(0, STAGE_HIGH + 0.003, 0), STAGE_IN - 0.22, 96)
	# Ниша за порталом: тёмные панели и вертикальный свет.
	for k in 7:
		var x := (k - 3) * 0.72
		kit.paint(Color(0.10, 0.19, 0.21), 0.5).box(Vector3(x, 2.17 - absf(k - 3) * 0.09, -DEEP + 0.05), Vector3(0.66, 4.34 - absf(k - 3) * 0.18, 0.08), 0.02)
	kit.paint(TEAL * 1.5, 0.45, false, Kit.GLOW)
	for k in 6:
		kit.box(Vector3((k - 2.5) * 0.72, 1.95, -DEEP + 0.03), Vector3(0.022, 3.7, 0.03))
	# Кадки у стволов. Край с доской, на нём можно сидеть.
	for s: float in [-1.0, 1.0]:
		var c := Vector3(s * 3.30, 0, -6.55)
		kit.paint(Color(0.30, 0.285, 0.27), 0.8).box(c + Vector3(0, 0.20, 0), Vector3(1.86, 0.40, 2.86), 0.02)
		kit.paint(OAK, 0.5)
		kit.box(c + Vector3(0, 0.43, 1.24), Vector3(1.96, 0.05, 0.46), 0.012)
		for e: float in [-1.0, 1.0]:
			kit.box(c + Vector3(e * 0.88, 0.43, -0.22), Vector3(0.18, 0.05, 2.46), 0.012)
		kit.paint(Color(0.085, 0.06, 0.04), 1.0).box(c + Vector3(0, 0.21, -0.2), Vector3(1.60, 0.43, 2.4))
		_solid(c + Vector3(0, 0.23, 0), Vector3(1.96, 0.46, 2.96))
		_round(Vector3(s * 2.85, 0.4, -7.2), 0.45, 3.2)
		_seat(Vector3(s * 3.45, 0.455, -5.28), PI, Vector2(0.30, 0.20))
	kit.paint(Color(0.05, 0.06, 0.07), 0.6).box(Vector3(0, 4.03, GATE_Z + 0.16), Vector3(2.5, 0.40, 0.10), 0.02)
	kit.paint(ORANGE, 0.5)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 1.27, 4.03, GATE_Z + 0.16), Vector3(0.06, 0.44, 0.13), 0.01)
	add_child(kit.instance("Stage"))
	_plate = _sign(Vector3(0, 4.03, GATE_Z + 0.215), 0.0, "", 100, Color(0.70, 0.80, 0.86), 0.0021, false)
	footing.disc(STAGE, [STAGE_OUT, (STAGE_OUT + STAGE_IN) * 0.5, STAGE_IN], STAGE_HIGH)
	_drum(STAGE, STAGE_OUT + 0.10, STAGE_IN, STAGE_HIGH)
	_barrier = _solid(Vector3(0, 2.0, GATE_Z), Vector3(3.0, 4.0, 0.56))
	for s: float in [-1.0, 1.0]:
		_solid(Vector3(s * 1.95, 2.0, GATE_Z), Vector3(0.9, 4.0, 0.56))
	_solid(Vector3(0, 2.0, GATE_Z - 0.6), Vector3(4.7, 4.0, 0.3))

	_ring = Gate.new()
	_ring.position = Vector3(0, STAGE_HIGH, GATE_Z)
	add_child(_ring)
	_tree()
	add_child(_road)


## Дерево срослось над порталом. Жилы в коре, фонарики и листва загораются, когда путь проверен.
func _tree() -> void:
	var kit := Kit.new()
	var veins := Kit.new()
	var lanterns := Kit.new()
	var leaves := Greenery.new()
	veins.paint(TEAL * 1.6, 0.42, false, Kit.GLOW)
	var tips := Greenery.arch(kit, leaves, veins, -7.2, 0.44)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4
	# Бумажные фонарики на разной высоте.
	for k in range(1, tips.size(), 3):
		var p := tips[k]
		if absf(p.x) < 0.9:
			continue
		var low := p.y - rng.randf_range(0.6, 1.3)
		kit.paint(Color(0.08, 0.07, 0.06), 0.8).cylinder(p, Vector3(p.x, low + 0.09, p.z), 0.004, 5)
		lanterns.paint(Color(1.0, 0.70, 0.36), 0.62, false, Kit.PLAIN, clampf((low - 3.0) / 4.5, 0.05, 0.95)).turned(Vector3(p.x, low - 0.09, p.z), PackedVector2Array([Vector2(0.03, 0), Vector2(0.075, 0.03), Vector2(0.10, 0.09), Vector2(0.075, 0.15), Vector2(0.03, 0.18)]), 18)
	for s: float in [-1.0, 1.0]:
		for k in 7:
			_plant(kit, Vector3(s * rng.randf_range(2.75, 3.95), 0.42 - 0.27 * 0.55, rng.randf_range(-7.7, -5.75)), rng.randf_range(0.45, 0.70), 200 + k + int(s) * 20, false)
		for k in 4:
			var p := Vector3(s * rng.randf_range(2.7, 4.0), 0.44, rng.randf_range(-6.9, -5.8))
			kit.paint(Color(0.42, 0.40, 0.38).darkened(rng.randf() * 0.3), 0.9).soft(p, Vector3(rng.randf_range(0.16, 0.34), 0.18, rng.randf_range(0.14, 0.28)), 0.07)
	add_child(kit.instance("Tree"))
	_veins = _quiet(veins, "Veins")
	_veins.material_override = RouteLine.trail(1.0, 0.0, 0.45)
	_lanterns = _quiet(lanterns, "Lanterns")
	_lanterns.material_override = RouteLine.trail(0.0, 1.0, 0.75)
	_lanterns.set_instance_shader_parameter("tone", Vector3(3.4, 1.75, 0.60))
	_leaves = leaves.instance("Leaves")
	add_child(_leaves)


## Усечённый конус: по нему поднимаются на помост без рывка.
func _drum(base: Vector3, low: float, high: float, tall: float) -> void:
	var points := PackedVector3Array()
	for k in 32:
		var out := Vector3(cos(TAU * k / 32.0), 0, sin(TAU * k / 32.0))
		points.append(out * low)
		points.append(out * high + Vector3(0, tall, 0))
	var shape := CollisionShape3D.new()
	var hull := ConvexPolygonShape3D.new()
	hull.points = points
	shape.shape = hull
	shape.position = base
	_body.add_child(shape)


## Главный терминал: широкий наклонный экран с двумя крыльями. Верх ниже кольца, поэтому портал виден за ним.
## Здесь корпус и стекло, карту и списки на них рисует route_screen.gd.
func _console() -> void:
	var kit := Kit.new()
	kit.paint(Color(0.17, 0.18, 0.19), 0.5).cylinder(CONSOLE, CONSOLE + Vector3(0, 0.003, 0), 1.92, 96)
	kit.paint(TEAL * 1.6, 0.35, false, Kit.GLOW).cylinder(CONSOLE, CONSOLE + Vector3(0, 0.0015, 0), 1.96, 96)
	kit.paint(OAK, 0.5).cylinder(CONSOLE, CONSOLE + Vector3(0, 0.0045, 0), 1.62, 96)
	kit.paint(Color(0.13, 0.14, 0.15), 0.4).cylinder(CONSOLE, CONSOLE + Vector3(0, 0.0060, 0), 1.55, 96)
	for k in 24:
		var a := TAU * k / 24.0
		kit.at = Transform3D(Basis(Vector3.UP, a), CONSOLE)
		kit.paint(CREAM if k % 6 == 0 else STEEL * 2.0, 0.6).box(Vector3(0, 0.002, 1.77), Vector3(0.05 if k % 6 == 0 else 0.022, 0.006, 0.18 if k % 6 == 0 else 0.10))
	# Нога: плита, две наклонные стойки и короб с кабелем к пути в полу.
	kit.at = Transform3D(Basis.IDENTITY, CONSOLE)
	kit.paint(STEEL, 0.45, true).box(Vector3(0, 0.035, -0.12), Vector3(1.30, 0.06, 0.80), 0.02)
	kit.paint(ORANGE, 0.5).box(Vector3(0, 0.069, 0.262), Vector3(1.20, 0.010, 0.022))
	for s: float in [-1.0, 1.0]:
		kit.at = Transform3D(Basis(Vector3.RIGHT, -0.22), CONSOLE + Vector3(s * 0.46, 0.46, -0.14))
		kit.paint(STEEL * 1.3, 0.42, true).box(Vector3.ZERO, Vector3(0.11, 0.88, 0.34), 0.025)
		kit.paint(TEAL * 1.6, 0.35, false, Kit.GLOW).box(Vector3(s * 0.054, 0, 0), Vector3(0.008, 0.70, 0.03), 0.002)
	kit.at = Transform3D(Basis(Vector3.RIGHT, -0.22), CONSOLE + Vector3(0, 0.46, -0.20))
	kit.paint(Color(0.10, 0.11, 0.12), 0.6).box(Vector3.ZERO, Vector3(0.62, 0.80, 0.16), 0.02)
	kit.paint(STEEL * 0.8, 0.6)
	for k in 7:
		kit.box(Vector3(0, -0.25 + k * 0.07, 0.082), Vector3(0.46, 0.022, 0.012), 0.004)
	kit.at = Transform3D.IDENTITY
	for x: float in [-0.10, 0.0, 0.10]:
		kit.paint([ORANGE, Color(0.06, 0.065, 0.07), TEAL * 1.4][int(x * 10.0) + 1], 0.6).tube(Kit.smooth([CONSOLE + Vector3(x, 0.62, -0.32), CONSOLE + Vector3(x, 0.30, -0.52), CONSOLE + Vector3(x, 0.04, -0.72), CONSOLE + Vector3(x * 0.5, 0.02, -1.50)], 6), 0.018, 8)

	var frame := Transform3D(Basis(Vector3.RIGHT, -LEAN), CONSOLE + Vector3(0, 1.15, 0.0))
	var half := Vector2(0.98, 0.50)
	kit.at = frame
	kit.paint(STEEL * 1.2, 0.4, true).box(Vector3(0, 0, -0.045), Vector3(half.x * 2.0 + 0.05, half.y * 2.0 + 0.07, 0.07), 0.018)
	kit.paint(STEEL * 0.8, 0.5, true).box(Vector3(0, -0.02, -0.12), Vector3(1.50, 0.72, 0.10), 0.03)
	# Тыльная сторона видна от портала: кант света и название.
	kit.paint(TEAL * 1.6, 0.38, false, Kit.GLOW)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(0, -0.02 + s * 0.33, -0.171), Vector3(1.36, 0.014, 0.006))
	var plate := _sign(Vector3.ZERO, 0.0, "HOME", 150, ORANGE * 1.15, 0.0016, false)
	plate.transform = frame * Transform3D(Basis(Vector3.UP, PI), Vector3(0, -0.02, -0.1715))
	_panel(kit, half)
	# Сетка карты.
	var ink := TEAL * 2.2
	kit.paint(ink * 0.45, 0.28, false, Kit.GLOW)
	for k in 13:
		kit.box(Vector3(-0.84 + k * 0.14, -0.02, 0.0035), Vector3(0.002, 0.66, 0.001))
	for k in 5:
		kit.box(Vector3(0, -0.30 + k * 0.14, 0.0035), Vector3(1.76, 0.002, 0.001))
	var wings: Array[Transform3D] = []
	# Крылья повёрнуты к тому, кто стоит у терминала.
	for s: float in [-1.0, 1.0]:
		var wing := frame * Transform3D(Basis.IDENTITY, Vector3(s * (half.x + 0.045), 0, 0)) * Transform3D(Basis(Vector3.UP, -s * 0.52), Vector3.ZERO) * Transform3D(Basis.IDENTITY, Vector3(s * 0.31, 0, 0))
		var side := Vector2(0.28, 0.46)
		kit.at = wing
		kit.paint(STEEL * 1.2, 0.4, true).box(Vector3(0, 0, -0.035), Vector3(side.x * 2.0 + 0.05, side.y * 2.0 + 0.06, 0.05), 0.016)
		_panel(kit, side)
		wings.append(wing)
	_map.transform = frame
	for k in 2:
		wings[k] = frame.affine_inverse() * wings[k]
	_map.setup(wings)
	add_child(_map)
	# Полка под руки с клавиатурой.
	kit.at = Transform3D(Basis.IDENTITY, CONSOLE + Vector3(0, 0.73, 0.44))
	kit.paint(OAK, 0.45).box(Vector3.ZERO, Vector3(1.95, 0.045, 0.27), 0.014)
	kit.paint(STEEL, 0.5, true).box(Vector3(0, -0.04, -0.05), Vector3(1.3, 0.05, 0.12), 0.01)
	kit.paint(Color(0.07, 0.075, 0.08), 0.6).box(Vector3(-0.05, 0.032, 0.02), Vector3(0.46, 0.018, 0.15), 0.005)
	for row in 4:
		kit.paint(ORANGE if row == 0 else CREAM * 0.8, 0.6)
		for k in 13:
			kit.box(Vector3(-0.257 + k * 0.0345, 0.044, -0.034 + row * 0.034), Vector3(0.028, 0.008, 0.027), 0.002)
	kit.paint(CREAM * 0.8, 0.6).soft(Vector3(0.32, 0.036, 0.03), Vector3(0.055, 0.026, 0.09), 0.012)
	Furniture.cup(kit, Vector3(0.74, 0.0225, 0.0), ORANGE)
	kit.at = Transform3D.IDENTITY
	add_child(kit.instance("Console"))
	_solid(CONSOLE + Vector3(0, 0.78, 0.05), Vector3(2.75, 1.56, 1.05))


## Стекло экрана лицом к +Z, светится слабо.
func _panel(kit: Kit, half: Vector2) -> void:
	kit.paint(Color(0.05, 0.15, 0.185), 0.20, false, Kit.GLOW).box(Vector3(0, 0, -0.008), Vector3(half.x * 2.0, half.y * 2.0, 0.02), 0.003)


## Очаг в стороне от прохода: вокруг него сидят лицом друг к другу.
func _hearth() -> void:
	var kit := Kit.new()
	for item: Array in [[2.15, 0.0010, Color(0.30, 0.16, 0.10)], [2.06, 0.0017, CREAM], [1.92, 0.0024, Color(0.42, 0.24, 0.15)], [1.35, 0.0031, CREAM * 0.9], [1.27, 0.0038, Color(0.30, 0.16, 0.10)]]:
		kit.paint(item[2], 0.97).cylinder(HEARTH, HEARTH + Vector3(0, item[1], 0), item[0], 72)
	kit.at = Transform3D(Basis.IDENTITY, HEARTH)
	Decor.hearth(kit, roof(HEARTH.x) + 0.02)
	kit.at = Transform3D(Basis(Vector3.UP, 0.5), HEARTH + Vector3(2.05, 0, 0.45))
	Decor.logs(kit)
	kit.at = Transform3D(Basis(Vector3.UP, 2.3), HEARTH + Vector3(-1.05, 0.006, 1.02))
	Decor.cat(kit)
	kit.at = Transform3D.IDENTITY
	var marks: Array[Rect2] = [_couch(kit, HEARTH + Vector3(0.25, 0, 1.95), 0.0, 3, Color(0.42, 0.22, 0.13), OAK * 0.75, [CREAM, TEAL * 1.5]),
		_couch(kit, HEARTH + Vector3(-1.90, 0, -0.25), -PI * 0.5, 1, Color(0.24, 0.33, 0.27), OAK * 0.75, [CREAM]),
		_couch(kit, HEARTH + Vector3(1.0, 0, -1.70), PI - 0.45, 1, Color(0.20, 0.33, 0.37), OAK * 0.75, [ORANGE * 0.85]),
		_pouf(kit, HEARTH + Vector3(-0.85, 0, -1.55), PI + 0.5, 0.25, ORANGE * 0.8, OAK * 0.8)]
	add_child(kit.instance("Hearth"))
	add_child(Surfaces.ground(marks, 0.28, 0.42))
	_round(HEARTH, 0.84, 2.6)
	_round(HEARTH + Vector3(2.05, 0, 0.45), 0.42, 0.84)
	var fire := Decor.flames()
	fire.position = HEARTH + Vector3(0, 0.36, 0)
	add_child(fire)
	_glow(HEARTH + Vector3(0, 0.95, 0), Color(1.0, 0.50, 0.18), 2.4, 4.6)


## Мастерская между столами и лестницей: перфопанель закрывает рабочие места от зала.
func _workshop() -> void:
	var kit := Kit.new()
	var c := Vector3(-6.9, 0, -1.7)
	kit.at = Transform3D(Basis.IDENTITY, c)
	Decor.bench(kit)
	kit.at = Transform3D(Basis(Vector3.UP, 0.12), c + Vector3(1.75, 0, 0.0))
	Decor.chest(kit, ORANGE * 0.9)
	kit.at = Transform3D(Basis.IDENTITY, c + Vector3(-1.75, 0, 0))
	Decor.crate(kit, Vector3.ZERO, Vector3(0.72, 0.56, 0.62), 0.06)
	Decor.crate(kit, Vector3(0.02, 0.56, 0), Vector3(0.52, 0.40, 0.46), -0.2)
	kit.at = kit.at * Transform3D(Basis(Vector3.UP, 0.5), Vector3(0.02, 0.96, 0))
	Decor.drone(kit)
	kit.at = Transform3D.IDENTITY
	Decor.stool(kit, c + Vector3(-0.3, 0, 0.80), TEAL * 1.4)
	# Стойка с одеждой у гардероба.
	var rail := Vector3(-11.45, 0, -1.1)
	kit.paint(STEEL, 0.45, true)
	for s: float in [-1.0, 1.0]:
		kit.cylinder(rail + Vector3(0, 0, s * 0.62), rail + Vector3(0, 1.62, s * 0.62), 0.014, 10)
		kit.cylinder(rail + Vector3(-0.22, 0.02, s * 0.62), rail + Vector3(0.22, 0.02, s * 0.62), 0.014, 10)
	kit.cylinder(rail + Vector3(0, 1.60, -0.66), rail + Vector3(0, 1.60, 0.66), 0.014, 10)
	var cloths := [ORANGE * 0.85, CREAM, TEAL * 1.3, Color(0.42, 0.14, 0.12), Color(0.20, 0.23, 0.28), CREAM * 0.8, TEAL * 1.7]
	for k in cloths.size():
		var p := rail + Vector3(0, 1.50, -0.48 + k * 0.16)
		var tall := 0.72 + 0.16 * (k * 3 % 4) * 0.5
		kit.paint(cloths[k], 0.95).soft(p - Vector3(0, tall * 0.5, 0), Vector3(0.44, tall, 0.075), 0.034)
		kit.paint(STEEL * 1.6, 0.4, true).cylinder(p, p + Vector3(0, 0.10, 0), 0.004, 6)
	_solid(rail + Vector3(0, 0.8, 0), Vector3(0.46, 1.6, 1.36))
	add_child(kit.instance("Workshop"))
	_solid(c + Vector3(0, 0.98, -0.03), Vector3(2.4, 1.96, 0.86))
	_solid(c + Vector3(1.75, 0.45, 0), Vector3(0.74, 0.90, 0.54))
	_solid(c + Vector3(-1.75, 0.5, 0), Vector3(0.76, 1.0, 0.68))
	_round(c + Vector3(-0.3, 0, 0.80), 0.20, 0.7)
	_glow(c + Vector3(-0.5, 1.5, 0.35), WARM, 1.0, 2.6)


## Под мостом у ворот: коврик, лавка с вешалкой, велосипед. Разметка пола ведёт к терминалу.
func _entry() -> void:
	var kit := Kit.new()
	kit.paint(Color(0.15, 0.15, 0.155), 0.98).box(Vector3(0, 0.004, 7.25), Vector3(2.6, 0.008, 0.95), 0.003)
	kit.paint(ORANGE * 0.9, 0.98)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(0, 0.0045, 7.25 + s * 0.40), Vector3(2.5, 0.009, 0.045))
	# Рулёжная дорожка: пунктир по оси и края, сходящиеся к кругу терминала.
	kit.paint(Color(0.78, 0.52, 0.16), 0.75)
	for k in 5:
		kit.box(Vector3(0, 0.0012, 6.35 - k * 0.68), Vector3(0.09, 0.0024, 0.40))
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 2.30, 0.0012, 4.95), Vector3(0.07, 0.0024, 3.2))
		kit.box(Vector3(s * 2.30, 0.0012, -0.55), Vector3(0.07, 0.0024, 2.6))
	# Лавка, крючки, куртки, обувь.
	var seat := Vector3(-3.95, 0, DEEP - 0.26)
	kit.paint(OAK, 0.55).box(seat + Vector3(0, 0.42, 0), Vector3(1.50, 0.05, 0.42), 0.012)
	for s: float in [-1.0, 1.0]:
		kit.box(seat + Vector3(s * 0.68, 0.20, 0), Vector3(0.05, 0.40, 0.38), 0.008)
	kit.box(seat + Vector3(0, 1.72, 0.235), Vector3(1.50, 0.12, 0.03), 0.008)
	for k in 5:
		var p := seat + Vector3(-0.60 + k * 0.30, 1.72, 0.17)
		kit.paint(STEEL, 0.4, true).cylinder(p + Vector3(0, 0, 0.05), p - Vector3(0, 0, 0.03), 0.012, 8)
		if k in [0, 1, 3]:
			kit.paint([ORANGE * 0.85, TEAL * 1.4, OAK, Color(0.24, 0.27, 0.24), OAK][k], 0.95).soft(p - Vector3(0, 0.40, 0.02), Vector3(0.34, 0.80, 0.12), 0.055)
	for k in 2:
		for s: float in [-1.0, 1.0]:
			kit.paint([Color(0.30, 0.17, 0.10), CREAM * 0.8][k], 0.7).soft(seat + Vector3(-0.35 + k * 0.62 + s * 0.065, 0.055, -0.02), Vector3(0.095, 0.11, 0.27), 0.04)
	_solid(seat + Vector3(0, 0.22, 0), Vector3(1.50, 0.44, 0.44))
	_seat(seat + Vector3(0, 0.445, -0.02), 0.0, Vector2(0.45, 0.19), {"back": true})
	kit.at = Transform3D(Basis(Vector3.UP, PI), Vector3(4.0, 1.45, DEEP - 0.13))
	Decor.bicycle(kit)
	kit.at = Transform3D.IDENTITY
	kit.paint(STEEL, 0.45, true)
	for x: float in [3.70, 4.22]:
		kit.box(Vector3(x, 1.86, DEEP - 0.07), Vector3(0.035, 0.05, 0.14), 0.005)
	Decor.crate(kit, Vector3(4.55, 0, DEEP - 0.40), Vector3(0.70, 0.52, 0.62), 0.05)
	Decor.crate(kit, Vector3(3.80, 0, DEEP - 0.38), Vector3(0.56, 0.42, 0.52), -0.08)
	_solid(Vector3(4.2, 0.9, DEEP - 0.36), Vector3(1.5, 1.8, 0.66))
	# Высокие табуреты у окна раздачи.
	for k in 3:
		var p := Vector3(-WING + 0.52, 0, 5.40 + k * 0.70)
		Decor.stool(kit, p, [ORANGE * 0.85, CREAM, TEAL * 1.4][k])
		_round(p, 0.18, 0.7)
	add_child(kit.instance("Entry"))


## Верх ангара: самолёт, кольцевая люстра над терминалом, воздуховоды, полотнища, неон.
func _overhead() -> void:
	var kit := Kit.new()
	kit.at = Transform3D(Basis(Vector3.UP, 0.30) * Basis(Vector3.BACK, 0.10) * Basis(Vector3.RIGHT, 0.07), Vector3(0, 6.75, 3.35))
	Decor.plane(kit)
	var hooks := [kit.at * Vector3(-0.9, 0.55, -0.55), kit.at * Vector3(0.9, 0.55, -0.55), kit.at * Vector3(0, 0.32, 1.2)]
	kit.at = Transform3D.IDENTITY
	kit.paint(STEEL, 0.5, true)
	for p: Vector3 in hooks:
		kit.cylinder(p, Vector3(p.x, roof(p.x) - 0.02, p.z), 0.008, 6)
	for s: float in [-1.0, 1.0]:
		Decor.duct(kit, Vector3(s * 9.7, 5.86, -DEEP + 0.02), Vector3(s * 9.7, 5.86, DEEP - 0.02), 0.25, roof)
	for k in 4:
		kit.at = Transform3D(Basis.IDENTITY, Vector3([-8.9, -7.35, 7.35, 8.9][k], 5.25, -DEEP))
		Decor.banner(kit, k, Vector2(1.10, 2.05))
	# Роспись на правой стене за очагом.
	kit.at = Transform3D(Basis(Vector3.UP, -PI * 0.5), Vector3(HALF, 0, -3.0))
	Decor.mural(kit, 9.6, 1.13)
	# Картины в проёме моста и неон над ним.
	for k in 3:
		kit.at = Transform3D(Basis(Vector3.UP, PI), Vector3(-3.4 + k * 3.4, DECK + 1.25, DEEP))
		Decor.picture(kit, Vector2(1.15, 0.80), [[Color(0.16, 0.24, 0.30), ORANGE, TEAL, Color(0.10, 0.13, 0.15)], [CREAM, Color(0.72, 0.26, 0.12), ORANGE, TEAL * 0.9], [Color(0.42, 0.20, 0.14), CREAM, Color(0.60, 0.33, 0.16), Color(0.20, 0.12, 0.10)]][k])
	kit.at = Transform3D.IDENTITY
	add_child(kit.instance("Overhead"))
	var light := Kit.new()
	light.at = Transform3D(Basis(Vector3.UP, PI), Vector3(0, 5.45, DEEP))
	Decor.neon(light, 0.95)
	light.at = Transform3D.IDENTITY
	# Кольцевая люстра.
	var c := Vector3(0, 4.75, CONSOLE.z)
	light.paint(STEEL, 0.45, true)
	Decor.loop(light, c + Vector3(0, 0.045, 0), Vector3.RIGHT, Vector3.BACK, 1.35, 0.045, 72)
	light.paint(WARM, 0.75, false, Kit.GLOW)
	Decor.loop(light, c, Vector3.RIGHT, Vector3.BACK, 1.35, 0.028, 72)
	light.paint(STEEL, 0.5, true)
	for k in 3:
		var a := TAU * k / 3.0 - PI * 0.5
		var p := c + Vector3(cos(a) * 1.35, 0.06, sin(a) * 1.35)
		light.cylinder(p, Vector3(p.x, roof(p.x) - 0.02, p.z), 0.006, 6)
	_quiet(light, "Neon")
	_glow(Vector3(0, 5.9, DEEP - 0.9), Color(1.0, 0.56, 0.26), 1.0, 4.0)
	_glow(c - Vector3(0, 0.3, 0), WARM, 0.8, 4.5)


## Зелень на краях второго уровня и в углах зала.
func _greens() -> void:
	var kit := Kit.new()
	var leaves := Greenery.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 23
	# Ящик за перилами: середина, длина, вдоль X или Z, самая длинная плеть.
	for item: Array in [[Vector3(-2.7, DECK + 0.08, BRIDGE - 0.14), 2.4, true, 0.75], [Vector3(2.7, DECK + 0.08, BRIDGE - 0.14), 2.4, true, 0.75],
			[Vector3(-WING + 0.09, DECK + 0.08, 4.95), 1.8, false, 0.55], [Vector3(WING - 0.09, DECK + 0.08, 3.9), 2.8, false, 1.35]]:
		var c: Vector3 = item[0]
		var along := Vector3.RIGHT if item[2] else Vector3.BACK
		var out := Vector3.FORWARD if item[2] else Vector3(-signf(c.x), 0, 0)
		var size := Vector3(item[1], 0.20, 0.20) if item[2] else Vector3(0.20, 0.20, item[1])
		kit.paint(OAK * 0.75, 0.75).box(c, size, 0.012)
		kit.paint(Color(0.07, 0.045, 0.03), 0.95).box(c + Vector3(0, 0.10, 0), size - Vector3(0.04, 0.19, 0.04))
		var count := int(item[1] / 0.11)
		for k in count:
			var p: Vector3 = c + along * ((k + 0.5) / count - 0.5) * (item[1] - 0.1) + out * 0.115 + Vector3(0, 0.10, 0)
			leaves.vine(kit, p, rng.randf_range(0.35, 1.0) * item[3], rng)
		for k in int(item[1] / 0.2):
			leaves.cloud(c + along * rng.randf_range(-0.46, 0.46) * item[1] + Vector3(0, 0.20, 0), Vector3(0.16, 0.12, 0.12), 14, 0.11, rng)
	for item: Array in [[Vector3(-4.95, 0, -7.35), 1.75, 61], [Vector3(4.95, 0, 1.25), 1.45, 62], [Vector3(11.3, 0, -7.3), 1.7, 63], [Vector3(-9.5, 0, -7.5), 1.5, 64]]:
		_plant(kit, item[0], item[1], item[2])
		_round(item[0], 0.28, 1.2)
	add_child(kit.instance("Greens"))
	add_child(leaves.instance("Vines"))


## Рабочие места за полосой зелени, гардероб под площадкой лестницы.
func _work() -> void:
	for k in 3:
		var desk := Workstation.new()
		desk.names = ["home-%d" % (k + 1)]
		desk.wood = OAK
		desk.position = Vector3(-HALF + 0.62, 0, -6.7 + k * 1.8)
		desk.rotation.y = PI * 0.5
		add_child(desk)
		desk.build(_solid)
		_desk_seat(desk)
		screens.append_array(desk.screens)
	_planter(Vector3(-7.0, 0, -5.3), Vector3(0.44, 0.62, 4.0), 7, 20)
	var kit := Kit.new()
	var c := Vector3(-11.0, 0, 0.55)
	kit.paint(STEEL, 0.55).cylinder(c, c + Vector3(0, 0.085, 0), 0.50, 56)
	kit.paint(OAK, 0.5).cylinder(c + Vector3(0, 0.085, 0), c + Vector3(0, 0.10, 0), 0.47, 56)
	kit.paint(WARM, 0.5, false, Kit.GLOW).cylinder(c + Vector3(0, 0.03, 0), c + Vector3(0, 0.05, 0), 0.508, 56)
	add_child(kit.instance("Podium"))
	_round(c, 0.50, 1.2)
	stand = {"at": c + Vector3(0, 0.10, 0), "yaw": -PI * 0.5, "eye": c + Vector3(3.75, 1.18, -0.42), "aim": c + Vector3(0, 0.98, 0.52)}
	_label("ГАРДЕРОБ", Vector3(-HALF + 0.012, 2.35, 0.55), PI * 0.5)
	_label("РАБОЧИЕ МЕСТА", Vector3(-HALF + 0.012, 3.75, -5.05), PI * 0.5)


func _label(text: String, at: Vector3, yaw: float) -> void:
	_sign(at, yaw, text, 96, Color(0.86, 0.78, 0.66), 0.0022)


func _planter(at: Vector3, size: Vector3, count: int, seed_value: int) -> void:
	var kit := Kit.new()
	kit.paint(STEEL * 1.3, 0.6).box(at + Vector3(0, size.y * 0.5, 0), size, 0.02)
	kit.paint(Color(0.07, 0.045, 0.03), 0.95).box(at + Vector3(0, size.y + 0.004, 0), Vector3(size.x - 0.08, 0.008, size.z - 0.08))
	for k in count:
		var along := (k + 0.5) / count - 0.5
		var tall := 1.15 + 0.22 * (k % 3)
		_plant(kit, at + Vector3(along * (size.x - 0.4) if size.x > size.z else 0.0, size.y - 0.27 * tall, along * (size.z - 0.4) if size.z >= size.x else 0.0), tall, seed_value + k, false)
	add_child(kit.instance("Planter%d" % seed_value))
	_solid(at + Vector3(0, 0.75, 0), Vector3(size.x, 1.5, size.z))


## Угол своих порталов за рейками и домашняя стойка под лестницей.
func _own() -> void:
	_slats(Vector3(4.6, 0, -6.3), 3.3, 2.7, "SlatsBack")
	var kit := Kit.new()
	kit.paint(CREAM, 0.7)
	for x in OWN:
		for s: float in [-1.0, 1.0]:
			kit.box(Vector3(x + s * 0.55, 0.0015, OWN_Z + 0.72), Vector3(0.05, 0.003, 1.05))
		kit.box(Vector3(x, 0.0015, OWN_Z + 1.22), Vector3(1.05, 0.003, 0.05))
	_quiet(kit, "Marks")
	# Портальная стенка: стойки между проёмами и общая балка, на которой держатся таблички.
	var wall := Kit.new()
	var deep := DEEP + OWN_Z
	var mid := OWN_Z - deep * 0.5
	var edge: float = OWN[0] - Portal.HALF - 0.36
	for k in OWN.size() + 1:
		var next: float = OWN[k] - Portal.HALF if k < OWN.size() else OWN[-1] + Portal.HALF + 0.36
		var block := Vector3((edge + next) * 0.5, 1.43, mid)
		wall.paint(Color(0.13, 0.22, 0.24), 0.6).box(block, Vector3(next - edge, 2.86, deep - 0.01))
		_solid(block, Vector3(next - edge, 2.86, deep))
		edge = next + Portal.HALF * 2.0
	for x in OWN:
		wall.box(Vector3(x, (Portal.TOP + 2.86) * 0.5, mid), Vector3(Portal.HALF * 2.0, 2.86 - Portal.TOP, deep - 0.01))
	wall.paint(OAK, 0.5).box(Vector3(OWN[1], 2.97, mid + 0.03), Vector3(OWN[-1] - OWN[0] + Portal.HALF * 2.0 + 0.82, 0.22, deep + 0.05), 0.012)
	add_child(wall.instance("OwnWall"))
	for k in OWN.size():
		var portal := Portal.new()
		portal.name = "Own%d" % (k + 1)
		portal.position = Vector3(OWN[k], 0, OWN_Z)
		add_child(portal)
		portal.setup(_solid(portal.position + Vector3(0, Portal.TOP * 0.5, -0.10), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.10)), true)
		_veil(portal.position + Vector3(0, Portal.TOP * 0.5, -0.17), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.30))
		portals.append(portal)
	_sign(Vector3(OWN[1], 2.97, mid + deep * 0.5 + 0.060), 0.0, "СВОИ ПОРТАЛЫ", 72, Color(0.16, 0.11, 0.07), 0.0021)
	var rack := Rack.new()
	rack.position = Vector3(RIGHT_X + 0.05, 0, 1.42)
	rack.rotation.y = PI * 0.5
	add_child(rack)
	rack.setup("local", "ПК", "web", TEAL, 4)
	rack.set_state(Rack.RUNNING)
	_solid(rack.position + Vector3(0, Rack.HEIGHT * 0.5, 0), Vector3(Rack.DEPTH, Rack.HEIGHT, Rack.WIDTH))


## Перегородка из вертикальных реек вдоль z: силуэты видны, комната целиком — нет.
func _slats(at: Vector3, length: float, high: float, title: String) -> void:
	var kit := Kit.new()
	var count := int(length / 0.17)
	kit.paint(OAK, 0.6)
	for k in count + 1:
		kit.box(at + Vector3(0, high * 0.5, (float(k) / count - 0.5) * length), Vector3(0.12, high - 0.08, 0.055), 0.006)
	kit.paint(STEEL, 0.5, true)
	for y: float in [0.03, high - 0.03]:
		kit.box(at + Vector3(0, y, 0), Vector3(0.14, 0.06, length + 0.10), 0.006)
	_quiet(kit, title).set_meta("zones", 3)
	_solid(at + Vector3(0, high * 0.5, 0), Vector3(0.14, high, length + 0.1))


## Кухню от зала отделяют стены с широким проёмом и окном раздачи, гостиную — рейки.
func _partitions() -> void:
	var before := get_child_count()
	var wall := Surfaces.wall({"upper": Color(0.50, 0.43, 0.34), "lower": Color(0.50, 0.43, 0.34), "split": -9.0, "panel": Vector2(1.1, 3.0), "base_rough": 0.8})
	var x := -WING - 0.07
	_slab(Vector3((-HALF - WING) * 0.5, UNDER * 0.5, EDGE + 0.07), Vector3(HALF - WING, UNDER, 0.14), wall)
	for part: Array in [[EDGE + 0.14, 2.9, 0.0, UNDER], [2.9, 4.3, 2.35, UNDER], [4.3, 5.0, 0.0, UNDER], [5.0, 7.2, 0.0, 1.04], [5.0, 7.2, 2.15, UNDER], [7.2, DEEP, 0.0, UNDER]]:
		_slab(Vector3(x, (part[2] + part[3]) * 0.5, (part[0] + part[1]) * 0.5), Vector3(0.14, part[3] - part[2], part[1] - part[0]), wall)
	for k in range(before, get_child_count()):
		get_child(k).set_meta("zones", 3)
	var kit := Kit.new()
	kit.paint(OAK, 0.5).box(Vector3(x, 1.06, 6.1), Vector3(0.42, 0.04, 2.3), 0.008)
	_quiet(kit, "Sill").set_meta("zones", 3)
	_slats(Vector3(WING + 0.08, 0, 6.05), 3.6, UNDER, "SlatsLounge")
	_label("КУХНЯ", Vector3(-WING + 0.004, 2.62, 3.6), PI * 0.5)


func _kitchen() -> void:
	_slab(Vector3((-HALF - WING - 0.2) * 0.5, -0.1, (EDGE + DEEP + 0.2) * 0.5), Vector3(HALF - WING + 0.2, 0.2, DEEP - EDGE + 0.2),
			Surfaces.wall({"upper": Color(0.46, 0.42, 0.37), "panel": Vector2(0.6, 0.6), "base_rough": 0.4}))
	var kit := Kit.new()
	var front := Color(0.12, 0.25, 0.26)
	# Ряд у стены: шкафы, столешница, мойка, плита, навесные полки, холодильник.
	var wide := 0.62
	for k in 6:
		var c := Vector3(-HALF + 0.31, 0.47, 3.05 + k * wide)
		kit.paint(front, 0.6).box(c, Vector3(0.58, 0.78, wide - 0.012), 0.008)
		kit.paint(CREAM, 0.4, true).box(c + Vector3(0.30, 0.28, 0), Vector3(0.02, 0.018, 0.30), 0.004)
	var middle := 3.05 + wide * 2.5
	kit.paint(STEEL, 0.7).box(Vector3(-HALF + 0.29, 0.04, middle), Vector3(0.50, 0.08, wide * 6.0 - 0.02))
	kit.paint(OAK, 0.45).box(Vector3(-HALF + 0.33, 0.885, middle), Vector3(0.64, 0.05, wide * 6.0 + 0.02), 0.008)
	kit.paint(Color(0.45, 0.47, 0.49), 0.25, true).box(Vector3(-HALF + 0.35, 0.913, 3.70), Vector3(0.42, 0.008, 0.52), 0.002)
	kit.tube(Kit.smooth([Vector3(-HALF + 0.12, 0.91, 3.70), Vector3(-HALF + 0.12, 1.18, 3.70), Vector3(-HALF + 0.22, 1.25, 3.70), Vector3(-HALF + 0.32, 1.16, 3.70)], 5), 0.013, 8)
	kit.paint(Color(0.02, 0.022, 0.025), 0.12).box(Vector3(-HALF + 0.35, 0.914, 5.55), Vector3(0.50, 0.010, 0.58), 0.002)
	kit.paint(OAK * 0.9, 0.6)
	for y: float in [1.62, 2.02]:
		kit.box(Vector3(-HALF + 0.15, y, middle), Vector3(0.28, 0.035, 3.4), 0.005)
	for k in 9:
		var p := Vector3(-HALF + 0.16, 1.6375, 3.2 + k * 0.33)
		kit.paint([ORANGE, CREAM, TEAL][k % 3], 0.4).cylinder(p, p + Vector3(0, 0.10 + 0.05 * (k % 2), 0), 0.05, 18)
	kit.paint(Color(0.62, 0.63, 0.62), 0.35, true).box(Vector3(-HALF + 0.37, 1.0, 7.25), Vector3(0.70, 1.98, 0.76), 0.03)
	kit.paint(STEEL, 0.4, true).box(Vector3(-HALF + 0.735, 1.05, 6.94), Vector3(0.025, 0.60, 0.025), 0.006)
	kit.paint(WARM, 0.8, false, Kit.GLOW).box(Vector3(-HALF + 0.20, 1.598, middle), Vector3(0.03, 0.010, 3.3))
	_solid(Vector3(-HALF + 0.33, 0.46, middle), Vector3(0.66, 0.92, wide * 6.0))
	_solid(Vector3(-HALF + 0.37, 1.0, 7.25), Vector3(0.70, 2.0, 0.76))
	# Остров.
	var isle := Vector3(-9.75, 0, 4.6)
	kit.paint(front, 0.6).box(isle + Vector3(0, 0.45, 0), Vector3(0.72, 0.84, 1.9), 0.01)
	kit.paint(OAK, 0.45).box(isle + Vector3(0, 0.895, 0), Vector3(0.90, 0.05, 2.1), 0.01)
	_solid(isle + Vector3(0, 0.46, 0), Vector3(0.90, 0.92, 2.1))
	Furniture.cup(kit, isle + Vector3(0.16, 0.92, 0.45), ORANGE)
	Furniture.cup(kit, isle + Vector3(-0.10, 0.92, 0.75), CREAM)
	# Общий стол.
	var table := Vector3(-7.35, 0, 6.15)
	Furniture.round_table(kit, table, 0.55, 0.745, OAK, STEEL)
	_round(table, 0.55, 0.745)
	Furniture.cup(kit, table + Vector3(0.2, 0.745, 0.1), TEAL * 1.6)
	_plant(kit, table + Vector3(-0.05, 0.745, -0.05), 0.36, 91)
	_chairs(table, 0.55, 4, PI * 0.25, [TEAL * 1.4, ORANGE * 0.8, CREAM], OAK * 0.8)
	# Меню на доске, миска с апельсинами, чайник, картина.
	kit.at = Transform3D(Basis.IDENTITY, Vector3(-8.1, 1.55, EDGE + 0.14))
	kit.paint(OAK * 0.7, 0.6).box(Vector3(0, 0, 0.012), Vector3(1.30, 0.95, 0.024), 0.006)
	kit.paint(Color(0.055, 0.075, 0.07), 0.9).box(Vector3(0, 0, 0.0255), Vector3(1.20, 0.85, 0.004))
	_sign_at(kit, Vector3(0, 0.26, 0.030), "МЕНЮ", 80, Color(1.0, 0.72, 0.40), 0.0017)
	_sign_at(kit, Vector3(0, -0.10, 0.030), "кофе\nчай с чабрецом\nсырники", 58, Color(0.88, 0.86, 0.80), 0.0016)
	kit.at = Transform3D(Basis(Vector3.UP, PI), Vector3(-7.4, 1.60, DEEP))
	Decor.picture(kit, Vector2(0.85, 0.62), [CREAM, ORANGE, TEAL * 1.2, Color(0.12, 0.20, 0.20)])
	kit.at = Transform3D.IDENTITY
	# Часы и полка с банками по сторонам от доски.
	var clock := Vector3(-6.55, 1.85, EDGE + 0.14)
	kit.paint(OAK * 0.7, 0.5).cylinder(clock, clock + Vector3(0, 0, 0.035), 0.20, 40)
	kit.paint(CREAM, 0.6).cylinder(clock, clock + Vector3(0, 0, 0.038), 0.175, 40)
	kit.paint(STEEL, 0.5).box(clock + Vector3(0, 0.055, 0.042), Vector3(0.014, 0.12, 0.005))
	kit.paint(ORANGE, 0.5).box(clock + Vector3(0.045, 0, 0.044), Vector3(0.10, 0.012, 0.005))
	for y: float in [1.30, 1.75]:
		kit.paint(OAK, 0.55).box(Vector3(-10.0, y, EDGE + 0.26), Vector3(1.60, 0.035, 0.24), 0.005)
		for k in 7:
			var jar := Vector3(-10.68 + k * 0.22, y + 0.0175, EDGE + 0.26)
			if k == (2 if y > 1.5 else 5):
				_plant(kit, jar, 0.34, 95 + k)
				continue
			kit.paint([ORANGE, CREAM, TEAL * 1.4, Color(0.44, 0.22, 0.13)][(k + int(y * 4.0)) % 4], 0.45).cylinder(jar, jar + Vector3(0, 0.13 + 0.05 * (k % 3), 0), 0.055, 18)
			kit.paint(OAK * 0.7, 0.6).cylinder(jar + Vector3(0, 0.13 + 0.05 * (k % 3), 0), jar + Vector3(0, 0.15 + 0.05 * (k % 3), 0), 0.047, 16)
	var bowl := isle + Vector3(0.05, 0.92, -0.35)
	kit.paint(TEAL * 1.3, 0.4).turned(bowl, PackedVector2Array([Vector2(0.07, 0), Vector2(0.13, 0.03), Vector2(0.17, 0.08), Vector2(0.155, 0.08), Vector2(0.10, 0.045)]), 28)
	for k in 5:
		var spin := TAU * k / 4.0
		kit.paint(Color(0.95, 0.50, 0.10), 0.6).soft(bowl + (Vector3(cos(spin) * 0.075, 0.09, sin(spin) * 0.075) if k < 4 else Vector3(0, 0.145, 0)), Vector3.ONE * 0.085, 0.042, 4)
	var pot := Vector3(-HALF + 0.35, 0.919, 5.42)
	kit.paint(ORANGE, 0.3).turned(pot, PackedVector2Array([Vector2(0.095, 0), Vector2(0.10, 0.04), Vector2(0.08, 0.12), Vector2(0.03, 0.15)]), 26)
	kit.paint(STEEL, 0.5).tube(Kit.smooth([pot + Vector3(0, 0.12, -0.08), pot + Vector3(0, 0.23, -0.05), pot + Vector3(0, 0.23, 0.05), pot + Vector3(0, 0.12, 0.08)], 5), 0.009, 8)
	kit.paint(ORANGE, 0.3).cylinder(pot + Vector3(0.07, 0.06, 0), pot + Vector3(0.16, 0.13, 0), 0.014, 10)
	add_child(kit.instance("Kitchen"))
	_lamp_over(table, 1.75)
	_lamp_over(isle + Vector3(0, 0, -0.5), 1.85)
	_lamp_over(isle + Vector3(0, 0, 0.5), 1.85)
	for z: float in [3.6, 6.2]:
		_glow(Vector3(-9.0, 2.3, z), WARM, 2.0, 6.0)


func _lounge() -> void:
	_slab(Vector3((HALF + WING + 0.2) * 0.5, -0.1, (EDGE + DEEP + 0.2) * 0.5), Vector3(HALF - WING + 0.2, 0.2, DEEP - EDGE + 0.2), Surfaces.planks())
	var kit := Kit.new()
	var c := Vector3(9.0, 0, 5.3)
	Furniture.rug(kit, c, Vector2(1.9, 1.8), [Color(0.16, 0.22, 0.24), Color(0.62, 0.54, 0.44), Color(0.30, 0.38, 0.39)])
	var marks: Array[Rect2] = [_couch(kit, c + Vector3(-1.45, 0, 0), -PI * 0.5, 3, Color(0.20, 0.33, 0.37), OAK * 0.75, [ORANGE * 0.85, CREAM]),
		_couch(kit, c + Vector3(0.15, 0, 1.75), 0.0, 2, Color(0.55, 0.32, 0.17), OAK * 0.75, [CREAM]),
		_pouf(kit, c + Vector3(0.35, 0, -1.30), PI, 0.24, ORANGE * 0.8, OAK * 0.8)]
	kit.paint(OAK, 0.5).box(c + Vector3(0.15, 0.36, 0), Vector3(0.60, 0.04, 1.05), 0.01)
	kit.paint(STEEL, 0.45, true).box(c + Vector3(0.15, 0.17, 0), Vector3(0.40, 0.34, 0.70), 0.01)
	_solid(c + Vector3(0.15, 0.20, 0), Vector3(0.60, 0.40, 1.05))
	Furniture.cup(kit, c + Vector3(0.05, 0.38, 0.25), CREAM)
	# Большой экран, на нём может быть терминал любого сервера.
	_screen("home-tv", Vector3(HALF - 0.055, 1.45, 5.3), -PI * 0.5, Vector2(2.52, 1.40), 1920, 110, 0.03)
	kit.paint(OAK * 0.7, 0.6).box(Vector3(HALF - 0.24, 0.26, 5.3), Vector3(0.44, 0.40, 2.9), 0.012)
	_solid(Vector3(HALF - 0.24, 0.26, 5.3), Vector3(0.44, 0.52, 2.9))
	_plant(kit, Vector3(HALF - 0.45, 0, 7.45), 1.4, 71)
	_round(Vector3(HALF - 0.45, 0, 7.45), 0.24, 1.2)
	# Колонки, приставка, торшер, картины над диваном.
	for s: float in [-1.0, 1.0]:
		var box := Vector3(HALF - 0.26, 0.46, 5.3 + s * 1.20)
		kit.paint(Color(0.10, 0.10, 0.105), 0.6).box(box + Vector3(0, 0.18, 0), Vector3(0.24, 0.36, 0.21), 0.012)
		for y: float in [0.11, 0.26]:
			kit.paint(OAK, 0.5).cylinder(box + Vector3(-0.115, y, 0), box + Vector3(-0.124, y, 0), 0.075 if y < 0.2 else 0.045, 24)
			kit.paint(Color(0.05, 0.05, 0.055), 0.8).cylinder(box + Vector3(-0.12, y, 0), box + Vector3(-0.127, y, 0), 0.060 if y < 0.2 else 0.034, 24)
	kit.paint(CREAM, 0.4).box(Vector3(HALF - 0.26, 0.49, 5.1), Vector3(0.24, 0.06, 0.30), 0.012)
	kit.at = Transform3D(Basis.IDENTITY, Vector3(6.15, 0, 7.45))
	Decor.floor_lamp(kit, ORANGE)
	kit.at = Transform3D.IDENTITY
	_round(Vector3(6.15, 0, 7.45), 0.16, 1.5)
	for k in 3:
		kit.at = Transform3D(Basis(Vector3.UP, PI), Vector3(8.05 + k * 1.05, 1.72, DEEP))
		Decor.picture(kit, Vector2(0.72, 0.92), [[TEAL, CREAM, ORANGE, Color(0.12, 0.18, 0.20)], [Color(0.62, 0.30, 0.15), CREAM, Color(0.36, 0.17, 0.11), Color(0.17, 0.10, 0.09)], [CREAM, TEAL * 1.6, Color(0.24, 0.40, 0.30), Color(0.12, 0.22, 0.20)]][k])
	kit.at = Transform3D.IDENTITY
	add_child(kit.instance("Lounge"))
	add_child(Surfaces.ground(marks, 0.28, 0.42))
	_lamp_over(c + Vector3(0.15, 0, 0), 1.95)
	_garland([Vector3(WING + 0.35, 2.86, 7.75), Vector3(8.7, 2.86, 7.80), Vector3(HALF - 0.3, 2.86, 7.75)], 0.22)
	for z: float in [3.4, 6.4]:
		_glow(Vector3(8.6, 2.2, z), Color(1.0, 0.80, 0.60), 1.9, 6.0)


## Второй уровень: слева тихий угол с книгами, справа место для игр. Мост между ними пуст.
func _upper() -> void:
	var kit := Kit.new()
	var up := Vector3(0, DECK, 0)
	kit.at = Transform3D(Basis.IDENTITY, up)
	Furniture.rug(kit, Vector3(-8.6, 0, 5.0), Vector2(1.9, 1.5), [Color(0.30, 0.16, 0.10), CREAM, Color(0.42, 0.25, 0.16)])
	Furniture.rug(kit, Vector3(8.6, 0, 5.0), Vector2(1.7, 1.7), [Color(0.13, 0.20, 0.23), CREAM, Color(0.20, 0.30, 0.32)])
	kit.at = Transform3D.IDENTITY
	_couch(kit, up + Vector3(-8.6, 0, 6.2), 0.0, 3, Color(0.52, 0.30, 0.17), OAK * 0.75, [CREAM, TEAL * 1.5])
	_couch(kit, up + Vector3(-10.4, 0, 4.7), -PI * 0.5, 1, Color(0.24, 0.33, 0.27), OAK * 0.75)
	for item: Array in [[Vector3(7.75, 0, 4.60), -1.9, ORANGE * 0.8], [Vector3(9.40, 0, 4.75), 1.6, TEAL * 1.5], [Vector3(8.45, 0, 5.85), 0.0, CREAM]]:
		_pouf(kit, up + item[0], item[1], 0.26, item[2], OAK * 0.8)
	# Книжный стеллаж у торца.
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var shelf := up + Vector3(-8.6, 0, DEEP - 0.19)
	kit.paint(STEEL, 0.5, true)
	for s: float in [-1.0, 0.0, 1.0]:
		kit.box(shelf + Vector3(s * 1.5, 1.0, 0), Vector3(0.035, 2.0, 0.32), 0.004)
	for y: float in [0.10, 0.55, 1.0, 1.45, 1.96]:
		kit.paint(OAK, 0.55).box(shelf + Vector3(0, y, 0), Vector3(3.0, 0.03, 0.31), 0.004)
	for y: float in [0.115, 0.565, 1.015, 1.465]:
		var x := -1.44
		while x < 1.40:
			var thick := rng.randf_range(0.026, 0.052)
			var tall := rng.randf_range(0.20, 0.32)
			if absf(x + thick * 0.5) > 0.06 and rng.randf() > 0.12:
				kit.paint([TEAL, CREAM, Color(0.44, 0.13, 0.11), Color(0.20, 0.22, 0.27), Color(0.72, 0.42, 0.13)][rng.randi() % 5], 0.8).box(shelf + Vector3(x + thick * 0.5, y + tall * 0.5, -0.02), Vector3(thick - 0.003, tall, 0.20), 0.003)
			x += thick
	_solid(shelf + Vector3(0, 1.0, 0), Vector3(3.1, 2.0, 0.34))
	for item: Array in [[Vector3(-11.4, 0, 7.4), 1.5, 81], [Vector3(11.4, 0, 7.4), 1.5, 82], [Vector3(6.0, 0, 7.5), 1.1, 83]]:
		_plant(kit, up + item[0], item[1], item[2])
		_round(up + item[0], 0.26, 1.2)
	# Слева столик и торшер, справа автоматы, настольная игра и телескоп у окна.
	var side := up + Vector3(-10.45, 0, 5.75)
	Furniture.round_table(kit, side, 0.24, 0.50, OAK, STEEL)
	Furniture.cup(kit, side + Vector3(0.04, 0.50, 0.02), TEAL * 1.6)
	_round(side, 0.24, 0.5)
	kit.at = Transform3D(Basis.IDENTITY, up + Vector3(-6.45, 0, 6.6))
	Decor.floor_lamp(kit, CREAM)
	_round(up + Vector3(-6.45, 0, 6.6), 0.16, 1.5)
	for k in 2:
		var spot := up + Vector3(9.3 + k * 0.95, 0, DEEP - 0.40)
		kit.at = Transform3D(Basis(Vector3.UP, PI), spot)
		Decor.arcade(kit, [TEAL * 1.4, ORANGE * 0.85][k])
		_solid(spot + Vector3(0, 0.95, 0), Vector3(0.70, 1.9, 0.76))
	kit.at = Transform3D(Basis(Vector3.UP, PI * 0.5), up + Vector3(11.2, 0, 4.6))
	Decor.telescope(kit)
	_round(up + Vector3(11.2, 0, 4.6), 0.40, 1.2)
	kit.at = Transform3D.IDENTITY
	var board := up + Vector3(8.55, 0, 4.95)
	Furniture.round_table(kit, board, 0.42, 0.42, OAK, STEEL)
	_round(board, 0.42, 0.42)
	for k in 64:
		kit.paint(CREAM if (k + k / 8) % 2 else Color(0.30, 0.18, 0.11), 0.6).box(board + Vector3((k % 8 - 3.5) * 0.052, 0.424, (k / 8 - 3.5) * 0.052), Vector3(0.052, 0.008, 0.052))
	for item: Array in [[-3, -2, 0], [1, -3, 0], [-1, 0, 0], [2, 1, 1], [-2, 2, 1], [0, 3, 1], [3, 2, 1]]:
		kit.paint([Color(0.12, 0.10, 0.09), CREAM * 1.15][item[2]], 0.4).turned(board + Vector3((item[0] + 0.5) * 0.052, 0.428, (item[1] - 0.5) * 0.052), PackedVector2Array([Vector2(0.018, 0), Vector2(0.016, 0.012), Vector2(0.008, 0.025), Vector2(0.013, 0.045), Vector2(0.004, 0.058)]), 12)
	add_child(kit.instance("Upper"))


## Подвесной светильник-колпак с тёплым пятном под ним.
func _lamp_over(at: Vector3, high: float) -> void:
	var kit := Kit.new()
	var p := at + Vector3(0, high, 0)
	kit.paint(ORANGE * 0.8, 0.5).turned(p, PackedVector2Array([Vector2(0.21, 0), Vector2(0.19, 0.07), Vector2(0.10, 0.15), Vector2(0.03, 0.18)]), 28)
	kit.paint(WARM, 0.9, false, Kit.GLOW).cylinder(p + Vector3(0, -0.004, 0), p + Vector3(0, 0.004, 0), 0.195, 28)
	kit.paint(STEEL, 0.5).cylinder(p + Vector3(0, 0.17, 0), Vector3(p.x, UNDER, p.z), 0.004, 6)
	_quiet(kit, "Shade")
	_glow(p - Vector3(0, 0.12, 0), WARM, 0.9, 2.8)


func _glow(at: Vector3, color: Color, energy: float, reach: float) -> OmniLight3D:
	var light := OmniLight3D.new()
	light.position = at
	light.light_color = color
	light.light_energy = energy
	light.light_specular = 0.12
	light.omni_range = reach
	light.omni_attenuation = 1.1
	add_child(light)
	return light


func _lights() -> void:
	var kit := Kit.new()
	for x: float in [-3.2, 3.2]:
		for z: float in [-5.0, -0.4, 4.2]:
			var p := Vector3(x, 5.5, z)
			kit.paint(STEEL, 0.45, true).turned(p, PackedVector2Array([Vector2(0.42, 0), Vector2(0.38, 0.12), Vector2(0.16, 0.30), Vector2(0.10, 0.46)]), 32)
			kit.paint(WARM, 0.95, false, Kit.GLOW).cylinder(p - Vector3(0, 0.005, 0), p + Vector3(0, 0.005, 0), 0.39, 32)
			kit.paint(STEEL, 0.5).cylinder(p + Vector3(0, 0.45, 0), Vector3(x, roof(x) - 0.05, z), 0.010, 6)
			var light := Lamp.new()
			light.cone = 66.0
			light.cone_shadow = 62.0
			light.setup(p - Vector3(0, 0.05, 0), WARM, 5.0, z < 4.0, 1 << zone | PEOPLE)
			light.spot_range = 9.5
			light.distance_fade_begin = sight
			add_child(light)
	_quiet(kit, "Bells")
	# Отражённый свет: под сводом, у стен и на втором уровне. Без него углы ангара проваливались в темноту.
	for x: float in [-7.0, 0.0, 7.0]:
		for z: float in [-4.2, 2.6]:
			_glow(Vector3(x, 5.0, z), WARM, 1.5, 9.0)
	for item: Array in [[Vector3(-9.0, 2.4, -5.4), WARM, 1.7, 6.0], [Vector3(8.0, 2.4, -5.4), Color(0.80, 0.90, 0.95), 1.5, 6.0], [Vector3(-10.2, 2.0, -0.2), WARM, 1.2, 3.6],
			[Vector3(-8.6, DECK + 1.9, 4.6), Color(1.0, 0.80, 0.60), 1.7, 6.0], [Vector3(8.6, DECK + 1.9, 4.6), Color(1.0, 0.80, 0.60), 1.7, 6.0],
			[Vector3(0, 2.4, 6.6), WARM, 1.4, 5.5], [Vector3(-3.3, 1.3, -5.4), Color(1.0, 0.76, 0.46), 1.2, 3.2], [Vector3(3.3, 1.3, -5.4), Color(1.0, 0.76, 0.46), 1.2, 3.2], [Vector3(9.9, 2.0, -0.6), WARM, 1.2, 4.0]]:
		_glow(item[0], item[1], item[2], item[3])
	# Эти два ведёт портал: перед кольцом и в кроне.
	_halo = _glow(Vector3(0, 1.7, -DEEP + 2.4), Color(0.36, 0.80, 0.86), 1.5, 4.2)
	_crown = _glow(Vector3(0, 5.6, -5.4), Color(0.40, 0.88, 0.92), 0.0, 6.0)
	# Гирлянды: от моста к аркам и вдоль перил.
	for s: float in [-1.0, 1.0]:
		_garland([Vector3(s * 5.3, 5.9, 5.6), Vector3(s * 5.0, 6.0, 2.7), Vector3(s * 5.0, 6.0, -0.4), Vector3(s * 5.0, 6.0, -3.7), Vector3(s * 5.0, 6.0, -6.4)], 0.55)
	_garland([Vector3(-WING, 5.7, 5.6), Vector3(0, 5.8, 5.6), Vector3(WING, 5.7, 5.6)], 0.5)


## Провод с лампочками провисает между точками. Сами лампочки не источники света.
func _garland(points: Array, sag: float) -> void:
	var kit := Kit.new()
	for k in points.size() - 1:
		var a: Vector3 = points[k]
		var b: Vector3 = points[k + 1]
		var wire := PackedVector3Array()
		var count := maxi(roundi(a.distance_to(b) / 0.42), 2)
		for j in count + 1:
			var u := float(j) / count
			wire.append(a.lerp(b, u) - Vector3(0, sag * 4.0 * u * (1.0 - u), 0))
		kit.paint(Color(0.05, 0.05, 0.055), 0.8).tube(wire, 0.006, 5, false)
		for j in count:
			var p := wire[j]
			kit.paint(Color(0.05, 0.05, 0.055), 0.8).cylinder(p, p - Vector3(0, 0.05, 0), 0.014, 8)
			kit.paint(Color(1.0, 0.74, 0.42), 0.9, false, Kit.GLOW).turned(p - Vector3(0, 0.125, 0), PackedVector2Array([Vector2(0.004, 0), Vector2(0.026, 0.014), Vector2(0.034, 0.038), Vector2(0.024, 0.064), Vector2(0.014, 0.078)]), 12)
	_quiet(kit, "Garland")
