extends RefCounted
## Экраны комнаты: настенный 2.4×1.33 (wall), на напольной стойке (stand) и рабочий стол с монитором (desk).
## Все предметы смотрят лицом в +Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Common := preload("res://scripts/world/items/common.gd")
const ItemNode := preload("res://scripts/world/items/item_node.gd")

const WALL_FOOTPRINT := AABB(Vector3(-1.25, -0.715, 0.0), Vector3(2.50, 1.43, 0.11))
const WALL_CLEARANCE := AABB(Vector3(-1.25, -0.715, 0.11), Vector3(2.50, 1.43, 1.60))

const STAND_FOOTPRINT := AABB(Vector3(-0.72, 0.0, -0.32), Vector3(1.44, 1.90, 0.64))
const STAND_CLEARANCE := AABB(Vector3(-0.72, 0.0, 0.32), Vector3(1.44, 1.90, 1.20))

const DESK_FOOTPRINT := AABB(Vector3(-0.72, 0.0, -0.38), Vector3(1.44, 1.38, 0.76))
const DESK_CLEARANCE := AABB(Vector3(-0.72, 0.0, 0.38), Vector3(1.44, 1.80, 0.90))


static func footprint(look: String) -> AABB:
	match look:
		"wall": return WALL_FOOTPRINT
		"stand": return STAND_FOOTPRINT
		"desk": return DESK_FOOTPRINT
		_: return AABB()


static func clearance(look: String) -> AABB:
	match look:
		"wall": return WALL_CLEARANCE
		"stand": return STAND_CLEARANCE
		"desk": return DESK_CLEARANCE
		_: return AABB()


static func build(look: String) -> Node3D:
	match look:
		"wall": return _build_wall()
		"stand": return _build_stand()
		"desk": return _build_desk()
		_: return null


