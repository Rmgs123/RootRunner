extends RefCounted
## Общие материалы стен, пола и мягких теней у основания.
## Зерно и пятна лежат в текстуре с уменьшенными копиями: дешевле расчёта в шейдере и не рябит вдали.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const WALL := preload("res://shaders/wall.gdshader")
const FLOOR := preload("res://shaders/floor.gdshader")
const WOOD := preload("res://shaders/wood.gdshader")
const GROUND := preload("res://shaders/ground_shadow.gdshader")

static var _grain: ImageTexture
static var _ground: ShaderMaterial


static func wall(params := {}) -> ShaderMaterial:
	return _make(WALL, params)


static func floor(params := {}) -> ShaderMaterial:
	return _make(FLOOR, params)


static func planks(params := {}) -> ShaderMaterial:
	return _make(WOOD, params)


static func _make(shader: Shader, params: Dictionary) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("grain_map", _texture())
	for key: String in params:
		mat.set_shader_parameter(key, params[key])
	return mat


## R — крупные пятна, G — мелкое зерно.
static func _texture() -> ImageTexture:
	if _grain:
		return _grain
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = 0.012
	noise.fractal_octaves = 4
	var cloud := noise.get_seamless_image(256, 256)
	noise.seed = 7
	noise.frequency = 0.22
	noise.fractal_octaves = 2
	var fine := noise.get_seamless_image(256, 256)
	cloud.convert(Image.FORMAT_L8)
	fine.convert(Image.FORMAT_L8)
	var a := cloud.get_data()
	var b := fine.get_data()
	var both := PackedByteArray()
	both.resize(a.size() * 2)
	for k in a.size():
		both[k * 2] = a[k]
		both[k * 2 + 1] = b[k]
	var image := Image.create_from_data(256, 256, false, Image.FORMAT_RG8, both)
	image.generate_mipmaps()
	_grain = ImageTexture.create_from_image(image)
	return _grain


## Затемнение пола у оснований: сажает мебель на пол без карт теней. rects — следы предметов по XZ.
static func ground(rects: Array, spread := 0.32, strength := 0.62) -> MeshInstance3D:
	var v := PackedVector3Array()
	var c := PackedColorArray()
	var add := func(x: float, z: float, dark: float) -> void:
		v.append(Vector3(x, 0.004, z))
		c.append(Color(dark, 0, 0))
	for r: Rect2 in rects:
		var xs := [r.position.x - spread, r.position.x, r.end.x, r.end.x + spread]
		var zs := [r.position.y - spread, r.position.y, r.end.y, r.end.y + spread]
		for i in 3:
			for j in 3:
				var dark := func(a: int, b: int) -> float: return strength if a in [1, 2] and b in [1, 2] else 0.0
				# Диагональ угла идёт от предмета наружу, иначе градиент ломается.
				var flip := (i == 0) == (j == 0) and i != 1 and j != 1
				var order := [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]] if flip else [[0, 0], [1, 0], [0, 1], [1, 0], [1, 1], [0, 1]]
				for p: Array in order:
					add.call(xs[i + p[0]], zs[j + p[1]], dark.call(i + p[0], j + p[1]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = v
	arrays[Mesh.ARRAY_COLOR] = c
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	Kit.remember(mesh, arrays)
	if _ground == null:
		_ground = ShaderMaterial.new()
		_ground.shader = GROUND
	mesh.surface_set_material(0, _ground)
	var node := MeshInstance3D.new()
	node.name = "GroundShadow"
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return node
