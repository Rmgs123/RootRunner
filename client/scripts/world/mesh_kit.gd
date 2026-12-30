extends RefCounted
## Сборка мешей из простых форм в одну поверхность.
## Цвет, рисунок и шероховатость пишутся в вершины, поэтому хватает одного материала.

const PLAIN := 0.0
const PERFORATED := 1.0
const SLOTS := 2.0
const LOUVER := 3.0
const GLOW := 4.0
const FAN := 5.0
const LED := 6.0
const PORTS := 7.0
const HOLES := 8.0

const SURFACE := preload("res://shaders/surface.gdshader")
static var _shared: ShaderMaterial

## Положение следующих форм.
var at := Transform3D.IDENTITY

var _v := PackedVector3Array()
var _n := PackedVector3Array()
var _c := PackedColorArray()
var _uv := PackedVector2Array()
var _uv2 := PackedVector2Array()
var _i := PackedInt32Array()
var _color := Color(0.5, 0.5, 0.5, 0.0)
var _style := Vector2(PLAIN, 0.6)


static func surface_material() -> ShaderMaterial:
	if _shared == null:
		_shared = ShaderMaterial.new()
		_shared.shader = SURFACE
	return _shared


## Задаёт вид следующих форм. accent — доля акцентного цвета экземпляра.
func paint(color: Color, rough := 0.6, metal := false, pattern := PLAIN, accent := 0.0) -> RefCounted:
	_color = Color(color.r, color.g, color.b, accent)
	_style = Vector2(pattern, rough + (2.0 if metal else 0.0))
	return self


func _push(p: Vector3, n: Vector3, uv: Vector2) -> int:
	_v.append(at * p)
	_n.append((at.basis * n).normalized())
	_c.append(_color)
	_uv.append(uv)
	_uv2.append(_style)
	return _v.size() - 1


## Лицевая сторона в Godot обходится по часовой стрелке.
func _tri(a: int, b: int, c: int) -> void:
	var from := _v[a]
	_i.append(a)
	if (_v[b] - from).cross(_v[c] - from).dot(_n[a] + _n[b] + _n[c]) > 0.0:
		_i.append(c)
		_i.append(b)
	else:
		_i.append(b)
		_i.append(c)


func quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3, uvs := []) -> void:
	# Из четырёхугольников состоит почти всё в комнатах, поэтому здесь нет временных массивов.
	var first := _v.size()
	var turned_n := (at.basis * n).normalized()
	_v.append(at * a)
	_v.append(at * b)
	_v.append(at * c)
	_v.append(at * d)
	for k in 4:
		_n.append(turned_n)
		_c.append(_color)
		_uv2.append(_style)
	if not uvs.is_empty():
		for k in 4:
			_uv.append(uvs[k])
	elif absf(n.x) > 0.7:
		_uv.append(Vector2(a.z, a.y))
		_uv.append(Vector2(b.z, b.y))
		_uv.append(Vector2(c.z, c.y))
		_uv.append(Vector2(d.z, d.y))
	elif absf(n.y) > 0.7:
		_uv.append(Vector2(a.x, a.z))
		_uv.append(Vector2(b.x, b.z))
		_uv.append(Vector2(c.x, c.z))
		_uv.append(Vector2(d.x, d.z))
	else:
		_uv.append(Vector2(a.x, a.y))
		_uv.append(Vector2(b.x, b.y))
		_uv.append(Vector2(c.x, c.y))
		_uv.append(Vector2(d.x, d.y))
	_tri(first, first + 1, first + 2)
	_tri(first, first + 2, first + 3)


