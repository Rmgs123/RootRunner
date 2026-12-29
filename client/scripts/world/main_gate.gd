extends Node3D
## Главный портал Home: кольцо из двенадцати блоков на помосте. Начало координат — пол помоста под серединой, лицо по +Z.
## Пока путь не проверен, проём закрыт диафрагмой. Сам портал ничего не проверяет и не подключает:
## сколько делений горит и насколько раскрыты лепестки, ему говорит комната.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const RouteLine := preload("res://scripts/world/route_line.gd")
const IRIS := preload("res://shaders/iris.gdshader")
const HALL := preload("res://shaders/gate.gdshader")

## Середина и радиусы: проём, желоб с делениями, кольцо блоков. Низ кольца утоплен в помост.
const MIDDLE := 1.35
const HOLE := 1.55
const GROOVE := Vector2(1.67, 1.75)
const RIM := 2.05
const BLOCKS := 12
const BLADES := 9
## Проём стоит за лепестками.
const FILM := -0.23

const STEEL := Color(0.36, 0.375, 0.40)
const TEAL := Color(0.10, 0.44, 0.50)
const ORANGE := Color(0.86, 0.42, 0.10)

var _marks: MeshInstance3D
var _iris: MeshInstance3D
var _lock: MeshInstance3D
var _film: MeshInstance3D


func _init() -> void:
	name = "Gate"
	var kit := Kit.new()
	kit.at = Transform3D(Basis.IDENTITY, Vector3(0, MIDDLE, 0))
	kit.paint(STEEL * 0.45, 0.45, true)
	_sector(kit, HOLE, HOLE + 0.09, -0.32, 0.24, 0.0, TAU, 72)
	kit.paint(STEEL * 1.25, 0.28, true)
	_sector(kit, HOLE + 0.09, GROOVE.x, -0.32, 0.27, 0.0, TAU, 72)
	kit.paint(STEEL * 0.25, 0.6)
	_sector(kit, GROOVE.x, RIM - 0.05, -0.30, 0.17, 0.0, TAU, 72)
	# Деления спят, пока путь не проверен, и загораются снизу вверх с обеих сторон.
	var marks := Kit.new()
	marks.at = kit.at
	for k in 48:
		var a := TAU * (k + 0.5) / 48.0
		marks.paint(TEAL * 1.3, 0.5, false, Kit.PLAIN, _height(a))
		_sector(marks, GROOVE.x + 0.025, GROOVE.y - 0.025, 0.165, 0.176, a - 0.045, a + 0.045, 2)
	for k in BLOCKS:
		var a := TAU * k / BLOCKS + PI * 0.5
		var key := k % 3 == 0
		kit.paint(STEEL * (1.0 if k % 2 == 0 else 0.86), 0.36, true)
		_sector(kit, GROOVE.y, RIM, -0.26, 0.26, a - 0.232, a + 0.232, 7)
		kit.paint(STEEL * 0.6, 0.4, true)
		_sector(kit, GROOVE.y + 0.05, RIM - 0.05, 0.25, 0.285, a - 0.165, a + 0.165, 5)
		# Замки на четырёх блоках, на остальных болты.
		var out := Vector3(cos(a), sin(a), 0)
		var keep := kit.at
		kit.at = keep * Transform3D(Basis(Vector3.BACK, a - PI * 0.5), out * (GROOVE.y + 0.15))
		if key:
			kit.paint(ORANGE, 0.5).box(Vector3(0, 0.02, 0.30), Vector3(0.30, 0.36, 0.10), 0.03)
			kit.paint(STEEL * 0.4, 0.4, true).box(Vector3(0, 0.04, 0.355), Vector3(0.17, 0.20, 0.03), 0.01)
			marks.at = kit.at
			marks.paint(TEAL * 1.6, 0.5, false, Kit.PLAIN, _height(a)).box(Vector3(0, 0.04, 0.372), Vector3(0.09, 0.12, 0.01), 0.003)
		else:
			kit.paint(STEEL * 1.4, 0.3, true)
			for s: float in [-1.0, 1.0]:
				kit.cylinder(Vector3(s * 0.20, 0, 0.28), Vector3(s * 0.20, 0, 0.30), 0.026, 12)
		kit.at = keep
	kit.at = Transform3D.IDENTITY
	# Опоры по бокам и толстые кабели в помост.
	for s: float in [-1.0, 1.0]:
		kit.at = Transform3D(Basis(Vector3.BACK, s * 0.35), Vector3(s * 1.95, 0.34, 0))
		kit.paint(STEEL * 0.7, 0.4, true).box(Vector3.ZERO, Vector3(0.34, 0.95, 0.62), 0.05)
		kit.paint(ORANGE, 0.5).box(Vector3(0, 0.10, 0.315), Vector3(0.20, 0.10, 0.02), 0.006)
		kit.at = Transform3D.IDENTITY
	add_child(kit.instance("Ring"))
	_marks = _light(marks, "Marks", RouteLine.trail(0.0, 1.0, 0.45))
	var blades := Kit.new()
	_blades(blades)
	var skin := ShaderMaterial.new()
	skin.shader = IRIS
	_iris = _light(blades, "Iris", skin)
	_iris.position.y = MIDDLE
	_iris.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var hub := Kit.new()
	hub.paint(STEEL, 0.3, true).cylinder(Vector3(0, 0, -0.05), Vector3(0, 0, 0.11), 0.20, 40)
	hub.paint(STEEL * 0.4, 0.4, true).cylinder(Vector3(0, 0, 0.10), Vector3(0, 0, 0.125), 0.15, 36)
	hub.paint(TEAL * 1.8, 0.55, false, Kit.GLOW)
	for k in 3:
		hub.at = Transform3D(Basis(Vector3.BACK, TAU * k / 3.0), Vector3.ZERO)
		hub.box(Vector3(0, 0.07, 0.128), Vector3(0.030, 0.10, 0.012), 0.004)
	_lock = hub.instance("Lock")
	_lock.position.y = MIDDLE
	add_child(_lock)
	var film := Kit.new()
	film.paint(Color.BLACK)
	for k in 72:
		var p := Vector3(cos(TAU * k / 72.0), sin(TAU * k / 72.0), 0) * (HOLE + 0.03)
		var q := Vector3(cos(TAU * (k + 1) / 72.0), sin(TAU * (k + 1) / 72.0), 0) * (HOLE + 0.03)
		var c := Vector3(0, MIDDLE, FILM)
		film._tri(film._push(c, Vector3.BACK, Vector2.ZERO), film._push(c + p, Vector3.BACK, Vector2.ZERO), film._push(c + q, Vector3.BACK, Vector2.ZERO))
	var hall := ShaderMaterial.new()
	hall.shader = HALL
	_film = _light(film, "Film", hall)
	set_charge(0.0)
	set_spread(0.0)


