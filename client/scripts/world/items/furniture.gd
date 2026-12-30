extends RefCounted
## Мебель комнаты без привязки к источникам (table, chair, sofa, plant, lamp, divider)
## и нейтральный запасной куб для незнакомых kind/look.
## Все предметы стоят на полу (y = 0 под серединой) и смотрят лицом в +Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Common := preload("res://scripts/world/items/common.gd")
const ItemNode := preload("res://scripts/world/items/item_node.gd")

const FOOTPRINTS := {
	"table/work": AABB(Vector3(-0.70, 0.0, -0.38), Vector3(1.40, 0.74, 0.76)),
	"table/round": AABB(Vector3(-0.45, 0.0, -0.45), Vector3(0.90, 0.74, 0.90)),
	"chair/wood": AABB(Vector3(-0.24, 0.0, -0.25), Vector3(0.48, 0.86, 0.50)),
	"chair/office": AABB(Vector3(-0.30, 0.0, -0.30), Vector3(0.60, 0.98, 0.60)),
	"sofa/double": AABB(Vector3(-0.83, 0.0, -0.44), Vector3(1.66, 0.86, 0.88)),
	"sofa/armchair": AABB(Vector3(-0.47, 0.0, -0.44), Vector3(0.94, 0.86, 0.88)),
	"plant/tall": AABB(Vector3(-0.33, 0.0, -0.33), Vector3(0.66, 1.62, 0.66)),
	"plant/pot": AABB(Vector3(-0.25, 0.0, -0.25), Vector3(0.50, 0.78, 0.50)),
	"lamp/floor": AABB(Vector3(-0.22, 0.0, -0.22), Vector3(0.44, 1.68, 0.44)),
	"lamp/arch": AABB(Vector3(-0.23, 0.0, -0.38), Vector3(0.46, 1.94, 0.76)),
	"divider/slats": AABB(Vector3(-0.75, 0.0, -0.17), Vector3(1.50, 1.96, 0.34)),
	"divider/panel": AABB(Vector3(-0.75, 0.0, -0.17), Vector3(1.50, 1.72, 0.34)),
}

const CLEARANCES := {
	"table/work": AABB(Vector3(-0.70, 0.0, 0.38), Vector3(1.40, 1.80, 0.65)),
	"table/round": AABB(Vector3(-0.45, 0.0, 0.45), Vector3(0.90, 1.80, 0.60)),
	"chair/wood": AABB(Vector3(-0.24, 0.0, 0.25), Vector3(0.48, 1.80, 0.55)),
	"chair/office": AABB(Vector3(-0.30, 0.0, 0.30), Vector3(0.60, 1.80, 0.60)),
	"sofa/double": AABB(Vector3(-0.83, 0.0, 0.44), Vector3(1.66, 1.80, 0.70)),
	"sofa/armchair": AABB(Vector3(-0.47, 0.0, 0.44), Vector3(0.94, 1.80, 0.70)),
	"plant/tall": AABB(Vector3(-0.33, 0.0, 0.33), Vector3(0.66, 1.62, 0.25)),
	"plant/pot": AABB(Vector3(-0.25, 0.0, 0.25), Vector3(0.50, 0.78, 0.25)),
	"lamp/floor": AABB(Vector3(-0.22, 0.0, 0.22), Vector3(0.44, 1.68, 0.25)),
	"lamp/arch": AABB(Vector3(-0.23, 0.0, 0.38), Vector3(0.46, 1.94, 0.30)),
	"divider/slats": AABB(Vector3(-0.75, 0.0, 0.17), Vector3(1.50, 1.96, 0.25)),
	"divider/panel": AABB(Vector3(-0.75, 0.0, 0.17), Vector3(1.50, 1.72, 0.25)),
}

const UNKNOWN_FOOT := AABB(Vector3(-0.40, 0.0, -0.40), Vector3(0.80, 0.80, 0.80))
const UNKNOWN_CLEAR := AABB(Vector3(-0.40, 0.0, 0.40), Vector3(0.80, 0.80, 0.50))


static func footprint(kind: String, look: String) -> AABB:
	var key := "%s/%s" % [kind, look]
	return FOOTPRINTS.get(key, AABB())


