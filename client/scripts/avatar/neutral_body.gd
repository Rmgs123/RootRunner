extends RefCounted
## Собственный нейтральный персонаж: скелет по SkeletonProfileHumanoid и меш из колец.
## Лицо смотрит в +Z, как у импортированных моделей. Поза покоя — T.

const Kit := preload("res://scripts/world/mesh_kit.gd")

const JACKET := Color(0.17, 0.215, 0.275)
const TROUSERS := Color(0.105, 0.115, 0.135)
const SHELL := Color(0.80, 0.815, 0.83)
const GLOVE := Color(0.60, 0.62, 0.645)
const VISOR := Color(0.018, 0.024, 0.034)
const SOLE := Color(0.82, 0.83, 0.84)

const JOINTS := {
	"Root": Vector3(0, 0, 0),
	"Hips": Vector3(0, 0.925, 0.0),
	"Spine": Vector3(0, 1.02, -0.006),
	"Chest": Vector3(0, 1.14, -0.014),
	"UpperChest": Vector3(0, 1.26, -0.020),
	"Neck": Vector3(0, 1.425, -0.022),
	"Head": Vector3(0, 1.505, -0.008),
	"Jaw": Vector3(0, 1.545, 0.020),
	"LeftEye": Vector3(0.031, 1.600, 0.070),
	"LeftShoulder": Vector3(0.030, 1.385, -0.018),
	"LeftUpperArm": Vector3(0.168, 1.372, -0.022),
	"LeftLowerArm": Vector3(0.432, 1.372, -0.028),
	"LeftHand": Vector3(0.672, 1.372, -0.018),
	"LeftUpperLeg": Vector3(0.088, 0.875, 0.0),
	"LeftLowerLeg": Vector3(0.090, 0.478, 0.006),
	"LeftFoot": Vector3(0.092, 0.084, -0.022),
	"LeftToes": Vector3(0.096, 0.026, 0.100),
}
const FINGERS := {
	"Thumb": [Vector3(0.695, 1.360, 0.012), Vector3(0.722, 1.350, 0.036), Vector3(0.746, 1.344, 0.052), Vector3(0.768, 1.340, 0.064)],
	"Index": [Vector3(0.764, 1.373, 0.014), Vector3(0.804, 1.371, 0.017), Vector3(0.828, 1.369, 0.018), Vector3(0.850, 1.367, 0.019)],
	"Middle": [Vector3(0.767, 1.375, -0.008), Vector3(0.812, 1.373, -0.008), Vector3(0.838, 1.371, -0.008), Vector3(0.862, 1.369, -0.008)],
	"Ring": [Vector3(0.763, 1.373, -0.030), Vector3(0.804, 1.371, -0.032), Vector3(0.829, 1.369, -0.033), Vector3(0.851, 1.367, -0.034)],
	"Little": [Vector3(0.755, 1.369, -0.050), Vector3(0.786, 1.367, -0.054), Vector3(0.806, 1.365, -0.056), Vector3(0.824, 1.363, -0.058)],
}

## Цвет куртки → готовые сетки: собирать фигуру заново для каждого участника дорого.
static var _made := {}

var jacket := JACKET
var skeleton: Skeleton3D
var body: MeshInstance3D
var head: MeshInstance3D

var _tips := {}
var _v := PackedVector3Array()
var _c := PackedColorArray()
var _s := PackedVector2Array()
var _b := PackedInt32Array()
var _w := PackedFloat32Array()
var _i := PackedInt32Array()


func build(colour := JACKET) -> void:
	jacket = colour
	_build_skeleton()
	if _made.has(jacket):
		body = _node("Body", _made[jacket][0])
		head = _node("Head", _made[jacket][1])
		return
	_torso()
	for side: String in ["Left", "Right"]:
		_leg(side)
		_arm(side)
	body = _finish("Body")
	_head()
	head = _finish("Head")
	_made[jacket] = [body.mesh, head.mesh]


