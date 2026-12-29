extends Node3D
## Видимое тело игрока. Получает положение и взгляд, на перемещение не влияет.

const NeutralBody := preload("res://scripts/avatar/neutral_body.gd")
const Profile := preload("res://scripts/avatar/avatar_profile.gd")
const Motion := preload("res://scripts/avatar/motion.gd")
const Graphics := preload("res://scripts/graphics.gd")
const FEET := preload("res://shaders/feet_shadow.gdshader")
const TOON := preload("res://shaders/avatar_toon.gdshader")
## Отдельный слой: свет падает из любой комнаты, в снимок отражений персонаж не попадает.
const LAYER := 1 << 19

var motion := Motion.new()
## Точка между глазами в пространстве модели (лицо +Z).
var eye := Vector3(0, 1.6, 0.07)
static var _lined: Shader

var label := "нейтральный"
## Цвет куртки нейтрального персонажа. Задаётся до setup, позже — через paint.
var jacket := NeutralBody.JACKET
## Файл профиля, пусто у нейтрального.
var source := ""
var problem := ""

var _model: Node3D
var _skeleton: Skeleton3D
var _head: Array[MeshInstance3D] = []
var _body: Array[MeshInstance3D] = []
var _springs: SpringBoneSimulator3D
var _contact: MeshInstance3D
var _blink_shapes := []
## Остальные выражения лица: имя → текущее значение и формы.
var _faces := {}
## Материалы с тканью: им каждый кадр передаётся место ног.
var _cloth: Array[ShaderMaterial] = []
var _blink_wait := 2.0
var _blink_time := -1.0


## Читает профиль с диска. Пустой путь — нейтральный персонаж.
func setup(profile_path := "") -> void:
	var profile: Profile = null
	if not profile_path.is_empty():
		profile = Profile.new()
		profile.open(profile_path)
	wear(profile, profile_path)


## Собирает персонажа из уже прочитанного профиля: чтение может идти в фоновом потоке.
func wear(profile: Profile, profile_path := "") -> void:
	top_level = true
	var names := {}
	var data := {}
	if profile:
		if profile.problem.is_empty():
			source = profile_path
			_model = profile.scene
			_skeleton = profile.skeleton
			_head = profile.head_meshes
			_body = profile.body_meshes
			data = profile.data
			names = data.bones
			label = profile.data.get("title", "локальный")
			motion.tuning.merge(profile.data.get("tuning", {}), true)
			var looks: Dictionary = profile.data.get("expressions", {})
			_blink_shapes = _shapes(looks.get("blink", []))
			for name: String in looks:
				if name != "blink":
					_faces[name] = {"value": 0.0, "shapes": _shapes(looks[name])}
		else:
			problem = profile.problem
			push_warning("Персонаж не загружен: %s. Используется нейтральный." % problem)
	if _model == null:
		var neutral := NeutralBody.new()
		neutral.build(jacket)
		_model = neutral.skeleton
		_skeleton = neutral.skeleton
		_head = [neutral.head]
		_body = [neutral.body]
	add_child(_model)
	motion.setup(_skeleton, names)
	motion.fit(data)
	_find_cloth()
	_springs = _skeleton.get_node_or_null("Springs")
	for node in _head + _body:
		node.extra_cull_margin = 0.5
		node.layers = LAYER
	_add_contact()
	var left := _skeleton.find_bone(names.get("LeftEye", "LeftEye"))
	var right := _skeleton.find_bone(names.get("RightEye", "RightEye"))
	if data.has("eye"):
		eye = Vector3(data.eye[0], data.eye[1], data.eye[2])
	elif left >= 0 and right >= 0:
		eye = (_skeleton.get_bone_global_rest(left).origin + _skeleton.get_bone_global_rest(right).origin) * 0.5


## Другой цвет куртки. У своих моделей куртки нет, там ничего не меняется.
func paint(colour: Color) -> void:
	jacket = colour
	if source.is_empty() and _model:
		var other := NeutralBody.new()
		other.build(colour)
		_body[0].mesh = other.body.mesh
		_head[0].mesh = other.head.mesh
		other.skeleton.free()


## 0 — обычный вид, 1 — фигуры не видно.
func fade(value: float) -> void:
	for node in _head + _body:
		node.transparency = value
	_contact.transparency = value


func reset(root: Vector3, yaw: float) -> void:
	global_transform = Transform3D(Basis(Vector3.UP, yaw + PI), root)
	motion.reset(root, yaw)
	if _springs:
		_springs.reset()


func tick(dt: float, root: Vector3, yaw: float, velocity: Vector3, look_yaw: float, look_pitch: float) -> void:
	global_transform = Transform3D(Basis(Vector3.UP, yaw + PI), root)
	motion.update(dt, root, yaw, velocity, look_yaw, look_pitch)
	_lay_cloth()
	_emote(dt)
	_blink(dt)
	if _contact.visible:
		var feet := motion.footprints()
		_contact.material_override.set_shader_parameter("left_foot", feet[0])
		_contact.material_override.set_shader_parameter("right_foot", feet[1])


