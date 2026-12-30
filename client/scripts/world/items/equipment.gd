extends RefCounted
## Одиночная стойка (rack: tall, half) с лампой состояния и шкаф папки (cabinet: shelves, tank) с видимым уровнем.
## Все предметы стоят на полу в начале координат и смотрят лицом в +Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Common := preload("res://scripts/world/items/common.gd")
const ItemNode := preload("res://scripts/world/items/item_node.gd")

const RACK_TALL_FOOT := AABB(Vector3(-0.32, 0.0, -0.46), Vector3(0.64, 2.08, 0.92))
const RACK_TALL_CLEAR := AABB(Vector3(-0.32, 0.0, 0.46), Vector3(0.64, 2.08, 0.90))

const RACK_HALF_FOOT := AABB(Vector3(-0.31, 0.0, -0.36), Vector3(0.62, 1.24, 0.72))
const RACK_HALF_CLEAR := AABB(Vector3(-0.31, 0.0, 0.36), Vector3(0.62, 1.24, 0.85))

const CAB_SHELVES_FOOT := AABB(Vector3(-0.48, 0.0, -0.25), Vector3(0.96, 1.86, 0.50))
const CAB_SHELVES_CLEAR := AABB(Vector3(-0.48, 0.0, 0.25), Vector3(0.96, 1.86, 0.85))

const CAB_TANK_FOOT := AABB(Vector3(-0.42, 0.0, -0.28), Vector3(0.84, 1.88, 0.56))
const CAB_TANK_CLEAR := AABB(Vector3(-0.42, 0.0, 0.28), Vector3(0.84, 1.88, 0.85))

const SHELF_TIERS := 6
const SHELF_SLOTS := 12


static func footprint(kind: String, look: String) -> AABB:
	if kind == "rack":
		return RACK_TALL_FOOT if look == "tall" else (RACK_HALF_FOOT if look == "half" else AABB())
	if kind == "cabinet":
		return CAB_SHELVES_FOOT if look == "shelves" else (CAB_TANK_FOOT if look == "tank" else AABB())
	return AABB()


static func clearance(kind: String, look: String) -> AABB:
	if kind == "rack":
		return RACK_TALL_CLEAR if look == "tall" else (RACK_HALF_CLEAR if look == "half" else AABB())
	if kind == "cabinet":
		return CAB_SHELVES_CLEAR if look == "shelves" else (CAB_TANK_CLEAR if look == "tank" else AABB())
	return AABB()


static func build(kind: String, look: String) -> Node3D:
	if kind == "rack":
		return _build_rack(look == "half") if look in ["tall", "half"] else null
	if kind == "cabinet":
		if look == "shelves":
			return _build_cabinet_shelves()
		if look == "tank":
			return _build_cabinet_tank()
	return null


# --- СТОЙКА (rack: tall / half) ---

