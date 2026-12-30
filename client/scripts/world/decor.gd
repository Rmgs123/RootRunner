extends RefCounted
## Предметы Home: очаг, самолёт под сводом, верстак, велосипед и мелочи. Только рисунок, столкновения и места задаёт комната.
## Предмет стоит на полу в начале координат kit.at и смотрит вдоль +Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const FLAME := preload("res://shaders/flame.gdshader")

const STEEL := Color(0.20, 0.205, 0.215)
const OAK := Color(0.53, 0.42, 0.30)
const ORANGE := Color(0.86, 0.42, 0.10)
const TEAL := Color(0.09, 0.33, 0.36)
const CREAM := Color(0.76, 0.70, 0.60)
const WARM := Color(1.0, 0.86, 0.70)


static func loop(kit: Kit, at: Vector3, u: Vector3, w: Vector3, radius: float, thick: float, sides := 40) -> void:
	var line := PackedVector3Array()
	for k in sides + 1:
		line.append(at + (u * cos(TAU * k / sides) + w * sin(TAU * k / sides)) * radius)
	kit.tube(line, thick, 8, false)


## Круглый очаг с подвесным колпаком. top — высота, где труба уходит в свод.
static func hearth(kit: Kit, top: float) -> void:
	kit.paint(Color(0.40, 0.37, 0.34), 0.9).turned(Vector3.ZERO, PackedVector2Array([Vector2(0.80, 0), Vector2(0.80, 0.26), Vector2(0.77, 0.30)]), 40)
	kit.paint(Color(0.30, 0.28, 0.26), 0.8).cylinder(Vector3(0, 0.30, 0), Vector3(0, 0.34, 0), 0.84, 48)
	kit.paint(Color(0.05, 0.045, 0.04), 1.0).cylinder(Vector3(0, 0.33, 0), Vector3(0, 0.345, 0), 0.60, 40)
	for k in 6:
		var a := TAU * k / 6.0 + 0.2
		var out := Vector3(cos(a), 0, sin(a))
		kit.paint(Color(0.20, 0.12, 0.07), 0.95).cylinder(out * 0.40 + Vector3(0, 0.39, 0), out * 0.02 + Vector3(0, 0.62, 0), 0.048, 9)
		kit.paint(Color(1.0, 0.36, 0.07), 0.45, false, Kit.GLOW).cylinder(out.rotated(Vector3.UP, 0.5) * 0.28 + Vector3(0, 0.34, 0), out.rotated(Vector3.UP, 0.5) * 0.28 + Vector3(0, 0.375, 0), 0.055, 7)
	kit.paint(Color(0.075, 0.075, 0.08), 0.45, true).turned(Vector3(0, 1.62, 0), PackedVector2Array([Vector2(0.78, 0), Vector2(0.78, 0.05), Vector2(0.52, 0.28), Vector2(0.28, 0.50), Vector2(0.15, 0.78), Vector2(0.13, 0.95)]), 40)
	kit.paint(Color(0.02, 0.018, 0.016), 0.9).cylinder(Vector3(0, 1.61, 0), Vector3(0, 1.625, 0), 0.77, 40)
	kit.paint(Color(0.075, 0.075, 0.08), 0.45, true).cylinder(Vector3(0, 2.5, 0), Vector3(0, top, 0), 0.13, 24)
	kit.paint(Color(0.72, 0.44, 0.24), 0.3, true)
	for y: float in [2.62, 4.2, 5.8]:
		kit.cylinder(Vector3(0, y, 0), Vector3(0, y + 0.05, 0), 0.142, 24)


static func flames() -> MeshInstance3D:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	var v := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var index := PackedInt32Array()
	for k in 4:
		var side := Vector3(cos(PI * k / 4.0), 0, sin(PI * k / 4.0)) * 0.44
		var n := v.size()
		v.append_array([-side, side, side + Vector3(0, 0.95, 0), -side + Vector3(0, 0.95, 0)])
		uv.append_array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
		for j in 4:
			uv2.append(Vector2(k * 0.37, 0))
		index.append_array([n, n + 1, n + 2, n, n + 2, n + 3])
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = index
	var node := MeshInstance3D.new()
	node.name = "Flames"
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	Kit.remember(mesh, arrays)
	node.mesh = mesh
	var mat := ShaderMaterial.new()
	mat.shader = FLAME
	node.material_override = mat
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return node


