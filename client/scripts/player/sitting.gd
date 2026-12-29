extends RefCounted
## Как персонаж садится и встаёт: подход к месту, посадка, время на месте, выход на свободный пол.
## Сиденье описывает комната, см. room.gd. Все расстояния считаются от роста персонажа, поэтому стопы стоят на полу, а колени — за краем.

enum {FREE, GO, TURN, DOWN, SEATED, UP, AWAY}

const PACE := 1.45
const DOWN_TIME := 1.15
const UP_TIME := 0.95
const SETTLE_TIME := 0.65

var stage := FREE
var seat := {}
## 0 — стоит, 1 — сидит. Та же величина управляет позой в motion.gd.
var down := 0.0
## 0 — кресло отодвинуто, 1 — придвинуто к столу.
var settle := 0.0
var velocity := Vector3.ZERO

var _path := PackedVector3Array()
var _from := Vector3.ZERO
var _reach := 0.38
## Сколько места нужно голени перед краем сиденья.
var _calf := 0.08
var _late: Node3D
var _late_rest := Transform3D.IDENTITY
var _wait := 0.0


func busy() -> bool:
	return stage != FREE


func seated() -> bool:
	return stage == SEATED


## Идёт ли персонаж сам: на подходе и при выходе ногами управляет путь.
func walking() -> bool:
	return stage == GO or stage == AWAY


## clear — можно ли пройти от точки к точке по прямой. Без неё путь идёт напрямую или через ближайший проход.
func start(to: Dictionary, at: Vector3, reach: float, calf := 0.08, clear := Callable()) -> void:
	seat = to
	stage = GO
	down = 0.0
	settle = 0.0
	velocity = Vector3.ZERO
	_reach = reach
	_calf = calf
	_from = at
	_wait = 0.0
	_path = _route(at, clear) if clear.is_valid() else PackedVector3Array()
	if _path.is_empty():
		_path = _way(at)
	_late = null


## За другого участника ходит он сам, здесь остаются кресло, посадка и поза.
func attend(to: Dictionary, reach: float, calf: float) -> void:
	drop()
	seat = to
	stage = GO
	_reach = reach
	_calf = calf
	_path = PackedVector3Array()
	_late = null


func approach(dt: float) -> void:
	_roll_chair(dt)


func sink() -> void:
	if stage == GO:
		stage = DOWN


## Посадка передаётся позе. Кресло под столом сдвинуто, поэтому место берётся каждый кадр.
func pose(motion: RefCounted, ground: float) -> void:
	if not busy() or down <= 0.0:
		motion.seat = {}
		motion.seated = 0.0
		return
	motion.seated = down
	motion.seat = {"height": seat.at.y - ground - (0.035 if seat.soft else 0.0), "back": seat.back, "soft": seat.soft, "half": seat.half, "wide": seat.get("wide", false),
		"frame": frame() * Transform3D(Basis(Vector3.UP, PI), Vector3.ZERO)}
	if seat.has("keys"):
		motion.seat.keys = seat.keys


func leave() -> void:
	if stage == GO or stage == TURN:
		stage = AWAY
		_path = PackedVector3Array()
	elif stage == DOWN or stage == SEATED:
		stage = UP


## Прерывание без движения: персонажа переносят в другое место.
func drop() -> void:
	if is_instance_valid(_late):
		_late.transform = _late_rest
		_late = null
	if seat.has("chair") and is_instance_valid(seat.chair):
		seat.chair.transform = seat.chair_rest
	_clear()


func _clear() -> void:
	stage = FREE
	seat = {}
	down = 0.0
	settle = 0.0


static func ease_in_out(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)


## Где сиденье сейчас: кресло едет вместе с сидящим, табурет поворачивается.
func frame() -> Transform3D:
	var e := ease_in_out(settle)
	return Transform3D(Basis(Vector3.UP, yaw()), seat.at + (seat.get("move", Vector3.ZERO) as Vector3) * e)


func yaw() -> float:
	return seat.yaw + float(seat.get("turn", 0.0)) * ease_in_out(settle)


## Высота пола под сиденьем: на втором уровне она не нулевая.
func floor_y() -> float:
	return seat.get("floor", 0.0)


## Место таза: глубоко, но колени за краем сиденья. У длинноногих это ближе к спинке.
func _root() -> Vector3:
	var half: Vector2 = seat.half
	var deep := minf(half.y - 0.13 if seat.back else 0.04, _reach - half.y - _calf)
	var at := frame()
	var point := at * Vector3(0, 0, deep)
	return Vector3(point.x, floor_y(), point.z)


func _stand() -> Vector3:
	return _root() - Basis(Vector3.UP, yaw()).z * _reach


