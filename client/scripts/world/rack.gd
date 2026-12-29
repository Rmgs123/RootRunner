extends Node3D
## Стойка. Лицо смотрит в −Z, начало координат — центр основания.
## Состояние только отображается: смена состояния не пересоздаёт геометрию и ничего не запускает.
## Геометрия общая: стойки одного набора и варианта в любых комнатах используют одни меши,
## различаются только цвет группы, питание и сдвиг мигания.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Gear := preload("res://scripts/world/gear.gd")
const Fit := preload("res://scripts/world/fit.gd")
const Graphics := preload("res://scripts/graphics.gd")
const STATUS := preload("res://shaders/status.gdshader")

const WIDTH := 0.6
const HEIGHT := 2.1
const DEPTH := 1.1
const RAIL_Z := -0.465
const BOTTOM := 0.098
## Сколько вариантов укладки патч-кордов у каждого набора.
const VARIANTS := 2

const RUNNING := "running"
const STOPPED := "stopped"
const UNKNOWN := "unknown"

const TEXT := {RUNNING: "РАБОТАЕТ", STOPPED: "ОСТАНОВЛЕНО", UNKNOWN: "НЕТ ДАННЫХ",
	"failed": "СБОЙ", "restarting": "ПЕРЕЗАПУСК", "changing": "ПЕРЕХОД", "completed": "ЗАВЕРШЕНО"}
const TONE := {RUNNING: Color(0.35, 1.0, 0.66), STOPPED: Color(1.0, 0.66, 0.28), UNKNOWN: Color(0.74, 0.80, 0.92),
	"failed": Color(1.0, 0.32, 0.30), "restarting": Color(1.0, 0.79, 0.30), "changing": Color(0.38, 0.82, 1.0), "completed": Color(0.58, 0.90, 0.86)}

const LAYOUT := {
	"compute": ["power", "compute", "compute", "compute", "compute", "blank", "compute", "compute", "server", "server", "server", "blank", "patch", "manager", "switch", "server", "server", "server", "blank", "server"],
	"storage": ["power", "storage", "storage", "storage", "storage", "storage", "storage", "blank", "storage", "storage", "storage", "storage", "server", "server", "server", "server", "blank", "patch", "manager", "switch", "blank", "storage", "storage", "storage", "blank"],
	"web": ["power", "bezel", "bezel", "bezel", "bezel", "server", "server", "bezel", "bezel", "bezel", "server", "server", "blank", "bezel", "bezel", "bezel", "patch", "manager", "switch", "blank", "bezel", "server", "server", "server", "blank", "bezel"],
	"network": ["power", "bezel", "bezel", "blank", "bezel", "bezel", "blank", "patch", "manager", "switch", "blank", "patch", "manager", "switch", "blank", "patch", "manager", "switch", "blank", "patch", "manager", "switch", "blank", "server", "server", "server", "server", "blank", "patch", "manager", "switch", "blank", "bezel", "bezel"],
	"empty": ["power", "blank", "server", "server"],
}

static var _meshes := {}
static var _status_mesh: ArrayMesh
static var _shadow_mesh: BoxMesh

var object_id := ""
var state := UNKNOWN
var stale := false

var _near: MeshInstance3D
var _far: MeshInstance3D
var _status: MeshInstance3D
var _state_label: Label3D
var _resource: Label3D
var _monitor: RefCounted


func setup(id: String, code: String, kind: String, accent: Color, seed_value: int) -> void:
	object_id = id
	name = code
	var variant := absi(seed_value) % VARIANTS
	_near = _part("Near", _mesh(kind, variant, false))
	_far = _part("Far", _mesh(kind, variant, true))
	for node: MeshInstance3D in [_near, _far]:
		node.set_instance_shader_parameter("accent", accent)
		node.set_instance_shader_parameter("shift", float(absi(seed_value) % 997) / 997.0)
	_status = _part("Status", _status_shape())
	# Тень отбрасывает простой короб.
	if _shadow_mesh == null:
		_shadow_mesh = BoxMesh.new()
		_shadow_mesh.size = Vector3(WIDTH, HEIGHT, DEPTH - 0.11)
	var shadow := _part("Shadow", _shadow_mesh)
	shadow.position = Vector3(0, HEIGHT * 0.5, 0.055)
	shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	var title := _label(code, 64, Color(0.92, 0.95, 1.0), 11.0)
	title.position.x = 0.222
	_state_label = _label("", 36, Color.WHITE, 6.5)
	_state_label.position.x = 0.050
	_resource = _label("", 34, Color.WHITE, 5.0)
	_resource.position = Vector3(0.22, 1.950, -DEPTH * 0.5 - 0.005)
	_resource.outline_size = 9
	add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)
	set_state(UNKNOWN)