static func logs(kit: Kit) -> void:
	kit.paint(STEEL, 0.5, true)
	loop(kit, Vector3(0, 0.42, 0.17), Vector3.RIGHT, Vector3.UP, 0.41, 0.014)
	loop(kit, Vector3(0, 0.42, -0.17), Vector3.RIGHT, Vector3.UP, 0.41, 0.014)
	for s: float in [-1.0, 1.0]:
		kit.cylinder(Vector3(s * 0.25, 0.012, -0.22), Vector3(s * 0.25, 0.012, 0.22), 0.012, 8)
	for row in 4:
		for k in 4 - row % 2 - int(row == 3):
			var x := (k - (3 - row % 2 - int(row == 3)) * 0.5) * 0.165
			var c := Vector3(x, 0.17 + row * 0.142, 0)
			if Vector2(x, c.y - 0.42).length() > 0.33:
				continue
			kit.paint(Color(0.30, 0.20, 0.13), 0.95).cylinder(c - Vector3(0, 0, 0.24), c + Vector3(0, 0, 0.24), 0.078, 10)
			kit.paint(Color(0.72, 0.56, 0.36), 0.9).cylinder(c + Vector3(0, 0, 0.23), c + Vector3(0, 0, 0.243), 0.064, 10)


## Небольшой винтовой самолёт. Нос по −Z, начало координат в середине фюзеляжа.
static func plane(kit: Kit) -> void:
	var skin := Color(0.80, 0.74, 0.63)
	var keep := kit.at
	kit.at = keep * Transform3D(Basis(Vector3.RIGHT, PI * 0.5), Vector3(0, 0, -1.75))
	kit.paint(skin, 0.5).turned(Vector3.ZERO, PackedVector2Array([Vector2(0.30, 0), Vector2(0.40, 0.12), Vector2(0.44, 0.7), Vector2(0.42, 1.5), Vector2(0.30, 2.5), Vector2(0.13, 3.7), Vector2(0.05, 3.95)]), 24)
	kit.paint(ORANGE, 0.45).turned(Vector3(0, -0.10, 0), PackedVector2Array([Vector2(0.06, 0), Vector2(0.30, 0.02), Vector2(0.415, 0.14), Vector2(0.45, 0.55), Vector2(0.445, 0.60)]), 24)
	kit.at = keep
	# Крылья над фюзеляжем, подкосы, хвост.
	kit.paint(ORANGE, 0.5).box(Vector3(0, 0.52, -0.55), Vector3(5.5, 0.075, 0.92), 0.034)
	kit.paint(skin, 0.5)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 2.0, 0.522, -0.55), Vector3(0.42, 0.085, 0.95), 0.034)
		kit.paint(STEEL, 0.45, true).cylinder(Vector3(s * 0.36, -0.22, -0.55), Vector3(s * 1.55, 0.49, -0.55), 0.022, 8)
		kit.cylinder(Vector3(s * 0.22, 0.30, -0.75), Vector3(s * 0.22, 0.50, -0.75), 0.018, 8)
		# Поплавков нет: два колеса на стойках.
		kit.cylinder(Vector3(s * 0.25, -0.32, -0.85), Vector3(s * 0.62, -0.78, -0.95), 0.024, 8)
		kit.paint(Color(0.05, 0.05, 0.055), 0.8).cylinder(Vector3(s * 0.60, -0.80, -0.95), Vector3(s * 0.70, -0.80, -0.95), 0.20, 22)
		kit.paint(skin, 0.4).cylinder(Vector3(s * 0.595, -0.80, -0.95), Vector3(s * 0.705, -0.80, -0.95), 0.09, 16)
	kit.box(Vector3(0, 0.10, 1.88), Vector3(1.75, 0.05, 0.50), 0.022)
	kit.paint(ORANGE, 0.5).box(Vector3(0, 0.42, 1.98), Vector3(0.05, 0.66, 0.46), 0.022)
	kit.paint(Color(0.05, 0.10, 0.13), 0.1).soft(Vector3(0, 0.36, -0.60), Vector3(0.60, 0.36, 0.95), 0.14)
	# Винт.
	kit.paint(OAK * 0.9, 0.4).box(Vector3(0, 0, -1.93), Vector3(0.13, 1.55, 0.035), 0.014)
	kit.paint(STEEL * 2.0, 0.3, true).cylinder(Vector3(0, 0, -2.02), Vector3(0, 0, -1.84), 0.075, 18)


