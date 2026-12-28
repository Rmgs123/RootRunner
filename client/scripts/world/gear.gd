extends RefCounted
## Лицевые панели оборудования в двух видах: near — с деталями, far — силуэт и цвет группы.
## Рисует в общий набор стойки. Начало координат панели — низ по центру, лицо смотрит в −Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const U := 0.04445
const HALF := 0.2225

const STEEL := Color(0.30, 0.315, 0.335)
const DARK := Color(0.115, 0.122, 0.135)
const INK := Color(0.045, 0.048, 0.055)

const GREEN := Color(0.15, 1.0, 0.45)
const BLUE := Color(0.20, 0.55, 1.0)
const AMBER := Color(1.0, 0.55, 0.10)

const UNITS := {"server": 1, "storage": 2, "bezel": 2, "compute": 4, "switch": 1, "patch": 1, "manager": 1, "power": 3, "blank": 1}
const FACE := {"server": 0.8, "storage": 0.7, "bezel": 0.6, "compute": 0.5, "switch": 0.55}


static func draw(kit: Kit, kind: String, far: bool, rng: RandomNumberGenerator) -> void:
	var units: int = UNITS[kind]
	var h := units * U
	kit.paint(STEEL * FACE[kind] if FACE.has(kind) else DARK, 0.5, FACE.has(kind)).face(Vector3(0, h * 0.5, -0.014), Vector2(HALF * 2.0, h - 0.0016))
	kit.paint(STEEL, 0.42, true)
	for s: float in [-1.0, 1.0]:
		kit.face(Vector3(s * 0.232, h * 0.5, -0.0145), Vector2(0.0185, h - 0.0016))
	if far:
		_far(kit, kind, h, rng)
		return
	kit.paint(Color(0.55, 0.57, 0.6), 0.3, true)
	for s: float in [-1.0, 1.0]:
		for y: float in ([0.5] if units == 1 else [0.22 / units, 1.0 - 0.22 / units]):
			kit.face(Vector3(s * 0.2335, h * y, -0.0152), Vector2(0.0060, 0.0060))
	match kind:
		"server": _server(kit, rng)
		"storage": _storage(kit, rng)
		"bezel": _bezel(kit, h, rng)
		"compute": _compute(kit, h, rng)
		"switch": _switch(kit, rng)
		"patch": _patch(kit)
		"manager": _manager(kit)
		"power": _power(kit, h, rng)
		"blank": kit.paint(DARK, 0.6, false, Kit.SLOTS).face(Vector3(0, U * 0.5, -0.0145), Vector2(0.34, 0.016))


## Мелочь меньше точки экрана вдали только рябит, поэтому остаются крупные пятна цвета.
static func _far(kit: Kit, kind: String, h: float, rng: RandomNumberGenerator) -> void:
	match kind:
		"server", "storage":
			var step := 0.0775 if kind == "server" else 0.108
			var first := 0.158 if kind == "server" else 0.162
			kit.paint(DARK * 1.15, 0.55).face(Vector3(first - step * 1.5, h * 0.5, -0.0150), Vector2(step * 4.0, h - 0.006))
			kit.paint(Color(0.25, 0.25, 0.25), 0.45, false, Kit.PLAIN, 0.62)
			for col in 4:
				kit.face(Vector3(first + step * 0.27 - col * step, h * 0.5, -0.0160), Vector2(step * 0.17, h - 0.012))
			for col in 2:
				kit.led(Vector3(first + step * 0.43 - col * 2 * step, h * 0.62, -0.0165), GREEN * 0.55, 0.0, rng.randf(), Vector2(0.006, 0.005))
		"bezel":
			kit.paint(DARK, 0.42).front(Vector3(0, h * 0.5, -0.026), Vector3(0.462, h - 0.004, 0.026))
			kit.paint(Color.WHITE, 0.4, false, Kit.PLAIN, 1.0).face(Vector3(-0.168, h * 0.5, -0.0420), Vector2(0.088, h - 0.016))
			kit.led(Vector3(-0.168, h * 0.68, -0.0430), GREEN * 0.35, 0.0, 0.0, Vector2(0.044, 0.006))
		"compute":
			_fans(kit, h)
			kit.led(Vector3(0.11, h * 0.93, -0.0244), GREEN * 0.35, 0.0, 0.0, Vector2(0.14, 0.005))
		"switch":
			kit.paint(INK, 0.6).face(Vector3(0.03, U * 0.48, -0.0150), Vector2(0.35, 0.028))
			for col in 4:
				kit.led(Vector3(0.17 - col * 0.09, U * 0.90, -0.0160), GREEN * 0.4, 0.0, rng.randf(), Vector2(0.05, 0.003))
		"patch":
			kit.paint(Color(0.80, 0.82, 0.84), 0.7).face(Vector3(0, U * 0.80, -0.0150), Vector2(0.42, 0.007))
		"power":
			kit.paint(INK, 0.2).face(Vector3(-0.02, h * 0.60, -0.0155), Vector2(0.106, 0.052))
			kit.led(Vector3(-0.02, h * 0.60, -0.0165), GREEN * 0.5, 0.0, 0.0, Vector2(0.060, 0.004))