func set_state(value: String, is_stale := false) -> void:
	state = value if TEXT.has(value) else UNKNOWN
	stale = is_stale
	for node: MeshInstance3D in [_near, _far]:
		node.set_instance_shader_parameter("power", 1.0 if state == RUNNING else 0.0)
		node.set_instance_shader_parameter("fresh", 0.25 if stale else 1.0)
	_status.set_instance_shader_parameter("state", TEXT.keys().find(state))
	_status.set_instance_shader_parameter("stale", 1.0 if stale else 0.0)
	Fit.line(_state_label, ("УСТАРЕЛО · " if stale else "") + TEXT[state], 0.28)
	_state_label.modulate = TONE[state].darkened(0.45) if stale else TONE[state]


func observe(monitor: RefCounted) -> void:
	_monitor = monitor
	_update()
	monitor.changed.connect(_update)


func _update() -> void:
	var group: Dictionary = _monitor.source(str(name))
	var item: Dictionary = group.rows.get(group.slots.get(str(name), ""), {})
	var old: bool = group.status != "ok" and not item.is_empty()
	set_state(item.get("state", UNKNOWN), old)
	var label: String = item.get("name", "systemd" if group.prefix == "A" else "Docker")
	if _resource.get_meta("full", "") != label:
		_resource.set_meta("full", label)
		Fit.line(_resource, label, 0.44)


## Граница общая и без запаса: иначе в полосе запаса могут скрыться оба вида.
func apply_graphics(settings: Dictionary) -> void:
	_near.visibility_range_end = settings.near
	_far.visibility_range_begin = settings.near


