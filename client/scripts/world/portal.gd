extends Node3D
## Портал сохранённого сервера. Начало координат — низ проёма на плоскости стены, лицо в комнату, +Z.
## Показывает цель, путь, актуальность сведений и ход подключения. Сам ничего не проверяет и не подключает.
## За проёмом нарисован зал сервера. Это общий вид, сведений о конкретной машине в нём нет.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Fit := preload("res://scripts/world/fit.gd")
const PORTAL := preload("res://shaders/portal.gdshader")

const HALF := 0.46
const TOP := 2.05
## Глубина, на которой стоит светящаяся плоскость.
const FILM := 0.20
const BOARD := Vector2(1.38, 0.56)
## Порядок состояний общий с portal.gdshader.
const STATES := ["fresh", "stale", "unknown", "home", "linking", "refused", "linked"]
const TONE := [Color(0.30, 0.86, 0.96), Color(1.0, 0.62, 0.24), Color(0.68, 0.76, 0.94), Color(1.0, 0.72, 0.44), Color(0.36, 0.90, 1.0), Color(1.0, 0.50, 0.30), Color(0.42, 0.92, 0.64)]
## Срез верхних углов проёма. Боковины не касаются стены, иначе поверхности спорили бы.
const CUT := 0.24
const INNER := Vector2(HALF - 0.006, TOP - 0.006)

static var _frame: ArrayMesh
static var _glow: ArrayMesh
static var _cover_mesh: ArrayMesh
static var _badge: QuadMesh
static var _shader: ShaderMaterial

## ID записи. Пусто — место свободно.
var profile := ""
var state := "unknown"

var _surface: MeshInstance3D
var _cover: MeshInstance3D
var _light: OmniLight3D
var _shape: CollisionShape3D
var _solid := false
var _width := BOARD.x - 0.11
var _name: Label3D
var _address: Label3D
var _state: Label3D
var _route: Label3D
var _mark: Label3D
var _free: Label3D


## shape закрывает проём. solid — плёнка держит и у занятого места: проходят после подключения, а не сквозь неё.
func setup(shape: CollisionShape3D, solid := false) -> void:
	_shape = shape
	_solid = solid
	_part(_frame_mesh())
	_surface = _part(_glow_mesh())
	_cover = _part(_closed_mesh())
	var left := -BOARD.x * 0.5 + 0.055
	_name = _label(Vector3(left, 2.615, 0), 62, Color(0.96, 0.97, 1.0))
	_name.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_name.line_spacing = -8.0
	_address = _label(Vector3(left, 2.500, 0), 42, Color(0.72, 0.80, 0.86))
	_route = _label(Vector3(left, 2.410, 0), 34, Color(0.60, 0.66, 0.72))
	_state = _label(Vector3(left + 0.070, 2.315, 0), 36, Color.WHITE)
	_mark = _label(Vector3(-left, 2.410, 0), 34, Color(1.0, 0.86, 0.62))
	_mark.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_mark.text = "выбран"
	_free = _label(Vector3(0, 2.46, 0), 44, Color(0.42, 0.45, 0.49))
	_free.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_free.text = "место свободно"
	_light = OmniLight3D.new()
	_light.position = Vector3(0, 1.2, 0.45)
	_light.light_energy = 0.38
	_light.light_specular = 0.2
	_light.omni_range = 2.3
	add_child(_light)
	bind({}, "")


func bind(record: Dictionary, freshness: String) -> void:
	profile = record.get("id", "")
	var filled := not record.is_empty()
	for node: Node3D in [_surface, _name, _address, _route, _state, _light]:
		node.visible = filled
	_cover.visible = not filled
	_free.visible = not filled
	_shape.set_deferred("disabled", filled and not _solid)
	set_chosen(false)
	if not filled:
		return
	_title(record.name if record.name else "Без названия", _width)
	Fit.line(_address, record.address, _width)
	Fit.line(_route, record.route, _width - 0.24)
	show_state(record.state, freshness)


## Состояние сведений или подключения и строка под ним.
func show_state(value: String, text: String, progress := 0.0) -> void:
	state = value
	var k := STATES.find(value)
	Fit.line(_state, text, _width - 0.07)
	_state.modulate = TONE[k]
	_light.light_color = TONE[k]
	_light.light_energy = 0.30 if value == "unknown" else 0.62
	_surface.set_instance_shader_parameter("state", k)
	set_progress(progress)


## Доля пути до входа: столько делений на раме горит.
func set_progress(value: float) -> void:
	_surface.set_instance_shader_parameter("progress", value)


