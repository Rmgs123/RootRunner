extends RefCounted
## Каталог, габариты, сборка и голограммы предметов для обустройства комнаты на сервере.
## Договор с CORE:
##   kinds() -> Array[Dictionary]
##   footprint(kind, look) -> AABB
##   clearance(kind, look) -> AABB
##   build(kind, look) -> Node3D
##   ghost(kind, look) -> Node3D
##   tint_ghost(node, ok: bool) -> void
##   placed_on(kind, look) -> String  ("floor" или "wall")
## Начало координат: у напольных — пол под серединой (y = 0), у настенных — стена в середине (z = 0). Лицо смотрит в +Z.

const Common := preload("res://scripts/world/items/common.gd")
const Screens := preload("res://scripts/world/items/screens.gd")
const Equipment := preload("res://scripts/world/items/equipment.gd")
const Breaker := preload("res://scripts/world/items/breaker.gd")
const Furniture := preload("res://scripts/world/items/furniture.gd")

const CATALOG := [
	{
		"kind": "screen",
		"looks": ["wall", "stand", "desk"],
		"title": "Экран",
		"note": "Показывает виджеты состояния, нагрузки, журнала, папки или приложения",
		"on": "wall",
		"on_by_look": {"wall": "wall", "stand": "floor", "desk": "floor"},
		"binds": ["app", "compose", "container", "unit", "process", "folder"],
	},
	{
		"kind": "rack",
		"looks": ["tall", "half"],
		"title": "Стойка",
		"note": "Одиночная серверная стойка с лампой и полосой состояния",
		"on": "floor",
		"binds": ["app", "compose", "container", "unit", "process"],
	},
	{
		"kind": "cabinet",
		"looks": ["shelves", "tank"],
		"title": "Шкаф папки",
		"note": "Показывает заполнение папки снаружи — полками или уровнем в ёмкости",
		"on": "floor",
		"binds": ["folder"],
	},
	{
		"kind": "breaker",
		"looks": ["wall"],
		"title": "Рубильник",
		"note": "Электрический щит с рычагом пуска/остановки и защищённой кнопкой перезапуска",
		"on": "wall",
		"binds": ["compose", "container", "unit"],
	},
	{
		"kind": "table",
		"looks": ["work", "round"],
		"title": "Стол",
		"note": "Рабочий или круглый стол без привязки к источникам",
		"on": "floor",
		"binds": [],
	},
	{
		"kind": "chair",
		"looks": ["wood", "office"],
		"title": "Стул",
		"note": "Деревянный стул или рабочее кресло на колёсах",
		"on": "floor",
		"binds": [],
	},
	{
		"kind": "sofa",
		"looks": ["double", "armchair"],
		"title": "Диван",
		"note": "Двухместный диван или широкое кресло для отдыха",
		"on": "floor",
		"binds": [],
	},
	{
		"kind": "plant",
		"looks": ["tall", "pot"],
		"title": "Растение",
		"note": "Высокое дерево в кашпо или низкий плантатор с листвой",
		"on": "floor",
		"binds": [],
	},
	{
		"kind": "lamp",
		"looks": ["floor", "arch"],
		"title": "Светильник",
		"note": "Тёплый торшер с абажуром или изогнутой дугой",
		"on": "floor",
		"binds": [],
	},
	{
		"kind": "divider",
		"looks": ["slats", "panel"],
		"title": "Перегородка",
		"note": "Дубовые рейки или акустическая студийная панель",
		"on": "floor",
		"binds": [],
	},
]


static func _strs(values: Array) -> Array[String]:
	var out: Array[String] = []
	for v: Variant in values:
		out.append(str(v))
	return out


static func _find_spec(kind: String) -> Dictionary:
	for entry: Dictionary in CATALOG:
		if entry.kind == kind:
			return entry
	return {}


static func _known(kind: String, look: String) -> bool:
	var spec := _find_spec(kind)
	if spec.is_empty():
		return false
	return look in spec.looks


## Полный каталог доступных предметов комнаты. Возвращает свежие копии словарей.
static func kinds() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry: Dictionary in CATALOG:
		var copy := {
			"kind": str(entry.kind),
			"looks": _strs(entry.looks),
			"title": str(entry.title),
			"note": str(entry.note),
			"on": str(entry.on),
			"binds": _strs(entry.binds),
		}
		if entry.has("on_by_look"):
			copy["on_by_look"] = (entry.on_by_look as Dictionary).duplicate()
		out.append(copy)
	return out


## Поверхность установки конкретного варианта: "wall" или "floor".
static func placed_on(kind: String, look := "") -> String:
	var spec := _find_spec(kind)
	if spec.is_empty():
		return "floor"
	if spec.has("on_by_look"):
		var map: Dictionary = spec.on_by_look
		if map.has(look):
			return str(map[look])
	return str(spec.on)