static func clearance(kind: String, look: String) -> AABB:
	var key := "%s/%s" % [kind, look]
	return CLEARANCES.get(key, AABB())


const SHADOW_PROXIES := {
	"sofa/double": [Vector3(0.0, 0.36, -0.02), Vector3(1.54, 0.58, 0.76)],
	"sofa/armchair": [Vector3(0.0, 0.36, -0.02), Vector3(0.82, 0.58, 0.76)],
	"divider/slats": [Vector3(0.0, 0.99, 0.0), Vector3(1.44, 1.90, 0.05)],
	"divider/panel": [Vector3(0.0, 0.87, 0.0), Vector3(1.44, 1.66, 0.05)],
	"plant/pot": [Vector3(0.0, 0.17, 0.0), Vector3(0.38, 0.32, 0.38)],
}


static func build(kind: String, look: String) -> Node3D:
	var key := "%s/%s" % [kind, look]
	if not FOOTPRINTS.has(key):
		return null
	var root := ItemNode.new()
	root.name = "%s_%s" % [kind.capitalize(), look.capitalize()]
	var mesh := _mesh_for(key)
	var has_proxy := SHADOW_PROXIES.has(key)
	var cast_real := (kind != "lamp") and not has_proxy
	root.add_child(Common.mesh_node("Shape", mesh, cast_real))

	var shadow: MeshInstance3D = null
	if has_proxy:
		var sp: Array = SHADOW_PROXIES[key]
		shadow = Common.shadow_proxy(sp[0], sp[1])
		root.add_child(shadow)

	# Мягкий тёплый свет без карт теней у торшеров.
	var glow_light: OmniLight3D = null
	if kind == "lamp":
		glow_light = OmniLight3D.new()
		glow_light.name = "WarmGlow"
		glow_light.position = Vector3(0.0, 1.46, 0.0) if look == "floor" else Vector3(0.0, 1.56, 0.20)
		glow_light.light_color = Common.WARM
		glow_light.light_energy = 0.72
		glow_light.light_specular = 0.25
		glow_light.omni_range = 3.4
		glow_light.shadow_enabled = false
		glow_light.distance_fade_enabled = true
		glow_light.distance_fade_begin = 9.0
		glow_light.distance_fade_length = 3.0
		root.add_child(glow_light)

	var foot: AABB = FOOTPRINTS[key]
	var solids: Array[AABB] = _solids_for(key, foot)
	root.configure(kind, look, solids, [], null, _seats_for(key))
	if glow_light != null or shadow != null:
		root.bind_graphics(func(s: Dictionary) -> void:
			if glow_light != null:
				glow_light.visible = bool(s.get("glow", true))
			if shadow != null:
				shadow.visible = bool(s.get("shadows", false))
		)
	return root


static func build_unknown() -> Node3D:
	var root := ItemNode.new()
	root.name = "UnknownItem"
	root.add_child(Common.mesh_node("Shape", _mesh_unknown()))
	var front_lbl := Common.make_label("LabelFront", "Неизвестный предмет", 46, Color(0.94, 0.96, 1.0), 0.0010, HORIZONTAL_ALIGNMENT_CENTER, 12.0)
	front_lbl.position = Vector3(0.0, 0.44, 0.396)
	Common.set_fitted_text(front_lbl, "Неизвестный предмет", 0.68)
	root.add_child(front_lbl)
	var back_lbl := Common.make_label("LabelBack", "Неизвестный предмет", 46, Color(0.94, 0.96, 1.0), 0.0010, HORIZONTAL_ALIGNMENT_CENTER, 12.0)
	back_lbl.position = Vector3(0.0, 0.44, -0.396)
	back_lbl.rotation.y = PI
	Common.set_fitted_text(back_lbl, "Неизвестный предмет", 0.68)
	root.add_child(back_lbl)
	root.configure("unknown", "default", [UNKNOWN_FOOT])
	return root