## Верстак с открытым сервером, перфопанелью и лампой.
static func bench(kit: Kit) -> void:
	kit.paint(STEEL * 1.2, 0.5, true)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 1.10, 0.43, sz * 0.32), Vector3(0.07, 0.86, 0.07), 0.006)
	kit.box(Vector3(0, 0.20, 0), Vector3(2.2, 0.03, 0.62), 0.004)
	kit.paint(OAK, 0.6).box(Vector3(0, 0.89, 0), Vector3(2.4, 0.07, 0.80), 0.012)
	kit.paint(TEAL * 1.3, 0.55).box(Vector3(0.68, 0.68, 0.02), Vector3(0.72, 0.34, 0.66), 0.01)
	kit.paint(CREAM, 0.4, true)
	for y: float in [0.60, 0.76]:
		kit.box(Vector3(0.68, y, 0.36), Vector3(0.30, 0.018, 0.02), 0.004)
	for item: Array in [[-0.75, ORANGE], [-0.30, CREAM], [0.10, TEAL * 1.6]]:
		kit.paint(item[1], 0.7).box(Vector3(item[0], 0.33, 0), Vector3(0.36, 0.23, 0.46), 0.014)
	# Перфопанель с инструментом.
	kit.paint(STEEL * 1.2, 0.5, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 1.15, 0.98, -0.43), Vector3(0.05, 1.96, 0.05), 0.005)
	kit.paint(CREAM * 0.8, 0.75).box(Vector3(0, 1.48, -0.43), Vector3(2.25, 0.92, 0.025), 0.004)
	var z := -0.405
	for k in 6:
		var x := -0.98 + k * 0.13
		kit.paint(STEEL * 1.8, 0.35, true).box(Vector3(x, 1.52 - k * 0.012, z), Vector3(0.022, 0.24 - k * 0.024, 0.012), 0.004)
		kit.paint(ORANGE if k % 2 else TEAL * 1.5, 0.5).box(Vector3(x, 1.70, z + 0.004), Vector3(0.036, 0.13, 0.026), 0.008)
	kit.paint(STEEL * 1.8, 0.35, true)
	for k in 3:
		loop(kit, Vector3(0.02 + k * 0.20, 1.72 - k * 0.02, z + 0.006), Vector3.RIGHT, Vector3.UP, 0.085 - k * 0.014, 0.010, 20)
		kit.box(Vector3(0.02 + k * 0.20, 1.50 - k * 0.01, z + 0.004), Vector3(0.026, 0.28 - k * 0.03, 0.012), 0.004)
	kit.paint(Color(0.05, 0.05, 0.055), 0.7)
	loop(kit, Vector3(0.84, 1.62, z + 0.02), Vector3.RIGHT, Vector3.UP, 0.15, 0.022, 28)
	kit.paint(ORANGE, 0.6)
	loop(kit, Vector3(0.84, 1.62, z + 0.035), Vector3.RIGHT, Vector3.UP, 0.10, 0.016, 24)
	# Открытый сервер: корпус, платы, вентиляторы.
	var top := 0.925
	kit.paint(STEEL * 1.5, 0.4, true).box(Vector3(-0.35, top + 0.008, 0.02), Vector3(0.86, 0.016, 0.56), 0.003)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(-0.35 + s * 0.425, top + 0.05, 0.02), Vector3(0.012, 0.10, 0.56))
		kit.box(Vector3(-0.35, top + 0.05, 0.02 + s * 0.275), Vector3(0.86, 0.10, 0.012))
	kit.paint(Color(0.06, 0.26, 0.17), 0.5).box(Vector3(-0.42, top + 0.022, 0.02), Vector3(0.60, 0.008, 0.46))
	for k in 6:
		kit.paint(Color(0.09, 0.10, 0.11), 0.4).box(Vector3(-0.62 + k * 0.036, top + 0.055, -0.05), Vector3(0.010, 0.06, 0.26))
	kit.paint(Color(0.66, 0.68, 0.70), 0.3, true).box(Vector3(-0.30, top + 0.05, 0.05), Vector3(0.13, 0.05, 0.13), 0.004)
	for k in 3:
		kit.paint(Color(0.05, 0.055, 0.06), 0.5).box(Vector3(-0.01, top + 0.06, -0.14 + k * 0.15), Vector3(0.05, 0.075, 0.12), 0.004)
	kit.paint(Color(0.2, 0.9, 0.5), 0.5, false, Kit.GLOW).box(Vector3(-0.17, top + 0.029, 0.20), Vector3(0.018, 0.006, 0.010))
	# Лампа на гнутой ноге.
	kit.paint(ORANGE, 0.45).cylinder(Vector3(-1.02, top, -0.24), Vector3(-1.02, top + 0.025, -0.24), 0.09, 24)
	kit.paint(STEEL, 0.4, true).tube(Kit.bend([Vector3(-1.02, top, -0.24), Vector3(-1.05, top + 0.42, -0.26), Vector3(-0.62, top + 0.60, -0.10)], 0.06), 0.010, 8)
	kit.paint(ORANGE, 0.45).turned(Vector3(-0.60, top + 0.50, -0.09), PackedVector2Array([Vector2(0.10, 0), Vector2(0.085, 0.05), Vector2(0.03, 0.11)]), 22)
	kit.paint(WARM, 0.9, false, Kit.GLOW).cylinder(Vector3(-0.60, top + 0.497, -0.09), Vector3(-0.60, top + 0.503, -0.09), 0.092, 22)
	# Отвёртки и коробочка с винтами.
	for k in 3:
		var x := 0.32 + k * 0.07
		kit.paint([ORANGE, TEAL * 1.6, CREAM][k], 0.5).cylinder(Vector3(x, top + 0.014, 0.22), Vector3(x + 0.02, top + 0.014, 0.12), 0.013, 10)
		kit.paint(STEEL * 2.0, 0.3, true).cylinder(Vector3(x + 0.02, top + 0.014, 0.12), Vector3(x + 0.04, top + 0.014, 0.01), 0.004, 6)
	kit.paint(TEAL * 1.5, 0.6).box(Vector3(0.85, top + 0.06, -0.14), Vector3(0.40, 0.12, 0.22), 0.012)