## Занятый предметом объём в метрах (в локальных координатах). Все меши и solids лежат внутри него.
static func footprint(kind: String, look := "") -> AABB:
	if not _known(kind, look):
		return Furniture.UNKNOWN_FOOT
	match kind:
		"screen": return Screens.footprint(look)
		"rack", "cabinet": return Equipment.footprint(kind, look)
		"breaker": return Breaker.footprint()
		_: return Furniture.footprint(kind, look)


## Свободный проход перед предметом (+Z) для чтения, открытия и работы с рычагом — отдельно от footprint.
static func clearance(kind: String, look := "") -> AABB:
	if not _known(kind, look):
		return Furniture.UNKNOWN_CLEAR
	match kind:
		"screen": return Screens.clearance(look)
		"rack", "cabinet": return Equipment.clearance(kind, look)
		"breaker": return Breaker.clearance()
		_: return Furniture.clearance(kind, look)


## Собирает готовый предмет комнаты. Незнакомый kind или look возвращает нейтральный куб без падения.
static func build(kind: String, look := "") -> Node3D:
	if not _known(kind, look):
		return Furniture.build_unknown()
	var node: Node3D = null
	match kind:
		"screen": node = Screens.build(look)
		"rack", "cabinet": node = Equipment.build(kind, look)
		"breaker": node = Breaker.build()
		_: node = Furniture.build(kind, look)
	return node if node != null else Furniture.build_unknown()


## Собирает полупрозрачную голограмму той же формы с рамкой занятого места и перечёркиванием запрета.
static func ghost(kind: String, look := "") -> Node3D:
	var valid := _known(kind, look)
	var key := "%s/%s" % [kind, look] if valid else "unknown/default"
	var foot := footprint(kind, look)
	var on_wall := valid and placed_on(kind, look) == "wall"

	var sample := build(kind, look)
	var root := Node3D.new()
	root.name = "Ghost_%s" % key.replace("/", "_")
	root.set_meta("ghost_kind", kind)
	root.set_meta("ghost_look", look)
	root.set_meta("footprint", foot)

	var holo_mat := Common.hologram_material()
	var body_nodes: Array[MeshInstance3D] = []
	_clone_meshes_as_hologram(sample, Transform3D.IDENTITY, root, holo_mat, body_nodes)
	sample.free()

	# Рамка занятого места (на полу для напольных, на стене для настенных).
	var frame := Common.mesh_node("FootprintFrame", Common.ghost_frame_mesh(key, foot, on_wall), false)
	frame.material_override = holo_mat
	frame.sorting_offset = 0.02
	frame.set_instance_shader_parameter("frame_mode", 1.0)
	frame.set_instance_shader_parameter("allowed", 1.0)
	root.add_child(frame)

	# Перечёркивание рамки (показывается при ok == false — различие не только цветом).
	var cross := Common.mesh_node("FootprintCross", Common.ghost_cross_mesh(key, foot, on_wall), false)
	cross.material_override = holo_mat
	cross.sorting_offset = 0.03
	cross.set_instance_shader_parameter("frame_mode", 1.0)
	cross.set_instance_shader_parameter("allowed", 0.0)
	cross.visible = false
	root.add_child(cross)

	tint_ghost(root, true)
	return root


## Переключает голограмму между «можно поставить» (голубой) и «нельзя» (красный + перечёркнутая рамка + штриховка).
static func tint_ghost(node: Node3D, ok: bool) -> void:
	if node == null:
		return
	var flag := 1.0 if ok else 0.0
	for child: Node in node.get_children():
		if child is MeshInstance3D:
			var mi := child as MeshInstance3D
			mi.set_instance_shader_parameter("allowed", flag)
			if mi.name == "FootprintCross":
				mi.visible = not ok


static func _clone_meshes_as_hologram(src: Node, parent_xform: Transform3D, dst: Node3D, mat: Material, out: Array[MeshInstance3D]) -> void:
	for child: Node in src.get_children():
		if not (child is Node3D):
			continue
		var n3 := child as Node3D
		if not n3.visible:
			continue
		var xform := parent_xform * n3.transform
		if n3 is MeshInstance3D:
			var mi := n3 as MeshInstance3D
			# Служебные мелкие плашки статуса, заместители теней и прозрачное стекло не усложняют силуэт голограммы.
			if mi.mesh != null and mi.name != "Status" and mi.name != "CoverGlass" and mi.name != "Shadow":
				var copy := MeshInstance3D.new()
				copy.name = "Holo_%s_%d" % [mi.name, out.size()]
				copy.mesh = mi.mesh
				copy.transform = xform
				copy.material_override = mat
				copy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				copy.set_instance_shader_parameter("frame_mode", 0.0)
				copy.set_instance_shader_parameter("allowed", 1.0)
				dst.add_child(copy)
				out.append(copy)
		_clone_meshes_as_hologram(n3, xform, dst, mat, out)