static func _solids_for(key: String, foot: AABB) -> Array[AABB]:
	match key:
		"sofa/double":
			return [
				AABB(Vector3(-0.83, 0.0, -0.44), Vector3(1.66, 0.48, 0.88)),
				AABB(Vector3(-0.83, 0.48, -0.44), Vector3(1.66, 0.38, 0.28)),
			]
		"sofa/armchair":
			return [
				AABB(Vector3(-0.47, 0.0, -0.44), Vector3(0.94, 0.48, 0.88)),
				AABB(Vector3(-0.47, 0.48, -0.44), Vector3(0.94, 0.38, 0.28)),
			]
		"lamp/arch":
			return [
				AABB(Vector3(-0.18, 0.0, -0.38), Vector3(0.36, 1.92, 0.36)),
				AABB(Vector3(-0.22, 1.54, 0.02), Vector3(0.44, 0.38, 0.36)),
			]
		_:
			return [foot]


static func _seats_for(key: String) -> Array[Dictionary]:
	match key:
		"chair/wood":
			return [{"at": Vector3(0.0, 0.464, 0.01), "yaw": PI, "half": Vector2(0.205, 0.195), "back": true, "soft": false, "title": "Сесть на стул"}]
		"chair/office":
			return [{"at": Vector3(0.0, 0.517, 0.02), "yaw": PI, "half": Vector2(0.230, 0.220), "back": true, "soft": true, "title": "Сесть в кресло"}]
		"sofa/double":
			var out: Array[Dictionary] = []
			for s: float in [-0.5, 0.5]:
				out.append({"at": Vector3(s * 0.66, 0.448, 0.185), "yaw": PI, "half": Vector2(0.33, 0.235), "back": true, "soft": true, "title": "Сесть на диван"})
			return out
		"sofa/armchair":
			return [{"at": Vector3(0.0, 0.448, 0.185), "yaw": PI, "half": Vector2(0.31, 0.235), "back": true, "soft": true, "title": "Сесть в кресло"}]
		_:
			return []


static func _mesh_for(key: String) -> ArrayMesh:
	return Common.cached_mesh("furniture/" + key, func() -> ArrayMesh:
		var kit := Kit.new()
		match key:
			"table/work": _draw_table_work(kit)
			"table/round": _draw_table_round(kit)
			"chair/wood": _draw_chair_wood(kit)
			"chair/office": _draw_chair_office(kit)
			"sofa/double": _draw_sofa(kit, 2)
			"sofa/armchair": _draw_sofa(kit, 1)
			"plant/tall": _draw_plant_tall(kit)
			"plant/pot": _draw_plant_pot(kit)
			"lamp/floor": _draw_lamp_floor(kit)
			"lamp/arch": _draw_lamp_arch(kit)
			"divider/slats": _draw_divider_slats(kit)
			"divider/panel": _draw_divider_panel(kit)
		return kit.commit()
	)


static func _mesh_unknown() -> ArrayMesh:
	return Common.cached_mesh("furniture/unknown", func() -> ArrayMesh:
		var kit := Kit.new()
		kit.paint(Color(0.30, 0.33, 0.37), 0.72).box(Vector3(0.0, 0.40, 0.0), Vector3(0.76, 0.76, 0.76), 0.016)
		kit.paint(Common.DARK, 0.48, true)
		for sx: float in [-1.0, 1.0]:
			for sy: float in [0.04, 0.76]:
				kit.box(Vector3(sx * 0.37, sy, 0.0), Vector3(0.05, 0.05, 0.78), 0.005)
				kit.box(Vector3(0.0, sy, sx * 0.37), Vector3(0.78, 0.05, 0.05), 0.005)
		kit.paint(Common.INK, 0.85)
		for sz: float in [-1.0, 1.0]:
			kit.box(Vector3(0.0, 0.44, sz * 0.384), Vector3(0.68, 0.16, 0.010), 0.002)
		return kit.commit()
	)


# --- СТОЛЫ (table: work, round) ---

static func _draw_table_work(kit: Kit) -> void:
	# Дубовая столешница с мягкой фаской.
	kit.paint(Common.OAK, 0.48).box(Vector3(0.0, 0.720, 0.0), Vector3(1.38, 0.036, 0.74), 0.007)
	# Подстолье и стальные А-образные рамы ног.
	kit.paint(Common.DARK, 0.42, true)
	for sx: float in [-1.0, 1.0]:
		var x := sx * 0.60
		kit.box(Vector3(x, 0.015, 0.0), Vector3(0.048, 0.030, 0.68))
		kit.box(Vector3(x, 0.688, 0.0), Vector3(0.048, 0.028, 0.62))
		for sz: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(x, 0.024, sz * 0.31), Vector3(x, 0.695, sz * 0.25), 0.021, 8)
	kit.box(Vector3(0.0, 0.675, 0.0), Vector3(1.16, 0.034, 0.065))
	kit.box(Vector3(0.0, 0.22, 0.0), Vector3(1.16, 0.026, 0.038))


