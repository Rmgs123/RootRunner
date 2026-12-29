extends Node3D
## Линия пути от терминала к порталу и узлы на ней. Каждый промежуточный сервер — поворот линии.
## Рисует готовое состояние из route.gd и сама ничего не проверяет. Ту же раскладку повторяет карта на экране терминала.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Fit := preload("res://scripts/world/fit.gd")
const TRAIL := preload("res://shaders/trail.gdshader")

const REST := Color(0.16, 0.70, 0.80)
const GROOVE := Color(0.09, 0.10, 0.11)
const TONES := {"wait": Color(0.13, 0.42, 0.48), "checking": Color(0.62, 0.86, 0.92), "ok": Color(0.30, 0.95, 0.98), "failed": Color(1.0, 0.44, 0.22)}
## На сколько линия уходит в сторону у промежуточного узла.
const SIDE := 1.7
const WIDE := 0.055

## Расстояние вдоль линии до каждого узла. Последний — портал.
var marks := PackedFloat32Array()

var _groove := MeshInstance3D.new()
var _light := MeshInstance3D.new()
var _stops := MeshInstance3D.new()
var _names: Array[Label3D] = []
var _spots: Array[Vector2] = []
var _radius := 0.0


## Материал бегущего света. along — место на линии в метрах из UV.y, span — в долях из COLOR.a.
static func trail(along: float, span: float, idle := 0.30) -> ShaderMaterial:
	var out := ShaderMaterial.new()
	out.shader = TRAIL
	for item: Array in [["along", along], ["span", span], ["idle", idle]]:
		out.set_shader_parameter(item[0], item[1])
	return out


## Раскладка пути с count промежуточными узлами между from и to по оси z: повороты, расстояния до них, узлы и расстояния до узлов.
static func plan(count: int, from: float, to: float) -> Dictionary:
	var points: Array[Vector2] = [Vector2(0, from)]
	var stops: Array[Vector2] = []
	var z := func(k: int) -> float: return lerpf(from, to, 0.14 + 0.72 * k / maxi(count, 1))
	for k in count:
		var x := SIDE if k % 2 == 0 else -SIDE
		points.append_array([Vector2(points[-1].x, z.call(k)), Vector2(x, z.call(k))])
		stops.append(Vector2(x, (z.call(k) + z.call(k + 1)) * 0.5))
	if count:
		points.append_array([Vector2(points[-1].x, z.call(count)), Vector2(0, z.call(count))])
	points.append(Vector2(0, to))
	var way := PackedFloat32Array([0.0])
	for k in points.size() - 1:
		way.append(way[k] + points[k].distance_to(points[k + 1]))
	var at := PackedFloat32Array()
	for k in count:
		at.append(way[2 + k * 2] + points[2 + k * 2].distance_to(stops[k]))
	return {"points": points, "way": way, "stops": stops, "marks": at}


## Полоса по ломаной лицом к up. Углы принадлежат предыдущему участку, поэтому полосы не накладываются.
static func strip(kit: Kit, points: Array, way: PackedFloat32Array, wide: float, up: Vector3) -> void:
	for k in points.size() - 1:
		var a: Vector3 = points[k]
		var b: Vector3 = points[k + 1]
		var dir := (b - a).normalized()
		var side := dir.cross(up) * wide * 0.5
		var p := a + (dir * wide * 0.5 if k > 0 else Vector3.ZERO)
		var q := b + (dir * wide * 0.5 if k < points.size() - 2 else Vector3.ZERO)
		var s := Vector2(0, way[k])
		var t := Vector2(0, way[k + 1])
		kit.quad(p - side, p + side, q + side, q - side, up, [s, s, t, t])


