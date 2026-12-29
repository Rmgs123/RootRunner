extends Node3D
## Живая часть экрана главного терминала: карта пути посередине, серверы слева, узлы справа.
## Начало координат — середина стекла, лицо +Z. Корпус и стекло строит комната.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Fit := preload("res://scripts/world/fit.gd")
const RouteLine := preload("res://scripts/world/route_line.gd")
const Route := preload("res://scripts/route.gd")
const Hub := preload("res://scripts/hub.gd")

const HOME := Color(1.0, 0.72, 0.40)
const INK := Color(0.86, 0.95, 0.97)
const SOFT := Color(0.52, 0.70, 0.74)
const LEFT := -0.70
const RIGHT := 0.66
const MID := -0.02
const TURN := 0.15
const ROWS := 6

var _base := MeshInstance3D.new()
var _trace := MeshInstance3D.new()
var _wings: Array[Transform3D] = []
var _labels := {}
var _used := {}


func setup(wings: Array[Transform3D]) -> void:
	name = "Screen"
	_wings = wings
	for node: MeshInstance3D in [_base, _trace]:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(node)
	_base.name = "Base"
	_trace.name = "Trace"
	_trace.material_override = RouteLine.trail(1.0, 0.0, 0.42)


## Рисует экран заново. Вызывается только при изменении выбора или хода проверки, свет по линии бежит отдельно.
func draw(route: Route, hub: Hub, from: float, to: float, total: float) -> void:
	_used = {}
	var nodes := route.nodes()
	var count := nodes.size() - 1
	var road := RouteLine.plan(count, from, to)
	var place := func(p: Vector2) -> Vector3: return Vector3(lerpf(LEFT, RIGHT, (from - p.y) / (from - to)), MID - p.x / RouteLine.SIDE * TURN, 0.005)
	var way: PackedFloat32Array = road.way
	way[-1] = total
	var trace := Kit.new()
	trace.paint(RouteLine.REST)
	RouteLine.strip(trace, road.points.map(place), way, 0.011, Vector3.BACK)
	_trace.mesh = trace.commit()

	var kit := Kit.new()
	var home := Vector3(LEFT, MID, 0.0055)
	kit.paint(HOME, 0.5, false, Kit.GLOW).cylinder(home, home + Vector3(0, 0, 0.004), 0.062, 32)
	kit.paint(Color(0.015, 0.045, 0.055), 0.3).cylinder(home, home + Vector3(0, 0, 0.0056), 0.050, 32)
	kit.paint(HOME, 0.6, false, Kit.GLOW).cylinder(home, home + Vector3(0, 0, 0.0072), 0.032, 28)
	_say("home", Vector2(LEFT, MID - 0.105), "HOME", 34, HOME, 0.3, 0)
	for k in nodes.size():
		var last := k == count
		var at: Vector3 = Vector3(RIGHT, MID, 0.005) if last else place.call(road.stops[k])
		at.z = 0.0055
		RouteLine.stop(kit, at, Vector3.BACK, 0.070 if last else 0.046, route.state(k), 0.004)
		var below := last or at.y < MID
		_say("node%d" % k, Vector2(at.x, at.y + (-0.115 if last else (-0.085 if below else 0.085))), _name(nodes[k]), 34 if last else 28,
				(RouteLine.TONES[route.state(k)] as Color).lerp(Color.WHITE, 0.4), 0.42 if last else 0.36, 0)
	_say("title", Vector2(-0.90, 0.40), "КУДА ИДЁМ?", 60, INK, 0.9)
	if not route.live():
		_say("demo", Vector2(0.90, 0.41), "СЕРВЕРЫ ВЫМЫШЛЕНЫ", 26, Color(1.0, 0.72, 0.36), 0.7, 1)
	_say("state", Vector2(-0.90, -0.42), route.summary(), 36, {Route.OPEN: Color(0.42, 0.95, 0.70), Route.FAILED: Color(1.0, 0.56, 0.34)}.get(route.phase, SOFT), 1.8)
	_list(kit, hub, nodes)
	_path(kit, route, nodes)
	_base.mesh = kit.commit()
	for key: String in _labels:
		_labels[key].visible = _used.has(key)


func shine(reach: float, next: float, mode: int, relay: bool) -> void:
	for item: Array in [["reach", reach], ["next", next], ["mode", mode], ["relay", 1.0 if relay else 0.0]]:
		_trace.set_instance_shader_parameter(item[0], item[1])