## Коробка с фаской. Фаска ловит блик и убирает «бумажный» край вблизи.
func box(center: Vector3, size: Vector3, bevel := 0.0) -> void:
	var h := size * 0.5
	var b := minf(bevel, minf(h.x, minf(h.y, h.z)) * 0.9)
	for axis in 3:
		for s: float in [-1.0, 1.0]:
			var n := Vector3.ZERO
			n[axis] = s
			var u := (axis + 1) % 3
			var w := (axis + 2) % 3
			var pts := []
			for k: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
				var p := Vector3.ZERO
				p[axis] = s * h[axis]
				p[u] = k.x * (h[u] - b)
				p[w] = k.y * (h[w] - b)
				pts.append(center + p)
			quad(pts[0], pts[1], pts[2], pts[3], n)
	if b <= 0.0:
		return
	for axis in 3:
		var u := (axis + 1) % 3
		var w := (axis + 2) % 3
		for su: float in [-1.0, 1.0]:
			for sw: float in [-1.0, 1.0]:
				var n := Vector3.ZERO
				n[u] = su
				n[w] = sw
				var pts := []
				for k: Vector2 in [Vector2(-1, 0), Vector2(1, 0), Vector2(1, 1), Vector2(-1, 1)]:
					var p := Vector3.ZERO
					p[axis] = k.x * (h[axis] - b)
					p[u] = su * (h[u] - (b if k.y > 0.5 else 0.0))
					p[w] = sw * (h[w] - (0.0 if k.y > 0.5 else b))
					pts.append(center + p)
				quad(pts[0], pts[1], pts[2], pts[3], n.normalized())
	for sx: float in [-1.0, 1.0]:
		for sy: float in [-1.0, 1.0]:
			for sz: float in [-1.0, 1.0]:
				var s := Vector3(sx, sy, sz)
				var n := s.normalized()
				var ids := []
				for axis in 3:
					var p := s * (h - Vector3.ONE * b)
					p[axis] = s[axis] * h[axis]
					ids.append(_push(center + p, n, Vector2.ZERO))
				_tri(ids[0], ids[1], ids[2])


## Мягкая форма: коробка с круглыми краями и гладкими нормалями — подушка, подлокотник, спинка.
func soft(center: Vector3, size: Vector3, radius: float, steps := 3) -> void:
	var h := size * 0.5
	var r := minf(radius, minf(h.x, minf(h.y, h.z)) * 0.98)
	var core := h - Vector3.ONE * r
	# Доли полуразмера вдоль грани: дуга, прямой участок, дуга.
	var line: Array[Vector2] = []
	for k in steps + 1:
		line.append(Vector2(-1.0, -tan(PI * 0.25 * (1.0 - float(k) / steps))))
	for k in steps + 1:
		line.append(Vector2(1.0, tan(PI * 0.25 * float(k) / steps)))
	for axis in 3:
		var u := (axis + 1) % 3
		var w := (axis + 2) % 3
		for s: float in [-1.0, 1.0]:
			var rows := []
			for a in line:
				var row := PackedInt32Array()
				for b in line:
					var n := Vector3.ZERO
					n[axis] = s
					n[u] = a.y
					n[w] = b.y
					n = n.normalized()
					var p := n * r
					p[axis] += s * core[axis]
					p[u] += a.x * core[u]
					p[w] += b.x * core[w]
					row.append(_push(center + p, n, Vector2(p[u], p[w])))
				rows.append(row)
			for j in line.size() - 1:
				for k in line.size() - 1:
					_tri(rows[j][k], rows[j + 1][k], rows[j + 1][k + 1])
					_tri(rows[j][k], rows[j + 1][k + 1], rows[j][k + 1])


## Тело вращения с гладкими боками. profile — радиус и высота снизу вверх, верх закрыт.
func turned(base: Vector3, profile: PackedVector2Array, sides := 40) -> void:
	var rows := []
	for j in profile.size():
		var along := profile[mini(j + 1, profile.size() - 1)] - profile[maxi(j - 1, 0)]
		var slope := Vector2(along.y, -along.x).normalized()
		var row := PackedInt32Array()
		for k in sides + 1:
			var out := Vector3(cos(TAU * k / sides), 0, sin(TAU * k / sides))
			row.append(_push(base + out * profile[j].x + Vector3(0, profile[j].y, 0), out * slope.x + Vector3(0, slope.y, 0), Vector2(float(k) / sides, profile[j].y)))
		rows.append(row)
	for j in profile.size() - 1:
		for k in sides:
			_tri(rows[j][k], rows[j + 1][k], rows[j + 1][k + 1])
			_tri(rows[j][k], rows[j + 1][k + 1], rows[j][k + 1])
	var top := _push(base + Vector3(0, profile[-1].y, 0), Vector3.UP, Vector2.ZERO)
	for k in sides:
		_tri(top, rows[-1][k], rows[-1][k + 1])


