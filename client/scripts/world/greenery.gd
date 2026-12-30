extends RefCounted
## Дерево, лианы и листва. Листья собираются в один меш и слегка качаются, стволы и корни строятся в общий Kit.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const LEAF := preload("res://shaders/leaf.gdshader")

const BARK := Color(0.37, 0.27, 0.19)
const GREENS := [Color(0.20, 0.42, 0.17), Color(0.30, 0.52, 0.20), Color(0.42, 0.58, 0.22), Color(0.60, 0.62, 0.22)]

static var _material: ShaderMaterial

var _v := PackedVector3Array()
var _n := PackedVector3Array()
var _c := PackedColorArray()
var _uv := PackedVector2Array()
var _i := PackedInt32Array()


## Лист-ромб: at — черешок, dir — куда растёт, normal — нормаль для света.
func leaf(at: Vector3, dir: Vector3, normal: Vector3, long: float, color: Color, sway: float) -> void:
	var side := dir.cross(Vector3.UP if absf(dir.y) < 0.9 else Vector3.RIGHT).normalized() * long * 0.27
	var k := _v.size()
	for p: Vector3 in [at, at + dir * long * 0.42 + side, at + dir * long, at + dir * long * 0.42 - side]:
		_v.append(p)
		_n.append(normal)
		_c.append(color)
		_uv.append(Vector2(0, sway))
	_i.append_array([k, k + 1, k + 2, k, k + 2, k + 3])


## Облако листьев вокруг точки.
func cloud(at: Vector3, half: Vector3, count: int, long: float, rng: RandomNumberGenerator) -> void:
	for k in count:
		var out := Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized()
		var p := at + out * half * pow(rng.randf(), 0.45)
		var dir := (out + Vector3(rng.randf_range(-0.7, 0.7), rng.randf_range(-0.9, 0.2), rng.randf_range(-0.7, 0.7))).normalized()
		# Низ кроны темнее, верх светлее.
		var tone := clampf((out.y + 1.0) * 0.32 + rng.randf() * 0.45, 0.0, 0.999) * (GREENS.size() - 1)
		var color: Color = GREENS[int(tone)].lerp(GREENS[int(tone) + 1], fposmod(tone, 1.0))
		leaf(p, dir, (out + Vector3(0, 0.25, 0)).normalized(), long * rng.randf_range(0.7, 1.2), color, 1.0)


## Плеть, свисающая вниз.
func vine(kit: Kit, at: Vector3, length: float, rng: RandomNumberGenerator) -> void:
	var turn := rng.randf() * TAU
	var drift := Vector3(cos(turn), 0, sin(turn)) * 0.05
	var count := maxi(int(length / 0.075), 3)
	kit.paint(Color(0.20, 0.30, 0.13), 0.8).tube(Kit.smooth([at, at - Vector3(0, length * 0.5, 0) + drift, at - Vector3(0, length, 0)], 4), 0.004, 5, false)
	for k in count:
		var u := (k + 0.5) / count
		var p := at - Vector3(0, length * u, 0) + drift * sin(u * PI)
		var a := k * 2.4 + turn
		var out := Vector3(cos(a), -0.55, sin(a)).normalized()
		leaf(p, out, Vector3(out.x, 0.5, out.z).normalized(), lerpf(0.13, 0.07, u) * rng.randf_range(0.8, 1.2), GREENS[rng.randi() % 3], u * 0.8)


func instance(title: String) -> MeshInstance3D:
	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = LEAF
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _v
	arrays[Mesh.ARRAY_NORMAL] = _n
	arrays[Mesh.ARRAY_COLOR] = _c
	arrays[Mesh.ARRAY_TEX_UV] = _uv
	arrays[Mesh.ARRAY_INDEX] = _i
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	Kit.remember(mesh, arrays)
	mesh.surface_set_material(0, _material)
	var node := MeshInstance3D.new()
	node.name = title
	node.mesh = mesh
	return node


## Ветвь или корень: трубка, которая сужается от r0 к r1. rough — глубина складок коры.
static func limb(kit: Kit, points: PackedVector3Array, r0: float, r1: float, sides := 9, rough := 0.10) -> void:
	var normal := Vector3.RIGHT
	var rows := []
	var last := points.size() - 1
	for k in points.size():
		var dir := (points[mini(k + 1, last)] - points[maxi(k - 1, 0)]).normalized()
		normal = normal - dir * normal.dot(dir)
		normal = normal.normalized() if normal.length() > 0.01 else dir.cross(Vector3.UP).normalized()
		var side := dir.cross(normal)
		var row := PackedInt32Array()
		for s in sides + 1:
			var a := TAU * s / sides
			var out := normal * cos(a) + side * sin(a)
			var r := lerpf(r0, r1, float(k) / last) * (1.0 + rough * sin(a * 3.0 + k * 0.5) + rough * 0.6 * sin(a * 5.0 - k * 0.8))
			row.append(kit._push(points[k] + out * r, out, Vector2(a, k)))
		rows.append(row)
	for k in last:
		for s in sides:
			kit._tri(rows[k][s], rows[k][s + 1], rows[k + 1][s])
			kit._tri(rows[k][s + 1], rows[k + 1][s + 1], rows[k + 1][s])