## Левое крыло: записи. Цель и промежуточные узлы отмечены знаком и подписью. Видна часть списка вокруг цели.
func _list(kit: Kit, hub: Hub, nodes: Array[Dictionary]) -> void:
	_say("left", Vector2(-0.23, 0.37), "СЕРВЕРЫ", 34, INK, 0.45, -1, 0)
	var ids := nodes.map(func(node: Dictionary) -> String: return node.record)
	var rows := hub.profiles
	var first := 0
	for k in rows.size():
		if rows[k].id == ids[-1]:
			first = clampi(k - ROWS + 1, 0, maxi(rows.size() - ROWS, 0))
	if rows.is_empty():
		_say("row0", Vector2(-0.23, 0.255), hub.problem if hub.problem else "пока пусто, нажмите E", 25, SOFT, 0.45, -1, 0)
	kit.at = _wings[0]
	for k in mini(rows.size(), ROWS):
		var record := rows[first + k]
		var y := 0.255 - k * 0.118
		var at := ids.find(record.id)
		_row(kit, y, 0.094, at >= 0)
		var note: String = "" if at < 0 else ("цель" if at == ids.size() - 1 else "узел %d" % (at + 1))
		kit.paint(HOME if note == "цель" else RouteLine.REST, 0.55 if at >= 0 else 0.16, false, Kit.GLOW).box(Vector3(-0.200, y, 0.006), Vector3(0.022, 0.050, 0.002))
		_say("row%d" % k, Vector2(-0.165, y + (0.014 if note else 0.0)), record.name if record.name else "Без названия", 27, INK if at >= 0 else SOFT, 0.37, -1, 0)
		if note:
			_say("note%d" % k, Vector2(-0.165, y - 0.026), note, 19, HOME if note == "цель" else SOFT, 0.37, -1, 0)
	kit.at = Transform3D.IDENTITY


## Правое крыло: узлы пути по порядку и ответ каждого.
func _path(kit: Kit, route: Route, nodes: Array[Dictionary]) -> void:
	_say("right", Vector2(-0.23, 0.37), "ПУТЬ", 34, INK, 0.45, -1, 1)
	kit.at = _wings[1]
	for k in nodes.size() + 1:
		var y := 0.255 - k * 0.124
		_row(kit, y, 0.108, k > 0 and route.state(k - 1) == "checking")
		if k == 0:
			kit.paint(HOME, 0.6, false, Kit.GLOW).cylinder(Vector3(-0.185, y, 0.0045), Vector3(-0.185, y, 0.007), 0.024, 20)
			_say("step0", Vector2(-0.14, y), "HOME", 27, HOME, 0.35, -1, 1)
			continue
		var state := route.state(k - 1)
		RouteLine.stop(kit, Vector3(-0.185, y, 0.0045), Vector3.BACK, 0.028, state)
		_say("step%d" % k, Vector2(-0.14, y + 0.018), _name(nodes[k - 1]), 27, INK, 0.35, -1, 1)
		_say("word%d" % k, Vector2(-0.14, y - 0.028), route.word(k - 1), 20, (RouteLine.TONES[state] as Color).lerp(Color.WHITE, 0.3), 0.35, -1, 1)
	kit.at = Transform3D.IDENTITY


func _row(kit: Kit, y: float, tall: float, bright: bool) -> void:
	kit.paint(Color(0.07, 0.24, 0.28) if bright else Color(0.03, 0.10, 0.12), 0.35, false, Kit.GLOW).box(Vector3(0, y, 0.0025), Vector3(0.47, tall, 0.002))


static func _name(node: Dictionary) -> String:
	return node.title if node.title else "ЦЕЛЬ"


## align: −1 от левого края, 0 посередине, 1 от правого. wing — номер крыла или −1 для середины.
func _say(key: String, at: Vector2, text: String, size: int, color: Color, width: float, align := -1, wing := -1) -> void:
	_used[key] = true
	var label: Label3D = _labels.get(key)
	if label == null:
		label = Label3D.new()
		label.pixel_size = 0.0013
		label.outline_size = 0
		label.shaded = false
		label.double_sided = false
		Fit.sharp(label)
		label.layers = _base.layers
		add_child(label)
		_labels[key] = label
	label.horizontal_alignment = [HORIZONTAL_ALIGNMENT_LEFT, HORIZONTAL_ALIGNMENT_CENTER, HORIZONTAL_ALIGNMENT_RIGHT][align + 1]
	label.transform = (_wings[wing] if wing >= 0 else Transform3D.IDENTITY) * Transform3D(Basis.IDENTITY, Vector3(at.x, at.y, 0.013))
	label.set_meta("size", size)
	label.modulate = color
	Fit.line(label, text, width)