## Ткань помечена цветом вершин при подготовке модели. Без метки поправка не включается.
func _find_cloth() -> void:
	if motion.skirt.chains.is_empty():
		return
	for node in _body:
		for k in node.mesh.get_surface_count():
			if not node.mesh.surface_get_format(k) & Mesh.ARRAY_FORMAT_COLOR:
				continue
			var mat := node.get_surface_override_material(k) as ShaderMaterial
			if mat and mat.shader == TOON:
				mat.shader = _two_sided()
			while mat:
				mat.set_shader_parameter("has_cloth", true)
				_cloth.append(mat)
				mat = mat.next_pass as ShaderMaterial


## У ткани без подкладки видна изнанка, у остального тела — нет. Без неё под поднятым краем был бы чёрный контур дальней стороны.
static func _two_sided() -> Shader:
	if _lined == null:
		_lined = Shader.new()
		_lined.code = TOON.code.replace("cull_back", "cull_disabled").replace("void fragment() {", "void fragment() {\n\tif (!FRONT_FACING && (COLOR.r < 0.5 || COLOR.b > 0.5)) {\n\t\tdiscard;\n\t}")
	return _lined


## Видеокарта готовит материалы под состав сетки, и первый персонаж на новом компьютере давал бы кадр в 150 мс.
## Треугольник нулевого размера с теми же материалами и составом собирает всё заранее, следующий запуск берёт готовое с диска.
static func warm(parent: Node) -> void:
	var skeleton := Skeleton3D.new()
	skeleton.add_bone("Root")
	var mesh := ArrayMesh.new()
	for cloth: bool in [false, true]:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
		arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
		arrays[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
		arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])
		arrays[Mesh.ARRAY_BONES] = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
		arrays[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])
		if cloth:
			arrays[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mat := ShaderMaterial.new()
		mat.shader = _two_sided() if cloth else TOON
		mat.next_pass = ShaderMaterial.new()
		mat.next_pass.shader = Profile.OUTLINE
		mesh.surface_set_material(mesh.get_surface_count() - 1, mat)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.custom_aabb = AABB(Vector3.ONE * -50.0, Vector3.ONE * 100.0)
	node.layers = LAYER
	skeleton.add_child(node)
	parent.add_child(skeleton)
	node.skeleton = NodePath("..")
	node.skin = skeleton.create_skin_from_rest_transforms()
	parent.get_tree().create_timer(1.0).timeout.connect(skeleton.queue_free)


func _lay_cloth() -> void:
	if _cloth.is_empty():
		return
	var legs: Array = motion.leg_lines()
	for mat in _cloth:
		mat.set_shader_parameter("leg_from", legs[0])
		mat.set_shader_parameter("leg_to", legs[1])
		mat.set_shader_parameter("leg_size", legs[2])


## Мимика жеста. Плавно, поверх неё работает моргание.
func _emote(dt: float) -> void:
	var want: String = Motion.Acts.FACE.get(motion.act, "")
	for name: String in _faces:
		var face: Dictionary = _faces[name]
		var goal := 1.0 if name == want else 0.0
		if is_equal_approx(face.value, goal):
			continue
		face.value = move_toward(face.value, goal, dt / 0.22)
		for item: Array in face.shapes:
			item[0].set_blend_shape_value(item[1], smoothstep(0.0, 1.0, face.value))


## Мягкое пятно под стопами заменяет карту теней на лёгком и среднем уровне.
func _add_contact() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(1.5, 1.5)
	var mat := ShaderMaterial.new()
	mat.shader = FEET
	_contact = MeshInstance3D.new()
	_contact.name = "Contact"
	_contact.mesh = plane
	_contact.material_override = mat
	_contact.position.y = 0.006
	_contact.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_contact)
	add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)


func apply_graphics(settings: Dictionary) -> void:
	_contact.visible = not settings.shadows


## Вид из глаз прячет только голову, прижатая к стене камера — всю фигуру. Тень остаётся.
func set_shown(head: bool, body := true) -> void:
	for node in _head:
		_show(node, head and body)
	for node in _body:
		_show(node, body)


static func _show(node: GeometryInstance3D, value: bool) -> void:
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if value else GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY


func is_head_visible() -> bool:
	return _head[0].cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON


func is_body_visible() -> bool:
	return _body[0].cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON


func _shapes(names: Array) -> Array:
	var out := []
	for node in _head:
		for name: String in names:
			var id := node.find_blend_shape_by_name(name)
			if id >= 0:
				out.append([node, id])
	return out


func _blink(dt: float) -> void:
	if _blink_shapes.is_empty() or motion.act == "stretch":
		return
	if _blink_time < 0.0:
		_blink_wait -= dt
		if _blink_wait > 0.0:
			return
		_blink_time = 0.0
		_blink_wait = randf_range(2.2, 5.5)
	_blink_time += dt
	var value := smoothstep(0.0, 0.06, _blink_time) * (1.0 - smoothstep(0.09, 0.20, _blink_time))
	if _blink_time > 0.2:
		_blink_time = -1.0
		value = 0.0
	for item: Array in _blink_shapes:
		item[0].set_blend_shape_value(item[1], value)