## Обратный путь из мира сервера: ровный тёплый свет, без сведений о проверке.
func lead_home() -> void:
	bind({"id": "home", "name": "Домой", "address": "Личная серверная", "route": "", "state": "unknown"}, "")
	_name.modulate = Color(1.0, 0.90, 0.76)
	_name.position.y = 2.52
	_address.position.y = 2.38
	show_state("home", "")
	_state.modulate.a = 0.0


## Отдельный значок свежести радиуса r лицом к +Z.
static func badge(r: float) -> MeshInstance3D:
	if _badge == null:
		_badge = QuadMesh.new()
		_badge.size = Vector2(2, 2)
	var node := MeshInstance3D.new()
	node.mesh = _badge
	node.material_override = _material()
	node.scale = Vector3(r, r, 1)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.set_instance_shader_parameter("lone", 1.0)
	return node


static func _material() -> ShaderMaterial:
	if _shader == null:
		_shader = ShaderMaterial.new()
		_shader.shader = PORTAL
		_shader.set_shader_parameter("opening", INNER)
		_shader.set_shader_parameter("cut", CUT)
	return _shader


## Длинное название занимает две строки мельче, а не обрезается сразу.
func _title(text: String, width: float) -> void:
	var room := width / _name.pixel_size
	_name.set_meta("size", 62)
	_name.autowrap_mode = TextServer.AUTOWRAP_OFF
	if Fit.measure(text, 62) * 0.8 <= room:
		Fit.line(_name, text, width)
		return
	_name.font_size = 38
	_name.width = room
	_name.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_name.text = Fit.middle(text, 38, room * 1.75)


func set_chosen(value: bool) -> void:
	_mark.visible = value and not profile.is_empty()
	_surface.set_instance_shader_parameter("chosen", 1.0 if value else 0.0)


func _part(mesh: ArrayMesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	add_child(node)
	return node


func _label(pos: Vector3, size: int, color: Color) -> Label3D:
	var label := Label3D.new()
	label.font_size = size
	label.pixel_size = 0.0015
	label.outline_size = 0
	label.modulate = color
	label.shaded = false
	label.double_sided = false
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.position = pos + Vector3(0, 0, 0.074)
	Fit.sharp(label)
	add_child(label)
	return label


## Контур от левого низа через верх к правому низу. half — полуширина и высота, cut — срез углов.
static func _path(half: Vector2, cut: float, z: float) -> Array[Vector3]:
	return [Vector3(-half.x, 0, z), Vector3(-half.x, half.y - cut, z), Vector3(-half.x + cut, half.y, z),
		Vector3(half.x - cut, half.y, z), Vector3(half.x, half.y - cut, z), Vector3(half.x, 0, z)]


## Полоса между двумя контурами. Сторона, куда она смотрит, следует из порядка контуров.
static func _strip(kit: Kit, a: Array[Vector3], b: Array[Vector3]) -> void:
	for k in a.size() - 1:
		var n := (a[k + 1] - a[k]).cross(b[k] - a[k]).normalized()
		kit.quad(a[k], a[k + 1], b[k + 1], b[k], n)


static func _frame_mesh() -> ArrayMesh:
	if _frame:
		return _frame
	var kit := Kit.new()
	var steel := Color(0.36, 0.375, 0.395)
	var grow := func(by: float) -> Vector2: return INNER + Vector2(by, by)
	# Глубокий проём, фаска, утопленный жёлоб под деления и широкая наружная рама.
	kit.paint(steel * 0.42, 0.45, true)
	_strip(kit, _path(INNER, CUT, -0.34), _path(INNER, CUT, 0.050))
	kit.paint(steel * 1.25, 0.28, true)
	_strip(kit, _path(INNER, CUT, 0.050), _path(grow.call(0.016), CUT, 0.066))
	kit.paint(steel * 0.22, 0.6)
	_strip(kit, _path(grow.call(0.016), CUT, 0.066), _path(grow.call(0.017), CUT, 0.056))
	_strip(kit, _path(grow.call(0.017), CUT, 0.056), _path(grow.call(0.043), CUT, 0.056))
	_strip(kit, _path(grow.call(0.043), CUT, 0.056), _path(grow.call(0.044), CUT, 0.072))
	kit.paint(steel, 0.36, true)
	var outer: Vector2 = Vector2(HALF + 0.135, TOP + 0.100)
	_strip(kit, _path(grow.call(0.044), CUT, 0.072), _path(outer - Vector2(0.014, 0.014), 0.10, 0.072))
	kit.paint(steel * 1.15, 0.3, true)
	_strip(kit, _path(outer - Vector2(0.014, 0.014), 0.10, 0.072), _path(outer, 0.10, 0.058))
	kit.paint(steel * 0.55, 0.5, true)
	_strip(kit, _path(outer, 0.10, 0.058), _path(outer, 0.10, -0.01))
	# Накладки с болтами на стойках рамы.
	for s: float in [-1.0, 1.0]:
		for y: float in [0.34, 1.10]:
			kit.paint(steel * 0.62, 0.45, true).box(Vector3(s * (HALF + 0.084), y, 0.0745), Vector3(0.062, 0.30, 0.012), 0.004)
			for by: float in [-0.12, 0.12]:
				kit.paint(steel * 1.3, 0.3, true).cylinder(Vector3(s * (HALF + 0.084), y + by, 0.079), Vector3(s * (HALF + 0.084), y + by, 0.0835), 0.0085, 10)
	# Порог: стальная решётка и кромка.
	kit.paint(steel * 0.45, 0.5, true).box(Vector3(0, 0.006, -0.14), Vector3(INNER.x * 2.0 - 0.004, 0.012, 0.39), 0.003)
	kit.paint(steel * 0.8, 0.4, true).box(Vector3(0, 0.005, 0.110), Vector3(HALF * 2.0 + 0.27, 0.010, 0.100), 0.004)
	# Табличка с адресом на двух кронштейнах.
	kit.paint(steel * 0.6, 0.4, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * 0.42, 2.165, 0.02), Vector3(0.05, 0.06, 0.03), 0.004)
	kit.box(Vector3(0, 2.455, 0.046), Vector3(BOARD.x + 0.030, BOARD.y + 0.030, 0.034), 0.008)
	kit.paint(Color(0.105, 0.12, 0.145), 0.62).box(Vector3(0, 2.455, 0.05), Vector3(BOARD.x, BOARD.y, 0.044), 0.006)
	_frame = kit.commit()
	return _frame


