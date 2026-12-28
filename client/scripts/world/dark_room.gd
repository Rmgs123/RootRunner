extends "res://scripts/world/room.gd"
## Сервер без пакета RootRunner: темнота без видимых стен и один включённый терминал. Рядом устройство для установки, позади портал домой.
## Края у пола нет. Кто уходит в темноту, через несколько шагов снова видит впереди тот же свет:
## комната целиком переносится вперёд, пока дымка скрывает её полностью. Самого персонажа это не трогает.

const Portal := preload("res://scripts/world/portal.gd")
const Workstation := preload("res://scripts/world/workstation.gd")
const DUST := preload("res://shaders/dust.gdshader")

const DARK := "dark"
const SCREEN := "dark-1"
const VOID := Color(0.013, 0.0175, 0.025)
const DAWN := Color(0.62, 0.66, 0.70)
const WARM := Color(1.0, 0.84, 0.62)
const AMBER := Color(1.0, 0.68, 0.30)
const LAMP := Vector3(0.05, 2.22, 0.18)
const DEVICE := Vector3(1.72, 0, 0.42)
const HOME_AT := Vector3(-1.75, 0, 4.7)
## Где дымка начинается и где скрывает всё.
const MIST := Vector2(2.6, 8.2)
## Дальше этого от стола видны только темнота и сам персонаж, даже когда камера отстаёт на 3,6 м.
const FAR := 17.0
## Сколько длится рассвет при включении света.
const RISE := 0.6

## Дымка для окружения сцены, см. main.gd.
var haze := {"color": VOID, "from": MIST.x, "to": MIST.y}
## Отражённый свет в пустоте ничего не даёт, а считается каждый кадр.
var bounce := false

var _lamp_light: Lamp
var _air: Array[ShaderMaterial] = []
var _glow: OmniLight3D
## Едва заметный свет вокруг идущего: вдали от лампы видно, куда ступаешь.
var _near: OmniLight3D
var _last := Vector3.ZERO
var _time := 0.0


func _ready() -> void:
	ambient = Color(0.37, 0.41, 0.48)
	sight = 20.0
	spawns = {"start": [Vector3(0.55, 0, 3.05), 0.10]}
	spots = [{"id": "home", "kind": "home", "point": HOME_AT + Vector3(0, 1.1, 0), "reach": 1.3, "title": "Вернуться домой", "note": "Личная серверная"},
		{"id": "install", "kind": "install", "point": DEVICE + Vector3(0, 1.0, 0), "reach": 1.35, "title": "Установить RootRunner", "note": "Включит свет и откроет мир этого сервера"}]
	_floor()
	_desk()
	_pendant()
	_device()
	_way_home()
	_dust()
	_near = OmniLight3D.new()
	_near.top_level = true
	_near.light_color = Color(0.80, 0.84, 0.92)
	_near.light_energy = 0.22
	_near.light_specular = 0.0
	_near.omni_range = 3.6
	add_child(_near)
	_layers()
	add_child(Surfaces.ground([Rect2(-0.75, -0.30, 1.5, 0.6), Rect2(-0.36, 0.52, 0.42, 0.40), Rect2(DEVICE.x - 0.12, DEVICE.z - 0.12, 0.24, 0.24)], 0.30, 0.55))
	_screens_on({SCREEN: ["shell", ""]})


func _floor() -> void:
	var node := MeshInstance3D.new()
	node.name = "Floor"
	var plane := PlaneMesh.new()
	plane.size = Vector2(90, 90)
	node.mesh = plane
	node.material_override = Surfaces.floor({"tile": 1.2, "tint": Color(0.30, 0.31, 0.33), "vented": Vector3(-1, 0, 0)})
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	# Опора бесконечна и не переезжает вместе с комнатой, иначе персонаж на кадр терял бы пол.
	var ground := StaticBody3D.new()
	ground.name = "Ground"
	ground.top_level = true
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	ground.add_child(shape)
	add_child(ground)