static func _build_rack(half: bool) -> Node3D:
	var look := "half" if half else "tall"
	var root := ItemNode.new()
	root.name = "RackHalf" if half else "RackTall"
	var body := Common.mesh_node("Shape", _mesh_rack_body(half), false)
	root.add_child(body)
	var shadow := Common.shadow_proxy(Vector3(0.0, 0.56 if half else 0.99, 0.0), Vector3(0.58, 1.08, 0.68) if half else Vector3(0.60, 1.92, 0.88))
	root.add_child(shadow)
	var status := Common.mesh_node("Status", _mesh_rack_status(half), false)
	root.add_child(status)
	var beacon := Common.mesh_node("Beacon", _mesh_rack_beacon(half), false)
	root.add_child(beacon)

	var z_lbl := (0.354 if half else 0.454)
	var y_top := (1.035 if half else 1.885)
	var y_state := (0.985 if half else 1.832)

	var title_lbl := Common.make_label("TitleLabel", "Стойка", 34, Color(0.93, 0.96, 1.0), 0.00080, HORIZONTAL_ALIGNMENT_LEFT, 9.0)
	title_lbl.position = Vector3(-0.155, y_top, z_lbl)
	Common.set_fitted_text(title_lbl, "Стойка", 0.39)
	root.add_child(title_lbl)

	var state_lbl := Common.make_label("StateLabel", Common.STATE_TEXT[Common.STATE_UNKNOWN], 30, Common.STATE_TONE[Common.STATE_UNKNOWN], 0.00078, HORIZONTAL_ALIGNMENT_LEFT, 9.0)
	state_lbl.position = Vector3(-0.155, y_state, z_lbl)
	root.add_child(state_lbl)

	var foot := RACK_HALF_FOOT if half else RACK_TALL_FOOT
	root.configure("rack", look, [foot])
	root.bind_handlers(
		func(st: String, is_fresh: bool) -> void:
			var tone := Common.state_color(st, is_fresh)
			body.set_instance_shader_parameter("power", 1.0 if st == "running" else 0.0)
			body.set_instance_shader_parameter("fresh", 1.0 if is_fresh else 0.25)
			body.set_instance_shader_parameter("accent", tone)
			status.set_instance_shader_parameter("state", Common.state_index(st))
			status.set_instance_shader_parameter("stale", 0.0 if is_fresh else 1.0)
			beacon.set_instance_shader_parameter("state", Common.state_index(st))
			beacon.set_instance_shader_parameter("stale", 0.0 if is_fresh else 1.0)
			Common.set_fitted_text(state_lbl, Common.state_caption(st, is_fresh), 0.39)
			state_lbl.modulate = tone,
		Callable(),
		func(target_name: String, _action: String) -> void:
			Common.set_fitted_text(title_lbl, target_name if not target_name.is_empty() else "Стойка", 0.39)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	root.bind_graphics(func(s: Dictionary) -> void:
		var r := Common.label_range(9.0, s)
		title_lbl.visibility_range_end = r
		state_lbl.visibility_range_end = r
		shadow.visible = bool(s.get("shadows", false))
	)
	return root


static func _mesh_rack_body(half: bool) -> ArrayMesh:
	var key := "rack/%s/body" % ("half" if half else "tall")
	return Common.cached_mesh(key, func() -> ArrayMesh:
		var kit := Kit.new()
		var w := 0.60 if half else 0.62
		var h := 1.12 if half else 1.96
		var d := 0.70 if half else 0.90
		var f := d * 0.5
		var rail_z := f - 0.036

		# Опорные ножки на полу y = 0.
		kit.paint(Common.INK, 0.75)
		for sx: float in [-1.0, 1.0]:
			for sz: float in [-1.0, 1.0]:
				kit.cylinder(Vector3(sx * (w * 0.5 - 0.055), 0.0, sz * (f - 0.065)), Vector3(sx * (w * 0.5 - 0.055), 0.032, sz * (f - 0.065)), 0.022, 8)

		# Несущий каркас стойки.
		kit.paint(Common.DARK, 0.44, true)
		kit.box(Vector3(0.0, 0.052, 0.0), Vector3(w, 0.044, d), 0.004)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * (w * 0.5 - 0.024), h * 0.5 + 0.015, f - 0.026), Vector3(0.048, h - 0.03, 0.052), 0.005)
			kit.box(Vector3(sx * (w * 0.5 - 0.024), h * 0.5 + 0.015, -f + 0.026), Vector3(0.048, h - 0.03, 0.052))
			kit.box(Vector3(sx * (w * 0.5 - 0.010), h * 0.5 + 0.015, 0.0), Vector3(0.016, h - 0.08, d - 0.10))
		# Перфорированные боковые вставки и задняя дверь.
		kit.paint(Common.STEEL, 0.52, true, Kit.PERFORATED)
		kit.box(Vector3(0.0, h * 0.5 + 0.01, -f + 0.014), Vector3(w - 0.09, h - 0.12, 0.014))
		# Верхняя крышка (у компактной стойки — тёплый дуб, у высокой — сталь с дубовой окантовкой).
		if half:
			kit.paint(Common.OAK, 0.48).box(Vector3(0.0, h - 0.016, 0.0), Vector3(w, 0.032, d), 0.006)
		else:
			kit.paint(Common.DARK, 0.42, true).box(Vector3(0.0, h - 0.016, 0.0), Vector3(w, 0.032, d), 0.005)
			kit.paint(Common.OAK, 0.50).box(Vector3(0.0, h - 0.038, 0.0), Vector3(w + 0.004, 0.014, d - 0.04))

		# Цоколь верхней лампы состояния (Beacon сидит сверху).
		var beacon_z := f - 0.13
		kit.paint(Common.STEEL, 0.38, true).cylinder(Vector3(0.0, h, beacon_z), Vector3(0.0, h + 0.022, beacon_z), 0.064, 14)
		kit.paint(Common.DARK, 0.45, true).cylinder(Vector3(0.0, h + 0.094, beacon_z), Vector3(0.0, h + 0.106, beacon_z), 0.056, 14)

		# Монтажные рейки 19" на лицевой стороне (+Z).
		kit.paint(Common.ALUMINUM * 0.65, 0.42, true, Kit.HOLES)
		var bay_top := h - 0.16
		var bay_h := bay_top - 0.09
		for sx: float in [-1.0, 1.0]:
			Common.front_quad(kit, Vector3(sx * 0.236, 0.09 + bay_h * 0.5, rail_z), Vector2(0.028, bay_h), [
				Vector2(0, 0), Vector2(0, bay_h / 0.044), Vector2(1, bay_h / 0.044), Vector2(1, 0)
			])
		# Тёмная внутренняя стенка за блоками.
		kit.paint(Common.INK, 0.85).box(Vector3(0.0, 0.09 + bay_h * 0.5, rail_z - 0.04), Vector3(0.45, bay_h, 0.04))

		# Наполнение стойки модулями (лицом в +Z).
		var y := 0.105
		# 1. Блок питания с жалюзи.
		_rack_unit_box(kit, y, 0.13, rail_z, Common.DARK)
		kit.paint(Common.STEEL, 0.55, false, Kit.LOUVER)
		Common.front_quad(kit, Vector3(-0.11, y + 0.065, rail_z + 0.019), Vector2(0.16, 0.09))
		Common.front_quad(kit, Vector3(0.12, y + 0.065, rail_z + 0.019), Vector2(0.14, 0.09))
		_front_led(kit, Vector3(0.0, y + 0.08, rail_z + 0.020), Color(0.18, 0.95, 0.48), 0.0, 0.1)
		_front_led(kit, Vector3(0.022, y + 0.08, rail_z + 0.020), Color(0.24, 0.65, 1.0), 1.8, 0.4)
		y += 0.145

		# 2. Дисковые корзины (4 колонки × 2 ряда).
		var storage_rows := 2 if half else 3
		for r in storage_rows:
			_rack_unit_box(kit, y, 0.095, rail_z, Common.STEEL * 0.72)
			for col in 4:
				var bx := -0.156 + col * 0.104
				kit.paint(Common.DARK, 0.48).box(Vector3(bx, y + 0.047, rail_z + 0.018), Vector3(0.094, 0.072, 0.012))
				kit.paint(Common.STEEL, 0.5, true, Kit.PERFORATED)
				Common.front_quad(kit, Vector3(bx - 0.012, y + 0.047, rail_z + 0.026), Vector2(0.056, 0.054))
				kit.paint(Color.WHITE, 0.42, false, Kit.PLAIN, 0.85).box(Vector3(bx + 0.026, y + 0.047, rail_z + 0.025), Vector3(0.016, 0.036, 0.006))
				_front_led(kit, Vector3(bx + 0.040, y + 0.064, rail_z + 0.026), Color(0.18, 0.98, 0.48), 1.4 + col * 0.5, float(col + r) * 0.19)
			y += 0.105

		# 3. Вентиляторный блок (лопасти крутятся только при power = 1.0).
		_rack_unit_box(kit, y, 0.175, rail_z, Common.DARK)
		kit.paint(Common.DARK, 0.5, false, Kit.FAN)
		for col in 4:
			var fx := -0.15 + col * 0.10
			for row in 2:
				var fy := y + 0.048 + row * 0.080
				Common.front_quad(kit, Vector3(fx, fy, rail_z + 0.020), Vector2(0.070, 0.070), [
					Vector2(-1, -1), Vector2(-1, 1), Vector2(1, 1), Vector2(1, -1)
				])
		y += 0.190

		# 4. Коммутатор с портами и патч-панелью.
		_rack_unit_box(kit, y, 0.068, rail_z, Common.STEEL * 0.8)
		kit.paint(Common.ALUMINUM * 0.85, 0.38, true, Kit.PORTS)
		for grp in 3:
			Common.front_quad(kit, Vector3(-0.12 + grp * 0.11, y + 0.034, rail_z + 0.020), Vector2(0.092, 0.034), [
				Vector2(0, 0), Vector2(0, 2), Vector2(6, 2), Vector2(6, 0)
			])
		for k in 6:
			_front_led(kit, Vector3(-0.15 + k * 0.056, y + 0.058, rail_z + 0.020), Color(0.20, 0.96, 0.50), 2.2 + k * 0.4, k * 0.17)
		y += 0.080

		# Дополнительные вычислительные модули для высокой стойки.
		if not half:
			for k in 5:
				if y + 0.12 > bay_top - 0.02:
					break
				_rack_unit_box(kit, y, 0.11, rail_z, Common.DARK if k % 2 == 0 else Common.STEEL * 0.72)
				kit.paint(Common.STEEL, 0.48, true, Kit.SLOTS)
				Common.front_quad(kit, Vector3(0.04, y + 0.055, rail_z + 0.020), Vector2(0.29, 0.068))
				kit.paint(Color.WHITE, 0.42, false, Kit.PLAIN, 0.9).box(Vector3(-0.165, y + 0.055, rail_z + 0.021), Vector3(0.072, 0.074, 0.008))
				_front_led(kit, Vector3(-0.165, y + 0.074, rail_z + 0.027), Color(0.18, 0.98, 0.48), 0.0, k * 0.13)
				_front_led(kit, Vector3(-0.142, y + 0.074, rail_z + 0.027), Color(0.24, 0.65, 1.0), 2.0 + k * 0.3, k * 0.27)
				y += 0.128

		# Верхняя матовая табличка состояния (+Z).
		kit.paint(Color(0.018, 0.022, 0.028), 0.85).box(Vector3(0.0, h - 0.105, f - 0.004), Vector3(w - 0.08, 0.125, 0.012), 0.003)
		return kit.commit()
	)


