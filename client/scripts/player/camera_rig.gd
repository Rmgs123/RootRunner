extends Camera3D
## Одна камера на оба вида. Переход — это движение вдоль одной линии, поворот взгляда не меняется.

const Avatar := preload("res://scripts/avatar/avatar.gd")
const DISTANCE_MIN := 1.3
const DISTANCE_MAX := 3.6
const SHOULDER := 0.34
const PROBE := 0.13
const BLEND_TIME := 0.42

var third := false
var blend := 0.0
var distance := 2.3
## Нынешний отход от плеча, метры.
var reach := 0.0

## Насколько отход вырастает на радиан в сторону от преграды. Так камера подъезжает к фигуре заранее, а не прыгает в тот кадр, когда преграда закрыла её.
const EASE := 4.2
## Веер проверки в стороны: до 40 градусов вбок и до 24 вверх и вниз. На таком шаге соседние сферы смыкаются, узкая стойка между ними не проскочит.
const STEP := 4.0
## Стены и преграды только для камеры, см. _veil в room.gd.
const WALLS := 3
## Видимые сетки комнаты, см. sights в room.gd.
const SIGHT := 4
## Чуть больше угла ближней плоскости.
const LENS := 0.075

var _shape := SphereShape3D.new()
var _query := PhysicsShapeQueryParameters3D.new()
var _near := PhysicsShapeQueryParameters3D.new()
var _ray := PhysicsRayQueryParameters3D.new()
var _fan: Array[Array] = []


func _ready() -> void:
	top_level = true
	near = 0.035
	cull_mask &= ~Avatar.PORTRAIT
	far = 60.0
	fov = 72.0
	_shape.radius = PROBE
	_query.shape = _shape
	_query.collision_mask = WALLS
	_ray.collision_mask = WALLS
	var lens := SphereShape3D.new()
	lens.radius = LENS
	_near.shape = lens
	_near.collision_mask = SIGHT
	for k in range(1, 11):
		for s: float in [-1.0, 1.0]:
			_fan.append([Basis(Vector3.UP, deg_to_rad(k * STEP * s)), 0.0, deg_to_rad(k * STEP)])
			if k % 2 == 0 and k <= 6:
				_fan.append([Basis.IDENTITY, deg_to_rad(k * STEP * s), deg_to_rad(k * STEP)])


func zoom(steps: float) -> void:
	distance = clampf(distance + steps * 0.22, DISTANCE_MIN, DISTANCE_MAX)


## head — точка глаз на вертикальной оси игрока, eye_forward — вынос глаз вперёд.
func follow(dt: float, head: Vector3, eye_forward: float, yaw: float, pitch: float, body: RID) -> void:
	blend = move_toward(blend, 1.0 if third else 0.0, dt / BLEND_TIME)
	var k := smoothstep(0.0, 1.0, blend)
	var turn := Basis(Vector3.UP, yaw)
	var look := turn * Basis(Vector3.RIGHT, pitch)
	# При взгляде вниз голова уходит вперёд, иначе в кадр попадает воротник.
	var down := clampf(-pitch / 1.3, 0.0, 1.0)
	var eye := head - turn.z * (eye_forward + 0.115 * down) - Vector3(0, 0.03 * down, 0)
	var at := eye
	if k > 0.0:
		_query.exclude = [body]
		_ray.exclude = [body]
		# Ось тела всегда свободна, поэтому проверка начинается от неё, а не от глаз: вынесенные вперёд глаза у стены уже касаются её.
		var side := turn.x * SHOULDER + Vector3(0, 0.06, 0)
		var pivot := head + side * _shoulder(head, side)
		var free := distance * _free(pivot, look.z * distance)
		for way: Array in _fan:
			var near: float = way[2] * EASE
			if near < free:
				# У каждого направления своё плечо: оно повернётся вместе со взглядом.
				var from := pivot
				if way[1] == 0.0:
					var arm: Vector3 = way[0] * side
					from = head + arm * _shoulder(head, arm)
				var back: Vector3 = way[0] * turn * Basis(Vector3.RIGHT, clampf(pitch + way[1], -1.5, 1.5)).z
				free = minf(free, distance * _free(from, back * distance, false) + near)
		reach = free if free < reach else lerpf(reach, free, 1.0 - exp(-dt * 5.0))
		at = eye.lerp(_clean(head, pivot, look.z), k)
	else:
		reach = 0.0
	global_transform = Transform3D(look, at)
	fov = lerpf(74.0, 64.0, k)


## Плечо не доходит до стены пару сантиметров, иначе следующая проверка начиналась бы с касания.
func _shoulder(head: Vector3, side: Vector3) -> float:
	return maxf(0.0, _free(head, side) - 0.06)


## Точка на отходе, где ближняя плоскость не режет ни балку, ни лоток, ни край экрана: у них есть только вид, без преграды для персонажа.
## Тонкий предмет между камерой и фигурой при этом не мешает.
func _clean(head: Vector3, pivot: Vector3, back: Vector3) -> Vector3:
	var space := get_world_3d().direct_space_state
	var at := pivot + back * reach
	for k in 48:
		_near.transform = Transform3D(Basis.IDENTITY, at)
		if space.intersect_shape(_near, 1).is_empty():
			return at
		# Наличник и балка выступают из стены: плечо может оказаться в них, ось тела — нет.
		at = at.move_toward(pivot, 0.09) if not at.is_equal_approx(pivot) and pivot != head else at.move_toward(head, 0.09)
		if at.is_equal_approx(pivot):
			pivot = head
		if at == head:
			break
	return head


## Свободная доля пути. Преграду, которой сфера касается уже в начале, движок пропускает, её находит луч.
func _free(from: Vector3, way: Vector3, strict := true) -> float:
	var long := way.length()
	if long < 0.01:
		return 1.0
	var space := get_world_3d().direct_space_state
	_query.transform = Transform3D(Basis.IDENTITY, from)
	_query.motion = way
	var hit := space.cast_motion(_query)
	var free := hit[0] if hit.size() == 2 else 1.0
	if not strict:
		return free
	_ray.from = from
	_ray.to = from + way * minf(1.0, free + PROBE / long)
	var wall := space.intersect_ray(_ray)
	if wall:
		# Сфера касалась стены вдоль неё: по лучу стена дальше, чем её край.
		free = minf(free, maxf(0.0, from.distance_to(wall.position) - PROBE) / long)
	return free