## Кратчайший путь к сиденью в обход мебели. Узлы — проходы сбоку и точки вокруг места.
func _route(at: Vector3, clear: Callable) -> PackedVector3Array:
	var stand := _stand()
	# Последние сантиметры у края сиденья и отъезжающий стул щуп задел бы всегда.
	var skip := 0.62 if seat.has("chair") else 0.32
	var near := func(from: Vector3) -> bool:
		var gap := from.distance_to(stand)
		return gap <= skip or clear.call(from, stand.lerp(from, skip / gap))
	var nodes: Array[Vector3] = [Vector3(at.x, stand.y, at.z)]
	nodes.append_array(seat.get("via", []))
	for ring: float in [0.75, 1.15, 1.65, 2.2]:
		for k in 12:
			nodes.append(stand + Basis(Vector3.UP, yaw() + TAU * k / 12.0) * Vector3(0, 0, ring))
	var far := PackedFloat32Array()
	far.resize(nodes.size())
	far.fill(INF)
	far[0] = 0.0
	var from := PackedInt32Array()
	from.resize(nodes.size())
	var open := range(nodes.size())
	while not open.is_empty():
		var here: int = open[0]
		for k: int in open:
			if far[k] < far[here]:
				here = k
		if far[here] == INF:
			break
		open.erase(here)
		if near.call(nodes[here]):
			var path := PackedVector3Array([stand])
			while here > 0:
				path.insert(0, nodes[here])
				here = from[here]
			return path
		for k: int in open:
			var long := far[here] + nodes[here].distance_to(nodes[k])
			if long < far[k] and clear.call(nodes[here], nodes[k]):
				far[k] = long
				from[k] = here
	return PackedVector3Array()


func _way(at: Vector3) -> PackedVector3Array:
	var stand := _stand()
	var best := PackedVector3Array([stand])
	var via: Array = seat.get("via", [])
	if via.is_empty() or at.distance_to(stand) < 0.35:
		return best
	var least := INF
	for point: Vector3 in via:
		var long := at.distance_to(point) + point.distance_to(stand)
		if long < least:
			least = long
			best = PackedVector3Array([point, stand])
	return best


## Возвращает новое место игрока. free — свободен ли пол в точке.
func tick(dt: float, at: Vector3, body_yaw: float, wants_up: bool, free: Callable) -> Vector3:
	_roll_chair(dt)
	match stage:
		GO:
			at = _walk(dt, at)
			if _path.is_empty():
				stage = TURN
				_wait = 0.0
		TURN:
			velocity = Vector3.ZERO
			_wait += dt
			if absf(wrapf(body_yaw - yaw(), -PI, PI)) < deg_to_rad(5.0) and _wait > 0.22:
				stage = DOWN
		DOWN:
			down = minf(down + dt / DOWN_TIME, 1.0)
			at = _stand().lerp(_root(), ease_in_out(down))
			if down >= 1.0:
				stage = SEATED
				_wait = 0.0
		SEATED:
			_wait += dt
			settle = minf(settle + dt / SETTLE_TIME, 1.0) if seat.has("move") or seat.has("turn") else 0.0
			at = _root()
			if wants_up and _wait > 0.3:
				stage = UP
		UP:
			if settle > 0.0:
				settle = maxf(settle - dt / (SETTLE_TIME * 0.7), 0.0)
				at = _root()
			else:
				down = maxf(down - dt / UP_TIME, 0.0)
				at = _stand().lerp(_root(), ease_in_out(down))
				if down <= 0.0:
					stage = AWAY
					_path = _out(at, free)
		AWAY:
			at = _walk(dt, at)
			if _path.is_empty():
				if seat.has("chair"):
					_late = seat.chair
					_late_rest = seat.chair_rest
				_clear()
	return at


## Освободившееся кресло докатывается на своё место само.
func rest(dt: float) -> void:
	if not is_instance_valid(_late):
		_late = null
		return
	_late.transform = _late.transform.interpolate_with(_late_rest, 1.0 - exp(-dt * 5.0))
	if _late.position.distance_to(_late_rest.origin) < 0.002:
		_late.transform = _late_rest
		_late = null


func _walk(dt: float, at: Vector3) -> Vector3:
	if _path.is_empty():
		return at
	var to := _path[0] - at
	to.y = 0.0
	var gap := to.length()
	# Перед последней точкой шаг короче, на промежуточной персонаж не останавливается.
	var pace := PACE if _path.size() > 1 else minf(PACE, 0.35 + gap * 4.0)
	velocity = velocity.move_toward(to.normalized() * pace, 8.0 * dt)
	var step := velocity.length() * dt
	if gap <= maxf(step, 0.012 if _path.size() == 1 else 0.10):
		var end := _path[0]
		_path.remove_at(0)
		return Vector3(end.x, at.y, end.z) if _path.is_empty() else at + velocity * dt
	return at + to.normalized() * step


## Ближайший свободный пол: вперёд от сиденья, затем проход сбоку, затем место, откуда пришли.
func _out(at: Vector3, free: Callable) -> PackedVector3Array:
	var ahead := -Basis(Vector3.UP, yaw()).z
	for k in 9:
		var point := at + ahead * 0.06 * k
		if free.call(point):
			return PackedVector3Array() if k == 0 else PackedVector3Array([point])
	var via: Array = seat.get("via", []).duplicate()
	via.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.distance_to(_from) < b.distance_to(_from))
	for point: Vector3 in via:
		if free.call(point):
			return PackedVector3Array([point])
	return PackedVector3Array([via[0], _from]) if via else PackedVector3Array([_from])


## Кресло отъезжает навстречу, под сидящим едет вместе с ним, после ухода возвращается на место.
func _roll_chair(dt: float) -> void:
	var chair: Node3D = seat.get("chair")
	if chair == null:
		return
	var here: Transform3D = (chair.get_parent() as Node3D).global_transform.affine_inverse() * frame().translated(Vector3(0, floor_y() - seat.at.y, 0))
	if stage == GO or stage == TURN:
		chair.transform = chair.transform.interpolate_with(here, 1.0 - exp(-dt * (10.0 if stage == TURN else 5.0)))
	elif stage == AWAY:
		chair.transform = chair.transform.interpolate_with(seat.chair_rest, 1.0 - exp(-dt * 5.0))
	else:
		chair.transform = here