static func _draw_table_round(kit: Kit) -> void:
	kit.paint(Common.OAK, 0.48).cylinder(Vector3(0.0, 0.704, 0.0), Vector3(0.0, 0.740, 0.0), 0.445, 24)
	kit.paint(Common.WALNUT, 0.52).cylinder(Vector3(0.0, 0.686, 0.0), Vector3(0.0, 0.704, 0.0), 0.36, 20)
	kit.paint(Common.DARK, 0.40, true)
	kit.cylinder(Vector3(0.0, 0.024, 0.0), Vector3(0.0, 0.688, 0.0), 0.040, 12)
	kit.cylinder(Vector3(0.0, 0.0, 0.0), Vector3(0.0, 0.026, 0.0), 0.265, 20)
	kit.paint(Common.BRASS, 0.32, true).cylinder(Vector3(0.0, 0.026, 0.0), Vector3(0.0, 0.040, 0.0), 0.056, 12)


# --- СТУЛЬЯ (chair: wood, office) — лицом в +Z (спинка в -Z) ---

static func _draw_chair_wood(kit: Kit) -> void:
	kit.paint(Common.OAK, 0.50)
	for sx: float in [-1.0, 1.0]:
		# Передние ножки (+Z) и задние стойки со спинкой (-Z).
		kit.tube(PackedVector3Array([Vector3(sx * 0.20, 0.0, 0.19), Vector3(sx * 0.175, 0.42, 0.165)]), 0.016, 8)
		kit.tube(PackedVector3Array([Vector3(sx * 0.20, 0.0, -0.21), Vector3(sx * 0.175, 0.42, -0.175), Vector3(sx * 0.175, 0.85, -0.232)]), 0.016, 8)
		kit.box(Vector3(sx * 0.175, 0.395, -0.005), Vector3(0.022, 0.048, 0.33))
	kit.box(Vector3(0.0, 0.395, 0.165), Vector3(0.33, 0.048, 0.022))
	kit.box(Vector3(0.0, 0.395, -0.175), Vector3(0.33, 0.048, 0.022))
	# Мягкое сиденье.
	kit.paint(Common.TEAL, 0.92).soft(Vector3(0.0, 0.440, 0.005), Vector3(0.41, 0.048, 0.39), 0.022, 1)
	# Слегка откинутая назад (-Z) деревянная спинка.
	kit.at = Transform3D(Basis(Vector3.RIGHT, -0.16), Vector3(0.0, 0.735, -0.212))
	kit.paint(Common.OAK, 0.50).soft(Vector3.ZERO, Vector3(0.37, 0.195, 0.032), 0.014, 1)
	kit.at = Transform3D.IDENTITY