## Доля горящих делений. Они же говорят лепесткам, сколько света в щелях.
func set_charge(value: float) -> void:
	_marks.set_instance_shader_parameter("reach", value * 1.1 - 0.05)
	_iris.set_instance_shader_parameter("charge", value)


## Раскрытие диафрагмы от 0 до 1. Сначала проворачивается и уходит замок, за ним лепестки.
func set_spread(value: float) -> void:
	var out := smoothstep(0.0, 0.22, value)
	_lock.visible = out < 0.99
	_lock.rotation.z = -out * PI
	_lock.scale = Vector3.ONE * maxf(1.0 - out, 0.01)
	var wide := smoothstep(0.12, 1.0, value)
	_iris.visible = wide < 0.995
	_iris.set_instance_shader_parameter("spread", wide)
	_film.visible = value > 0.0
	_film.set_instance_shader_parameter("spread", wide)


## Каскад: за кольцом стоит по кольцу на каждый промежуточный узел.
func set_hops(count: int) -> void:
	_film.set_instance_shader_parameter("hops", count)
	_marks.set_instance_shader_parameter("relay", 1.0 if count else 0.0)


func _light(kit: Kit, title: String, material: Material) -> MeshInstance3D:
	var node := kit.instance(title)
	node.material_override = material
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


