extends Node3D
## Рабочее место: стол, кресло, один или несколько мониторов. Что показывают экраны, решает комната.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Graphics := preload("res://scripts/graphics.gd")
const Display := preload("res://scripts/world/display.gd")

const TOP := 0.735

const PANEL := Vector2(0.705, 0.403)

var wood := Color(0.42, 0.29, 0.19)
## ID экранов слева направо. Два монитора стоят под углом к креслу.
var names := ["desk"]
var lamp := true
var screens: Array[Display] = []

## Кресло отдельным узлом: им управляет посадка.
var chair: Node3D

var _glow: SpotLight3D


func build(solid: Callable) -> void:
	var kit := Kit.new()
	var steel := Color(0.10, 0.105, 0.115)
	kit.paint(wood, 0.5).box(Vector3(0, TOP - 0.015, 0), Vector3(1.7, 0.030, 0.78), 0.004)
	kit.paint(steel, 0.42, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.74, 0.36, 0), Vector3(0.05, 0.69, 0.05), 0.004)
		kit.box(Vector3(s * 0.74, 0.012, 0), Vector3(0.06, 0.024, 0.70), 0.004)
		kit.box(Vector3(s * 0.74, 0.69, 0), Vector3(0.05, 0.03, 0.62), 0.004)
	kit.box(Vector3(0, 0.62, -0.20), Vector3(1.44, 0.10, 0.02), 0.003)
	# Тумба.
	kit.paint(Color(0.55, 0.57, 0.60), 0.5).box(Vector3(0.50, 0.31, -0.02), Vector3(0.38, 0.56, 0.52), 0.006)
	for k in 3:
		kit.paint(Color(0.62, 0.64, 0.67), 0.5).box(Vector3(0.50, 0.13 + k * 0.18, 0.243), Vector3(0.36, 0.165, 0.012), 0.004)
		kit.paint(steel, 0.35, true).box(Vector3(0.50, 0.17 + k * 0.18, 0.254), Vector3(0.12, 0.012, 0.012), 0.003)
	# Мониторы на подставках.
	for k in names.size():
		var m := Vector3(-0.08, 1.115, -0.17) if names.size() == 1 else Vector3((k - (names.size() - 1) * 0.5) * 0.765, 1.115, -0.15)
		var turn := 0.0 if names.size() == 1 else (0.5 - k) * 0.30
		kit.at = Transform3D(Basis(Vector3.UP, turn), m)
		kit.paint(steel, 0.38).box(Vector3(0, -0.03, -0.055), Vector3(0.24, 0.20, 0.03), 0.01)
		kit.cylinder(Vector3(0, TOP - m.y, -0.075), Vector3(0, -0.01, -0.065), 0.018, 16)
		kit.box(Vector3(0, TOP - m.y + 0.007, -0.04), Vector3(0.26, 0.014, 0.20), 0.004)
		kit.at = Transform3D.IDENTITY
		var screen := Display.new()
		screen.name = "Display%d" % k
		screen.position = m
		screen.rotation.y = turn
		add_child(screen)
		screen.setup(names[k], PANEL, 1120, 72, 0.013)
		screens.append(screen)
	# Клавиатура: клавиши отдельные, ряды смещены.
	var kb := Vector3(-0.10, TOP + 0.010, 0.17)
	kit.paint(Color(0.13, 0.135, 0.15), 0.5).box(kb, Vector3(0.44, 0.018, 0.142), 0.004)
	for row in 5:
		var x := -0.205 + [0.0, 0.007, 0.011, 0.018, 0.0][row] as float
		var widths := []
		if row == 4:
			widths = [1.25, 1.25, 1.25, 6.25, 1.25, 1.25, 1.25, 1.0, 1.0]
		else:
			for k in 15:
				widths.append(1.0)
		for w: float in widths:
			var size := w * 0.0272
			if x + size > 0.214:
				break
			var accent := (row == 0 and x < -0.2) or (row == 2 and x + size > 0.185)
			kit.paint(Color(0.86, 0.42, 0.10) if accent else Color(0.72, 0.74, 0.76) if (row + int(w > 1.1)) % 5 else Color(0.38, 0.40, 0.43), 0.6)
			kit.box(kb + Vector3(x + size * 0.5, 0.0125, -0.053 + row * 0.0265), Vector3(size - 0.0035, 0.009, 0.0232), 0.002)
			x += size
	# Мышь на коврике, кружка, блокнот.
	kit.paint(Color(0.07, 0.075, 0.085), 0.9).box(Vector3(0.27, TOP + 0.0015, 0.17), Vector3(0.22, 0.003, 0.20), 0.001)
	kit.paint(Color(0.15, 0.155, 0.17), 0.4).box(Vector3(0.27, TOP + 0.018, 0.17), Vector3(0.058, 0.030, 0.102), 0.013)
	kit.paint(Color(0.86, 0.42, 0.10), 0.5).box(Vector3(0.27, TOP + 0.0335, 0.145), Vector3(0.008, 0.004, 0.018), 0.001)
	var mug := Vector3(-0.60, TOP, 0.10)
	kit.paint(Color(0.80, 0.81, 0.82), 0.3).cylinder(mug, mug + Vector3(0, 0.095, 0), 0.040, 28)
	kit.paint(Color(0.06, 0.03, 0.015), 0.1).cylinder(mug + Vector3(0, 0.0951, 0), mug + Vector3(0, 0.0954, 0), 0.036, 24)
	kit.paint(Color(0.80, 0.81, 0.82), 0.3).tube(Kit.smooth([mug + Vector3(-0.038, 0.076, 0), mug + Vector3(-0.066, 0.070, 0), mug + Vector3(-0.066, 0.034, 0), mug + Vector3(-0.038, 0.024, 0)], 5), 0.006, 8)
	kit.at = Transform3D(Basis(Vector3.UP, 0.22), Vector3(-0.57, TOP, 0.26))
	kit.paint(Color(0.10, 0.36, 0.27), 0.7).box(Vector3(0, 0.007, 0), Vector3(0.15, 0.014, 0.21), 0.002)
	kit.paint(Color(0.86, 0.42, 0.10), 0.35).cylinder(Vector3(0.03, 0.019, -0.07), Vector3(0.05, 0.019, 0.07), 0.0045, 10)
	kit.at = Transform3D.IDENTITY
	if lamp:
		_lamp(kit, Vector3(0.62, TOP, -0.20))
	add_child(kit.instance("Table"))

	_chair(Vector3(-0.12, 0, 0.72), 0.42)
	var spill := OmniLight3D.new()
	spill.position = Vector3(0, 1.12, 0.05)
	spill.light_color = Color(0.45, 0.70, 0.95)
	spill.light_energy = 0.22
	spill.omni_range = 1.3
	add_child(spill)
	var block := func(at: Vector3, size: Vector3) -> void: solid.call(transform * at, (basis * size).abs())
	block.call(Vector3(0, 0.40, 0), Vector3(1.7, 0.80, 0.78))
	block.call(Vector3(-0.08 if names.size() == 1 else 0.0, 1.08, -0.17), Vector3(0.74 if names.size() == 1 else 1.52, 0.50, 0.14 if names.size() == 1 else 0.22))
	block.call(Vector3(-0.12, 0.52, 0.74), Vector3(0.56, 1.04, 0.56))