func _desk() -> void:
	var desk := Workstation.new()
	desk.name = "Desk"
	desk.names = []
	desk.lamp = false
	desk.wood = Color(0.30, 0.23, 0.17)
	add_child(desk)
	desk.build(_solid)
	_desk_seat(desk)
	# Глубокий старый терминал: корпус, шея и ряд прорезей.
	var kit := Kit.new()
	var shell := Color(0.30, 0.31, 0.30)
	var at := Vector3(-0.08, 1.075, -0.13)
	kit.at = Transform3D(Basis(Vector3.RIGHT, -0.07), at)
	kit.paint(shell, 0.62).box(Vector3(0, -0.005, -0.075), Vector3(0.70, 0.53, 0.13), 0.022)
	kit.box(Vector3(0, -0.005, -0.21), Vector3(0.56, 0.42, 0.16), 0.03)
	kit.paint(shell * 0.45, 0.8, false, Kit.SLOTS).box(Vector3(0, 0.207, -0.21), Vector3(0.44, 0.004, 0.11))
	kit.paint(Color(0.36, 0.95, 0.66), 0.7, false, Kit.GLOW).box(Vector3(0.300, -0.245, -0.008), Vector3(0.022, 0.006, 0.004))
	kit.at = Transform3D.IDENTITY
	kit.paint(shell * 0.7, 0.55).box(Vector3(at.x, Workstation.TOP + 0.030, -0.20), Vector3(0.34, 0.060, 0.24), 0.012)
	add_child(kit.instance("Terminal"))
	var screen := _screen(SCREEN, at + Vector3(0, 0.012, 0.004), 0.0, Vector2(0.60, 0.43), 1024, 64, 0.016)
	screen.rotation.x = -0.07
	# Экран светит на клавиши, стол и того, кто сидит.
	var spill := SpotLight3D.new()
	spill.position = at + Vector3(0, 0.0, 0.03)
	spill.rotation = Vector3(-0.30, PI, 0)
	spill.light_color = Color(0.42, 0.76, 0.92)
	spill.light_energy = 1.5
	spill.spot_range = 3.4
	spill.spot_angle = 64.0
	spill.light_specular = 0.6
	add_child(spill)


## Лампа на длинном проводе. Откуда он спускается, не видно.
func _pendant() -> void:
	var kit := Kit.new()
	kit.paint(Color(0.05, 0.055, 0.06), 0.7).cylinder(LAMP + Vector3(0, 0.20, 0), LAMP + Vector3(0, 9.0, 0), 0.006, 6)
	kit.paint(Color(0.075, 0.13, 0.12), 0.38).turned(LAMP - Vector3(0, 0.02, 0), PackedVector2Array([Vector2(0.235, 0.0), Vector2(0.232, 0.012), Vector2(0.15, 0.10), Vector2(0.062, 0.150), Vector2(0.050, 0.23)]), 40)
	kit.paint(WARM, 0.95, false, Kit.GLOW).cylinder(LAMP - Vector3(0, 0.018, 0), LAMP - Vector3(0, 0.024, 0), 0.195, 36)
	add_child(kit.instance("Pendant"))
	_lamp_light = Lamp.new()
	_lamp_light.cone = 40.0
	_lamp_light.cone_shadow = 40.0
	_lamp_light.setup(LAMP - Vector3(0, 0.05, 0), WARM, 4.2, true, 1 << zone | PEOPLE)
	_lamp_light.spot_angle_attenuation = 1.6
	_lamp_light.distance_fade_enabled = false
	add_child(_lamp_light)