static func _handles(kit: Kit, h: float) -> void:
	kit.paint(Color(0.05, 0.05, 0.055), 0.45)
	for x: float in [-0.2315, 0.2315]:
		kit.tube(PackedVector3Array([Vector3(x, 0.008, -0.014), Vector3(x, 0.011, -0.034), Vector3(x, h * 0.5, -0.037),
				Vector3(x, h - 0.011, -0.034), Vector3(x, h - 0.008, -0.014)]), 0.0034, 4, false)


static func _bay(kit: Kit, c: Vector3, size: Vector2, rate: float, rng: RandomNumberGenerator) -> void:
	kit.paint(DARK, 0.5).front(c + Vector3(0, 0, -0.002), Vector3(size.x - 0.0022, size.y - 0.0022, 0.008))
	kit.paint(STEEL * 0.62, 0.55, true, Kit.PERFORATED).face(c + Vector3(-size.x * 0.20 + 0.005, 0, -0.0064), Vector2(size.x * 0.60, size.y - 0.008))
	# Защёлка в цвете группы оборудования.
	kit.paint(Color.WHITE, 0.45, false, Kit.PLAIN, 1.0).front(c + Vector3(size.x * 0.27, 0, -0.0075), Vector3(size.x * 0.17, size.y * 0.42, 0.005))
	kit.led(c + Vector3(size.x * 0.43, size.y * 0.2, -0.0068), GREEN, rate * rng.randf_range(0.6, 1.3), rng.randf())
	kit.led(c + Vector3(size.x * 0.43, -size.y * 0.2, -0.0068), BLUE, 0.0, 0.0)


static func _server(kit: Kit, rng: RandomNumberGenerator) -> void:
	for col in 4:
		for row in 2:
			_bay(kit, Vector3(0.158 - col * 0.0775, U * (0.27 + row * 0.46), -0.014), Vector2(0.0755, 0.0195), 1.0 + 0.7 * ((col + row) % 3), rng)
	kit.paint(STEEL * 0.5, 0.6, true, Kit.PERFORATED).face(Vector3(-0.145, U * 0.5, -0.0146), Vector2(0.060, U - 0.010))
	kit.paint(INK, 0.4).front(Vector3(-0.198, U * 0.5, -0.0145), Vector3(0.034, U - 0.010, 0.004))
	kit.led(Vector3(-0.190, U * 0.68, -0.0172), GREEN, 0.0, 0.0)
	kit.led(Vector3(-0.190, U * 0.34, -0.0172), BLUE, 2.4, rng.randf())
	_handles(kit, U)


