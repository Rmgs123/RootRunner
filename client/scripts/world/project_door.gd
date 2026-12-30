extends Node3D
## Дверь проекта в холле сервера. Начало координат — низ двери на плоскости стены, лицо в зал, +Z.
## Показывает проект и последнюю попытку выпуска. Входят клавишей, сама дверь не открывается.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Fit := preload("res://scripts/world/fit.gd")
const Overview := preload("res://scripts/overview.gd")

const HALF := 0.58
const TOP := 2.30
## Высота флажка: выше номера над дверью, чтобы не закрывать его при взгляде вдоль стены.
const FLAG := 3.16
const PLATE := Vector3(1.28, 1.55, 0.03)
const PLATE_SIZE := Vector2(1.06, 0.74)
const ACCENTS := [Color(0.06, 0.42, 0.46), Color(0.80, 0.36, 0.07), Color(0.29, 0.24, 0.64), Color(0.16, 0.40, 0.20), Color(0.60, 0.16, 0.22), Color(0.22, 0.34, 0.60)]
const INK := Color(0.95, 0.97, 1.0)
const DIM := Color(0.60, 0.66, 0.72)

static var _open: ArrayMesh
static var _shut: ArrayMesh

var project := ""

var _leaf: MeshInstance3D
var _blank: MeshInstance3D
var _room: Label3D
var _flags: Array[Label3D] = []
var _name: Label3D
var _floor: Label3D
var _active: Label3D
var _last: Label3D


func setup(slot: int) -> void:
	_leaf = _part(_leaf_mesh())
	_leaf.set_instance_shader_parameter("accent", ACCENTS[slot % ACCENTS.size()])
	_blank = _part(_blank_mesh())
	_room = _label(Vector3(0, TOP + 0.33, 0.012), 110, 0.0026, Color(0.16, 0.18, 0.20))
	_room.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Флажок поперёк стены читается издали, от портала и от лифта.
	for s: float in [-1.0, 1.0]:
		var flag := _label(Vector3(-HALF - 0.36 + s * 0.0215, FLAG, 0.50), 112, 0.0026, INK)
		flag.rotation.y = s * PI * 0.5
		flag.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_flags.append(flag)
	var x := PLATE.x - PLATE_SIZE.x * 0.5 + 0.06
	_name = _label(Vector3(x, PLATE.y + 0.24, 0.056), 62, 0.0016, INK)
	_floor = _label(Vector3(x, PLATE.y + 0.11, 0.056), 38, 0.0016, DIM)
	_active = _label(Vector3(x, PLATE.y - 0.07, 0.056), 46, 0.0016, INK)
	_last = _label(Vector3(x, PLATE.y - 0.23, 0.056), 40, 0.0016, DIM)


## state — свежесть сведений о сервере. Пустой project закрывает проём щитом.
func bind(item: Dictionary, state: String) -> void:
	var filled := not item.is_empty()
	project = item.get("name", "")
	_leaf.visible = filled
	_blank.visible = not filled
	for label: Label3D in [_room, _name, _floor, _active, _last] + _flags:
		label.visible = filled
	if not filled:
		return
	for label: Label3D in [_room] + _flags:
		# Комнату называют и словом: оно мельче номера, но целиком.
		Fit.line(label, item.room, HALF * 2.0 if label == _room else 0.76, 0.4)
	var wide := PLATE_SIZE.x - 0.12
	var stale := state != "fresh"
	Fit.line(_name, item.name, wide)
	Fit.line(_floor, "Комната %s · этаж %d" % [item.room, item.floor] + (" · сведения устарели" if stale else ""), wide)
	Fit.line(_active, "Работает %s" % item.active if item.active else "Работающая версия неизвестна", wide)
	Fit.line(_last, Overview.attempt(item), wide)
	_active.modulate = DIM if stale else INK
	_last.modulate = Color(1.0, 0.62, 0.26) if item.stage == "failed" else (Color(0.42, 0.92, 0.68) if item.stage == "healthy" else DIM)
	if stale:
		_last.modulate = _last.modulate.darkened(0.3)


func _part(mesh: ArrayMesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)
	return node


func _label(pos: Vector3, size: int, pixel: float, color: Color) -> Label3D:
	var label := Label3D.new()
	label.font_size = size
	label.pixel_size = pixel
	label.outline_size = 0
	label.modulate = color
	label.shaded = false
	label.double_sided = false
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	label.position = pos
	Fit.sharp(label)
	add_child(label)
	return label


static func _frame(kit: Kit, color: Color) -> void:
	kit.paint(color, 0.45, true)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (HALF + 0.05), TOP * 0.5, 0.03), Vector3(0.10, TOP, 0.10), 0.010)
	kit.box(Vector3(0, TOP + 0.05, 0.03), Vector3(HALF * 2.0 + 0.20, 0.10, 0.10), 0.010)


static func _leaf_mesh() -> ArrayMesh:
	if _open:
		return _open
	var kit := Kit.new()
	_frame(kit, Color(0.30, 0.315, 0.335))
	kit.paint(Color(0.55, 0.44, 0.32), 0.55).box(Vector3(0, TOP * 0.5, 0.012), Vector3(HALF * 2.0, TOP - 0.01, 0.03), 0.004)
	# Матовое окно, полоса цвета проекта и ручка.
	kit.paint(Color(0.93, 0.88, 0.78), 0.24, false, Kit.GLOW).box(Vector3(0.24, 1.35, 0.028), Vector3(0.26, 1.35, 0.004))
	kit.paint(Color.WHITE, 0.6, false, Kit.PLAIN, 1.0).box(Vector3(-0.42, TOP * 0.5, 0.028), Vector3(0.14, TOP - 0.03, 0.004))
	kit.paint(Color(0.66, 0.68, 0.70), 0.28, true).tube(Kit.smooth([Vector3(-0.20, 0.88, 0.03), Vector3(-0.20, 0.89, 0.085), Vector3(-0.20, 1.31, 0.085), Vector3(-0.20, 1.32, 0.03)], 5), 0.013, 10)
	# Табличка и флажок с номером.
	kit.paint(Color(0.115, 0.13, 0.155), 0.75).box(PLATE - Vector3(0, 0, 0.005), Vector3(PLATE_SIZE.x, PLATE_SIZE.y, 0.05), 0.010)
	kit.paint(Color.WHITE, 0.6, false, Kit.PLAIN, 1.0).box(PLATE + Vector3(-PLATE_SIZE.x * 0.5 + 0.014, 0, 0.021), Vector3(0.022, PLATE_SIZE.y - 0.03, 0.004))
	kit.paint(Color.WHITE, 0.6, false, Kit.PLAIN, 1.0).box(Vector3(-HALF - 0.36, FLAG, 0.50), Vector3(0.04, 0.48, 0.86), 0.006)
	kit.paint(Color(0.30, 0.315, 0.335), 0.45, true).box(Vector3(-HALF - 0.36, FLAG, 0.035), Vector3(0.05, 0.10, 0.07), 0.004)
	_open = kit.commit()
	return _open


static func _blank_mesh() -> ArrayMesh:
	if _shut:
		return _shut
	var kit := Kit.new()
	_frame(kit, Color(0.52, 0.52, 0.51))
	kit.paint(Color(0.60, 0.59, 0.57), 0.7)
	for k in 4:
		kit.box(Vector3(0, TOP * (k + 0.5) / 4.0, 0.012), Vector3(HALF * 2.0 - 0.01, TOP / 4.0 - 0.012, 0.03), 0.006)
	_shut = kit.commit()
	return _shut