static func _build_wall() -> Node3D:
	var root := ItemNode.new()
	root.name = "ScreenWall"
	var body := Common.mesh_node("Shape", _mesh_wall_body(), false)
	root.add_child(body)
	var status := Common.mesh_node("Status", _mesh_wall_status(), false)
	root.add_child(status)
	var slots: Array[Dictionary] = [{
		"at": Transform3D(Basis.IDENTITY, Vector3(0.0, 0.0, 0.095)),
		"size": Vector2(2.40, 1.33),
		"across": 1920,
	}]
	var solids: Array[AABB] = [AABB(Vector3(-1.25, -0.715, 0.0), Vector3(2.50, 1.43, 0.105))]
	root.configure("screen", "wall", solids, slots)
	root.bind_handlers(func(state: String, is_fresh: bool) -> void:
		_apply_status(body, status, state, is_fresh)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	return root


static func _build_stand() -> Node3D:
	var root := ItemNode.new()
	root.name = "ScreenStand"
	var body := Common.mesh_node("Shape", _mesh_stand_body())
	root.add_child(body)
	var status := Common.mesh_node("Status", _mesh_stand_status(), false)
	root.add_child(status)
	var slots: Array[Dictionary] = [{
		"at": Transform3D(Basis.IDENTITY, Vector3(0.0, 1.48, 0.036)),
		"size": Vector2(1.36, 0.74),
		"across": 1280,
	}]
	var solids: Array[AABB] = [
		AABB(Vector3(-0.62, 0.0, -0.31), Vector3(1.24, 1.06, 0.62)),
		AABB(Vector3(-0.72, 1.06, -0.09), Vector3(1.44, 0.84, 0.18)),
	]
	root.configure("screen", "stand", solids, slots)
	root.bind_handlers(func(state: String, is_fresh: bool) -> void:
		_apply_status(body, status, state, is_fresh)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	return root


static func _build_desk() -> Node3D:
	var root := ItemNode.new()
	root.name = "ScreenDesk"
	var body := Common.mesh_node("Shape", _mesh_desk_body())
	root.add_child(body)
	var status := Common.mesh_node("Status", _mesh_desk_status(), false)
	root.add_child(status)
	var slots: Array[Dictionary] = [{
		"at": Transform3D(Basis.IDENTITY, Vector3(-0.04, 1.13, -0.124)),
		"size": Vector2(0.76, 0.415),
		"across": 1280,
	}]
	var solids: Array[AABB] = [
		AABB(Vector3(-0.72, 0.0, -0.38), Vector3(1.44, 0.76, 0.76)),
		AABB(Vector3(-0.46, 0.76, -0.30), Vector3(0.84, 0.62, 0.24)),
	]
	root.configure("screen", "desk", solids, slots)
	root.bind_handlers(func(state: String, is_fresh: bool) -> void:
		_apply_status(body, status, state, is_fresh)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	return root


static func _apply_status(body: MeshInstance3D, status: MeshInstance3D, state: String, is_fresh: bool) -> void:
	body.set_instance_shader_parameter("power", 1.0 if state == "running" else 0.0)
	body.set_instance_shader_parameter("fresh", 1.0 if is_fresh else 0.25)
	body.set_instance_shader_parameter("accent", Common.state_color(state, is_fresh))
	status.set_instance_shader_parameter("state", Common.state_index(state))
	status.set_instance_shader_parameter("stale", 0.0 if is_fresh else 1.0)


## Сборка корпуса монитора с углублённой стеклянной подложкой и рамкой по периметру (лицо +Z).
static func _draw_monitor(kit: Kit, center: Vector3, screen_size: Vector2, rim: float, depth: float) -> void:
	var outer_w := screen_size.x + rim * 2.0
	var outer_h := screen_size.y + rim * 2.0
	var back_z := center.z - depth
	var chassis_front := center.z - 0.016
	# Основной тёмный металлический корпус с фаской.
	kit.paint(Common.DARK, 0.44, true).box(
		Vector3(center.x, center.y, (back_z + chassis_front) * 0.5),
		Vector3(outer_w, outer_h, chassis_front - back_z),
		0.007
	)
	# Вентиляционные прорези на задней стенке.
	kit.paint(Common.STEEL, 0.55, false, Kit.LOUVER).face(
		Vector3(center.x, center.y + outer_h * 0.16, back_z - 0.0015),
		Vector2(outer_w * 0.62, outer_h * 0.18)
	)
	# Тёмная матовая подложка стекла: утоплена глубже точки крепления Display (без Z-fighting).
	kit.paint(Color(0.022, 0.032, 0.044), 0.22).box(
		Vector3(center.x, center.y, chassis_front + 0.002),
		Vector3(screen_size.x - 0.004, screen_size.y - 0.004, 0.004),
		0.0
	)
	# Выступающая рамка по четырём сторонам вокруг стекла.
	var bezel_d := 0.016
	var bezel_z := chassis_front + bezel_d * 0.5
	kit.paint(Common.STEEL, 0.40, true)
	kit.box(Vector3(center.x, center.y + (screen_size.y + rim) * 0.5, bezel_z), Vector3(outer_w, rim, bezel_d))
	kit.box(Vector3(center.x, center.y - (screen_size.y + rim) * 0.5, bezel_z), Vector3(outer_w, rim, bezel_d))
	kit.box(Vector3(center.x - (screen_size.x + rim) * 0.5, center.y, bezel_z), Vector3(rim, screen_size.y, bezel_d))
	kit.box(Vector3(center.x + (screen_size.x + rim) * 0.5, center.y, bezel_z), Vector3(rim, screen_size.y, bezel_d))
	# Тёплая дубовая акцентная вставка на нижней кромке.
	kit.paint(Common.OAK, 0.52).box(
		Vector3(center.x, center.y - (screen_size.y + rim) * 0.5, center.z + 0.002),
		Vector3(minf(0.46, outer_w * 0.28), rim * 0.36, 0.004)
	)


static func _mesh_wall_body() -> ArrayMesh:
	return Common.cached_mesh("screen/wall/body", func() -> ArrayMesh:
		var kit := Kit.new()
		# Настенный кронштейн вплотную к стене z = 0.
		kit.paint(Common.STEEL, 0.48, true)
		kit.box(Vector3(0.0, 0.0, 0.011), Vector3(1.72, 0.78, 0.022))
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.62, 0.0, 0.028), Vector3(0.06, 0.88, 0.024))
			kit.box(Vector3(sx * 0.80, 0.34, 0.023), Vector3(0.03, 0.03, 0.006))
			kit.box(Vector3(sx * 0.80, -0.34, 0.023), Vector3(0.03, 0.03, 0.006))
		_draw_monitor(kit, Vector3(0.0, 0.0, 0.098), Vector2(2.40, 1.33), 0.044, 0.064)
		return kit.commit()
	)


static func _mesh_wall_status() -> ArrayMesh:
	return Common.cached_mesh("screen/wall/status", func() -> ArrayMesh:
		var kit := Kit.new()
		Common.status_bar_quad(kit, Vector3(0.96, -0.688, 0.103), Vector2(0.24, 0.012))
		Common.status_icon_quad(kit, Vector3(1.13, -0.688, 0.103), 0.010)
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


static func _mesh_stand_body() -> ArrayMesh:
	return Common.cached_mesh("screen/stand/body", func() -> ArrayMesh:
		var kit := Kit.new()
		# Тяжёлое стальное Н-основание на полу (y = 0).
		kit.paint(Common.STEEL, 0.44, true)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.50, 0.022, 0.0), Vector3(0.075, 0.032, 0.60), 0.006)
			for sz: float in [-1.0, 1.0]:
				kit.paint(Common.INK, 0.7).cylinder(Vector3(sx * 0.50, 0.0, sz * 0.25), Vector3(sx * 0.50, 0.008, sz * 0.25), 0.024, 8)
			kit.paint(Common.STEEL, 0.44, true)
			# Стойки-опоры.
			kit.box(Vector3(sx * 0.34, 0.80, -0.055), Vector3(0.056, 1.54, 0.064), 0.006)
		kit.box(Vector3(0.0, 0.026, -0.055), Vector3(0.96, 0.036, 0.085))
		kit.box(Vector3(0.0, 0.75, -0.055), Vector3(0.68, 0.035, 0.055))
		kit.box(Vector3(0.0, 1.48, -0.055), Vector3(0.84, 0.18, 0.044))
		# Задний кабель-канал.
		kit.paint(Common.DARK, 0.55).box(Vector3(0.0, 0.68, -0.095), Vector3(0.09, 1.24, 0.036))
		# Тёплая дубовая полка для клавиатуры/инструментов.
		kit.paint(Common.OAK, 0.50).box(Vector3(0.0, 0.785, 0.095), Vector3(0.96, 0.028, 0.30), 0.006)
		kit.paint(Common.STEEL, 0.45, true)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.34, 0.745, 0.08), Vector3(0.028, 0.05, 0.24))
		# Экран на стойке (1.36 × 0.74, верх на 1.88 < 1.90).
		_draw_monitor(kit, Vector3(0.0, 1.48, 0.038), Vector2(1.36, 0.74), 0.030, 0.058)
		return kit.commit()
	)