func _build_skeleton() -> void:
	skeleton = Skeleton3D.new()
	skeleton.name = "Skeleton"
	var points := {}
	for key: String in JOINTS:
		points[key] = JOINTS[key]
	for finger: String in FINGERS:
		var names := ["Metacarpal", "Proximal", "Distal"] if finger == "Thumb" else ["Proximal", "Intermediate", "Distal"]
		for k in 3:
			points["Left" + finger + names[k]] = FINGERS[finger][k]
		_tips["Left" + finger + "Distal"] = FINGERS[finger][3]
	for key: String in points.keys():
		if key.begins_with("Left"):
			points["Right" + key.substr(4)] = _mirror(points[key])
	for key: String in _tips.keys():
		_tips["Right" + key.substr(4)] = _mirror(_tips[key])
	# Ориентация костей берётся из профиля: к скелету подойдут клипы, перенесённые на SkeletonProfileHumanoid.
	var profile := SkeletonProfileHumanoid.new()
	var basis := {}
	for k in profile.bone_size:
		var bone := String(profile.get_bone_name(k))
		var parent := String(profile.get_bone_parent(k))
		basis[bone] = (basis[parent] if parent else Basis.IDENTITY) * profile.get_reference_pose(k).basis
		skeleton.add_bone(bone)
		if parent:
			skeleton.set_bone_parent(k, skeleton.find_bone(parent))
	for k in profile.bone_size:
		var bone := String(profile.get_bone_name(k))
		var parent := String(profile.get_bone_parent(k))
		var rest := Transform3D(basis[bone], points[bone])
		if parent:
			rest = Transform3D(basis[parent], points[parent]).affine_inverse() * rest
		skeleton.set_bone_rest(k, rest.orthonormalized())
	skeleton.reset_bone_poses()


static func _mirror(p: Vector3) -> Vector3:
	return Vector3(-p.x, p.y, p.z)


## Кольцо: центр, оси и радиусы, показатель суперэллипса, цвет, доля акцента, веса.
func _loft(rings: Array, sides: int, caps := Vector2(1, 1)) -> void:
	var rows := []
	for ring: Dictionary in rings:
		rows.append(_ring(ring, sides))
	# Обход един для всей трубки: на подвороте ворота и штанин наружная сторона смотрит внутрь.
	var vote := 0.0
	for k in rows.size() - 1:
		for s in sides:
			var a: Vector3 = _v[rows[k][s]]
			var cross := (_v[rows[k][(s + 1) % sides]] - a).cross(_v[rows[k + 1][s]] - a)
			vote += cross.dot(a - rings[k].c)
	for k in rows.size() - 1:
		for s in sides:
			var n := (s + 1) % sides
			var quad := [rows[k][s], rows[k][n], rows[k + 1][n], rows[k + 1][s]]
			if vote > 0.0:
				quad.reverse()
			_i.append_array([quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]])
	for end in 2:
		if caps[end] <= 0.0:
			continue
		var at := 0 if end == 0 else rows.size() - 1
		var ring: Dictionary = rings[at]
		var centre: Vector3 = ring.c
		var out: Vector3 = (rings[at].c - rings[1 if end == 0 else at - 1].c).normalized()
		var hub := _vertex(centre + out * caps[end] * 0.001, ring)
		for s in sides:
			_oriented(hub, rows[at][s], rows[at][(s + 1) % sides], out)


func _ring(ring: Dictionary, sides: int) -> Array:
	var ids := []
	var e: float = 2.0 / ring.get("e", 2.0)
	for s in sides:
		var a := TAU * s / sides
		var ca := cos(a)
		var sa := sin(a)
		var p: Vector3 = ring.c + ring.u * (signf(ca) * pow(absf(ca), e)) + ring.v * (signf(sa) * pow(absf(sa), e))
		ids.append(_vertex(p, ring))
	return ids


func _vertex(p: Vector3, ring: Dictionary) -> int:
	_v.append(p)
	var tint: Color = ring.get("tint", jacket)
	_c.append(Color(tint.r, tint.g, tint.b, ring.get("accent", 0.0)))
	_s.append(Vector2(0.0, ring.get("rough", 0.82)))
	var weights: Array = ring.w
	for k in 4:
		if k < weights.size():
			_b.append(skeleton.find_bone(weights[k][0]))
			_w.append(weights[k][1])
		else:
			_b.append(0)
			_w.append(0.0)
	return _v.size() - 1