## Инструментальный шкаф на колёсах.
static func chest(kit: Kit, color: Color) -> void:
	kit.paint(color, 0.4).box(Vector3(0, 0.50, 0), Vector3(0.68, 0.78, 0.46), 0.02)
	for k in 5:
		var y := 0.20 + k * 0.145
		kit.paint(color * 0.86, 0.4).box(Vector3(0, y, 0.232), Vector3(0.62, 0.128, 0.012), 0.004)
		kit.paint(STEEL * 2.4, 0.3, true).box(Vector3(0, y + 0.04, 0.243), Vector3(0.52, 0.014, 0.016), 0.004)
	kit.paint(Color(0.05, 0.05, 0.055), 0.8)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * 0.27 - 0.018, 0.055, sz * 0.17), Vector3(sx * 0.27 + 0.018, 0.055, sz * 0.17), 0.055, 14)
	kit.box(Vector3(0, 0.895, 0), Vector3(0.66, 0.012, 0.44), 0.003)


static func crate(kit: Kit, at: Vector3, size: Vector3, turn := 0.0) -> void:
	var keep := kit.at
	kit.at = keep * Transform3D(Basis(Vector3.UP, turn), at)
	kit.paint(OAK * 0.72, 0.85).box(Vector3(0, size.y * 0.5, 0), size - Vector3.ONE * 0.05)
	kit.paint(OAK * 1.05, 0.8)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * (size.x * 0.5 - 0.035), size.y * 0.5, sz * (size.z * 0.5 - 0.035)), Vector3(0.07, size.y, 0.07), 0.006)
	for y: float in [0.045, size.y * 0.5, size.y - 0.045]:
		for s: float in [-1.0, 1.0]:
			kit.box(Vector3(0, y, s * (size.z * 0.5 - 0.016)), Vector3(size.x - 0.14, 0.085, 0.022), 0.004)
			kit.box(Vector3(s * (size.x * 0.5 - 0.016), y, 0), Vector3(0.022, 0.085, size.z - 0.14), 0.004)
	kit.at = keep