static func _mesh_stand_status() -> ArrayMesh:
	return Common.cached_mesh("screen/stand/status", func() -> ArrayMesh:
		var kit := Kit.new()
		Common.status_bar_quad(kit, Vector3(0.50, 1.095, 0.043), Vector2(0.18, 0.010))
		Common.status_icon_quad(kit, Vector3(0.63, 1.095, 0.043), 0.0085)
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


static func _mesh_desk_body() -> ArrayMesh:
	return Common.cached_mesh("screen/desk/body", func() -> ArrayMesh:
		var kit := Kit.new()
		var top := 0.750
		# Дубовая столешница.
		kit.paint(Common.OAK, 0.48).box(Vector3(0.0, top - 0.016, 0.0), Vector3(1.42, 0.032, 0.74), 0.005)
		# Тёмно-стальные рамы ног и задняя балка.
		kit.paint(Common.DARK, 0.42, true)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.635, 0.365, 0.0), Vector3(0.048, 0.70, 0.048))
			kit.box(Vector3(sx * 0.635, 0.014, 0.0), Vector3(0.056, 0.028, 0.68))
			kit.box(Vector3(sx * 0.635, 0.705, 0.0), Vector3(0.048, 0.026, 0.60))
		kit.box(Vector3(0.0, 0.615, -0.22), Vector3(1.22, 0.11, 0.022))
		# Тумба справа (лицом в +Z).
		kit.paint(Common.SLATE, 0.55).box(Vector3(0.41, 0.32, -0.02), Vector3(0.36, 0.56, 0.50), 0.006)
		for k in 3:
			var y := 0.14 + k * 0.18
			kit.paint(Common.SLATE.lightened(0.08), 0.52).box(Vector3(0.41, y, 0.236), Vector3(0.335, 0.16, 0.014))
			kit.paint(Common.ALUMINUM, 0.34, true).box(Vector3(0.41, y + 0.038, 0.249), Vector3(0.11, 0.012, 0.014))
		# Стойка монитора и экран 0.76 × 0.415.
		var mx := -0.04
		var my := 1.13
		var mz := -0.122
		kit.paint(Common.DARK, 0.40, true)
		kit.box(Vector3(mx, top + 0.008, -0.19), Vector3(0.25, 0.016, 0.19))
		kit.cylinder(Vector3(mx, top + 0.014, -0.22), Vector3(mx, my - 0.02, -0.20), 0.019, 10)
		kit.box(Vector3(mx, my - 0.02, -0.178), Vector3(0.20, 0.16, 0.026))
		_draw_monitor(kit, Vector3(mx, my, mz), Vector2(0.76, 0.415), 0.020, 0.044)
		# Механическая клавиатура (компактная по вершинам, с фирменными оранжевыми акцентами).
		var kb := Vector3(-0.08, top + 0.010, 0.165)
		kit.paint(Common.DARK, 0.52).box(kb, Vector3(0.40, 0.018, 0.135))
		kit.paint(Color(0.68, 0.70, 0.73), 0.6).box(kb + Vector3(0.0, 0.012, 0.0), Vector3(0.37, 0.009, 0.11))
		kit.paint(Common.ORANGE, 0.5).box(kb + Vector3(-0.165, 0.0145, -0.042), Vector3(0.024, 0.008, 0.020))
		kit.box(kb + Vector3(0.155, 0.0145, 0.002), Vector3(0.042, 0.008, 0.020))
		# Коврик, мышь, кружка и блокнот.
		kit.paint(Common.INK, 0.90).box(Vector3(0.24, top + 0.002, 0.165), Vector3(0.20, 0.004, 0.19))
		kit.paint(Common.STEEL, 0.42).box(Vector3(0.24, top + 0.017, 0.165), Vector3(0.058, 0.028, 0.098), 0.010)
		kit.paint(Common.ORANGE, 0.5).box(Vector3(0.24, top + 0.032, 0.145), Vector3(0.008, 0.004, 0.018))
		var mug := Vector3(-0.50, top, 0.10)
		kit.paint(Common.CREAM, 0.34).cylinder(mug, mug + Vector3(0, 0.090, 0), 0.038, 12)
		kit.paint(Color(0.07, 0.035, 0.018), 0.15).cylinder(mug + Vector3(0, 0.0905, 0), mug + Vector3(0, 0.092, 0), 0.034, 12)
		kit.paint(Common.TEAL, 0.65).box(Vector3(-0.49, top + 0.008, 0.25), Vector3(0.14, 0.016, 0.19))
		return kit.commit()
	)


static func _mesh_desk_status() -> ArrayMesh:
	return Common.cached_mesh("screen/desk/status", func() -> ArrayMesh:
		var kit := Kit.new()
		Common.status_bar_quad(kit, Vector3(0.23, 0.913, -0.118), Vector2(0.12, 0.008))
		Common.status_icon_quad(kit, Vector3(0.32, 0.913, -0.118), 0.007)
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)