func _oriented(a: int, b: int, c: int, out: Vector3) -> void:
	if (_v[b] - _v[a]).cross(_v[c] - _v[a]).dot(out) > 0.0:
		_i.append_array([a, c, b])
	else:
		_i.append_array([a, b, c])


func _face(a: int, b: int, c: int, d: int, ca: Vector3, cc: Vector3) -> void:
	var out := (_v[a] + _v[b] + _v[c] + _v[d]) * 0.25 - (ca + cc) * 0.5
	_oriented(a, b, c, out)
	_oriented(b, d, c, out)


func _finish(name: String) -> MeshInstance3D:
	var normals := PackedVector3Array()
	normals.resize(_v.size())
	for k in range(0, _i.size(), 3):
		var n := (_v[_i[k + 2]] - _v[_i[k]]).cross(_v[_i[k + 1]] - _v[_i[k]])
		for j in 3:
			normals[_i[k + j]] += n
	for k in normals.size():
		normals[k] = normals[k].normalized() if normals[k].length_squared() > 1e-16 else Vector3.UP
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _v
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = _c
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array(Array(_v).map(func(p: Vector3) -> Vector2: return Vector2(p.x, p.y)))
	arrays[Mesh.ARRAY_TEX_UV2] = _s
	arrays[Mesh.ARRAY_BONES] = _b
	arrays[Mesh.ARRAY_WEIGHTS] = _w
	arrays[Mesh.ARRAY_INDEX] = _i
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, Kit.surface_material())
	_v = PackedVector3Array()
	_c = PackedColorArray()
	_s = PackedVector2Array()
	_b = PackedInt32Array()
	_w = PackedFloat32Array()
	_i = PackedInt32Array()
	return _node(name, mesh)


