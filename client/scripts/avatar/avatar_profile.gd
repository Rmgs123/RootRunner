extends RefCounted
## Описание внешнего персонажа вне res://: profile.json со схемой SCHEMA рядом с моделью.
## GLB читается при запуске, поэтому частные файлы не попадают в проект.

const SCHEMA := "rootrunner.avatar.v1"
const TOON := preload("res://shaders/avatar_toon.gdshader")
const OUTLINE := preload("res://shaders/outline.gdshader")

var data := {}
var folder := ""
var problem := ""
var scene: Node3D
var skeleton: Skeleton3D
var head_meshes: Array[MeshInstance3D] = []
var body_meshes: Array[MeshInstance3D] = []


## Путь абсолютный либо относительно корня репозитория.
func open(path: String) -> bool:
	var full := path
	if not path.is_absolute_path():
		full = ProjectSettings.globalize_path("res://").path_join("..").path_join(path).simplify_path()
	folder = full.get_base_dir()
	var text := FileAccess.get_file_as_string(full)
	if text.is_empty():
		return _fail("не найден профиль " + path.get_file())
	var parsed: Variant = JSON.parse_string(text)
	if not parsed is Dictionary or parsed.get("schema") != SCHEMA:
		return _fail("неизвестный формат профиля")
	data = parsed
	var document := GLTFDocument.new()
	var gltf := GLTFState.new()
	var file: String = folder.path_join(str(data.get("model", "")))
	if not FileAccess.file_exists(file) or document.append_from_file(file, gltf) != OK:
		return _fail("не удалось прочитать модель")
	scene = document.generate_scene(gltf)
	var found := scene.find_children("*", "Skeleton3D", true, false)
	if found.is_empty():
		return _fail("в модели нет скелета")
	skeleton = found[0]
	var missing := []
	for key: String in ["Hips", "Spine", "Head", "LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot",
			"LeftUpperArm", "LeftLowerArm", "LeftHand", "RightUpperArm", "RightLowerArm", "RightHand"]:
		if skeleton.find_bone(data.get("bones", {}).get(key, "")) < 0:
			missing.append(key)
	if not missing.is_empty():
		return _fail("нет костей: " + ", ".join(missing))
	for node: MeshInstance3D in scene.find_children("*", "MeshInstance3D", true, false):
		if String(node.name) in data.get("head_meshes", []):
			head_meshes.append(node)
		else:
			body_meshes.append(node)
		_materials(node)
	_springs()
	return true


## Ещё один такой же персонаж. Сетка и текстуры общие, поза, лицо и место ног в материалах ткани — свои.
func copy() -> RefCounted:
	var out: RefCounted = get_script().new()
	out.data = data
	out.folder = folder
	out.scene = scene.duplicate()
	out.skeleton = out.scene.get_node(scene.get_path_to(skeleton))
	for node in head_meshes:
		out.head_meshes.append(out.scene.get_node(scene.get_path_to(node)))
	for node in body_meshes:
		out.body_meshes.append(out.scene.get_node(scene.get_path_to(node)))
	if data.get("skirts", []):
		for node: MeshInstance3D in out.body_meshes:
			for k in node.mesh.get_surface_count():
				var mat := node.get_surface_override_material(k)
				if mat:
					mat = mat.duplicate()
					if mat.next_pass:
						mat.next_pass = mat.next_pass.duplicate()
					node.set_surface_override_material(k, mat)
	return out


func _fail(text: String) -> bool:
	problem = text
	if scene:
		scene.free()
		scene = null
	return false


func _materials(node: MeshInstance3D) -> void:
	var rules: Dictionary = data.get("materials", {})
	for k in node.mesh.get_surface_count():
		var source := node.mesh.surface_get_material(k) as BaseMaterial3D
		var rule: Dictionary = rules.get(source.resource_name if source else "", rules.get("*", {}))
		if source == null or rule.is_empty():
			continue
		if rule.get("hidden", false):
			var none := StandardMaterial3D.new()
			none.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
			none.albedo_color = Color(0, 0, 0, 0)
			node.set_surface_override_material(k, none)
			continue
		var mat := ShaderMaterial.new()
		mat.shader = TOON
		mat.set_shader_parameter("base_map", source.albedo_texture)
		for key: String in ["edge", "softness", "cutoff", "unlit_mix"]:
			if rule.has(key):
				mat.set_shader_parameter(key, rule[key])
		if rule.get("inside", false):
			mat.set_shader_parameter("inside", true)
		if rule.get("covered", false):
			mat.set_shader_parameter("covered", true)
		if rule.has("shade_tint"):
			mat.set_shader_parameter("shade_tint", Color(rule.shade_tint))
		if rule.has("outline"):
			var line := ShaderMaterial.new()
			line.shader = OUTLINE
			line.set_shader_parameter("width", rule.outline)
			line.set_shader_parameter("covered", rule.get("covered", false))
			line.set_shader_parameter("tint", Color(rule.get("outline_tint", "#1a1218")))
			mat.next_pass = line
		mat.render_priority = int(rule.get("priority", 0))
		node.set_surface_override_material(k, mat)


## Вторичное движение: хвост, волосы, одежда. Цепочки и ограничители задаёт профиль.
func _springs() -> void:
	var chains: Array = data.get("springs", [])
	if chains.is_empty():
		return
	var sim := SpringBoneSimulator3D.new()
	sim.name = "Springs"
	skeleton.add_child(sim)
	for item: Dictionary in data.get("colliders", []):
		var a := skeleton.find_bone(item.bone)
		var b := skeleton.find_bone(item.get("to", ""))
		if a < 0:
			continue
		var node: SpringBoneCollision3D = SpringBoneCollisionCapsule3D.new() if b >= 0 else SpringBoneCollisionSphere3D.new()
		node.set("radius", item.radius)
		sim.add_child(node)
		node.bone_name = item.bone
		if b >= 0:
			var rest := skeleton.get_bone_global_rest(a)
			var tip := rest.affine_inverse() * skeleton.get_bone_global_rest(b).origin
			node.set("height", tip.length() + float(item.radius) * 2.0)
			node.position_offset = tip * 0.5
			node.rotation_offset = Quaternion(Vector3.UP, tip.normalized())
		elif item.has("offset"):
			node.position_offset = Vector3(item.offset[0], item.offset[1], item.offset[2])
	var valid := chains.filter(func(c: Dictionary) -> bool: return skeleton.find_bone(c.root) >= 0 and skeleton.find_bone(c.end) >= 0)
	sim.setting_count = valid.size()
	for k in valid.size():
		var chain: Dictionary = valid[k]
		sim.set_root_bone_name(k, chain.root)
		sim.set_end_bone_name(k, chain.end)
		sim.set_extend_end_bone(k, true)
		sim.set_end_bone_length(k, chain.get("tip", 0.05))
		sim.set_radius(k, chain.get("radius", 0.01))
		sim.set_stiffness(k, chain.get("stiffness", 1.0))
		sim.set_drag(k, chain.get("drag", 0.4))
		sim.set_gravity(k, chain.get("gravity", 0.0))
		sim.set_enable_all_child_collisions(k, chain.get("collide", false))
		# Рукав качается от взмаха руки. От самой ходьбы его сносило бы назад, и рука выходила бы сквозь стенку.
		var hips := skeleton.find_bone(data.get("bones", {}).get("Hips", ""))
		if chain.get("on_body", false) and hips >= 0:
			sim.set_center_from(k, SpringBoneSimulator3D.CENTER_FROM_BONE)
			sim.set_center_bone(k, hips)