static func _rack_unit_box(kit: Kit, y: float, unit_h: float, rail_z: float, color: Color) -> void:
	kit.paint(color, 0.48, true).box(Vector3(0.0, y + unit_h * 0.5, rail_z), Vector3(0.45, unit_h - 0.004, 0.032))
	kit.paint(Common.ALUMINUM * 0.7, 0.36, true)
	for sx: float in [-1.0, 1.0]:
		kit.box(Vector3(sx * 0.236, y + unit_h * 0.5, rail_z + 0.008), Vector3(0.018, unit_h - 0.006, 0.006))


static func _front_led(kit: Kit, center: Vector3, color: Color, rate: float, phase: float) -> void:
	kit.paint(color, 1.0, false, Kit.LED)
	var uv := Vector2(phase, rate)
	Common.front_quad(kit, center, Vector2(0.008, 0.005), [uv, uv, uv, uv])


static func _mesh_rack_status(half: bool) -> ArrayMesh:
	var key := "rack/%s/status" % ("half" if half else "tall")
	return Common.cached_mesh(key, func() -> ArrayMesh:
		var kit := Kit.new()
		var w := 0.60 if half else 0.62
		var h := 1.12 if half else 1.96
		var f := (0.70 if half else 0.90) * 0.5
		# Вертикальная полоса состояния слева на передней стойке (+Z).
		Common.status_bar_quad(kit, Vector3(-(w * 0.5 - 0.024), h * 0.5, f + 0.003), Vector2(0.014, h - 0.16))
		# Геометрический значок состояния рядом с текстом на верхней табличке.
		var y_icon := 1.010 if half else 1.858
		Common.status_icon_quad(kit, Vector3(-0.200, y_icon, f + 0.004), 0.022)
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


## Лампа состояния сверху стойки: цилиндрический маяк, использующий status.gdshader.
static func _mesh_rack_beacon(half: bool) -> ArrayMesh:
	var key := "rack/%s/beacon" % ("half" if half else "tall")
	return Common.cached_mesh(key, func() -> ArrayMesh:
		var kit := Kit.new()
		var h := 1.12 if half else 1.96
		var f := (0.70 if half else 0.90) * 0.5
		var c := Vector3(0.0, h + 0.022, f - 0.13)
		var r := 0.052
		var bh := 0.072
		var sides := 14
		# Полоса маяка (COLOR.r = 0, UV.y вдоль высоты): светится цветом и рисунком состояния со всех сторон.
		kit.paint(Color.BLACK)
		for k in sides:
			var a0 := TAU * k / sides
			var a1 := TAU * (k + 1) / sides
			var n0 := Vector3(cos(a0), 0.0, sin(a0))
			var n1 := Vector3(cos(a1), 0.0, sin(a1))
			var nm := (n0 + n1).normalized()
			var p0 := c + n0 * r
			var p1 := c + n1 * r
			var p2 := p1 + Vector3(0.0, bh, 0.0)
			var p3 := p0 + Vector3(0.0, bh, 0.0)
			var u0 := float(k) / sides
			var u1 := float(k + 1) / sides
			kit.quad(p0, p3, p2, p1, nm, [
				Vector2(u0, 0.0), Vector2(u0, bh * 3.0), Vector2(u1, bh * 3.0), Vector2(u1, 0.0)
			])
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


# --- ШКАФ ДЛЯ ПАПКИ (cabinet: shelves / tank) ---

static func _build_cabinet_shelves() -> Node3D:
	var root := ItemNode.new()
	root.name = "CabinetShelves"
	var body := Common.mesh_node("Shape", _mesh_cabinet_shelves_body(), false)
	root.add_child(body)
	var shadow := Common.shadow_proxy(Vector3(0.0, 0.92, 0.0), Vector3(0.92, 1.80, 0.44))
	root.add_child(shadow)
	var status := Common.mesh_node("Status", _mesh_cabinet_shelves_status(), false)
	root.add_child(status)

	# 12 отдельных полочных секций с общим мешем (Forward+ объединяет одинаковые меши в один вызов).
	var slot_mesh := _mesh_shelf_cluster()
	var slots: Array[MeshInstance3D] = []
	for tier in SHELF_TIERS:
		var shelf_y := 0.120 + tier * 0.240
		for half_idx in 2:
			var slot := Common.mesh_node("Fill%d" % (tier * 2 + half_idx), slot_mesh, false)
			slot.position = Vector3(-0.22 if half_idx == 0 else 0.12, shelf_y, 0.01)
			slot.visible = false
			root.add_child(slot)
			slots.append(slot)

	# Наружная светящаяся шкала заполнения на правой передней стойке.
	var gauge := Common.mesh_node("GaugeBar", Common.unit_glow_bar(), false)
	gauge.position = Vector3(0.390, 0.125, 0.232)
	gauge.scale = Vector3(0.036, 0.001, 0.014)
	gauge.visible = false
	root.add_child(gauge)

	var title_lbl := Common.make_label("TitleLabel", "Папка", 40, Color(0.95, 0.97, 1.0), 0.00090, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	title_lbl.position = Vector3(-0.33, 1.750, 0.246)
	Common.set_fitted_text(title_lbl, "Папка", 0.68)
	root.add_child(title_lbl)

	var level_lbl := Common.make_label("LevelLabel", "НЕТ ДАННЫХ", 34, Common.STATE_TONE[Common.STATE_UNKNOWN], 0.00086, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	level_lbl.position = Vector3(-0.33, 1.682, 0.246)
	root.add_child(level_lbl)

	var update := func() -> void:
		var has_lvl := root.level >= 0.0
		var count := int(roundi(root.level * SHELF_SLOTS)) if has_lvl else 0
		if has_lvl and root.level > 0.01 and count == 0:
			count = 1
		var tone := Common.level_color(root.level, root.fresh)
		for i in slots.size():
			slots[i].visible = i < count
			slots[i].set_instance_shader_parameter("accent", tone)
		gauge.visible = has_lvl and root.level > 0.005
		if gauge.visible:
			gauge.scale = Vector3(0.036, maxf(0.015, root.level * 1.41), 0.014)
			gauge.set_instance_shader_parameter("accent", tone)
		status.set_instance_shader_parameter("state", Common.state_index(root.state))
		status.set_instance_shader_parameter("stale", 0.0 if root.fresh else 1.0)
		var txt: String
		if has_lvl:
			txt = ("%sЗАПОЛНЕНО %d %%" % ["" if root.fresh else "УСТАРЕЛО · ", roundi(root.level * 100.0)])
			level_lbl.modulate = tone
		else:
			txt = Common.state_caption(root.state, root.fresh)
			level_lbl.modulate = Common.state_color(root.state, root.fresh)
		Common.set_fitted_text(level_lbl, txt, 0.68)

	root.configure("cabinet", "shelves", [CAB_SHELVES_FOOT])
	root.bind_handlers(
		func(_st: String, _is_fresh: bool) -> void: update.call(),
		func(_part: float) -> void: update.call(),
		func(target_name: String, _action: String) -> void:
			Common.set_fitted_text(title_lbl, target_name if not target_name.is_empty() else "Папка", 0.68)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	root.show_level(-1.0)
	root.bind_graphics(func(s: Dictionary) -> void:
		var r := Common.label_range(10.0, s)
		title_lbl.visibility_range_end = r
		level_lbl.visibility_range_end = r
		shadow.visible = bool(s.get("shadows", false))
	)
	return root


static func _mesh_cabinet_shelves_body() -> ArrayMesh:
	return Common.cached_mesh("cabinet/shelves/body", func() -> ArrayMesh:
		var kit := Kit.new()
		# Каркас: тёплый дуб + тёмно-стальные стойки и задняя стенка (0.94 × 1.84 × 0.48).
		kit.paint(Common.DARK, 0.46, true)
		kit.box(Vector3(0.0, 0.045, 0.0), Vector3(0.94, 0.09, 0.46), 0.004)
		kit.box(Vector3(0.0, 0.96, -0.225), Vector3(0.92, 1.74, 0.022))
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.450, 0.96, 0.0), Vector3(0.040, 1.74, 0.46), 0.005)
		# Вертикальная стойка-разделитель перед наружной шкалой уровня справа.
		kit.box(Vector3(0.320, 0.84, 0.0), Vector3(0.026, 1.48, 0.44))
		# Внутренний дубовый верх и 6 полок.
		kit.paint(Common.OAK, 0.50)
		kit.box(Vector3(0.0, 1.825, 0.0), Vector3(0.95, 0.032, 0.48), 0.006)
		for tier in SHELF_TIERS:
			var y := 0.105 + tier * 0.240
			kit.box(Vector3(-0.06, y, 0.01), Vector3(0.74, 0.024, 0.42))
		# Ниша шкалы заполнения справа (+Z) с делениями 0 / 25 / 50 / 75 / 100 %.
		kit.paint(Common.INK, 0.80).box(Vector3(0.390, 0.830, 0.218), Vector3(0.066, 1.44, 0.016))
		kit.paint(Common.ALUMINUM, 0.35, true)
		for k in 5:
			var ty := 0.125 + k * (1.41 * 0.25)
			kit.box(Vector3(0.354, ty, 0.233), Vector3(0.018, 0.006, 0.008))
			kit.box(Vector3(0.426, ty, 0.233), Vector3(0.018, 0.006, 0.008))
		# Верхняя табличка (y: 1.62..1.80).
		kit.paint(Color(0.018, 0.022, 0.028), 0.85).box(Vector3(0.0, 1.715, 0.232), Vector3(0.84, 0.165, 0.018), 0.004)
		return kit.commit()
	)


static func _mesh_cabinet_shelves_status() -> ArrayMesh:
	return Common.cached_mesh("cabinet/shelves/status", func() -> ArrayMesh:
		var kit := Kit.new()
		Common.status_icon_quad(kit, Vector3(-0.382, 1.715, 0.244), 0.024)
		Common.status_bar_quad(kit, Vector3(-0.448, 0.83, 0.235), Vector2(0.012, 1.44))
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


## Общий меш половины полки (3 архивных короба/папки с акцентной полосой).
static func _mesh_shelf_cluster() -> ArrayMesh:
	return Common.cached_mesh("cabinet/shelves/cluster", func() -> ArrayMesh:
		var kit := Kit.new()
		var widths := [0.098, 0.104, 0.096]
		var heights := [0.175, 0.192, 0.162]
		var tones := [Common.SLATE, Common.WALNUT, Common.STEEL.lightened(0.06)]
		var x := -0.106
		for k in 3:
			var bw: float = widths[k]
			var bh: float = heights[k]
			var cx := x + bw * 0.5
			kit.paint(tones[k], 0.65).box(Vector3(cx, bh * 0.5, 0.0), Vector3(bw - 0.008, bh, 0.34))
			# Цветная метка уровня на корешке (+Z).
			kit.paint(Color.WHITE, 0.36, false, Kit.GLOW, 1.0).box(Vector3(cx, bh * 0.72, 0.173), Vector3(bw - 0.028, 0.022, 0.006))
			# Металлическая скоба на корешке.
			kit.paint(Common.ALUMINUM, 0.35, true).box(Vector3(cx, bh * 0.32, 0.173), Vector3(0.036, 0.012, 0.006))
			x += bw + 0.006
		return kit.commit()
	)


static func _build_cabinet_tank() -> Node3D:
	var root := ItemNode.new()
	root.name = "CabinetTank"
	var body := Common.mesh_node("Shape", _mesh_cabinet_tank_body(), false)
	root.add_child(body)
	var shadow := Common.shadow_proxy(Vector3(0.0, 0.90, 0.0), Vector3(0.76, 1.72, 0.48))
	root.add_child(shadow)
	var status := Common.mesh_node("Status", _mesh_cabinet_tank_status(), false)
	root.add_child(status)

	# Уровень внутри смотровой камеры (отдельные узлы — не пересоздают меш).
	var fluid := Common.mesh_node("Fluid", _mesh_tank_fluid(), false)
	fluid.position = Vector3(0.0, 0.22, 0.04)
	fluid.scale = Vector3(1.0, 0.001, 1.0)
	fluid.visible = false
	root.add_child(fluid)

	var meniscus := Common.mesh_node("Meniscus", _mesh_tank_meniscus(), false)
	meniscus.position = Vector3(0.0, 0.22, 0.04)
	meniscus.visible = false
	root.add_child(meniscus)

	var title_lbl := Common.make_label("TitleLabel", "Папка", 40, Color(0.95, 0.97, 1.0), 0.00090, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	title_lbl.position = Vector3(-0.25, 1.662, 0.266)
	Common.set_fitted_text(title_lbl, "Папка", 0.56)
	root.add_child(title_lbl)

	var level_lbl := Common.make_label("LevelLabel", "НЕТ ДАННЫХ", 34, Common.STATE_TONE[Common.STATE_UNKNOWN], 0.00086, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	level_lbl.position = Vector3(-0.25, 1.592, 0.266)
	root.add_child(level_lbl)

	var update := func() -> void:
		var has_lvl := root.level >= 0.0
		var tone := Common.level_color(root.level, root.fresh)
		fluid.visible = has_lvl and root.level > 0.005
		meniscus.visible = fluid.visible
		if fluid.visible:
			var fh := maxf(0.018, root.level * 1.18)
			fluid.scale = Vector3(1.0, fh, 1.0)
			fluid.set_instance_shader_parameter("accent", tone)
			meniscus.position.y = 0.22 + fh
			meniscus.set_instance_shader_parameter("accent", tone.lightened(0.22))
		status.set_instance_shader_parameter("state", Common.state_index(root.state))
		status.set_instance_shader_parameter("stale", 0.0 if root.fresh else 1.0)
		var txt: String
		if has_lvl:
			txt = ("%sЗАПОЛНЕНО %d %%" % ["" if root.fresh else "УСТАРЕЛО · ", roundi(root.level * 100.0)])
			level_lbl.modulate = tone
		else:
			txt = Common.state_caption(root.state, root.fresh)
			level_lbl.modulate = Common.state_color(root.state, root.fresh)
		Common.set_fitted_text(level_lbl, txt, 0.56)

	root.configure("cabinet", "tank", [CAB_TANK_FOOT])
	root.bind_handlers(
		func(_st: String, _is_fresh: bool) -> void: update.call(),
		func(_part: float) -> void: update.call(),
		func(target_name: String, _action: String) -> void:
			Common.set_fitted_text(title_lbl, target_name if not target_name.is_empty() else "Папка", 0.56)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	root.show_level(-1.0)
	root.bind_graphics(func(s: Dictionary) -> void:
		var r := Common.label_range(10.0, s)
		title_lbl.visibility_range_end = r
		level_lbl.visibility_range_end = r
		shadow.visible = bool(s.get("shadows", false))
	)
	return root


static func _mesh_cabinet_tank_body() -> ArrayMesh:
	return Common.cached_mesh("cabinet/tank/body", func() -> ArrayMesh:
		var kit := Kit.new()
		# Дубовый цоколь на полу (y = 0..0.11).
		kit.paint(Common.OAK, 0.50).box(Vector3(0.0, 0.055, 0.0), Vector3(0.82, 0.11, 0.54), 0.008)
		# Тёмно-стальной силовой корпус вокруг смотровой шахты.
		kit.paint(Common.DARK, 0.44, true)
		kit.box(Vector3(0.0, 0.16, 0.0), Vector3(0.78, 0.10, 0.50), 0.006)
		kit.box(Vector3(0.0, 1.61, 0.0), Vector3(0.78, 0.28, 0.50), 0.008)
		kit.box(Vector3(0.0, 0.84, -0.17), Vector3(0.76, 1.32, 0.16), 0.006)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.325, 0.84, 0.04), Vector3(0.13, 1.32, 0.42), 0.006)
		# Тёмная внутренняя стенка камеры за уровнем.
		kit.paint(Common.INK, 0.85).box(Vector3(0.0, 0.81, -0.075), Vector3(0.50, 1.24, 0.03))
		# Защитные горизонтальные рёбра и калиброванные отметки уровня 0..100 %.
		kit.paint(Common.STEEL, 0.38, true)
		for y_bar: float in [0.515, 0.810, 1.105]:
			kit.box(Vector3(0.0, y_bar, 0.246), Vector3(0.56, 0.018, 0.016))
		kit.paint(Common.BRASS, 0.34, true)
		for k in 5:
			var ty := 0.22 + k * (1.18 * 0.25)
			for sx: float in [-1.0, 1.0]:
				kit.box(Vector3(sx * 0.275, ty, 0.254), Vector3(0.042, 0.008, 0.008))
		# Верхний коллектор с латунными фитингами и вентилем (y: 1.75..1.87).
		kit.paint(Common.COPPER, 0.32, true)
		for sx: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * 0.20, 1.74, -0.04), Vector3(sx * 0.20, 1.83, -0.04), 0.032, 10)
		kit.cylinder(Vector3(-0.22, 1.82, -0.04), Vector3(0.22, 1.82, -0.04), 0.026, 10)
		kit.paint(Common.ORANGE, 0.45).cylinder(Vector3(0.0, 1.84, -0.04), Vector3(0.0, 1.868, -0.04), 0.070, 14)
		# Верхняя табличка (+Z).
		kit.paint(Color(0.018, 0.022, 0.028), 0.85).box(Vector3(0.0, 1.625, 0.252), Vector3(0.70, 0.18, 0.018), 0.004)
		return kit.commit()
	)


static func _mesh_cabinet_tank_status() -> ArrayMesh:
	return Common.cached_mesh("cabinet/tank/status", func() -> ArrayMesh:
		var kit := Kit.new()
		Common.status_icon_quad(kit, Vector3(-0.305, 1.625, 0.264), 0.024)
		Common.status_bar_quad(kit, Vector3(-0.365, 0.84, 0.255), Vector2(0.014, 1.24))
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


static func _mesh_tank_fluid() -> ArrayMesh:
	return Common.cached_mesh("cabinet/tank/fluid", func() -> ArrayMesh:
		var kit := Kit.new()
		# Столб высотой 1.0 от y = 0 до y = 1 (мягкое свечение, чтобы сохранялся объём и фаски).
		kit.paint(Color.WHITE, 0.14, false, Kit.GLOW, 1.0).box(Vector3(0.0, 0.5, 0.0), Vector3(0.46, 1.0, 0.26), 0.022)
		return kit.commit()
	)


static func _mesh_tank_meniscus() -> ArrayMesh:
	return Common.cached_mesh("cabinet/tank/meniscus", func() -> ArrayMesh:
		var kit := Kit.new()
		kit.paint(Color.WHITE, 0.55, false, Kit.GLOW, 1.0).box(Vector3(0.0, 0.0, 0.0), Vector3(0.472, 0.020, 0.272))
		return kit.commit()
	)