## Устройство на стойке: по нему видно, что здесь можно сделать дальше.
func _device() -> void:
	var kit := Kit.new()
	var steel := Color(0.17, 0.18, 0.195)
	var turn := Basis(Vector3.UP, -0.42)
	kit.at = Transform3D(turn, DEVICE)
	kit.paint(steel, 0.45, true)
	kit.cylinder(Vector3.ZERO, Vector3(0, 0.016, 0), 0.17, 36)
	kit.cylinder(Vector3(0, 0.01, 0), Vector3(0, 0.98, 0), 0.020, 16)
	kit.at = Transform3D(turn * Basis(Vector3.RIGHT, -0.62), DEVICE + Vector3(0, 1.03, 0))
	kit.paint(steel * 0.8, 0.5).box(Vector3.ZERO, Vector3(0.46, 0.29, 0.034), 0.010)
	kit.paint(Color(0.030, 0.046, 0.055), 0.35).box(Vector3(0, 0, 0.0175), Vector3(0.42, 0.25, 0.004), 0.001)
	kit.paint(AMBER, 0.42, false, Kit.GLOW)
	# Рамка кнопки.
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(0, -0.055 + s * 0.031, 0.0205), Vector3(0.30, 0.003, 0.002))
		kit.box(Vector3(s * 0.1485, -0.055, 0.0205), Vector3(0.003, 0.059, 0.002))
	_sign_tilted(kit.at, Vector3(0, 0.052, 0.0212), "RootRunner не установлен", 34, Color(0.74, 0.82, 0.88))
	_sign_tilted(kit.at, Vector3(0, -0.055, 0.0212), "Установить", 52, AMBER)
	add_child(kit.instance("Device"))
	_solid(DEVICE + Vector3(0, 0.6, 0), Vector3(0.34, 1.2, 0.34))
	_glow = OmniLight3D.new()
	_glow.position = DEVICE + turn * Vector3(0, 1.14, 0.22)
	_glow.light_color = AMBER
	_glow.light_energy = 0.30
	_glow.omni_range = 1.5
	_glow.light_specular = 0.0
	add_child(_glow)



func _sign_tilted(frame: Transform3D, pos: Vector3, text: String, size: int, color: Color) -> void:
	var label := _sign(Vector3.ZERO, 0.0, text, size, color, 0.00078, false)
	label.transform = frame * Transform3D(Basis.IDENTITY, pos)


func _way_home() -> void:
	var portal := Portal.new()
	portal.name = "Way"
	portal.position = HOME_AT
	portal.rotation.y = PI
	add_child(portal)
	portal.setup(_solid(HOME_AT + Vector3(0, Portal.TOP * 0.5, 0.3), Vector3(Portal.HALF * 2.0, Portal.TOP, 0.05)))
	portal.lead_home()
	# Тыльная сторона: портал стоит сам по себе, его можно обойти.
	var kit := Kit.new()
	kit.at = Transform3D(Basis(Vector3.UP, PI), HOME_AT)
	kit.paint(Color(0.075, 0.08, 0.09), 0.6, true).box(Vector3(0, 1.075, -0.375), Vector3(1.20, 2.15, 0.06), 0.01)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.535, 1.075, -0.18), Vector3(0.13, 2.15, 0.34), 0.008)
	kit.box(Vector3(0, 2.40, -0.12), Vector3(1.20, 0.50, 0.05), 0.01)
	kit.box(Vector3(0, 2.115, -0.18), Vector3(1.20, 0.07, 0.34), 0.008)
	add_child(kit.instance("WayBack"))
	for s: float in [-1.0, 1.0]:
		_solid(HOME_AT + Vector3(s * 0.53, 1.1, 0.19), Vector3(0.14, 2.2, 0.42))


