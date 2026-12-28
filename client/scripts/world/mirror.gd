extends ReflectionProbe
## Отражения одной комнаты. Снимаются один раз при входе, персонажи в них не попадают.

const Graphics := preload("res://scripts/graphics.gd")
## Движок хранит ограниченное число снимков (reflection_count в настройках проекта) и падает,
## если в кадр попало больше. Поэтому включены только ближайшие к камере.
const ACTIVE := 4

static var _all: Array[ReflectionProbe] = []

var _wait := 0.0


func setup(center: Vector3, room: Vector3, captures: int, lights_up: int) -> void:
	position = center
	size = room + Vector3.ONE * 0.4
	origin_offset = Vector3(0, 1.5 - center.y, 0)
	box_projection = true
	interior = true
	ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	update_mode = ReflectionProbe.UPDATE_ONCE
	max_distance = 14.0
	cull_mask = captures
	reflection_mask = lights_up
	blend_distance = 0.2
	visible = false


func _enter_tree() -> void:
	_all.append(self)


func _exit_tree() -> void:
	_all.erase(self)


## Выбор делает первый снимок в списке, остальные ничего не считают.
func _process(dt: float) -> void:
	if _all[0] != self:
		return
	_wait -= dt
	if _wait > 0.0:
		return
	_wait = 0.25
	var camera := get_viewport().get_camera_3d()
	if camera == null or not Graphics.current.reflections:
		for probe in _all:
			probe.visible = false
		return
	var eye := camera.global_position
	var order := _all.duplicate()
	order.sort_custom(func(a: ReflectionProbe, b: ReflectionProbe) -> bool: return a.gap(eye) < b.gap(eye))
	# Сначала гасим лишние, чтобы их снимки освободились.
	for k in range(ACTIVE, order.size()):
		order[k].visible = false
	for k in mini(ACTIVE, order.size()):
		order[k].visible = true


## Расстояние от точки до объёма комнаты, внутри — ноль.
func gap(point: Vector3) -> float:
	var local := (global_transform.affine_inverse() * point).abs() - size * 0.5
	return local.max(Vector3.ZERO).length()