static func _storage(kit: Kit, rng: RandomNumberGenerator) -> void:
	for col in 4:
		for row in 3:
			_bay(kit, Vector3(0.162 - col * 0.108, U * 2.0 * (0.175 + row * 0.325), -0.014), Vector2(0.1055, 0.0278), 0.8 + 0.5 * ((col * 2 + row) % 4), rng)
	_handles(kit, U * 2.0)


static func _bezel(kit: Kit, h: float, rng: RandomNumberGenerator) -> void:
	kit.paint(DARK, 0.42).front(Vector3(0, h * 0.5, -0.026), Vector3(0.462, h - 0.004, 0.026))
	kit.paint(STEEL * 0.75, 0.5, true, Kit.PERFORATED).face(Vector3(0.045, h * 0.5, -0.0394), Vector2(0.320, h - 0.024))
	# Цветной блок: группа читается с другого конца прохода.
	kit.paint(Color.WHITE, 0.4, false, Kit.PLAIN, 1.0).front(Vector3(-0.168, h * 0.5, -0.0405), Vector3(0.088, h - 0.016, 0.006))
	kit.paint(INK, 0.25).face(Vector3(-0.168, h * 0.68, -0.0438), Vector2(0.060, 0.014))
	for k in 4:
		kit.led(Vector3(-0.148 - k * 0.013, h * 0.68, -0.0445), GREEN if k < 3 else BLUE, 0.0 if k == 0 else 1.6 + k, rng.randf())
	kit.paint(DARK, 0.42)
	for k in 3:
		kit.front(Vector3(0.1515 - 0.107 * k, h * 0.5, -0.0405), Vector3(0.006, h - 0.016, 0.004))


static func _fans(kit: Kit, h: float) -> void:
	kit.paint(Color(0.1, 0.1, 0.1), 0.48, false, Kit.PLAIN, 0.96).front(Vector3(0, h * 0.5, -0.017), Vector3(0.444, h - 0.004, 0.010))
	for col in 5:
		for row in 2:
			kit.paint(Color(0.05, 0.05, 0.05), 0.5, false, Kit.PLAIN, 0.80).fan(Vector3(0.170 - col * 0.085, h * (0.27 + row * 0.42), -0.0226), 0.036)
	kit.paint(INK, 0.35).face(Vector3(0, h * 0.93, -0.0228), Vector2(0.40, 0.009))


static func _compute(kit: Kit, h: float, rng: RandomNumberGenerator) -> void:
	_fans(kit, h)
	for k in 12:
		kit.led(Vector3(0.18 - k * 0.0125, h * 0.93, -0.0236), GREEN if k % 5 else BLUE, 0.0 if k % 5 == 0 else 1.2 + 0.4 * (k % 4), rng.randf())
	_handles(kit, h)


static func _switch(kit: Kit, rng: RandomNumberGenerator) -> void:
	kit.paint(DARK, 0.5).front(Vector3(0, U * 0.5, -0.0155), Vector3(0.440, U - 0.005, 0.004))
	kit.paint(STEEL * 0.9, 0.35, true, Kit.PORTS)
	for group in 4:
		kit.face(Vector3(0.1705 - group * 0.0888, U * 0.48, -0.0180), Vector2(0.0828, 0.0300), Vector2(6, 2))
	kit.face(Vector3(-0.188, U * 0.36, -0.0180), Vector2(0.0592, 0.0110), Vector2(4, 1))
	for col in 24:
		for row in 2:
			if (col * 7 + row * 3) % 5 != 0:
				kit.led(Vector3(switch_x(col) + 0.0035, U * (0.075 if row == 0 else 0.90), -0.0182), GREEN, 2.0 + (col * 5 + row) % 6, rng.randf())
	for k in 4:
		kit.led(Vector3(-0.166 - k * 0.0148, U * 0.66, -0.0182), BLUE, 3.0 + k, rng.randf())