static func _draw_chair_office(kit: Kit) -> void:
	var fabric := Color(0.14, 0.18, 0.22)
	# Пятилучевая крестовина с роликами (y = 0).
	for k in 5:
		var a := TAU * k / 5.0
		var tip := Vector3(sin(a) * 0.26, 0.072, cos(a) * 0.26)
		kit.paint(Common.DARK, 0.42, true).tube(PackedVector3Array([Vector3(0.0, 0.115, 0.0), tip]), 0.016, 6)
		kit.paint(Common.INK, 0.65).cylinder(tip + Vector3(cos(a) * 0.018, -0.044, -sin(a) * 0.018), tip + Vector3(-cos(a) * 0.018, -0.044, sin(a) * 0.018), 0.028, 8)
	# Газлифт и механизм сиденья.
	kit.paint(Common.ALUMINUM, 0.26, true).cylinder(Vector3(0.0, 0.095, 0.0), Vector3(0.0, 0.42, 0.0), 0.023, 10)
	kit.paint(Common.DARK, 0.48, true).box(Vector3(0.0, 0.425, -0.01), Vector3(0.28, 0.032, 0.28))
	# Сиденье и эргономичная спинка (спинка в -Z, лицо в +Z).
	kit.paint(fabric, 0.92).soft(Vector3(0.0, 0.478, 0.015), Vector3(0.46, 0.078, 0.44), 0.032, 1)
	kit.at = Transform3D(Basis(Vector3.RIGHT, -0.13), Vector3(0.0, 0.77, -0.215))
	kit.soft(Vector3.ZERO, Vector3(0.43, 0.42, 0.056), 0.024, 1)
	kit.paint(Common.DARK, 0.45, true).box(Vector3(0.0, -0.14, -0.038), Vector3(0.07, 0.36, 0.020))
	kit.at = Transform3D.IDENTITY
	# Подлокотники.
	kit.paint(Common.DARK, 0.46, true)
	for sx: float in [-1.0, 1.0]:
		kit.tube(Kit.smooth([Vector3(sx * 0.20, 0.43, -0.01), Vector3(sx * 0.26, 0.47, -0.01), Vector3(sx * 0.26, 0.65, -0.01)], 2), 0.011, 6)
		kit.box(Vector3(sx * 0.26, 0.665, 0.02), Vector3(0.058, 0.024, 0.23), 0.008)


# --- ДИВАН И КРЕСЛО (sofa: double, armchair) — лицом в +Z (спинка в -Z) ---

static func _draw_sofa(kit: Kit, seats: int) -> void:
	var cloth := Common.TEAL
	var wide := 0.62 if seats == 1 else 0.66
	var arm := 0.14
	var inner := wide * seats
	var width := inner + arm * 2.0
	var deep := 0.84
	# Деревянные сужающиеся книзу ножки ровно на полу y = 0.
	kit.paint(Common.OAK, 0.50)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.turned(Vector3(sx * (width * 0.5 - 0.09), 0.0, sz * 0.315), PackedVector2Array([
				Vector2(0.017, 0.0), Vector2(0.025, 0.125)
			]), 8)
	# Каркас основания, задняя спинка (-Z) и подлокотники.
	kit.paint(cloth.darkened(0.18), 0.94)
	kit.soft(Vector3(0.0, 0.205, 0.0), Vector3(width, 0.165, deep), 0.038, 1)
	kit.soft(Vector3(0.0, 0.51, -0.355), Vector3(width - 0.02, 0.54, 0.13), 0.056, 1)
	for sx: float in [-1.0, 1.0]:
		kit.soft(Vector3(sx * (inner + arm) * 0.5, 0.41, 0.005), Vector3(arm, 0.41, deep - 0.03), 0.062, 1)
	# Подушки сиденья и спинки (смотрят в +Z).
	kit.paint(cloth, 0.94)
	for k in seats:
		var x := (k - (seats - 1) * 0.5) * wide
		kit.at = Transform3D.IDENTITY
		kit.soft(Vector3(x, 0.365, 0.070), Vector3(wide - 0.014, 0.165, 0.68), 0.054, 2)
		kit.at = Transform3D(Basis(Vector3.RIGHT, -0.16), Vector3(x, 0.635, -0.185))
		kit.soft(Vector3.ZERO, Vector3(wide - 0.022, 0.39, 0.21), 0.088, 2)
	# Тёплые декоративные подушки по краям.
	var pillows := [Common.ORANGE] if seats == 1 else [Common.ORANGE, Common.CREAM]
	for k in pillows.size():
		var s := -1.0 if k % 2 == 0 else 1.0
		kit.at = Transform3D(Basis(Vector3.UP, s * 0.38) * Basis(Vector3.RIGHT, -0.30) * Basis(Vector3.BACK, s * 0.10), Vector3(s * (inner * 0.5 - 0.11), 0.59, 0.01))
		kit.paint(pillows[k], 0.94).soft(Vector3.ZERO, Vector3(0.29, 0.29, 0.10), 0.046, 2)
	kit.at = Transform3D.IDENTITY


# --- РАСТЕНИЯ (plant: tall, pot) ---