static func drone(kit: Kit) -> void:
	kit.paint(CREAM, 0.4).soft(Vector3(0, 0.10, 0), Vector3(0.20, 0.09, 0.28), 0.04)
	kit.paint(Color(0.02, 0.03, 0.035), 0.1).soft(Vector3(0, 0.09, 0.14), Vector3(0.09, 0.06, 0.05), 0.02)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			var tip := Vector3(sx * 0.24, 0.13, sz * 0.22)
			kit.paint(STEEL, 0.5).cylinder(Vector3(sx * 0.07, 0.11, sz * 0.08), tip, 0.014, 8)
			kit.cylinder(tip - Vector3(0, 0.13, 0), tip + Vector3(0, 0.03, 0), 0.016, 10)
			kit.paint(ORANGE, 0.5)
			loop(kit, tip + Vector3(0, 0.02, 0), Vector3.RIGHT, Vector3.BACK, 0.125, 0.008, 24)
			kit.paint(STEEL * 1.4, 0.5).box(tip + Vector3(0, 0.034, 0), Vector3(0.22, 0.006, 0.022), 0.002)


## Велосипед боком к стене: длина вдоль X, начало координат — середина между осями колёс.
static func bicycle(kit: Kit) -> void:
	var back := Vector3(-0.52, 0, 0)
	var fore := Vector3(0.52, 0, 0)
	for c: Vector3 in [back, fore]:
		kit.paint(Color(0.05, 0.05, 0.055), 0.8)
		loop(kit, c, Vector3.RIGHT, Vector3.UP, 0.33, 0.017)
		kit.paint(CREAM, 0.3, true)
		loop(kit, c, Vector3.RIGHT, Vector3.UP, 0.306, 0.008)
		for k in 9:
			var out := Vector3(cos(TAU * k / 9.0), sin(TAU * k / 9.0), 0)
			kit.cylinder(c, c + out * 0.305, 0.002, 4, false)
		kit.cylinder(c - Vector3(0, 0, 0.045), c + Vector3(0, 0, 0.045), 0.022, 12)
	var pedal := Vector3(-0.07, -0.04, 0)
	var saddle := Vector3(-0.20, 0.44, 0)
	var head := Vector3(0.36, 0.45, 0)
	kit.paint(ORANGE, 0.4)
	for bar: Array in [[pedal, saddle], [saddle, head], [pedal, head - Vector3(-0.02, 0.08, 0)], [back, pedal], [back, saddle], [fore, head + Vector3(-0.02, 0.10, 0)]]:
		kit.cylinder(bar[0], bar[1], 0.017, 10)
	kit.paint(STEEL, 0.4, true).cylinder(saddle, saddle + Vector3(-0.04, 0.13, 0), 0.013, 8)
	kit.cylinder(head, head + Vector3(-0.03, 0.17, 0), 0.013, 8)
	kit.tube(Kit.bend([head + Vector3(0.10, 0.16, -0.23), head + Vector3(-0.03, 0.17, -0.10), head + Vector3(-0.03, 0.17, 0.10), head + Vector3(0.10, 0.16, 0.23)], 0.04), 0.012, 8)
	loop(kit, pedal + Vector3(0, 0, 0.04), Vector3.RIGHT, Vector3.UP, 0.09, 0.008, 24)
	kit.cylinder(pedal + Vector3(0, 0, 0.05), pedal + Vector3(0.10, -0.13, 0.07), 0.010, 8)
	kit.paint(OAK * 0.55, 0.7).soft(saddle + Vector3(-0.05, 0.15, 0), Vector3(0.25, 0.055, 0.13), 0.025)


## Табурет выше обычного: стоит у окна раздачи.
static func stool(kit: Kit, at: Vector3, cloth: Color) -> void:
	kit.paint(STEEL, 0.45, true)
	for k in 4:
		var out := Vector3(cos(PI * 0.25 + k * PI * 0.5), 0, sin(PI * 0.25 + k * PI * 0.5))
		kit.cylinder(at + out * 0.21, at + out * 0.13 + Vector3(0, 0.66, 0), 0.012, 8)
	loop(kit, at + Vector3(0, 0.24, 0), Vector3.RIGHT, Vector3.BACK, 0.182, 0.009, 28)
	kit.paint(cloth, 0.9).turned(at + Vector3(0, 0.655, 0), PackedVector2Array([Vector2(0.165, 0), Vector2(0.175, 0.02), Vector2(0.172, 0.045), Vector2(0.14, 0.06)]), 28)