## Узел: кольцо с тёмной серединой. Знак внутри повторяет цвет: точка — ответил, крест — отказ, три точки — проверяем.
static func stop(kit: Kit, at: Vector3, up: Vector3, radius: float, state: String, thin := 0.003) -> void:
	var tone: Color = TONES[state]
	var right := Vector3.RIGHT
	var fore := up.cross(right)
	var glow := 0.30 if state == "wait" else 0.62
	kit.paint(tone, glow, false, Kit.GLOW).cylinder(at, at + up * thin, radius, 40)
	kit.paint(Color(0.045, 0.06, 0.07), 0.4).cylinder(at, at + up * thin * 1.4, radius * 0.80, 40)
	kit.paint(tone, glow, false, Kit.GLOW)
	if state == "ok":
		kit.cylinder(at, at + up * thin * 1.8, radius * 0.46, 28)
	elif state == "checking":
		for k: float in [-1.0, 0.0, 1.0]:
			kit.cylinder(at + right * k * radius * 0.40, at + right * k * radius * 0.40 + up * thin * 1.8, radius * 0.13, 14)
	elif state == "failed":
		# Второй штрих креста чуть выше первого, иначе они спорили бы за одну плоскость.
		for k: float in [-1.0, 1.0]:
			var dir := (right + fore * k).normalized() * radius * 0.52
			var lift := up * thin * (1.8 + k * 0.2)
			strip(kit, [at - dir + lift, at + dir + lift], PackedFloat32Array([0, 1]), radius * 0.20, up)


func _init(material: ShaderMaterial = null) -> void:
	name = "Path"
	for node: MeshInstance3D in [_groove, _light, _stops]:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(node)
	_groove.name = "Groove"
	_light.name = "Light"
	_stops.name = "Stops"
	_light.material_override = material if material else trail(1.0, 0.0)
	for k in 4:
		var label := Label3D.new()
		label.name = "Stop%d" % k
		label.font_size = 64
		label.pixel_size = 0.0021
		label.outline_size = 0
		label.shaded = false
		label.double_sided = false
		label.rotation.x = -PI * 0.5
		Fit.sharp(label)
		add_child(label)
		_names.append(label)


## Новая раскладка. tail — продолжение за краем пола: точки ступеней до самого кольца.
func lay(count: int, from: float, to: float, tail: Array) -> void:
	var road := plan(count, from, to)
	var flat: Array = road.points.map(func(p: Vector2) -> Vector3: return Vector3(p.x, 0, p.y))
	var way: PackedFloat32Array = road.way
	var kit := Kit.new()
	var glow := Kit.new()
	var raise := func(y: float) -> Array: return flat.map(func(p: Vector3) -> Vector3: return p + Vector3(0, y, 0))
	kit.paint(GROOVE, 0.4)
	strip(kit, raise.call(0.0022), way, 0.30, Vector3.UP)
	kit.paint(Color(0.17, 0.18, 0.19), 0.5)
	strip(kit, raise.call(0.0034), way, 0.25, Vector3.UP)
	glow.paint(REST)
	strip(glow, raise.call(0.0050), way, WIDE, Vector3.UP)
	var total := way[-1]
	for step: Array in tail:
		strip(glow, step, PackedFloat32Array([total, total + step[0].distance_to(step[1])]), WIDE, Vector3.UP)
		total += step[0].distance_to(step[1])
	marks = road.marks
	marks.append(total)
	_groove.mesh = kit.commit()
	_light.mesh = glow.commit()
	_spots = road.stops
	_radius = minf(0.30, absf(to - from) * 0.72 / maxi(count, 1) * 0.36)


## Состояния и названия промежуточных узлов.
func show_stops(states: Array, titles: Array) -> void:
	_stops.visible = not _spots.is_empty()
	for k in _names.size():
		_names[k].visible = k < _spots.size()
	if _spots.is_empty():
		return
	var kit := Kit.new()
	for k in _spots.size():
		var at := Vector3(_spots[k].x, 0.0056, _spots[k].y)
		stop(kit, at, Vector3.UP, _radius, states[k])
		var out := signf(at.x)
		_names[k].horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT if out > 0.0 else HORIZONTAL_ALIGNMENT_RIGHT
		_names[k].position = at + Vector3(out * (_radius + 0.09), 0.002, 0)
		_names[k].modulate = (TONES[states[k]] as Color).lerp(Color.WHITE, 0.35)
		Fit.line(_names[k], titles[k], 0.95)
	_stops.mesh = kit.commit()


## Свет на линии: до reach подтверждено, участок до next проверяют или он не пройден.
func shine(reach: float, next: float, mode: int, relay: bool) -> void:
	for item: Array in [["reach", reach], ["next", next], ["mode", mode], ["relay", 1.0 if relay else 0.0]]:
		_light.set_instance_shader_parameter(item[0], item[1])