func _lamp(kit: Kit, at: Vector3) -> void:
	var steel := Color(0.10, 0.105, 0.115)
	kit.paint(Color(0.86, 0.42, 0.10), 0.4)
	kit.cylinder(at, at + Vector3(0, 0.018, 0), 0.075, 28)
	kit.paint(steel, 0.35, true)
	kit.tube(PackedVector3Array([at + Vector3(0, 0.01, 0), at + Vector3(0.05, 0.30, -0.02)]), 0.007, 10)
	kit.tube(PackedVector3Array([at + Vector3(0.05, 0.30, -0.02), at + Vector3(-0.16, 0.46, 0.09)]), 0.007, 10)
	kit.paint(Color(0.86, 0.42, 0.10), 0.4).cylinder(at + Vector3(-0.15, 0.475, 0.085), at + Vector3(-0.185, 0.405, 0.105), 0.052, 24)
	kit.paint(Color(1.0, 0.80, 0.52), 0.9, false, Kit.GLOW).cylinder(at + Vector3(-0.1851, 0.4048, 0.1051), at + Vector3(-0.186, 0.403, 0.1055), 0.044, 20)
	var glow := SpotLight3D.new()
	glow.position = at + Vector3(-0.19, 0.39, 0.11)
	glow.rotation_degrees = Vector3(-72, 25, 0)
	glow.light_color = Color(1.0, 0.76, 0.48)
	glow.light_energy = 1.1
	glow.spot_range = 1.7
	glow.spot_angle = 58.0
	add_child(glow)
	_glow = glow
	add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)


func _chair(pos: Vector3, yaw: float) -> void:
	var kit := Kit.new()
	var fabric := Color(0.115, 0.135, 0.165)
	var steel := Color(0.12, 0.125, 0.135)
	for k in 5:
		var a := TAU * k / 5.0
		var tip := Vector3(sin(a) * 0.29, 0.075, cos(a) * 0.29)
		kit.paint(steel, 0.4, true).tube(PackedVector3Array([Vector3(0, 0.12, 0), tip]), 0.017, 8)
		kit.paint(Color(0.03, 0.03, 0.035), 0.6).cylinder(tip + Vector3(cos(a) * 0.022, -0.045, -sin(a) * 0.022), tip + Vector3(-cos(a) * 0.022, -0.045, sin(a) * 0.022), 0.030, 14)
	kit.paint(Color(0.45, 0.47, 0.50), 0.25, true).cylinder(Vector3(0, 0.10, 0), Vector3(0, 0.42, 0), 0.024, 16)
	kit.paint(steel, 0.5).box(Vector3(0, 0.425, 0), Vector3(0.30, 0.03, 0.30), 0.01)
	kit.paint(fabric, 0.92).box(Vector3(0, 0.475, 0.0), Vector3(0.49, 0.080, 0.47), 0.032)
	kit.at = Transform3D(Basis(Vector3.RIGHT, 0.14), Vector3(0, 0.80, 0.245))
	kit.box(Vector3.ZERO, Vector3(0.45, 0.50, 0.060), 0.026)
	kit.paint(steel, 0.5).box(Vector3(0, -0.16, 0.040), Vector3(0.07, 0.42, 0.022), 0.006)
	kit.at = Transform3D.IDENTITY
	kit.paint(steel, 0.5)
	for s: float in [-1.0, 1.0]:
		kit.tube(Kit.smooth([Vector3(s * 0.21, 0.43, 0.02), Vector3(s * 0.285, 0.46, 0.02), Vector3(s * 0.285, 0.66, 0.02)], 5), 0.012, 8)
		kit.box(Vector3(s * 0.285, 0.675, -0.01), Vector3(0.065, 0.028, 0.25), 0.011)
	var node := kit.instance("Chair")
	node.position = pos
	node.rotation.y = yaw
	add_child(node)
	chair = node


func apply_graphics(settings: Dictionary) -> void:
	if _glow:
		_glow.shadow_enabled = settings.shadows