static func _draw_plant_tall(kit: Kit) -> void:
	# Деревянная подставка-тренога (y: 0..0.18).
	kit.paint(Common.OAK, 0.52)
	for k in 4:
		var a := PI * 0.25 + k * PI * 0.5
		var p := Vector3(cos(a) * 0.17, 0.0, sin(a) * 0.17)
		kit.cylinder(p, p + Vector3(0.0, 0.21, 0.0), 0.016, 6)
	kit.box(Vector3(0.0, 0.11, 0.0), Vector3(0.34, 0.022, 0.026))
	kit.box(Vector3(0.0, 0.11, 0.0), Vector3(0.026, 0.022, 0.34))
	# Керамическое терракотовое кашпо (y: 0.10..0.44).
	kit.paint(Common.CLAY, 0.72).turned(Vector3(0.0, 0.10, 0.0), PackedVector2Array([
		Vector2(0.135, 0.0), Vector2(0.155, 0.06), Vector2(0.175, 0.22),
		Vector2(0.182, 0.31), Vector2(0.172, 0.34)
	]), 16)
	kit.paint(Common.SOIL, 0.96).cylinder(Vector3(0.0, 0.415, 0.0), Vector3(0.0, 0.432, 0.0), 0.158, 12)

	# Ветвящийся древесный ствол и крона листьев строго внутри r <= 0.32, y <= 1.60.
	kit.paint(Common.WALNUT, 0.88)
	var main_stem := Kit.smooth([Vector3(0.0, 0.42, 0.0), Vector3(0.02, 0.74, -0.01), Vector3(-0.01, 1.08, 0.02), Vector3(0.01, 1.38, 0.0)], 2)
	kit.tube(main_stem, 0.020, 6)
	var branches := [
		[Vector3(0.01, 0.78, 0.0), Vector3(0.11, 0.94, 0.08), Vector3(0.17, 1.12, 0.12)],
		[Vector3(0.00, 0.88, 0.0), Vector3(-0.12, 1.06, -0.07), Vector3(-0.18, 1.24, -0.10)],
		[Vector3(-0.01, 1.00, 0.01), Vector3(-0.08, 1.18, 0.12), Vector3(-0.14, 1.34, 0.16)],
		[Vector3(0.00, 1.12, 0.01), Vector3(0.10, 1.28, -0.11), Vector3(0.14, 1.44, -0.15)],
	]
	for b_pts: Array in branches:
		kit.tube(Kit.smooth(b_pts, 2), 0.010, 5)

	var rng := RandomNumberGenerator.new()
	rng.seed = 407
	var clusters := [
		Vector3(0.15, 1.08, 0.11), Vector3(-0.16, 1.18, -0.09),
		Vector3(-0.13, 1.30, 0.14), Vector3(0.13, 1.38, -0.13),
		Vector3(0.01, 1.44, 0.01), Vector3(0.05, 1.24, -0.03),
		Vector3(-0.07, 1.02, 0.08), Vector3(0.08, 0.96, -0.09),
		Vector3(0.00, 1.34, 0.08), Vector3(-0.06, 1.36, -0.07),
	]
	for c: Vector3 in clusters:
		for k in 14:
			var a := TAU * k / 14.0 + rng.randf_range(-0.28, 0.28)
			var up := rng.randf_range(-0.12, 0.58)
			var dir := Vector3(cos(a), up, sin(a)).normalized()
			var leaf_len := rng.randf_range(0.12, 0.175)
			var origin := c + Vector3(cos(a) * 0.025, rng.randf_range(-0.045, 0.045), sin(a) * 0.025)
			# Обрезаем длину, если лист может приблизиться к границе footprint.
			var tip := origin + dir * leaf_len
			if absf(tip.x) > 0.305 or absf(tip.z) > 0.305 or tip.y > 1.58:
				leaf_len *= 0.62
			_leaf_blade(kit, origin, dir, leaf_len, leaf_len * 0.44, Common.LEAVES[k % Common.LEAVES.size()])


