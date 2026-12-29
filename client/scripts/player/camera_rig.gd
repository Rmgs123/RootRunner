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
## Доля пути до желаемой точки, доступная без пересечения со стенами.
var clear := 1.0

var _shape := SphereShape3D.new()


func _ready() -> void:
	top_level = true
	near = 0.035
	cull_mask &= ~Avatar.PORTRAIT
	far = 60.0
	fov = 72.0
	_shape.radius = PROBE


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
	var goal := eye.lerp(head + turn.x * SHOULDER + Vector3(0, 0.06, 0) + look.z * distance, k)
	var free := _probe(eye, goal, body)
	clear = free if free < clear else lerpf(clear, free, 1.0 - exp(-dt * 7.0))
	global_transform = Transform3D(look, eye.lerp(goal, clear))
	fov = lerpf(74.0, 64.0, k)


func _probe(from: Vector3, to: Vector3, body: RID) -> float:
	if from.distance_squared_to(to) < 0.0001:
		return 1.0
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _shape
	query.transform = Transform3D(Basis.IDENTITY, from)
	query.motion = to - from
	query.exclude = [body]
	query.margin = 0.01
	var hit := get_world_3d().direct_space_state.cast_motion(query)
	return hit[0] if hit.size() == 2 else 1.0