static func _patch(kit: Kit) -> void:
	kit.paint(Color(0.80, 0.82, 0.84), 0.7).face(Vector3(0, U * 0.80, -0.0152), Vector2(0.42, 0.007))
	kit.paint(DARK * 1.5, 0.6, false, Kit.PORTS)
	for group in 4:
		kit.face(Vector3((port_x(group * 6) + port_x(group * 6 + 5)) * 0.5, U * 0.42, -0.0156), Vector2(0.0978, 0.0160), Vector2(6, 1))


## Центр порта патч-панели.
static func port_x(col: int) -> float:
	return 0.198 - col * 0.0163 - floorf(col / 6.0) * 0.007


## Центр порта коммутатора.
static func switch_x(col: int) -> float:
	return 0.205 - col * 0.0138 - floorf(col / 6.0) * 0.006


static func _manager(kit: Kit) -> void:
	kit.paint(INK, 0.5)
	for k in 5:
		var x := -0.18 + k * 0.09
		kit.tube(PackedVector3Array([Vector3(x, 0.006, -0.014), Vector3(x, 0.005, -0.056), Vector3(x, U - 0.005, -0.056), Vector3(x, U - 0.006, -0.014)]), 0.0030, 4, false)


static func _power(kit: Kit, h: float, rng: RandomNumberGenerator) -> void:
	kit.paint(DARK * 1.2, 0.5, false, Kit.LOUVER)
	kit.face(Vector3(0.125, h * 0.5, -0.0146), Vector2(0.150, h - 0.024))
	kit.face(Vector3(-0.145, h * 0.5, -0.0146), Vector2(0.110, h - 0.024))
	kit.paint(INK, 0.2).front(Vector3(-0.02, h * 0.60, -0.0160), Vector3(0.106, 0.052, 0.006))
	for k in 5:
		kit.led(Vector3(0.012 - k * 0.016, h * 0.60, -0.0196), GREEN if k < 4 else AMBER, 0.0, rng.randf())
	_handles(kit, h)


## Патч-корды от панели к коммутатору. Укладка и цвета у обоих видов одинаковы, вдали вместо трубок ленты.
static func cords(kit: Kit, patch_y: float, switch_y: float, far: bool, seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	for col in 24:
		var pick := rng.randi() % 4
		var skip := rng.randf() < 0.16
		var row := rng.randi() % 2
		var out := rng.randf_range(0.040, 0.062)
		var drift := rng.randf_range(-0.012, 0.012)
		if skip:
			continue
		var a := Vector3(port_x(col), patch_y + U * 0.42, -0.018)
		var b := Vector3(switch_x(col), switch_y + U * (0.29 + row * 0.38), -0.018)
		if pick < 2:
			kit.paint(Color.WHITE, 0.55, false, Kit.PLAIN, 0.94)
		else:
			kit.paint(Color(0.78, 0.80, 0.82) if pick == 2 else Color(0.10, 0.11, 0.12), 0.55)
		var line := [a + Vector3(0, 0, -0.012), a + Vector3(drift * 0.3, 0.004, -out),
				(a + b) * 0.5 + Vector3(drift, 0, -out - 0.010), b + Vector3(drift * 0.3, -0.004, -out), b + Vector3(0, 0, -0.012)]
		if far:
			var w := Vector3(0.0030, 0, 0)
			for k in 4:
				var p: Vector3 = line[k]
				var q: Vector3 = line[k + 1]
				kit.quad(p - w, p + w, q + w, q - w, Vector3.FORWARD)
				# Сбоку лента не видна, поэтому вторая стоит ребром.
				if k == 1 or k == 2:
					var d := Vector3(0, 0, 0.0030)
					for s: float in [-1.0, 1.0]:
						kit.quad(p - d, p + d, q + d, q - d, Vector3(s, 0, 0))
			continue
		for end: Vector3 in [a, b]:
			kit.front(end + Vector3(0, 0, -0.006), Vector3(0.0098, 0.0088, 0.016))
		kit.tube(Kit.smooth(line, 2), 0.0028, 4, false)