## Спящий кот клубком.
static func cat(kit: Kit) -> void:
	var fur := Color(0.62, 0.36, 0.16)
	kit.paint(fur, 0.95).soft(Vector3(0, 0.085, 0), Vector3(0.40, 0.17, 0.30), 0.083, 5)
	kit.paint(fur * 1.1, 0.95).soft(Vector3(0.15, 0.095, 0.12), Vector3(0.15, 0.125, 0.14), 0.061, 5)
	for s: float in [-1.0, 1.0]:
		var ear := Vector3(0.15 + s * 0.042, 0.145, 0.115)
		kit.turned(ear, PackedVector2Array([Vector2(0.024, 0), Vector2(0.012, 0.028), Vector2(0.002, 0.048)]), 8)
	kit.paint(Color(0.86, 0.78, 0.66), 0.95).soft(Vector3(0.165, 0.075, 0.185), Vector3(0.075, 0.055, 0.045), 0.021)
	kit.paint(fur * 0.8, 0.95).tube(Kit.smooth([Vector3(-0.17, 0.05, -0.06), Vector3(-0.20, 0.045, 0.09), Vector3(-0.08, 0.045, 0.18), Vector3(0.07, 0.05, 0.19)], 6), 0.030, 10)
	kit.paint(fur * 0.7, 0.95)
	for k in 3:
		kit.soft(Vector3(-0.09 + k * 0.075, 0.150, -0.01), Vector3(0.026, 0.045, 0.19), 0.012)


## Полотнище на рейке: рисунок из простых фигур. kind — какой из четырёх.
static func banner(kit: Kit, kind: int, size: Vector2) -> void:
	var back: Color = [TEAL * 1.15, CREAM, ORANGE * 0.88, Color(0.20, 0.24, 0.27)][kind]
	kit.paint(OAK, 0.6).cylinder(Vector3(-size.x * 0.5 - 0.08, 0, 0.03), Vector3(size.x * 0.5 + 0.08, 0, 0.03), 0.022, 10)
	kit.paint(back, 0.95).box(Vector3(0, -size.y * 0.5, 0.03), Vector3(size.x, size.y, 0.012))
	var z := 0.037
	var disc := func(at: Vector2, r: float, color: Color, lift: float) -> void:
		kit.paint(color, 0.95).cylinder(Vector3(at.x, at.y, z), Vector3(at.x, at.y, z + lift), r, 40)
	match kind:
		0:
			disc.call(Vector2(0, -size.y * 0.36), size.x * 0.32, ORANGE, 0.002)
			for k in 4:
				kit.paint(CREAM, 0.95).box(Vector3(0, -size.y * (0.62 + k * 0.075), z), Vector3(size.x * (0.80 - k * 0.14), 0.05, 0.003))
		1:
			for k in 4:
				disc.call(Vector2(0, -size.y * 0.42), size.x * (0.40 - k * 0.09), [TEAL * 1.3, CREAM * 0.98, ORANGE, CREAM * 0.98][k], 0.002 + 0.001 * k)
			kit.paint(TEAL * 1.3, 0.95).box(Vector3(0, -size.y * 0.82, z), Vector3(size.x * 0.6, 0.07, 0.003))
		2:
			for k in 5:
				var h: float = size.y * [0.22, 0.36, 0.52, 0.32, 0.18][k]
				kit.paint(CREAM, 0.95).box(Vector3((k - 2) * size.x * 0.165, -size.y * 0.80 + h * 0.5, z), Vector3(size.x * 0.10, h, 0.003))
		3:
			# Корень: путь с развилками.
			kit.paint(CREAM, 0.95)
			var lines := [[Vector2(0, -0.12), Vector2(0, -0.50)], [Vector2(0, -0.50), Vector2(-0.28, -0.66)], [Vector2(0, -0.50), Vector2(0.28, -0.66)], [Vector2(-0.28, -0.66), Vector2(-0.28, -0.86)], [Vector2(0.28, -0.66), Vector2(0.28, -0.80)], [Vector2(0, -0.50), Vector2(0, -0.88)]]
			for line: Array in lines:
				kit.cylinder(Vector3(line[0].x * size.x, line[0].y * size.y, z), Vector3(line[1].x * size.x, line[1].y * size.y, z), 0.022, 8)
			disc.call(Vector2(0, -size.y * 0.13), 0.10, ORANGE, 0.03)
			for p: Vector2 in [Vector2(-0.28, -0.87), Vector2(0.28, -0.81), Vector2(0, -0.89)]:
				disc.call(p * size, 0.065, TEAL * 1.8, 0.03)