## Деталь лицевой панели: перед и бока. Задней стороны нет, её никогда не видно.
func front(center: Vector3, size: Vector3) -> void:
	var h := size * 0.5
	face(center + Vector3(0, 0, -h.z), Vector2(size.x, size.y))
	for s: float in [-1.0, 1.0]:
		quad(center + Vector3(s * h.x, -h.y, -h.z), center + Vector3(s * h.x, -h.y, h.z), center + Vector3(s * h.x, h.y, h.z), center + Vector3(s * h.x, h.y, -h.z), Vector3(s, 0, 0))
		quad(center + Vector3(-h.x, s * h.y, -h.z), center + Vector3(h.x, s * h.y, -h.z), center + Vector3(h.x, s * h.y, h.z), center + Vector3(-h.x, s * h.y, h.z), Vector3(0, s, 0))


## Плоский прямоугольник лицом к −Z. cells задаёт UV в штуках рисунка, иначе UV в метрах.
func face(center: Vector3, size: Vector2, cells := Vector2.ZERO) -> void:
	var x := size.x * 0.5
	var y := size.y * 0.5
	quad(center + Vector3(-x, -y, 0), center + Vector3(x, -y, 0), center + Vector3(x, y, 0), center + Vector3(-x, y, 0), Vector3.FORWARD,
			[] if cells == Vector2.ZERO else [Vector2.ZERO, Vector2(cells.x, 0), cells, Vector2(0, cells.y)])


## Индикатор. rate 0 светит ровно, иначе мигает с этой частотой.
func led(center: Vector3, color: Color, rate: float, phase: float, size := Vector2(0.0044, 0.0026)) -> void:
	paint(color, 1.0, false, LED)
	var uv := Vector2(phase, rate)
	var x := size.x * 0.5
	var y := size.y * 0.5
	quad(center + Vector3(-x, -y, 0), center + Vector3(x, -y, 0), center + Vector3(x, y, 0), center + Vector3(-x, y, 0), Vector3.FORWARD, [uv, uv, uv, uv])


func tube(points: PackedVector3Array, radius: float, sides := 8, capped := true) -> void:
	var count := points.size()
	if count < 2:
		return
	var normal := Vector3.UP
	var first := (points[1] - points[0]).normalized()
	if absf(first.dot(normal)) > 0.9:
		normal = Vector3.RIGHT
	var rows := []
	var length := 0.0
	for k in count:
		var dir := (points[mini(k + 1, count - 1)] - points[maxi(k - 1, 0)]).normalized()
		normal = (normal - dir * normal.dot(dir)).normalized()
		var side := dir.cross(normal)
		if k > 0:
			length += points[k].distance_to(points[k - 1])
		var row := []
		for s in sides + 1:
			var a := TAU * s / sides
			var out := normal * cos(a) + side * sin(a)
			row.append(_push(points[k] + out * radius, out, Vector2(a * radius, length)))
		rows.append(row)
	for k in count - 1:
		for s in sides:
			_tri(rows[k][s], rows[k][s + 1], rows[k + 1][s])
			_tri(rows[k][s + 1], rows[k + 1][s + 1], rows[k + 1][s])
	if capped:
		for end in [0, count - 1]:
			var dir: Vector3 = (points[0] - points[1]).normalized() if end == 0 else (points[end] - points[end - 1]).normalized()
			var hub := _push(points[end], dir, Vector2.ZERO)
			var ring := []
			for s in sides + 1:
				ring.append(_push(at.affine_inverse() * _v[rows[end][s]], dir, Vector2.ZERO))
			for s in sides:
				_tri(hub, ring[s], ring[s + 1])