func _node(name: String, mesh: Mesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = name
	node.mesh = mesh
	node.skin = skeleton.create_skin_from_rest_transforms()
	node.set_instance_shader_parameter("accent", Color(0.86, 0.36, 0.06))
	skeleton.add_child(node)
	node.skeleton = NodePath("..")
	return node


static func _flat(y: float, rx: float, rz: float, z: float, w: Array, extra := {}) -> Dictionary:
	var ring := {"c": Vector3(0, y, z), "u": Vector3(rx, 0, 0), "v": Vector3(0, 0, rz), "w": w, "e": 2.4}
	ring.merge(extra, true)
	return ring


## Форма корпуса для жестов, как в профилях готовых моделей: радиус через каждые 4 см от «вперёд» до «назад».
static func limbs() -> Dictionary:
	# Полуширина и полутолщина свитера, как в _torso.
	var girth := [[0.150, 0.100], [0.166, 0.122], [0.162, 0.117], [0.156, 0.111], [0.153, 0.108], [0.155, 0.108], [0.160, 0.110], [0.166, 0.114], [0.173, 0.115], [0.177, 0.115], [0.180, 0.110], [0.172, 0.098], [0.124, 0.081]]
	var rows := []
	for size: Array in girth:
		var row := []
		for k in 9:
			var turn := PI * k / 8.0
			row.append("%.3f" % pow(pow(absf(sin(turn)) / size[0], 2.4) + pow(absf(cos(turn)) / size[1], 2.4), -1.0 / 2.4))
		rows.append(" ".join(row))
	return {"torso": {"from": 0.86, "step": 0.045, "z": -0.008, "rows": rows}, "sleeve": 0.045, "chin": [0.0, 1.495, 0.065]}


func _torso() -> void:
	var trousers := {"tint": TROUSERS, "rough": 0.88}
	_loft([
		_flat(0.800, 0.070, 0.050, 0.0, [["Hips", 1.0]], trousers),
		_flat(0.835, 0.140, 0.078, 0.0, [["Hips", 1.0]], trousers),
		_flat(0.880, 0.152, 0.098, -0.002, [["Hips", 1.0]], trousers),
		_flat(0.930, 0.150, 0.106, -0.002, [["Hips", 1.0]], trousers),
	], 28)
	var hem := {"accent": 1.0}
	_loft([
		_flat(0.872, 0.158, 0.114, -0.002, [["Hips", 1.0]]),
		_flat(0.874, 0.166, 0.122, -0.002, [["Hips", 1.0]]),
		_flat(0.900, 0.168, 0.124, -0.002, [["Hips", 1.0]]),
		_flat(0.905, 0.164, 0.120, -0.002, [["Hips", 1.0]]),
		_flat(0.960, 0.158, 0.114, -0.002, [["Hips", 0.6], ["Spine", 0.4]]),
		_flat(1.030, 0.152, 0.108, -0.004, [["Hips", 0.15], ["Spine", 0.85]]),
		_flat(1.100, 0.155, 0.108, -0.006, [["Spine", 0.55], ["Chest", 0.45]]),
		_flat(1.180, 0.165, 0.113, -0.008, [["Chest", 0.8], ["UpperChest", 0.2]]),
		_flat(1.196, 0.168, 0.114, -0.008, [["Chest", 0.7], ["UpperChest", 0.3]], hem),
		_flat(1.222, 0.171, 0.115, -0.008, [["Chest", 0.5], ["UpperChest", 0.5]], hem),
		_flat(1.230, 0.172, 0.115, -0.008, [["Chest", 0.45], ["UpperChest", 0.55]]),
		_flat(1.290, 0.177, 0.115, -0.010, [["Chest", 0.1], ["UpperChest", 0.9]]),
		_flat(1.345, 0.181, 0.108, -0.014, [["UpperChest", 1.0]]),
		_flat(1.385, 0.166, 0.093, -0.018, [["UpperChest", 1.0]]),
		_flat(1.414, 0.122, 0.080, -0.020, [["UpperChest", 1.0]]),
		_flat(1.430, 0.080, 0.074, -0.018, [["UpperChest", 0.7], ["Neck", 0.3]]),
		# Воротник.
		_flat(1.440, 0.070, 0.070, -0.016, [["UpperChest", 0.5], ["Neck", 0.5]], {"tint": jacket * 0.8}),
		_flat(1.478, 0.066, 0.068, -0.012, [["UpperChest", 0.35], ["Neck", 0.65]], {"tint": jacket * 0.8}),
		_flat(1.482, 0.058, 0.060, -0.012, [["UpperChest", 0.35], ["Neck", 0.65]], {"tint": jacket * 0.7}),
		_flat(1.450, 0.052, 0.054, -0.014, [["UpperChest", 0.5], ["Neck", 0.5]], {"tint": jacket * 0.5}),
	], 32, Vector2(1, 0))


func _leg(side: String) -> void:
	var hip: Vector3 = skeleton.get_bone_global_rest(skeleton.find_bone(side + "UpperLeg")).origin
	var x := hip.x
	var up := side + "UpperLeg"
	var low := side + "LowerLeg"
	var foot := side + "Foot"
	var toes := side + "Toes"
	var ring := func(y: float, rx: float, rz: float, z: float, w: Array, extra := {}) -> Dictionary:
		var r := _flat(y, rx, rz, z, w, {"tint": TROUSERS, "rough": 0.88, "e": 2.1})
		r.c.x = x
		r.merge(extra, true)
		return r
	_loft([
		ring.call(0.925, 0.062, 0.088, -0.004, [["Hips", 0.8], [up, 0.2]]),
		ring.call(0.870, 0.076, 0.096, -0.004, [["Hips", 0.45], [up, 0.55]]),
		ring.call(0.810, 0.082, 0.094, -0.002, [["Hips", 0.12], [up, 0.88]]),
		ring.call(0.720, 0.079, 0.088, 0.000, [[up, 1.0]]),
		ring.call(0.620, 0.072, 0.079, 0.002, [[up, 1.0]]),
		ring.call(0.540, 0.066, 0.071, 0.004, [[up, 0.88], [low, 0.12]]),
		ring.call(0.500, 0.064, 0.068, 0.006, [[up, 0.64], [low, 0.36]]),
		ring.call(0.460, 0.062, 0.066, 0.004, [[up, 0.36], [low, 0.64]]),
		ring.call(0.420, 0.061, 0.066, 0.000, [[up, 0.10], [low, 0.90]]),
		ring.call(0.330, 0.059, 0.066, -0.008, [[low, 1.0]]),
		ring.call(0.220, 0.055, 0.060, -0.012, [[low, 1.0]]),
		ring.call(0.125, 0.054, 0.058, -0.014, [[low, 0.85], [foot, 0.15]]),
		ring.call(0.095, 0.055, 0.059, -0.014, [[low, 0.70], [foot, 0.30]]),
		ring.call(0.096, 0.046, 0.050, -0.014, [[low, 0.60], [foot, 0.40]], {"tint": TROUSERS * 0.6}),
	], 20, Vector2(1, 0))
	# Обувь вытянута вдоль Z, носок сгибается вместе с пальцами.
	var shoe := func(z: float, half: float, bottom: float, top: float, w: Array, extra := {}) -> Dictionary:
		var r := {"c": Vector3(x + signf(x) * 0.004, (bottom + top) * 0.5, z), "u": Vector3(half, 0, 0), "v": Vector3(0, (top - bottom) * 0.5, 0), "w": w, "e": 2.8, "tint": Color(0.20, 0.215, 0.24), "rough": 0.7}
		r.merge(extra, true)
		return r
	_loft([
		shoe.call(-0.078, 0.022, 0.020, 0.070, [[foot, 1.0]]),
		shoe.call(-0.070, 0.036, 0.014, 0.092, [[foot, 1.0]]),
		shoe.call(-0.040, 0.042, 0.012, 0.112, [[foot, 1.0]]),
		shoe.call(0.000, 0.043, 0.012, 0.116, [[foot, 1.0]]),
		shoe.call(0.032, 0.044, 0.012, 0.096, [[foot, 1.0]]),
		shoe.call(0.066, 0.047, 0.012, 0.078, [[foot, 0.9], [toes, 0.1]]),
		shoe.call(0.100, 0.049, 0.012, 0.066, [[foot, 0.5], [toes, 0.5]]),
		shoe.call(0.135, 0.047, 0.012, 0.057, [[foot, 0.05], [toes, 0.95]]),
		shoe.call(0.162, 0.038, 0.014, 0.048, [[toes, 1.0]]),
		shoe.call(0.176, 0.020, 0.018, 0.038, [[toes, 1.0]]),
	], 20)
	var sole := {"tint": SOLE, "rough": 0.6, "e": 5.0}
	_loft([
		shoe.call(-0.082, 0.026, 0.002, 0.024, [[foot, 1.0]], sole),
		shoe.call(-0.072, 0.040, 0.000, 0.025, [[foot, 1.0]], sole),
		shoe.call(0.000, 0.046, 0.000, 0.024, [[foot, 1.0]], sole),
		shoe.call(0.066, 0.050, 0.000, 0.022, [[foot, 0.9], [toes, 0.1]], sole),
		shoe.call(0.100, 0.052, 0.000, 0.021, [[foot, 0.5], [toes, 0.5]], sole),
		shoe.call(0.135, 0.050, 0.000, 0.021, [[foot, 0.05], [toes, 0.95]], sole),
		shoe.call(0.166, 0.040, 0.002, 0.022, [[toes, 1.0]], sole),
		shoe.call(0.181, 0.020, 0.006, 0.022, [[toes, 1.0]], sole),
	], 20)


func _arm(side: String) -> void:
	var sgn := 1.0 if side == "Left" else -1.0
	var up := side + "UpperArm"
	var low := side + "LowerArm"
	var hand := side + "Hand"
	var clav := side + "Shoulder"
	var ring := func(x: float, ry: float, rz: float, y: float, z: float, w: Array, extra := {}) -> Dictionary:
		var r := {"c": Vector3(sgn * x, y, z), "u": Vector3(0, ry, 0), "v": Vector3(0, 0, rz), "w": w, "e": 2.1}
		r.merge(extra, true)
		return r
	var y := 1.372
	_loft([
		ring.call(0.095, 0.040, 0.054, 1.350, -0.018, [["UpperChest", 0.4], [clav, 0.6]]),
		ring.call(0.138, 0.052, 0.062, 1.347, -0.020, [[clav, 0.65], [up, 0.35]]),
		ring.call(0.175, 0.058, 0.063, 1.353, -0.021, [[clav, 0.25], [up, 0.75]]),
		ring.call(0.215, 0.057, 0.060, 1.362, -0.022, [[up, 1.0]]),
		ring.call(0.290, 0.052, 0.054, y, -0.024, [[up, 1.0]]),
		ring.call(0.375, 0.047, 0.049, y, -0.027, [[up, 0.92], [low, 0.08]]),
		ring.call(0.415, 0.046, 0.048, y, -0.028, [[up, 0.66], [low, 0.34]]),
		ring.call(0.450, 0.045, 0.047, y, -0.028, [[up, 0.34], [low, 0.66]]),
		ring.call(0.490, 0.044, 0.046, y, -0.027, [[up, 0.06], [low, 0.94]]),
		ring.call(0.560, 0.041, 0.042, y, -0.024, [[low, 1.0]]),
		ring.call(0.618, 0.037, 0.038, y, -0.021, [[low, 1.0]]),
		ring.call(0.622, 0.039, 0.040, y, -0.021, [[low, 1.0]], {"accent": 1.0}),
		ring.call(0.654, 0.038, 0.039, y, -0.019, [[low, 0.9], [hand, 0.1]], {"accent": 1.0}),
		ring.call(0.656, 0.030, 0.031, y, -0.019, [[low, 0.8], [hand, 0.2]], {"tint": jacket * 0.5}),
	], 20, Vector2(1, 0))
	var glove := {"tint": GLOVE, "rough": 0.7, "e": 2.6}
	_loft([
		ring.call(0.640, 0.024, 0.027, y, -0.018, [[low, 0.8], [hand, 0.2]], glove),
		ring.call(0.672, 0.023, 0.029, y, -0.018, [[low, 0.35], [hand, 0.65]], glove),
		ring.call(0.700, 0.021, 0.038, y, -0.016, [[hand, 1.0]], glove),
		ring.call(0.735, 0.018, 0.045, y, -0.016, [[hand, 1.0]], glove),
		ring.call(0.762, 0.0145, 0.044, y, -0.017, [[hand, 1.0]], glove),
		ring.call(0.774, 0.009, 0.040, y, -0.018, [[hand, 1.0]], glove),
	], 18)
	for finger: String in FINGERS:
		var names := ["Metacarpal", "Proximal", "Distal"] if finger == "Thumb" else ["Proximal", "Intermediate", "Distal"]
		var pts: Array = FINGERS[finger].map(func(p: Vector3) -> Vector3: return p if sgn > 0.0 else _mirror(p))
		var r0 := 0.0118 if finger == "Thumb" else (0.0085 if finger == "Little" else 0.0100)
		var rings := []
		var dir0: Vector3 = (pts[1] - pts[0]).normalized()
		var finger_ring := func(p: Vector3, dir: Vector3, r: float, w: Array) -> Dictionary:
			var u := dir.cross(Vector3.UP).normalized()
			return {"c": p, "u": u * r, "v": u.cross(dir).normalized() * r, "w": w, "tint": GLOVE, "rough": 0.7}
		rings.append(finger_ring.call(pts[0] - dir0 * 0.012, dir0, r0 * 0.9, [[hand, 1.0]]))
		for k in 3:
			var bone: String = side + finger + names[k]
			var prev: String = hand if k == 0 else side + finger + names[k - 1]
			var dir: Vector3 = (pts[k + 1] - pts[k]).normalized()
			var r := r0 * (1.0 - 0.09 * k)
			rings.append(finger_ring.call(pts[k], dir, r * 1.02, [[prev, 0.5], [bone, 0.5]]))
			rings.append(finger_ring.call(pts[k].lerp(pts[k + 1], 0.5), dir, r * 0.95, [[bone, 1.0]]))
		var last: String = side + finger + names[2]
		var dl: Vector3 = (pts[3] - pts[2]).normalized()
		rings.append(finger_ring.call(pts[3] - dl * 0.003, dl, r0 * 0.68, [[last, 1.0]]))
		rings.append(finger_ring.call(pts[3], dl, r0 * 0.36, [[last, 1.0]]))
		_loft(rings, 10)


func _head() -> void:
	var w := [["Head", 1.0]]
	var shell := {"tint": SHELL, "rough": 0.5, "e": 2.15}
	_loft([
		_flat(1.440, 0.043, 0.045, -0.014, [["Neck", 1.0]], {"tint": GLOVE * 0.7}),
		_flat(1.500, 0.042, 0.045, -0.008, [["Neck", 0.6], ["Head", 0.4]], {"tint": GLOVE * 0.7}),
		_flat(1.545, 0.042, 0.046, -0.006, w, {"tint": GLOVE * 0.7}),
	], 20, Vector2(1, 0))
	_loft([
		_flat(1.508, 0.020, 0.024, 0.030, w, shell),
		_flat(1.514, 0.036, 0.044, 0.022, w, shell),
		_flat(1.530, 0.051, 0.064, 0.013, w, shell),
		_flat(1.555, 0.063, 0.081, 0.004, w, shell),
		_flat(1.585, 0.071, 0.092, -0.002, w, shell),
		_flat(1.620, 0.075, 0.097, -0.004, w, shell),
		_flat(1.655, 0.074, 0.095, -0.006, w, shell),
		_flat(1.688, 0.066, 0.085, -0.009, w, shell),
		_flat(1.712, 0.052, 0.067, -0.012, w, shell),
		_flat(1.728, 0.032, 0.041, -0.014, w, shell),
		_flat(1.734, 0.012, 0.015, -0.015, w, shell),
	], 32)
	# Визор: узкая тёмная лента спереди.
	var rows := []
	for row: Array in [[1.574, 0.0702, 0.0905, -0.0005], [1.580, 0.0742, 0.0955, -0.001], [1.604, 0.0770, 0.0995, -0.003], [1.628, 0.0775, 0.1000, -0.004], [1.644, 0.0762, 0.0980, -0.005], [1.650, 0.0725, 0.0935, -0.0055]]:
		var ids := []
		for s in 25:
			var a := lerpf(-1.18, 1.18, s / 24.0)
			var inset := 0.985 if s == 0 or s == 24 else 1.0
			ids.append(_vertex(Vector3(sin(a) * row[1] * inset, row[0], row[3] + cos(a) * row[2] * inset), {"w": w, "tint": VISOR, "rough": 0.08}))
		rows.append(ids)
	for k in rows.size() - 1:
		for s in 24:
			_face(rows[k][s], rows[k][s + 1], rows[k + 1][s], rows[k + 1][s + 1], Vector3(0, 1.61, 0), Vector3(0, 1.61, 0))
	# Наушники с акцентом.
	for sgn: float in [-1.0, 1.0]:
		var cup := func(x: float, r: float, extra: Dictionary) -> Dictionary:
			var ring := {"c": Vector3(sgn * x, 1.608, -0.010), "u": Vector3(0, r, 0), "v": Vector3(0, 0, r * 0.86), "w": w, "tint": Color(0.10, 0.11, 0.125), "rough": 0.6}
			ring.merge(extra, true)
			return ring
		_loft([cup.call(0.066, 0.036, {}), cup.call(0.080, 0.038, {}), cup.call(0.088, 0.036, {}), cup.call(0.0905, 0.030, {"accent": 1.0}), cup.call(0.0915, 0.026, {"accent": 1.0})], 24)
	var band := []
	for k in 17:
		var a := lerpf(-1.42, 1.42, k / 16.0)
		var dir := Vector3(sin(a), cos(a), 0)
		band.append({"c": Vector3(0, 1.640, -0.010) + Vector3(dir.x * 0.0835, dir.y * 0.103, 0), "u": dir * 0.005, "v": Vector3(0, 0, 0.012), "w": w, "tint": Color(0.10, 0.11, 0.125), "rough": 0.6, "e": 3.0})
	_loft(band, 10)