## Роспись во всю стену: солнце и гряды холмов. wide — ширина, low — где начинается краска. Лицо по +Z.
static func mural(kit: Kit, wide: float, low: float) -> void:
	kit.paint(Color(0.88, 0.50, 0.18), 0.9).cylinder(Vector3(1.0, low + 2.45, 0), Vector3(1.0, low + 2.45, 0.004), 1.10, 72)
	kit.paint(Color(0.80, 0.70, 0.54), 0.9)
	for k in 4:
		kit.box(Vector3(1.0, low + 1.70 + k * 0.24, 0.0045), Vector3(2.4, 0.075 - k * 0.012, 0.003))
	var tones := [Color(0.62, 0.48, 0.34), Color(0.24, 0.40, 0.40), Color(0.15, 0.29, 0.31)]
	for layer in 3:
		kit.paint(tones[layer], 0.9)
		var z := 0.009 + layer * 0.003
		var count := 48
		for k in count:
			var y := [0.0, 0.0]
			for e in 2:
				var x := (k + e) * wide / count
				y[e] = low + [2.05, 1.35, 0.70][layer] + sin(x * [0.75, 0.95, 1.2][layer] + layer * 2.0) * [0.55, 0.38, 0.22][layer] + sin(x * 2.1 + layer) * 0.10
			var a := -wide * 0.5 + k * wide / count
			var b := -wide * 0.5 + (k + 1) * wide / count
			kit.quad(Vector3(a, low, z), Vector3(b, low, z), Vector3(b, y[1], z), Vector3(a, y[0], z), Vector3.BACK)


## Картина в раме, низ начала координат — середина, лицо по +Z.
static func picture(kit: Kit, size: Vector2, tones: Array) -> void:
	kit.paint(OAK * 0.7, 0.5).box(Vector3(0, 0, 0.015), Vector3(size.x + 0.07, size.y + 0.07, 0.03), 0.006)
	kit.paint(tones[0], 0.9).box(Vector3(0, 0, 0.0305), Vector3(size.x, size.y, 0.004))
	kit.paint(tones[1], 0.9).cylinder(Vector3(size.x * 0.18, size.y * 0.16, 0.032), Vector3(size.x * 0.18, size.y * 0.16, 0.0345), minf(size.x, size.y) * 0.19, 32)
	kit.paint(tones[2], 0.9).box(Vector3(0, -size.y * 0.22, 0.0325), Vector3(size.x * 0.999, size.y * 0.30, 0.005))
	kit.paint(tones[3], 0.9).box(Vector3(0, -size.y * 0.38, 0.0335), Vector3(size.x * 0.998, size.y * 0.235, 0.006))


## Торшер.
static func floor_lamp(kit: Kit, cloth: Color) -> void:
	kit.paint(STEEL, 0.45, true).cylinder(Vector3.ZERO, Vector3(0, 0.025, 0), 0.15, 28)
	kit.cylinder(Vector3(0, 0.025, 0), Vector3(0, 1.45, 0), 0.012, 10)
	kit.paint(cloth.lerp(WARM, 0.55), 0.30, false, Kit.GLOW).turned(Vector3(0, 1.36, 0), PackedVector2Array([Vector2(0.20, 0), Vector2(0.185, 0.12), Vector2(0.15, 0.27)]), 32)


## Игровой автомат, экран выключен.
static func arcade(kit: Kit, color: Color) -> void:
	kit.paint(color, 0.5).box(Vector3(0, 0.50, 0), Vector3(0.66, 1.0, 0.72), 0.02)
	kit.box(Vector3(0, 1.38, -0.16), Vector3(0.66, 0.80, 0.40), 0.02)
	for s: float in [-1.0, 1.0]:
		kit.paint(STEEL, 0.5).box(Vector3(s * 0.342, 0.95, -0.02), Vector3(0.025, 1.86, 0.70), 0.008)
	kit.paint(Color(0.012, 0.02, 0.025), 0.12).box(Vector3(0, 1.33, 0.045), Vector3(0.56, 0.44, 0.012), 0.004)
	kit.paint(CREAM.lerp(ORANGE, 0.45), 0.35, false, Kit.GLOW).box(Vector3(0, 1.68, 0.045), Vector3(0.58, 0.14, 0.02), 0.004)
	kit.paint(STEEL * 0.7, 0.5).box(Vector3(0, 1.02, 0.22), Vector3(0.62, 0.05, 0.30), 0.01)
	kit.paint(STEEL * 2.0, 0.3, true).cylinder(Vector3(-0.17, 1.04, 0.22), Vector3(-0.17, 1.12, 0.22), 0.009, 8)
	kit.paint(ORANGE, 0.35).soft(Vector3(-0.17, 1.135, 0.22), Vector3(0.05, 0.05, 0.05), 0.024)
	for k in 4:
		kit.paint([ORANGE, TEAL * 2.0, CREAM, Color(0.6, 0.12, 0.10)][k], 0.35).cylinder(Vector3(0.05 + (k % 2) * 0.09, 1.045, 0.17 + (k / 2) * 0.09), Vector3(0.05 + (k % 2) * 0.09, 1.056, 0.17 + (k / 2) * 0.09), 0.026, 14)