static func _glow_mesh() -> ArrayMesh:
	if _glow:
		return _glow
	var kit := Kit.new()
	# Плёнка из трёх частей по форме проёма.
	kit.paint(Color.BLACK)
	var low := INNER.y - CUT
	kit.quad(Vector3(-INNER.x, 0.012, -FILM), Vector3(INNER.x, 0.012, -FILM), Vector3(INNER.x, low, -FILM), Vector3(-INNER.x, low, -FILM), Vector3.BACK)
	kit.quad(Vector3(-INNER.x, low, -FILM), Vector3(INNER.x, low, -FILM), Vector3(INNER.x - CUT, INNER.y, -FILM), Vector3(-INNER.x + CUT, INNER.y, -FILM), Vector3.BACK)
	# Деления в жёлобе. UV.x — доля пути от пола до середины верха, одинаковая с обеих сторон.
	kit.paint(Color(0.5, 0, 0))
	var a := _path(INNER + Vector2(0.024, 0.024), CUT, 0.058)
	var b := _path(INNER + Vector2(0.036, 0.036), CUT, 0.058)
	var top := Vector3(0, a[2].y, 0.058)
	var top_b := Vector3(0, b[2].y, 0.058)
	var total := a[0].distance_to(a[1]) + a[1].distance_to(a[2]) + a[2].distance_to(top)
	for s: float in [1.0, -1.0]:
		var mirror := Vector3(s, 1, 1)
		var way := 0.0
		for k in 3:
			var p0 := a[k] * mirror
			var p1 := (a[k + 1] if k < 2 else top) * mirror
			var q0 := b[k] * mirror
			var q1 := (b[k + 1] if k < 2 else top_b) * mirror
			var next := way + p0.distance_to(p1) / total
			kit.quad(p0, p1, q1, q0, Vector3.BACK, [Vector2(way, 0), Vector2(next, 0), Vector2(next, 1), Vector2(way, 1)])
			way = next
	var c := Vector3(-BOARD.x * 0.5 + 0.079, 2.315, 0.0735)
	var r := 0.024
	kit.paint(Color.WHITE).quad(c + Vector3(-r, -r, 0), c + Vector3(r, -r, 0), c + Vector3(r, r, 0), c + Vector3(-r, r, 0), Vector3.BACK,
			[Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	_glow = kit.commit()
	_glow.surface_set_material(0, _material())
	return _glow


static func _closed_mesh() -> ArrayMesh:
	if _cover_mesh:
		return _cover_mesh
	var kit := Kit.new()
	kit.paint(Color(0.20, 0.215, 0.235), 0.55)
	for k in 4:
		kit.box(Vector3(0, TOP * (k + 0.5) / 4.0, -0.10), Vector3(HALF * 2.0 - 0.01, TOP / 4.0 - 0.012, 0.05), 0.008)
	kit.paint(Color(0.02, 0.022, 0.026), 0.9).box(Vector3(0, TOP * 0.5, -0.14), Vector3(HALF * 2.0, TOP, 0.02))
	_cover_mesh = kit.commit()
	return _cover_mesh