## Дерево из двух сплетённых стволов: они обнимают портал и срастаются над ним. Стоит в мировых координатах комнаты, портал на оси x = 0.
## z — плоскость стволов, base — высота земли. Возвращает концы ветвей, на них вешают фонари.
static func arch(kit: Kit, leaves: RefCounted, veins: Kit, z: float, base: float) -> Array[Vector3]:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var tips: Array[Vector3] = []
	var ends := [Vector3(5.7, 5.9, 0.5), Vector3(4.5, 6.9, 1.9), Vector3(2.5, 7.5, 0.5), Vector3(1.2, 7.4, 2.4), Vector3(4.9, 5.0, 0.2)]
	for s: float in [-1.0, 1.0]:
		var way := Kit.smooth([Vector3(s * 3.05, base - 0.05, z), Vector3(s * 2.72, base + 1.1, z + 0.02), Vector3(s * 2.62, base + 2.3, z - 0.05), Vector3(s * 1.90, base + 3.50, z), Vector3(s * 0.85, base + 4.15, z + 0.05), Vector3(s * 0.12, base + 4.75, z + 0.05)], 7)
		for k in 5:
			var strand := PackedVector3Array()
			var outer := PackedVector3Array()
			for j in way.size():
				var u := float(j) / (way.size() - 1)
				var a := TAU * k / 5.0 + u * 4.2 * s
				var out := Vector3(cos(a), 0, sin(a)).slerp(Vector3(0, cos(a), sin(a)), u * 0.7).normalized()
				var spread := lerpf(0.30, 0.13, u) + 0.22 * pow(1.0 - u, 6.0)
				strand.append(way[j] + out * spread)
				outer.append(way[j] + out * (spread + lerpf(0.19, 0.10, u) * 1.04))
			# Прядь ствола продолжается ветвью: на своей стороне или через ось.
			var side := s if k != 2 else -s
			var end: Vector3 = ends[k] * Vector3(side, 1, 1) + Vector3(rng.randf_range(-0.3, 0.3), rng.randf_range(-0.2, 0.2), z + rng.randf_range(-0.1, 0.3))
			var from := strand[-1]
			var rise := from.lerp(end, 0.45) + Vector3(0, 0.55, 0)
			kit.paint(BARK.lerp(Color(0.47, 0.36, 0.26), rng.randf() * 0.7), 0.9)
			limb(kit, strand, 0.19, 0.10)
			limb(kit, Kit.smooth([strand[-2], from, rise, end], 6), 0.125, 0.030, 8)
			for j in 4:
				var root := rise.lerp(end, 0.12 + j * 0.27)
				var turn := rng.randf_range(-0.5, 0.5) + j * 2.2
				var tip := root + Vector3(cos(turn) * 0.75, rng.randf_range(0.05, 0.45), absf(sin(turn)) * 0.8 - 0.1)
				if j == 3:
					tip = end + (end - rise).normalized() * 0.25
				limb(kit, PackedVector3Array([root - Vector3(0, 0.06, 0), root.lerp(tip, 0.5) + Vector3(0, 0.08, 0), tip]), 0.032, 0.008, 5, 0.0)
				leaves.cloud(tip, Vector3(0.95, 0.48, 0.70), 190, 0.20, rng)
				tips.append(tip)
			if k in [0, 3]:
				veins.tube(outer, 0.012, 5)
			# Корень уходит от ствола по земле и через край кадки.
			var foot := strand[0]
			var spin := lerpf(-0.25, 1.15, k / 4.0) * PI
			var run := Vector3(cos(spin) * s, 0, sin(spin))
			var far := rng.randf_range(0.75, 1.15)
			limb(kit, Kit.smooth([strand[2], foot + Vector3(0, 0.02, 0), Vector3(foot.x, base + 0.03, foot.z) + run * far * 0.5, Vector3(foot.x, base - 0.05, foot.z) + run * far], 5), 0.17, 0.035, 7)
	return tips