## Высота деления: 0 внизу кольца, 1 наверху.
static func _height(a: float) -> float:
	return clampf(absf(angle_difference(a, -PI * 0.5)) / PI, 0.01, 0.99)


## Часть кольца: лицо, внутренняя и наружная стенки, торцы у неполного кольца.
static func _sector(kit: Kit, r0: float, r1: float, back: float, front: float, a0: float, a1: float, steps: int) -> void:
	for k in steps:
		var a := lerpf(a0, a1, float(k) / steps)
		var b := lerpf(a0, a1, float(k + 1) / steps)
		var p := Vector3(cos(a), sin(a), 0)
		var q := Vector3(cos(b), sin(b), 0)
		var n := (p + q).normalized()
		var f := Vector3(0, 0, front)
		var z := Vector3(0, 0, back)
		kit.quad(p * r0 + f, q * r0 + f, q * r1 + f, p * r1 + f, Vector3.BACK)
		kit.quad(p * r1 + f, q * r1 + f, q * r1 + z, p * r1 + z, n)
		kit.quad(p * r0 + f, q * r0 + f, q * r0 + z, p * r0 + z, -n)
	if a1 - a0 > TAU - 0.01:
		return
	for s: float in [-1.0, 1.0]:
		var a := a0 if s < 0.0 else a1
		var p := Vector3(cos(a), sin(a), 0)
		kit.quad(p * r0 + Vector3(0, 0, front), p * r1 + Vector3(0, 0, front), p * r1 + Vector3(0, 0, back), p * r0 + Vector3(0, 0, back), Vector3(-sin(a), cos(a), 0) * s)


## Лепестки закрученной диафрагмы. Каждый поднят над соседом, в щели тлеет свет.
static func _blades(kit: Kit) -> void:
	var step := TAU / BLADES
	var rows := 14
	var place := func(k: int, u: float, t: float, lift: float) -> Vector3:
		var r := lerpf(HOLE + 0.01, 0.15, t)
		var a := (k + u) * step + 1.35 * pow(t, 1.25)
		return Vector3(cos(a) * r, sin(a) * r, -0.10 + 0.07 * (1.0 - u) + 0.09 * t + lift)
	for k in BLADES:
		for j in rows:
			var t0 := float(j) / rows
			var t1 := float(j + 1) / rows
			for c in 4:
				var u0 := c / 4.0
				var u1 := (c + 1) / 4.0
				kit.paint(Color(0.17, 0.215, 0.24) * lerpf(1.25, 0.62, (u0 + u1) * 0.5) * (1.0 if k % 2 == 0 else 0.88), 0.34, true)
				var a: Vector3 = place.call(k, u0, t0, 0.0)
				var b: Vector3 = place.call(k, u1, t0, 0.0)
				var d: Vector3 = place.call(k, u0, t1, 0.0)
				var e: Vector3 = place.call(k, u1, t1, 0.0)
				var n := (b - a).cross(d - a).normalized()
				kit.quad(a, b, e, d, n if n.z > 0.0 else -n)
			# Стенка поднятого края и полоса света под ней, на соседнем лепестке.
			var p: Vector3 = place.call(k, 0.0, t0, 0.0)
			var q: Vector3 = place.call(k, 0.0, t1, 0.0)
			var low := Vector3(0, 0, 0.07)
			var wall := (q - p).cross(Vector3.BACK).normalized()
			var across := Vector3(-p.y, p.x, 0)
			kit.paint(Color(0.10, 0.12, 0.13), 0.5, true).quad(p, q, q - low, p - low, wall if wall.dot(across) < 0.0 else -wall)
			kit.paint(TEAL * 1.5, 0.42, false, Kit.GLOW)
			var wide := 0.016 / maxf(lerpf(HOLE, 0.15, t0) * step, 0.12)
			var g := [place.call(k - 1, 1.0 - wide, t0, 0.006), place.call(k - 1, 1.0, t0, 0.006), place.call(k - 1, 1.0, t1, 0.006), place.call(k - 1, 1.0 - wide, t1, 0.006)]
			kit.quad(g[0], g[1], g[2], g[3], Vector3.BACK)