static func _draw_plant_pot(kit: Kit) -> void:
	# Архитектурный квадратный плантатор (сталь + дуб).
	kit.paint(Common.DARK, 0.46, true)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.185, 0.165, sz * 0.185), Vector3(0.032, 0.33, 0.032))
	kit.box(Vector3(0.0, 0.025, 0.0), Vector3(0.40, 0.05, 0.40))
	kit.paint(Common.OAK, 0.52).box(Vector3(0.0, 0.185, 0.0), Vector3(0.38, 0.29, 0.38), 0.006)
	kit.paint(Common.DARK, 0.48, true).box(Vector3(0.0, 0.332, 0.0), Vector3(0.41, 0.020, 0.41))
	kit.paint(Common.SOIL, 0.96).box(Vector3(0.0, 0.326, 0.0), Vector3(0.35, 0.016, 0.35))

	# Густая розетка вытянутых дугообразных листьев (строго внутри 0.50 × 0.78 × 0.50).
	for ring in 2:
		var count := 8 if ring == 0 else 10
		var tilt := 1.45 if ring == 0 else 0.92
		var length := 0.38 if ring == 0 else 0.27
		for k in count:
			var a := TAU * (k + ring * 0.5) / count
			var dir := Vector3(cos(a) * 0.55, tilt, sin(a) * 0.55).normalized()
			var start := Vector3(cos(a) * (0.03 + ring * 0.045), 0.335, sin(a) * (0.03 + ring * 0.045))
			_leaf_blade(kit, start, dir, length, 0.072, Common.LEAVES[(k + ring) % Common.LEAVES.size()])


## Объёмный двусторонний лист-лодочка в MeshKit (1 материал, корректные нормали).
static func _leaf_blade(kit: Kit, root_pos: Vector3, dir: Vector3, length: float, width: float, color: Color) -> void:
	var fwd := dir.normalized()
	var side := fwd.cross(Vector3.UP if absf(fwd.y) < 0.92 else Vector3.RIGHT).normalized()
	var up := side.cross(fwd).normalized()
	var p0 := root_pos
	var mid := root_pos + fwd * (length * 0.46) + up * (length * 0.07)
	var p1 := mid + side * (width * 0.5)
	var p3 := mid - side * (width * 0.5)
	var p2 := root_pos + fwd * length - up * (length * 0.08)
	kit.paint(color, 0.68)
	kit.quad(p0, p1, p2, p3, up)
	kit.paint(color.darkened(0.18), 0.75)
	kit.quad(p0, p3, p2, p1, -up)


# --- ТОРШЕРЫ (lamp: floor, arch) ---

static func _draw_lamp_floor(kit: Kit) -> void:
	# Устойчивое стальное основание и тонкая стойка с латунными кольцами.
	kit.paint(Common.DARK, 0.42, true)
	kit.cylinder(Vector3(0.0, 0.0, 0.0), Vector3(0.0, 0.028, 0.0), 0.165, 18)
	kit.cylinder(Vector3(0.0, 0.028, 0.0), Vector3(0.0, 1.46, 0.0), 0.013, 8)
	kit.paint(Common.BRASS, 0.30, true)
	kit.cylinder(Vector3(0.0, 0.028, 0.0), Vector3(0.0, 0.052, 0.0), 0.024, 10)
	kit.cylinder(Vector3(0.0, 1.28, 0.0), Vector3(0.0, 1.35, 0.0), 0.020, 10)
	# Тёплый льняной абажур с мягким янтарным свечением (читается и на светлой стене).
	kit.paint(Color(0.84, 0.69, 0.47), 0.21, false, Kit.GLOW).turned(Vector3(0.0, 1.34, 0.0), PackedVector2Array([
		Vector2(0.21, 0.0), Vector2(0.20, 0.10), Vector2(0.18, 0.22), Vector2(0.16, 0.32)
	]), 18)
	# Тёмный ореховый кант по нижней и верхней кромкам абажура.
	kit.paint(Common.WALNUT, 0.52)
	kit.cylinder(Vector3(0.0, 1.332, 0.0), Vector3(0.0, 1.352, 0.0), 0.214, 18)
	kit.cylinder(Vector3(0.0, 1.648, 0.0), Vector3(0.0, 1.666, 0.0), 0.164, 18)