## Телескоп на треноге, смотрит по +Z и вверх.
static func telescope(kit: Kit) -> void:
	kit.paint(OAK, 0.5)
	for k in 3:
		var a := TAU * k / 3.0 + 0.4
		kit.cylinder(Vector3(cos(a) * 0.42, 0, sin(a) * 0.42), Vector3(cos(a) * 0.05, 1.10, sin(a) * 0.05), 0.018, 8)
	kit.paint(STEEL, 0.4, true).cylinder(Vector3(0, 1.06, 0), Vector3(0, 1.24, 0), 0.05, 16)
	var way := Vector3(0, 0.42, 0.9).normalized()
	var c := Vector3(0, 1.32, 0)
	kit.paint(CREAM, 0.35).cylinder(c - way * 0.35, c + way * 0.50, 0.062, 24)
	kit.paint(Color(0.72, 0.44, 0.24), 0.3, true).cylinder(c + way * 0.48, c + way * 0.56, 0.075, 24)
	kit.cylinder(c - way * 0.52, c - way * 0.34, 0.034, 18)


## Круглый воздуховод вдоль Z с хомутами и решётками.
static func duct(kit: Kit, from: Vector3, to: Vector3, radius: float, hang: Callable) -> void:
	kit.paint(Color(0.50, 0.52, 0.53), 0.36, true).cylinder(from, to, radius, 28)
	var count := int(from.distance_to(to) / 1.9)
	for k in count:
		var p := from.lerp(to, (k + 0.5) / count)
		kit.paint(Color(0.38, 0.40, 0.41), 0.4, true).cylinder(p - Vector3(0, 0, 0.035), p + Vector3(0, 0, 0.035), radius + 0.014, 28)
		kit.paint(STEEL, 0.5).cylinder(p + Vector3(0, radius, 0), Vector3(p.x, hang.call(p.x), p.z), 0.008, 6)


## Неоновые буквы HOME. high — высота букв, строка по центру, лицо по +Z.
static func neon(kit: Kit, high: float) -> void:
	var glyphs := [[[Vector2(0, 0), Vector2(0, 1)], [Vector2(0.62, 0), Vector2(0.62, 1)], [Vector2(0, 0.5), Vector2(0.62, 0.5)]], [],
		[[Vector2(0, 0), Vector2(0, 1), Vector2(0.38, 0.42), Vector2(0.76, 1), Vector2(0.76, 0)]],
		[[Vector2(0.56, 0), Vector2(0, 0), Vector2(0, 1), Vector2(0.56, 1)], [Vector2(0, 0.5), Vector2(0.46, 0.5)]]]
	var x := -1.84
	kit.paint(Color(1.0, 0.56, 0.22), 0.62, false, Kit.GLOW)
	for k in 4:
		if k == 1:
			loop(kit, Vector3((x + 0.42) * high, 0.5 * high, 0.09), Vector3.RIGHT * 0.84, Vector3.UP, 0.5 * high, 0.026)
			x += 0.84 + 0.30
			continue
		var wide := 0.0
		for line: Array in glyphs[k]:
			var points := []
			for p: Vector2 in line:
				points.append(Vector3((x + p.x) * high, p.y * high, 0.09))
				wide = maxf(wide, p.x)
			kit.tube(Kit.bend(points, 0.06) if points.size() > 2 else PackedVector3Array(points), 0.026, 8)
		x += wide + 0.30
	kit.paint(STEEL, 0.5, true)
	for y: float in [0.22, 0.78]:
		kit.box(Vector3(0, y * high, 0.025), Vector3(4.0 * high, 0.035, 0.03), 0.004)