func _part(title: String, mesh: Mesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = title
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


static func _mesh(kind: String, variant: int, far: bool) -> ArrayMesh:
	var key := "%s/%d/%s" % [kind, variant, far]
	if not _meshes.has(key):
		var kit := Kit.new()
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(kind) + variant
		_draw_frame(kit, far)
		_draw_gear(kit, kind, far, rng)
		var mesh := kit.commit()
		# Расстояние для смены вида считается от середины габарита, поэтому габарит у обоих видов один.
		mesh.custom_aabb = AABB(Vector3(-0.31, 0, -0.62), Vector3(0.62, 2.12, 1.24))
		_meshes[key] = mesh
	return _meshes[key]


static func _draw_gear(kit: Kit, kind: String, far: bool, rng: RandomNumberGenerator) -> void:
	var rng_seed := rng.seed
	var level := 0
	var patch := -1.0
	for item: String in LAYOUT[kind]:
		var units: int = Gear.UNITS[item]
		if level + units > 42:
			break
		var y := BOTTOM + level * Gear.U
		kit.at = Transform3D(Basis.IDENTITY, Vector3(0, y, RAIL_Z))
		Gear.draw(kit, item, far, rng)
		if item == "patch":
			patch = y
		elif item == "switch" and patch >= 0.0:
			kit.at = Transform3D(Basis.IDENTITY, Vector3(0, 0, RAIL_Z))
			Gear.cords(kit, patch, y, far, hash([kind, level, rng_seed]))
			patch = -1.0
		level += units
	# Тёмный тыл за панелями и крышка верхнего блока.
	kit.at = Transform3D.IDENTITY
	var h := level * Gear.U
	kit.paint(Color(0.05, 0.053, 0.06), 0.8).face(Vector3(0, BOTTOM + h * 0.5, RAIL_Z - 0.012), Vector2(0.445, h))
	var top := BOTTOM + h
	kit.paint(Gear.STEEL * 0.6, 0.5, true).quad(Vector3(-0.2225, top, RAIL_Z - 0.014), Vector3(0.2225, top, RAIL_Z - 0.014),
			Vector3(0.2225, top, 0.24), Vector3(-0.2225, top, 0.24), Vector3.UP)


static func _draw_frame(kit: Kit, far: bool) -> void:
	var black := Color(0.135, 0.145, 0.16)
	var f := -DEPTH * 0.5
	kit.paint(black, 0.42)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.276, HEIGHT * 0.5, f + 0.030), Vector3(0.046, HEIGHT - 0.03, 0.060), 0.0 if far else 0.005)
		kit.box(Vector3(s * 0.276, HEIGHT * 0.5, -f - 0.030), Vector3(0.046, HEIGHT - 0.03, 0.060))
		kit.box(Vector3(s * 0.294, HEIGHT * 0.5, 0), Vector3(0.010, HEIGHT - 0.06, DEPTH - 0.10))
	kit.box(Vector3(0, HEIGHT - 0.012, 0), Vector3(WIDTH - 0.002, 0.024, DEPTH))
	kit.box(Vector3(0, 0.052, f + 0.040), Vector3(0.508, 0.080, 0.050))
	kit.box(Vector3(0, 0.030, 0), Vector3(WIDTH - 0.004, 0.030, DEPTH - 0.01))
	# Монтажные рейки с отверстиями видны там, где нет оборудования.
	kit.paint(Color(0.34, 0.355, 0.375), 0.4, true, Kit.HOLES)
	for s: float in [-1.0, 1.0]:
		kit.face(Vector3(s * 0.2375, BOTTOM + 21 * Gear.U, RAIL_Z + 0.002), Vector2(0.030, 42 * Gear.U), Vector2(1, 42))
	# Задняя дверь.
	kit.paint(Color(0.46, 0.48, 0.52), 0.5, false, Kit.PERFORATED).box(Vector3(0, 1.04, -f - 0.012), Vector3(0.50, 1.94, 0.012))
	kit.paint(black, 0.4)
	for y: float in [0.10, 1.04, 1.98]:
		kit.box(Vector3(0, y, -f - 0.004), Vector3(0.52, 0.045, 0.014))
	kit.paint(Color(0.5, 0.52, 0.55), 0.3, true).box(Vector3(0.20, 1.04, -f + 0.006), Vector3(0.022, 0.16, 0.018))
	# Козырёк под дисплей. Кончается под верхней балкой: их лица в одной плоскости.
	kit.paint(black * 0.85, 0.6).box(Vector3(0, 2.027, f + 0.022), Vector3(0.508, 0.094, 0.044))
	# Матовый: блик лампы не должен закрывать слово состояния.
	kit.paint(Color(0.012, 0.014, 0.018), 0.85).box(Vector3(0, 2.030, f - 0.0005), Vector3(0.486, 0.078, 0.004))


## Полоса слева от зрителя и значок перед надписью.
static func _status_shape() -> ArrayMesh:
	if _status_mesh:
		return _status_mesh
	var kit := Kit.new()
	var f := -DEPTH * 0.5
	kit.paint(Color.BLACK).face(Vector3(0.272, 1.03, f - 0.0012), Vector2(0.010, 1.84), Vector2(0.010, 1.84))
	var c := Vector3(0.076, 2.030, f - 0.0040)
	var r := 0.0125
	kit.paint(Color.WHITE).quad(c + Vector3(-r, -r, 0), c + Vector3(r, -r, 0), c + Vector3(r, r, 0), c + Vector3(-r, r, 0), Vector3.FORWARD,
			[Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	_status_mesh = kit.commit()
	var mat := ShaderMaterial.new()
	mat.shader = STATUS
	_status_mesh.surface_set_material(0, mat)
	return _status_mesh


func _label(text: String, size: int, color: Color, seen_from: float) -> Label3D:
	var label := Label3D.new()
	label.text = text
	label.font_size = size
	label.pixel_size = 0.00078
	label.outline_size = 0
	label.modulate = color
	label.double_sided = false
	label.position = Vector3(0, 2.030, -DEPTH * 0.5 - 0.004)
	label.rotation.y = PI
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	Fit.sharp(label)
	label.visibility_range_end = seen_from
	add_child(label)
	return label
