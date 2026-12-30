extends Node3D
## Две кнопки под рамкой экрана: питание и показ другим. Состояние видно по знаку, цвету и по тому, вдавлена ли кнопка.
## Начало координат — середина между кнопками, лицо +Z.

const Kit := preload("res://scripts/world/mesh_kit.gd")

const POWER := "power"
const SHARE := "share"
const GREEN := Color(0.36, 0.95, 0.66)
const AMBER := Color(1.0, 0.66, 0.30)
const PALE := Color(0.50, 0.55, 0.61)
const STEP := 0.040
const ROUND := 0.0135
## Дальше этого кнопок не разглядеть, и рисовать их незачем.
const SIGHT := 7.0

## Одинаковые кнопки всех экранов делят сетки.
static var _made := {}

var _caps := {}
var _on := {}


func setup(shared: bool) -> void:
	name = "Keypad"
	for key: String in [POWER, SHARE] if shared else [POWER]:
		_caps[key] = _piece(_cap(key, false))
		_on[key] = false
	_piece(_plate(shared))
	show_state(POWER, false)


func _piece(mesh: Mesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	node.visibility_range_end = SIGHT * maxf(scale.x, 1.0)
	add_child(node)
	return node


static func _place(key: String) -> Vector3:
	return Vector3(STEP * (0.5 if key == POWER else -0.5), 0, 0)


func show_state(key: String, on: bool) -> void:
	if _caps.has(key) and _on[key] != on:
		_on[key] = on
		_caps[key].mesh = _cap(key, on)


## На какую кнопку смотрят: точка на плоскости экрана в метрах от середины между кнопками.
func at(point: Vector2) -> String:
	for key: String in _caps:
		var gap := (point - Vector2(position.x, position.y)) / scale.x - Vector2(_place(key).x, 0)
		if absf(gap.x) < STEP * 0.5 and absf(gap.y) < 0.026:
			return key
	return ""


static func _plate(shared: bool) -> Mesh:
	var key := "plate%s" % shared
	if not _made.has(key):
		var kit := Kit.new()
		kit.paint(Color(0.055, 0.060, 0.068), 0.45)
		kit.box(Vector3(0 if shared else STEP * 0.5, 0, -0.016), Vector3(STEP * (2.1 if shared else 1.1), 0.036, 0.026), 0.005)
		_made[key] = kit.commit()
	return _made[key]


static func _cap(key: String, on: bool) -> Mesh:
	var word := key + str(on)
	if _made.has(word):
		return _made[word]
	var kit := Kit.new()
	var c := _place(key)
	var front := 0.0015 if on else 0.0045
	kit.paint(Color(0.17, 0.18, 0.20), 0.4).cylinder(c + Vector3(0, 0, -0.004), c + Vector3(0, 0, front), ROUND, 28)
	var tone := (GREEN if key == POWER else AMBER) if on else PALE
	kit.paint(tone, 0.9 if on else 0.5, false, Kit.GLOW if on else Kit.PLAIN)
	var z := front + 0.0004
	if key == POWER:
		kit.tube(_arc(c + Vector3(0, -0.0008, z), 0.0066, 0.22 * PI, 1.78 * PI), 0.0010, 6)
		kit.tube(PackedVector3Array([c + Vector3(0, 0.0012, z), c + Vector3(0, 0.0078, z)]), 0.0010, 6)
	else:
		# Глаз: другие смотрят на этот экран.
		for s: float in [-1.0, 1.0]:
			var lid := PackedVector3Array()
			for k in 9:
				var t := k / 8.0
				lid.append(c + Vector3(lerpf(-0.0085, 0.0085, t), s * 0.0052 * sin(PI * t), z))
			kit.tube(lid, 0.0009, 6)
		kit.cylinder(c + Vector3(0, 0, z - 0.0006), c + Vector3(0, 0, z + 0.0006), 0.0025, 14)
		if not on:
			kit.tube(PackedVector3Array([c + Vector3(-0.0072, -0.0072, z + 0.0004), c + Vector3(0.0072, 0.0072, z + 0.0004)]), 0.0009, 6)
	_made[word] = kit.commit()
	return _made[word]


## Дуга от верхней точки по часовой стрелке.
static func _arc(c: Vector3, radius: float, from: float, to: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	for k in 21:
		var a := lerpf(from, to, k / 20.0)
		out.append(c + Vector3(sin(a), cos(a), 0) * radius)
	return out