static func _draw_lamp_arch(kit: Kit) -> void:
	# Тяжёлый цилиндрический цоколь сзади (-Z), дуга склоняется вперёд (+Z).
	var base := Vector3(0.0, 0.0, -0.22)
	kit.paint(Common.DARK, 0.45, true).cylinder(base, base + Vector3(0.0, 0.09, 0.0), 0.15, 16)
	kit.paint(Common.OAK, 0.52).cylinder(base + Vector3(0.0, 0.09, 0.0), base + Vector3(0.0, 0.125, 0.0), 0.135, 16)
	kit.paint(Common.STEEL, 0.38, true).tube(Kit.smooth([
		Vector3(0.0, 0.12, -0.22),
		Vector3(0.0, 1.18, -0.24),
		Vector3(0.0, 1.76, -0.14),
		Vector3(0.0, 1.91, 0.04),
		Vector3(0.0, 1.82, 0.20),
	], 3), 0.015, 8)
	# Купольный плафон и тёплый рассеиватель.
	var head := Vector3(0.0, 1.62, 0.20)
	kit.paint(Common.BRASS, 0.30, true).cylinder(head + Vector3(0.0, 0.17, 0.0), head + Vector3(0.0, 0.21, 0.0), 0.026, 10)
	kit.paint(Common.DARK, 0.38, true).turned(head, PackedVector2Array([
		Vector2(0.165, 0.0), Vector2(0.160, 0.03), Vector2(0.132, 0.10), Vector2(0.072, 0.155), Vector2(0.032, 0.175)
	]), 18)
	kit.paint(Common.WARM, 0.90, false, Kit.GLOW).cylinder(head + Vector3(0.0, -0.004, 0.0), head + Vector3(0.0, 0.008, 0.0), 0.148, 16)


# --- ПЕРЕГОРОДКИ (divider: slats, panel) ---

static func _draw_divider_slats(kit: Kit) -> void:
	# Тонкая стальная рама на плоских опорах (1.48 × 1.95 × 0.32).
	kit.paint(Common.DARK, 0.44, true)
	for sx: float in [-1.0, 1.0]:
		kit.box(Vector3(sx * 0.62, 0.014, 0.0), Vector3(0.056, 0.028, 0.32))
		kit.box(Vector3(sx * 0.725, 0.985, 0.0), Vector3(0.034, 1.93, 0.052), 0.004)
	kit.box(Vector3(0.0, 0.048, 0.0), Vector3(1.48, 0.040, 0.054))
	kit.box(Vector3(0.0, 1.935, 0.0), Vector3(1.48, 0.036, 0.054))
	# 13 вертикальных дубовых реек (как в Home/Hangar).
	kit.paint(Common.OAK, 0.50)
	for k in 13:
		var x := -0.63 + k * 0.105
		kit.box(Vector3(x, 0.99, 0.0), Vector3(0.042, 1.84, 0.040))


static func _draw_divider_panel(kit: Kit) -> void:
	# Акустическая студийная перегородка (1.48 × 1.70 × 0.32).
	kit.paint(Common.DARK, 0.44, true)
	for sx: float in [-1.0, 1.0]:
		kit.box(Vector3(sx * 0.62, 0.014, 0.0), Vector3(0.056, 0.028, 0.32))
		kit.box(Vector3(sx * 0.725, 0.865, 0.0), Vector3(0.034, 1.69, 0.056), 0.004)
	kit.box(Vector3(0.0, 0.050, 0.0), Vector3(1.48, 0.040, 0.058))
	kit.box(Vector3(0.0, 1.695, 0.0), Vector3(1.48, 0.034, 0.058))
	# Нижняя дубовая панель.
	kit.paint(Common.OAK, 0.52).box(Vector3(0.0, 0.225, 0.0), Vector3(1.41, 0.31, 0.044))
	# Акустическая секционная панель из тёмно-бирюзового войлока (3 секции с вертикальными стыками).
	kit.paint(Common.TEAL, 0.94)
	for k in 3:
		var x := (k - 1) * 0.466
		kit.soft(Vector3(x, 1.03, 0.0), Vector3(0.452, 1.26, 0.048), 0.014, 1)
	# Горизонтальный стальной разделительный профиль между деревом и войлоком.
	kit.paint(Common.STEEL, 0.42, true).box(Vector3(0.0, 0.390, 0.0), Vector3(1.42, 0.024, 0.054))