func cylinder(a: Vector3, b: Vector3, radius: float, sides := 12, capped := true) -> void:
	tube(PackedVector3Array([a, b]), radius, sides, capped)


## Квадрат с вентилятором, нормаль вдоль −Z.
func fan(center: Vector3, half: float) -> void:
	var keep := _style
	_style.x = FAN
	quad(center + Vector3(-half, -half, 0), center + Vector3(half, -half, 0),
			center + Vector3(half, half, 0), center + Vector3(-half, half, 0), Vector3.FORWARD,
			[Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	_style = keep


## Плавная кривая через контрольные точки.
static func smooth(points: Array, steps := 6) -> PackedVector3Array:
	var out := PackedVector3Array()
	for k in points.size() - 1:
		var p0: Vector3 = points[maxi(k - 1, 0)]
		var p1: Vector3 = points[k]
		var p2: Vector3 = points[k + 1]
		var p3: Vector3 = points[mini(k + 2, points.size() - 1)]
		for s in steps:
			out.append(p1.cubic_interpolate(p2, p0, p3, float(s) / steps))
	out.append(points[-1])
	return out


## Ломаная со скруглёнными углами: прямые участки остаются прямыми, соседние линии не пересекаются.
static func bend(points: Array, radius: float, steps := 4) -> PackedVector3Array:
	var out := PackedVector3Array([points[0]])
	for k in range(1, points.size() - 1):
		var p: Vector3 = points[k]
		var a := p.move_toward(points[k - 1], minf(radius, p.distance_to(points[k - 1]) * 0.45))
		var b := p.move_toward(points[k + 1], minf(radius, p.distance_to(points[k + 1]) * 0.45))
		for s in steps + 1:
			var t := float(s) / steps
			out.append(a.lerp(p, t).lerp(p.lerp(b, t), t))
	out.append(points[-1])
	return out


func is_empty() -> bool:
	return _v.is_empty()


func commit() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _v
	arrays[Mesh.ARRAY_NORMAL] = _n
	arrays[Mesh.ARRAY_COLOR] = _c
	arrays[Mesh.ARRAY_TEX_UV] = _uv
	arrays[Mesh.ARRAY_TEX_UV2] = _uv2
	arrays[Mesh.ARRAY_INDEX] = _i
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, surface_material())
	remember(mesh, arrays)
	return mesh


## Сетка помнит свои точки, пока по ней не сделана преграда. Иначе их пришлось бы считывать обратно из видеокарты, а та на это время встаёт.
static func remember(mesh: Mesh, arrays: Array) -> void:
	mesh.set_meta("raw", [arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_INDEX]])


## Преграда по треугольникам сетки, одна на все её копии. null — в сетке нет треугольников.
static func skin(mesh: Mesh) -> Shape3D:
	if mesh.has_meta("skin"):
		return mesh.get_meta("skin")
	var raw: Array = mesh.get_meta("raw", [])
	if raw.is_empty() and mesh is PrimitiveMesh:
		var arrays := (mesh as PrimitiveMesh).get_mesh_arrays()
		raw = [arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_INDEX]]
	var out: ConcavePolygonShape3D
	if raw.is_empty():
		out = mesh.create_trimesh_shape()
	else:
		var faces: PackedVector3Array = raw[0]
		if raw[1] != null:
			var points := faces
			var order: PackedInt32Array = raw[1]
			faces = PackedVector3Array()
			faces.resize(order.size())
			for k in order.size():
				faces[k] = points[order[k]]
		if faces.is_empty():
			return null
		out = ConcavePolygonShape3D.new()
		out.set_faces(faces)
	if out == null:
		return null
	out.backface_collision = true
	mesh.set_meta("skin", out)
	mesh.remove_meta("raw")
	return out


func instance(name: String) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = name
	node.mesh = commit()
	return node