func _dust() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var quad := QuadMesh.new()
	quad.size = Vector2(2, 2)
	var many := MultiMesh.new()
	many.transform_format = MultiMesh.TRANSFORM_3D
	many.use_custom_data = true
	many.mesh = quad
	many.instance_count = 170
	for k in many.instance_count:
		var turn := rng.randf() * TAU
		var reach := sqrt(rng.randf()) * 2.6
		many.set_instance_transform(k, Transform3D(Basis.IDENTITY, Vector3(cos(turn) * reach, rng.randf_range(0.15, 2.5), sin(turn) * reach)))
		many.set_instance_custom_data(k, Color(rng.randf(), rng.randf(), rng.randf(), rng.randf_range(0.0012, 0.0032)))
	var dust := MultiMeshInstance3D.new()
	dust.name = "Dust"
	dust.multimesh = many
	dust.material_override = _air_material(0.0)
	dust.custom_aabb = AABB(Vector3(-3, 0, -3), Vector3(6, 3, 6))
	dust.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(dust)
	var cone := CylinderMesh.new()
	cone.top_radius = 0.19
	cone.bottom_radius = 1.50
	cone.height = LAMP.y - 0.05
	cone.radial_segments = 48
	cone.cap_top = false
	cone.cap_bottom = false
	var beam := MeshInstance3D.new()
	beam.name = "Beam"
	beam.mesh = cone
	beam.position = Vector3(LAMP.x, cone.height * 0.5 + 0.02, LAMP.z)
	beam.material_override = _air_material(1.0)
	beam.material_override.set_shader_parameter("lamp", Vector3(0, cone.height * 0.5, 0))
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(beam)


func _air_material(beam: float) -> ShaderMaterial:
	var out := ShaderMaterial.new()
	out.shader = DUST
	out.set_shader_parameter("beam", beam)
	out.set_shader_parameter("lamp", LAMP)
	_air.append(out)
	return out


func crossed(point: Vector3) -> Dictionary:
	var at := to_local(point)
	return {"kind": "home"} if at.z > HOME_AT.z + 0.06 and at.z < HOME_AT.z + 0.3 and absf(at.x - HOME_AT.x) < Portal.HALF else {}


## Кто далеко ушёл в темноту, идёт навстречу тому же свету. Вызывается каждый кадр с местом игрока.
func keep(point: Vector3) -> void:
	var step := (point - _last) * Vector3(1, 0, 1)
	_last = point
	_near.global_position = point + Vector3(0, 2.0, 0)
	if (to_local(point) * Vector3(1, 0, 1)).length() < FAR or step.length_squared() < 1e-8:
		return
	# Чуть в стороне, чтобы не упереться прямо в портал или стол.
	var ahead := step.normalized().rotated(Vector3.UP, 0.05)
	_shift(point + ahead * (FAR - 0.2) - Vector3(0, point.y, 0) - global_position)


## Места для сидения заданы в мире, поэтому переезжают вместе с комнатой.
func _shift(by: Vector3) -> void:
	position += by
	for seat in seats:
		seat.at += by
		if seat.has("keys"):
			seat.keys += by
		if seat.has("via"):
			seat.via = seat.via.map(func(p: Vector3) -> Vector3: return p + by)


## Свет загорается: дымка светлеет и отступает. environment возвращает прежний вид main.gd при входе в следующую комнату.
func wake(environment: Environment) -> void:
	var rise := create_tween().set_parallel().set_ease(Tween.EASE_IN).set_trans(Tween.TRANS_QUAD)
	rise.tween_property(environment, "fog_light_color", DAWN, RISE)
	rise.tween_property(environment, "background_color", DAWN, RISE)
	rise.tween_property(environment, "ambient_light_color", Color(0.80, 0.82, 0.84), RISE)
	rise.tween_property(environment, "fog_depth_end", 16.0, RISE)
	rise.tween_property(_lamp_light, "light_energy", 11.0, RISE)
	rise.tween_property(_lamp_light, "spot_angle", 74.0, RISE)
	rise.tween_property(_glow, "light_energy", 1.6, RISE)
	rise.tween_method(func(value: float) -> void:
		for one in _air:
			one.set_shader_parameter("power", value), 1.0, 3.0, RISE)


func _process(dt: float) -> void:
	_time += dt
	if _glow.light_energy < 1.0:
		_glow.light_energy = 0.26 + 0.10 * sin(_time * 1.7)
