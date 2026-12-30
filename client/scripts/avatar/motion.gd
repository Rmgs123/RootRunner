extends RefCounted
## Процедурная походка для любого скелета, сопоставленного с SkeletonProfileHumanoid.
## Опорная стопа закреплена в мире, фаза шага зависит от пройденного пути, поэтому ноги не скользят.
## Перемещением управляет только контроллер игрока: здесь меняется лишь поза.
## Пространство модели: лицо +Z, левая сторона +X, Y вверх.

const Acts := preload("res://scripts/avatar/acts.gd")
const Skirt := preload("res://scripts/avatar/skirt.gd")
const Footing := preload("res://scripts/world/footing.gd")
const UP := Vector3.UP

## Скорость, при которой походка полностью раскрыта.
const FULL_SPEED := 1.25
const START_SPEED := 0.22
const STOP_SPEED := 0.12
## Между этими скоростями шаг переходит в бег: опора короче, между шагами обе ноги в воздухе.
const RUN_FROM := 2.35
const RUN_FULL := 3.0
## Насколько таз отворачивается от корпуса.
const HIP_TURN := 0.87
## Присед: насколько опускается таз в долях длины ноги, на месте и на ходу.
const LOW_REST := 0.52
const LOW_WALK := 0.33
## Наклон груди в приседе на месте и на ходу и отвод таза назад: голова остаётся над стопами.
const LOW_LEAN := Vector2(0.20, 0.40)
const LOW_BACK := Vector2(0.05, 0.10)
## На месте персонаж опускается на колено: левая стопа впереди, правая позади на носке. Доли длины ноги.
const LOW_STEP := Vector2(0.17, 0.27)
## Где на ноге искать встречную: до единицы — доля бедра, после — доля голени.
const KNEE_AT := [0.6, 0.8, 1.0, 1.12, 1.3, 1.5]
## Насколько колено летящей ноги может уйти вбок, радианы. Опорной — в три раза меньше.
const KNEE_SPLIT := 0.95
## Наклон на бегу, при котором камера ещё не видит воротник, градусы. Остальное она проходит вместе с головой.
const EYE_LEAN := 7.0
## Вверх с первой скорости шагают через ступень, ниже второй снова на каждую. Вниз — всегда на каждую.
const LEAP := Vector2(1.45, 1.25)
## Насколько выше обычного проносится стопа над ступенями вниз и вверх, метры.
const STAIR_LIFT := Vector2(0.045, 0.11)
## Носок на лестнице: вниз стопа встаёт на носок, вверх — плоско, градусы.
const STAIR_STRIKE := Vector2(20.0, 0.0)
## Как далеко стопа на лестнице уходит от своего места под телом, в длинах ноги: шагом и через ступень.
const LEASH := Vector2(0.46, 0.62)
## За сколько секунд отставшая стопа подтягивается подшагом.
const CATCH := 0.16
## Приседание после падения, секунды.
const RECOIL := 0.42
## Быстрота отвода руки от одежды.
const ASIDE := 45.0
## Как быстро колено в воздухе меняет скорость сгиба, рад/с².
const KNEE_PUSH := 650.0
## Быстрота, с которой переносимая нога обходит опорную.
const AROUND := 60.0
## Быстрота, с которой рука в жесте обходит корпус.
const CLEAR := 13.0
## Как сидят: сдвиг левой и правой стопы (вбок к левой стороне, вперёд) и руки — на бёдрах или вместе. Позы изредка сменяют друг друга.
const WAYS := [
	{"left": Vector2(0.0, 0.0), "right": Vector2(0.0, 0.0), "folded": 0.0},
	{"left": Vector2(0.0, 0.0), "right": Vector2(0.0, 0.085), "folded": 1.0},
	{"left": Vector2(0.045, 0.05), "right": Vector2(0.060, 0.035), "folded": 1.0},
	{"left": Vector2(0.0, 0.10), "right": Vector2(0.0, 0.02), "folded": 0.0},
]


## Считать ли ткань в этом кадре. Выключает её только толпа, у себя она считается всегда.
var dress := true
## Реже этого ткань не считается: на экране 144 Гц лишние расчёты не видны, а стоят вдвое дороже. На 60 Гц она считается каждый кадр.
const CLOTH_PACE := 0.012
## За это время покоя ткань укладывается. Дальше у стоящего она считается реже, а у сидящего ждёт, пока под ней сдвинутся таз или бёдра.
const CLOTH_SETTLES := 1.5
const CLOTH_CALM := 0.05
const CLOTH_SHIFT := 0.004
const CLOTH_TURN := 0.02
const CLOTH_UNDER: Array[String] = ["Hips", "LeftUpperLeg", "RightUpperLeg", "LeftLowerLeg", "RightLowerLeg"]
var _laid := {}
var _owed := 0.0
var _calm := 0.0
var _was_low := 0.0
var _was_seated := 0.0


class Foot:
	var name := ""
	var side := 1.0
	var offset := 0.0
	var pos := Vector3.ZERO
	var yaw := 0.0
	var pitch := 0.0
	## Насколько пятка закидывается в этом шаге. В воздухе не меняется, иначе колено дёргалось бы на повороте.
	var kick := 0.0
	var lift := 0.0
	var planted := true
	## Подшаг на развороте: hop — идёт, air — насколько стопа оторвана.
	var hop := false
	var air := 0.0
	## Поворот колена вокруг линии «бедро — лодыжка», когда ноги идут накрест.
	var splay := 0.0
	var timed := false
	var s := 0.0
	var duration := 0.3
	var from := Vector3.ZERO
	var from_yaw := 0.0
	var from_s := 0.0
	var from_lift := 0.0
	## Выбранная ступень для этого шага.
	var goal := Vector3.ZERO
	## Насколько ступень сдвигает приземление с ровного места. Меняется плавно, поэтому стопа не прыгает.
	var shift := Vector3.ZERO
	## Приземление выбрано на ступени, а не на ровном полу.
	var stepped := false
	## Насколько перенос идёт через край ступени.
	var ledge := 0.0
	## Подшаг: доля пути, от 1 и дальше — его нет.
	var skip := 1.0
	var skip_to := Vector3.ZERO
	## Фаза в прошлом кадре: нога встаёт, только когда цикл дошёл до конца.
	var p := 0.0
	## Сгиб колена на экране, его скорость и расчётный сгиб прошлого кадра. Меньше нуля — ещё не считался.
	var flex := -1.0
	var flex_rate := 0.0
	var flex_goal := 0.0
	## Обход опорной ноги: насколько стопа отведена и с какой скоростью.
	var around := 0.0
	var around_speed := 0.0


## Маятник руки: плечо, локоть и кисть догоняют цель каждый со своим запаздыванием.
class Arm:
	var side := 1.0
	var flex := 0.0
	var flex_speed := 0.0
	var bend := 0.3
	var bend_speed := 0.0
	var wrist := 0.0
	var wrist_speed := 0.0
	## Доля жеста и посадки в позе этой руки.
	var held := 0.0
	var goal := {}
	## Насколько рука отведена от одежды сверх обычного. Быстро растёт и медленно спадает, иначе рука дёргалась бы в такт юбке.
	var aside := 0.0
	## Куда рука отводится и с какой скоростью.
	var wish := 0.0
	var aside_speed := 0.0
	## Доля жеста без посадки: только в жесте рука обходит корпус по его форме.
	var clear := 0.0
	## Где сейчас локоть.
	var joint := Vector3.ZERO
	## Поправка от корпуса: локоть, запястье, кончики пальцев и её скорость. Копится плавно, иначе на входе в жест рука дёргалась бы.
	var off := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
	var off_speed := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
	var shifted := false


## Вид бега и спокойных рук, общий для всех моделей. Выбран владельцем по ролику с вариантами 28.12.2026.
## arm_rest и arm_walk — свободный отвод рук в покое и на ходу, hand_gap — запас кисти до таза, cloth_gap и gap_walk — до ткани в покое и на ходу, в метрах.
## relax — как быстро отведённая рука возвращается к телу. tuck — насколько локоть сгибается у пышной одежды: кисть идёт выше подола, и руку не нужно отводить. tuck_most — предел этого сгиба, градусы.
## hand_ahead и palm_back — кисть впереди бедра и доворот ладони.
## run_lean — добавка к наклону, run_hips — доля наклона у таза, run_twist и run_nod — работа плеч и спины, run_swing, run_back, run_bend, run_in и run_out — мах, отвод назад, локоть и сведение кистей впереди и сзади.
## low_* — руки на ходу в приседе: сгиб локтя, вынос плеча вперёд и сведение предплечий.
var look := {"arm_rest": 6.0, "arm_walk": 6.0, "hand_gap": 0.020, "cloth_gap": 0.010, "gap_walk": 0.030, "relax": 0.8, "tuck": 120.0, "tuck_from": 0.10, "tuck_most": 34.0, "walk_elbow": 0.65, "run_elbow": 0.40, "fore": 1.2, "kick": 0.13, "walk_swing": 21.0, "walk_back": 6.0, "hand_ahead": 6.0, "palm_back": 45.0,
	"run_lean": 23.0, "run_hips": 0.4, "run_twist": 2.6, "run_nod": 2.0, "run_fore": 0.006, "run_swing": 36.0, "run_back": 10.0, "run_bend": 78.0, "run_in": 14.0, "run_out": 8.0,
	"low_bend": 60.0, "low_flex": 0.30, "low_in": -4.0}
var tuning := {"arm_spread": 9.0, "stance": 1.0, "toe_out": 6.0, "elbow": 13.0, "curl": 1.0, "narrow": 0.0, "rise": 1.0}
var phase := 0.0
var weight := 0.0
## 0 — шаг, 1 — бег.
var run := 0.0
var moving := false
## Смещение таза относительно спокойной стойки, нужно камере для лёгкого покачивания.
var bob := Vector3.ZERO
## Ступени комнаты. Без них пол ровный и стопа встаёт на высоту персонажа.
var footing: Footing
## Лестница под ногами: −1 — вниз, 1 — вверх, 0 — ровный пол.
var stairs := 0.0
## Персонаж падает: стопы висят под телом, а не держатся за пол.
var aloft := false
var _flying := false
var _leash := 1.0
var _fall := 0.0
var _recoil := 1.0
var _recoil_deep := 0.0
var _last_root := Vector3.ZERO

## Замеры тела для жестов и посадки. Подбородок — от кости головы, талия — в покое: половина ширины, высота, глубина.
var chin := Vector3(0, 0.02, 0.09)
var waist := Vector3(0.12, 1.0, 0.0)
var thigh_top := 0.075
var skirt := Skirt.new()

## Текущий жест и его мимика.
var act := ""
var act_time := 0.0
## Сиденье: height, back (есть спинка), soft (диван), keys (место клавиатуры в мире, если есть). Пусто — стоя.
var seat := {}
## 0 — стоя, 1 — сидя.
var seated := 0.0
var typing := false
## Просьба присесть. crouched — насколько персонаж уже присел: 0 — стоит, 1 — сидит на корточках.
var low := false
var crouched := 0.0
## Куда в приседе уходят глаза: вниз и вперёд. Без покачивания, чтобы камера шла ровно.
var eye_shift := Vector2.ZERO
## Насколько шаг направлен вперёд, от −1 до 1.
var _onward := 0.0
## Насколько больше запас руки до одежды, от 0 до 1. Место даёт сгиб локтя, поэтому на развороте руки не расходятся в стороны.
var _wary := 0.0
## Долго ли шаг идёт боком или спиной вперёд, от 0 до 1. Только тогда рука отводится от плеча: на обычном развороте это выглядело бы расставленными руками.
var _aslant := 0.0

var _low_speed := 0.0
var _low_goal := 0.0
## Глубина приседа, наклон груди и отвод таза сейчас.
var _sink := 0.0
var _bow := 0.0
var _hang_back := 0.0
## Поза на сиденье: прежняя, новая, доля новой и время до смены.
var _way := 0
var _way_from := 0
var _way_mix := 1.0
var _way_wait := 10.0
var _arms: Array[Arm] = []
var _seed := 0.0
var _chest := Basis.IDENTITY
var _tap := 0.0
var _act_weight := 0.0
var _act_last := ""

var _sk: Skeleton3D
var _bone := {}
var _parent := {}
var _bridge := {}
var _local := {}
var _rest := {}
var _g := {}
var _feet: Array[Foot] = []
var _flip := Basis(UP, PI)
var _world := Transform3D.IDENTITY

var _l1 := 0.4
var _l2 := 0.4
var _leg := 0.8
var _a1 := 0.24
var _a2 := 0.23
var _hip_height := 0.9
var _hip_half := 0.09
## Корпус вместе с одеждой: радиус вокруг оси по высоте и направлению, от «вперёд» до «назад».
var _torso: Array[PackedFloat32Array] = []
## Правая сторона, если она отличается: бант или сумка на одном боку.
var _torso_right: Array[PackedFloat32Array] = []
var _torso_from := 0.0
var _torso_step := 0.04
var _torso_z := 0.0
## От запястья до основания среднего пальца.
var _palm := 0.08
## Толщина предплечья вместе с рукавом.
var _sleeve := 0.03
var _time := 0.0
var _dir := Vector3.FORWARD
var _last_velocity := Vector3.ZERO
var _accel := Vector3.ZERO
var _last_yaw := 0.0
var _yaw_rate := 0.0
## Таз и ноги доворачивают к ходу, грудь остаётся за взглядом: боком и по диагонали шаг всё равно прямой, ноги не скрещиваются.
var _twist := 0.0
var _twist_rate := 0.0
var _back := false
## Скорость поворота самого пути, рад/с. Нужна, чтобы ставить ногу туда, куда тело придёт по дуге.
var _bend := 0.0
var _last_dir := Vector3.FORWARD
var _head_yaw := 0.0
var _head_pitch := 0.0
var _since_stop := 10.0
var _drop := 0.0
## Ускорение цикла при отставшей опоре и данные шага для прогноза позы.
var _hurry := 0.0
## Ровный ход вперёд без поворота, 0–1. Боком и на развороте нога поднимается ниже и шагает короче: иначе цепляет другую.
var _steady := 0.0
var _rate := 0.0
var _duty := 0.6
var _roll := 0.0
var _leaping := false
## Длина цикла с плавным переходом на ступени, 0 — ровный пол.
var _tread := 0.0
var _dt := 0.0
var _root_y := 0.0
## Скорость персонажа по высоте.
var _rise := 0.0


## names: имя в профиле человека → имя кости в скелете.
func setup(skeleton: Skeleton3D, names: Dictionary) -> void:
	_sk = skeleton
	var profile := SkeletonProfileHumanoid.new()
	for k in profile.bone_size:
		var key := String(profile.get_bone_name(k))
		var id := _sk.find_bone(names.get(key, key))
		if id >= 0:
			_bone[key] = id
	for key: String in _bone:
		var id: int = _bone[key]
		var up := _sk.get_bone_parent(id)
		var mapped := ""
		var walk := up
		while walk >= 0 and mapped.is_empty():
			for other: String in _bone:
				if _bone[other] == walk:
					mapped = other
					break
			walk = _sk.get_bone_parent(walk)
		var up_rest := _sk.get_bone_global_rest(up) if up >= 0 else Transform3D.IDENTITY
		_parent[key] = mapped
		_bridge[key] = (_sk.get_bone_global_rest(_bone[mapped]).affine_inverse() * up_rest) if mapped else up_rest
		_local[key] = _sk.get_bone_rest(id).origin
		_rest[key] = _sk.get_bone_global_rest(id)
		_g[key] = _rest[key]
	var hip: Vector3 = _rest["LeftUpperLeg"].origin
	var knee: Vector3 = _rest["LeftLowerLeg"].origin
	var ankle: Vector3 = _rest["LeftFoot"].origin
	_l1 = hip.distance_to(knee)
	_l2 = knee.distance_to(ankle)
	_leg = hip.y
	_a1 = _rest["LeftUpperArm"].origin.distance_to(_rest["LeftLowerArm"].origin)
	_a2 = _rest["LeftLowerArm"].origin.distance_to(_rest["LeftHand"].origin)
	_hip_height = (_rest["Hips"] as Transform3D).origin.y
	_hip_half = absf(hip.x)
	for side: float in [1.0, -1.0]:
		var foot := Foot.new()
		foot.name = "Left" if side > 0.0 else "Right"
		foot.side = side
		foot.offset = 0.0 if side > 0.0 else 0.5
		_feet.append(foot)
		var arm := Arm.new()
		arm.side = side
		_arms.append(arm)
	waist = Vector3(_hip_half * 1.45, _hip_height + 0.12 * _leg, 0.0)
	_seed = fposmod(_leg * 371.0 + _hip_half * 913.0, TAU)


## Замеры и ткань из профиля персонажа.
func fit(data: Dictionary) -> void:
	var limbs: Dictionary = data.get("limbs", {})
	if limbs.has("thigh"):
		thigh_top = (float(limbs.thigh[1]) + float(limbs.thigh[2])) * 0.5
	if limbs.has("chin"):
		var head: Transform3D = _rest["Head"]
		chin = head.affine_inverse() * Vector3(limbs.chin[0], limbs.chin[1], limbs.chin[2])
	if limbs.has("waist"):
		waist = Vector3(limbs.waist[0], limbs.waist[1], limbs.waist[2])
	var shape: Dictionary = limbs.get("torso", {})
	if shape:
		_torso_from = shape.from
		_torso_step = shape.step
		_torso_z = shape.z
		for row: String in shape.rows:
			_torso.append(PackedFloat32Array(Array(row.split_floats(" "))))
		for row: String in shape.get("right", shape.rows):
			_torso_right.append(PackedFloat32Array(Array(row.split_floats(" "))))
	_sleeve = minf(limbs.get("sleeve", _sleeve), 0.05)
	if _bone.has("LeftMiddleProximal"):
		_palm = (_rest["LeftHand"] as Transform3D).origin.distance_to((_rest["LeftMiddleProximal"] as Transform3D).origin)
	skirt.setup(_sk, data.get("skirts", []), _bone, limbs, data.get("covers", []))
	skirt.rise = tuning.rise


func reset(root: Vector3, yaw: float) -> void:
	_world = Transform3D(Basis(UP, yaw) * _flip, root)
	moving = false
	weight = 0.0
	low = false
	crouched = 0.0
	_low_speed = 0.0
	_low_goal = 0.0
	_hurry = 0.0
	stairs = 0.0
	_leaping = false
	_tread = 0.0
	_root_y = root.y
	_rise = 0.0
	_sink = 0.0
	eye_shift = Vector2.ZERO
	_twist = 0.0
	_last_yaw = yaw
	_last_velocity = Vector3.ZERO
	skirt.reset()
	_calm = 0.0
	_owed = 0.0
	_laid.clear()
	for arm in _arms:
		arm.off.fill(Vector3.ZERO)
		arm.off_speed.fill(Vector3.ZERO)
		arm.shifted = false
	for foot in _feet:
		foot.pos = _neutral(foot, root, yaw)
		foot.yaw = yaw + deg_to_rad(tuning.toe_out) * foot.side
		foot.flex = -1.0
		foot.planted = true
		foot.pitch = 0.0
		foot.lift = 0.0
		foot.goal = Vector3.INF
		foot.shift = Vector3.ZERO
		foot.stepped = false
		foot.ledge = 0.0
		foot.skip = 1.0
	aloft = false
	_flying = false
	_recoil = 1.0
	_last_root = root


func update(dt: float, root: Vector3, yaw: float, velocity: Vector3, look_yaw: float, look_pitch: float) -> void:
	if dt <= 0.0:
		return
	_time += dt
	_dt = dt
	velocity.y = 0.0
	if aloft:
		velocity = Vector3.ZERO
	var speed := velocity.length()
	var body := Basis(UP, yaw)
	_world = Transform3D(body * _flip, root)
	if speed > 0.05:
		_dir = velocity / speed
		var swerve := clampf(_last_dir.signed_angle_to(_dir, UP) / dt, -8.0, 8.0)
		_bend = lerpf(_bend, swerve if speed > 0.4 else 0.0, 1.0 - exp(-dt * 10.0))
		_last_dir = _dir
	_accel = _accel.lerp((velocity - _last_velocity) / dt, 1.0 - exp(-dt * 8.0))
	_last_velocity = velocity
	_yaw_rate = lerpf(_yaw_rate, wrapf(yaw - _last_yaw, -PI, PI) / dt, 1.0 - exp(-dt * 12.0))
	_last_yaw = yaw
	weight = lerpf(weight, clampf(speed / FULL_SPEED, 0.0, 1.0), 1.0 - exp(-dt * 9.0))
	_rise = lerpf(_rise, clampf((root.y - _root_y) / dt, -3.0, 3.0), 1.0 - exp(-dt * 20.0)) if footing else 0.0
	_root_y = root.y
	# По ступеням бегут почти без полёта.
	run = lerpf(run, smoothstep(RUN_FROM, RUN_FULL, speed) * (1.0 - 0.7 * absf(stairs)), 1.0 - exp(-dt * 12.0))

	_low_goal = move_toward(_low_goal, 1.0 if low and seat.is_empty() else 0.0, dt / 0.15)
	var down := _follow(crouched, _low_speed, _low_goal, dt, 12.0, 0.92)
	crouched = clampf(down.x, 0.0, 1.03)
	_low_speed = down.y
	_sink = _leg * lerpf(LOW_REST, LOW_WALK, weight) * crouched
	var torso: float = _rest["Head"].origin.y - _hip_height
	_bow = lerpf(LOW_LEAN.x, LOW_LEAN.y, weight) * crouched
	_hang_back = lerpf(LOW_BACK.x, LOW_BACK.y, weight) * crouched
	# На бегу голова уходит вперёд вместе с корпусом. Без этого при взгляде вниз камера смотрела бы в воротник.
	var ahead := deg_to_rad(maxf(look.run_lean - EYE_LEAN, 0.0)) * run * weight * _onward
	eye_shift = Vector2(_sink + torso * (1.0 - cos(_bow)), torso * (sin(_bow) + sin(ahead)) - _hang_back)
	_settle_way(dt)

	_turn_hips(dt, yaw, speed)
	_recoil = minf(_recoil + dt / RECOIL, 1.0)
	if aloft:
		_fly(dt, root, yaw + _twist)
	else:
		if _flying:
			_touch_down(root, yaw + _twist)
		_step_feet(dt, root, yaw + _twist, speed, velocity)
	_last_root = root
	_pose(dt, yaw, speed, look_yaw, look_pitch)


## Ткань считается сразу за ногами и до рук: рука обходит её нынешнее место. На бегу за один кадр одежда уезжает на шесть сантиметров.
func _dress(dt: float) -> void:
	skirt.seat = seat if seat and seated > 0.3 else {}
	# Место ткани — посередине между «свисает» и «лежит на бёдрах». Ближе к бёдрам она топорщилась бы доской, а бедро её и так поднимает.
	skirt.lap = 0.49 * smoothstep(0.15, 0.95, seated) if seat else 0.45 * smoothstep(0.25, 0.95, crouched)
	# На корточках сзади ткань просто свисает, сиденья под ней нет.
	skirt.rear = 1.0 if seat else 0.12
	_owed += dt
	_calm = _calm + dt if _resting() else 0.0
	_was_low = crouched
	_was_seated = seated
	skirt.still = smoothstep(0.4, CLOTH_SETTLES, _calm)
	if not skirt.patient() or (dress and _owed >= CLOTH_PACE and (_calm < CLOTH_SETTLES or (_shifted() if seated > 0.0 else _owed >= CLOTH_CALM))):
		skirt.update(_owed, _world, _g, _rest)
		_owed = 0.0
		if _calm > 0.0:
			for bone in CLOTH_UNDER:
				_laid[bone] = _g[bone]
	else:
		skirt.wait(_world)


## Тело сдвинулось под уложенной тканью. Дыхание меньше этого порога.
func _shifted() -> bool:
	for bone in CLOTH_UNDER:
		var was: Transform3D = _laid.get(bone, Transform3D(Basis.IDENTITY, Vector3.INF))
		var now: Transform3D = _g[bone]
		if not now.origin.distance_to(was.origin) < CLOTH_SHIFT or now.basis.x.distance_to(was.basis.x) > CLOTH_TURN or now.basis.y.distance_to(was.basis.y) > CLOTH_TURN:
			return true
	return false


## Стоит или сидит, ничего не меняя. Дыхание и набор текста ткань не тревожат.
func _resting() -> bool:
	return weight < 0.02 and absf(_yaw_rate) < 0.05 and absf(_twist_rate) < 0.05 and act.is_empty() and _act_weight < 0.02 and not aloft \
		and is_equal_approx(crouched, _was_low) and is_equal_approx(seated, _was_seated) and _way_mix >= 1.0 and _feet.all(func(foot: Foot) -> bool: return foot.planted)


## Жест. Повтор того же жеста, который держится, его заканчивает.
func play(name: String) -> void:
	if name == act and Acts.TIME.get(name, 1.0) == 0.0:
		act = ""
		return
	act = name
	act_time = 0.0


## Смена позы на сиденье. Стопы переставляются обычным шагом, руки переходят плавно.
func _settle_way(dt: float) -> void:
	_way_mix = move_toward(_way_mix, 1.0, dt / 0.9)
	if seat.is_empty() or seated < 1.0:
		_way_wait = 7.0 + 3.0 * sin(_seed)
		if seated <= 0.0:
			_way = int(absf(_seed) * 10.0) % WAYS.size()
			_way_from = _way
		return
	_way_wait -= dt
	if _way_wait < 0.0:
		_way_wait = randf_range(11.0, 22.0)
		_way_from = _way
		_way = (_way + randi_range(1, WAYS.size() - 1)) % WAYS.size()
		_way_mix = 0.0


func _folded() -> float:
	return lerpf(WAYS[_way_from].folded, WAYS[_way].folded, _way_mix * _way_mix * (3.0 - 2.0 * _way_mix))


## Насколько стопы не достают до пола на этом сиденье.
func _hang() -> float:
	var ankle: float = _rest["LeftFoot"].origin.y
	return maxf(0.0, float(seat.height) + thigh_top - _l1 * 0.14 - _l2 - ankle)


## Где глаза на самом деле, с учётом посадки и наклона.
func eye_at(eye: Vector3) -> Vector3:
	return _world * ((_g["Head"] as Transform3D) * ((_rest["Head"] as Transform3D).affine_inverse() * eye))


## Сколько от сиденья до стоп: столько же персонаж отступает от стула, вставая.
func sit_reach() -> float:
	return _l1 * 0.98


## Голень с сапогом перед краем сиденья.
func sit_calf() -> float:
	return maxf(skirt.calf[0], skirt.calf[1]) + 0.025


## Насколько опущен взгляд, радианы.
func head_down() -> float:
	return maxf(-_head_pitch, 0.0)


func arm_length() -> float:
	return _a1 + _a2


func shoulder(side: float) -> Vector3:
	return _origin("LeftUpperArm" if side > 0.0 else "RightUpperArm")


func middle() -> Vector3:
	return (shoulder(1.0) + shoulder(-1.0)) * 0.5


## Точка у таза, заданная в позе покоя.
func on_hips(point: Vector3) -> Vector3:
	return (_g["Hips"] as Transform3D) * (_rest["Hips"] as Transform3D).affine_inverse() * point


func on_hips_inverse(point: Vector3) -> Vector3:
	return (_rest["Hips"] as Transform3D) * (_g["Hips"] as Transform3D).affine_inverse() * point


## Ноги для поправки ткани: начало, конец и толщина бедра и голени в пространстве модели.
func leg_lines() -> Array:
	var from := PackedVector4Array()
	var to := PackedVector4Array()
	var size := PackedVector4Array()
	for side: String in ["Left", "Right"]:
		var hip: Vector3 = _g[side + "UpperLeg"].origin
		var knee: Vector3 = _g[side + "LowerLeg"].origin
		var foot: Vector3 = _g[side + "Foot"].origin
		var t := skirt.thigh
		var c := skirt.calf
		from.append(Vector4(hip.x, hip.y, hip.z, 1.0))
		to.append(Vector4(knee.x, knee.y, knee.z, 0.0))
		size.append(Vector4(t[0], t[1], t[2], t[3]))
		from.append(Vector4(knee.x, knee.y, knee.z, 1.0))
		to.append(Vector4(foot.x, foot.y, foot.z, 0.0))
		size.append(Vector4(c[0], c[1], c[2], c[3]))
	return [from, to, size]


func _turn_hips(dt: float, yaw: float, speed: float) -> void:
	var goal := 0.0
	if speed > 0.3:
		var way := (-Basis(UP, yaw).z).signed_angle_to(_dir, UP)
		_back = absf(way) > deg_to_rad(82.0 if _back else 104.0)
		goal = clampf(wrapf(way - PI, -PI, PI) if _back else way, -HIP_TURN, HIP_TURN) * smoothstep(0.3, 0.9, speed)
	var before := _twist
	_twist = lerpf(_twist, goal, 1.0 - exp(-dt * 11.0))
	_twist_rate = lerpf(_twist_rate, (_twist - before) / dt, 1.0 - exp(-dt * 12.0))


# --- Шаги -------------------------------------------------------------------

func _cycle(speed: float, forward: float) -> float:
	# В повороте и боком шаг короче, иначе опорную ногу выкручивает. В узкой юбке он тоже короче: шире шага ткань не пускает.
	return _leg * lerpf(1.0 + 0.55 * speed / 1.6, 1.35 + 0.5 * speed, run) * lerpf(0.74, 1.0, absf(forward)) * lerpf(1.0, 0.86, crouched) * (1.0 - 0.22 * tuning.narrow) / (1.0 + 0.24 * absf(_bend))


func _step_feet(dt: float, root: Vector3, yaw: float, speed: float, velocity: Vector3) -> void:
	var forward := _dir.dot(-Basis(UP, yaw).z)
	_steady = lerpf(_steady, clampf(forward, 0.0, 1.0) * (1.0 - smoothstep(0.5, 2.2, absf(_yaw_rate + _twist_rate))), 1.0 - exp(-dt * 10.0))
	var duty := lerpf(clampf(lerpf(0.63, 0.56, (speed - 1.0) / 1.4), 0.56, 0.65) + 0.03 * crouched, 0.30, run)
	if not moving and speed > START_SPEED:
		moving = true
		_begin_walk(root, yaw, duty)
	elif moving and speed < STOP_SPEED:
		moving = false
		_since_stop = 0.0
		for foot in _feet:
			if not foot.planted or foot.skip < 1.0:
				if foot.planted:
					foot.s = 0.4
					foot.planted = false
				foot.skip = 1.0
				foot.goal = Vector3.INF
				_segment(foot, 0.26)
	var left := -Basis(UP, yaw).x
	var toe_out := deg_to_rad(tuning.toe_out)
	var flight: Dictionary = footing.climb(root, _dir) if footing and seat.is_empty() else {}
	stairs = lerpf(stairs, clampf(flight.up * 1.4, -1.0, 1.0) if flight and moving else 0.0, 1.0 - exp(-dt * 14.0))
	if moving:
		var cycle := _cycle(speed, forward)
		if flight and absf(flight.up) > 0.5:
			# На лестнице длина шага — целое число ступеней, иначе стопа не попадала бы на них.
			_leaping = flight.up > 0.0 and speed > (LEAP.y if _leaping else LEAP.x)
			var want: float = flight.tread * (4.0 if _leaping else 2.0)
			_tread = lerpf(_tread if _tread > 0.0 else cycle, want, 1.0 - exp(-dt * 16.0))
			cycle = _tread
		elif _tread > 0.0:
			_tread = lerpf(_tread, cycle, 1.0 - exp(-dt * 16.0))
			cycle = _tread
			if absf(stairs) < 0.02:
				_tread = 0.0
		var rate := speed / cycle
		if absf(stairs) > 0.3:
			# Темп подстраивается, чтобы касание приходилось на середину ступени, а нога не тянулась к ней.
			for foot in _feet:
				if not foot.planted:
					rate *= 1.0 - clampf(foot.shift.dot(_dir) / cycle * 3.0, -0.35, 0.35)
		var lead := lerpf(0.5, lerpf(0.40, 0.34, run), clampf(forward, 0.0, 1.0)) * duty * cycle
		# После рывка или разворота опора может отстать сильнее обычного. Тогда шаг сменяется раньше.
		var late := 0.0
		for foot in _feet:
			if foot.planted:
				var behind := (root - foot.pos).dot(_dir)
				late = maxf(late, behind - (fposmod(phase + foot.offset, 1.0) * cycle - lead))
		# Темп меняется плавно: по нему считается место приземления, скачок сдвигал бы стопу в воздухе.
		_hurry = lerpf(_hurry, clampf(late / (0.16 * _leg), 0.0, 1.6), 1.0 - exp(-dt * 34.0))
		rate *= 1.0 + _hurry
		phase = fposmod(phase + rate * dt, 1.0)
		var roll := clampf(forward, -0.4, 1.0) * lerpf(clampf(speed / 1.3, 0.35, 1.15), 1.0, run) * lerpf(1.0, 0.8, crouched)
		_rate = rate
		_duty = duty
		_roll = roll
		_uncross(dt, root, left)
		for foot in _feet:
			var p := fposmod(phase + foot.offset, 1.0)
			var want := 0.0
			var wrapped := p < foot.p - 0.5
			var was := foot.pos
			# Быстрее ногу не перенести: без предела на развороте стопа перескакивала бы за кадр.
			var far := (3.2 + 3.4 * speed) * dt
			if wrapped or (foot.planted and p < duty):
				if not foot.planted:
					# Встать можно только на ту ступень, над которой стопа уже оказалась.
					var near := _on_step(foot, foot.pos, yaw) if footing else foot.pos
					if near == foot.pos:
						near = _target(foot, _landing(foot, root, left, velocity, 0.0, lead), yaw, INF)
						if _tread > 0.0:
							# Перед лестницей персонаж тормозит, и расчётное место уходит вперёд быстрее стопы.
							near = Vector3(foot.pos.x, near.y, foot.pos.z)
					foot.pos = near
					_part(0.0, foot, left)
					near = foot.pos
					foot.pos = was.move_toward(near, far)
					foot.planted = true
					foot.lift = 0.0
					if footing and foot.pos.distance_to(near) > 0.004:
						# Не успела: доходит до ступени подшагом, а не повисает между ними.
						foot.pos = was
						foot.skip = 0.0
						foot.skip_to = _on_step(foot, near, yaw)
				want = (lerpf(_stance_pitch(p / duty), _run_stance_pitch(p / duty), run) + _stair_pitch(1.0 - smoothstep(0.0, 0.16, p / duty))) * roll
				_pivot(foot, yaw + toe_out * foot.side)
			else:
				if foot.planted:
					foot.s = (p - duty) / (1.0 - duty)
					foot.goal = Vector3.INF
					_segment(foot, 0.0)
					foot.kick = _steady
					foot.around = 0.0
					foot.around_speed = 0.0
					foot.planted = false
				else:
					# Доля опоры меняется при переходе с бега на шаг. Перенос всё равно плавно доходит до конца.
					foot.s += (1.0 - foot.s) * clampf((p - foot.p) / maxf(1.0 - foot.p, 0.001), 0.0, 1.0)
				_advance(foot, _target(foot, _landing(foot, root, left, velocity, (1.0 - p) / maxf(rate, 0.05), lead), yaw, dt), yaw + toe_out * foot.side)
				_part(dt, foot, left)
				foot.pos = was.move_toward(foot.pos, far)
				want = (lerpf(_swing_pitch(foot.s), _run_swing_pitch(foot.s), run) + _stair_pitch(smoothstep(0.62, 0.95, foot.s))) * roll
			foot.p = p
			foot.pitch = lerpf(foot.pitch, want, 1.0 - exp(-dt * 28.0))
		_keep_close(dt, root, yaw, velocity)
		return

	_since_stop += dt
	var busy := false
	for foot in _feet:
		if foot.planted and foot.air > 0.0:
			foot.air = move_toward(foot.air, 0.0, dt / 0.05)
			foot.lift = 0.028 * _leg * foot.air
		if seat and _hang() > 0.02 and seated > 0.6:
			# Стопы не достают до пола и двигаются вместе с сидящим.
			foot.pos = foot.pos.lerp(_neutral(foot, root, yaw), 1.0 - exp(-dt * 14.0))
			foot.yaw = lerp_angle(foot.yaw, yaw + toe_out * foot.side, 1.0 - exp(-dt * 14.0))
			foot.planted = true
			foot.lift = 0.0
		if not foot.planted:
			busy = true
			foot.s = minf(foot.s + dt * (1.0 - foot.from_s) / maxf(foot.duration, 0.05), 1.0)
			var place := _neutral(foot, root, yaw)
			if footing and seat.is_empty():
				var was := foot.pos
				foot.pos = _stand(foot, root, yaw)
				if on_steps():
					_apart(foot, left)
				place = _target(foot, foot.pos, yaw, dt)
				foot.pos = was
			_advance(foot, place, yaw + toe_out * foot.side + _yaw_rate * 0.05)
			if foot.s >= 1.0:
				if footing and seat.is_empty():
					foot.pos = _on_step(foot, foot.pos, yaw)
				foot.planted = true
				foot.lift = 0.0
		# На корточках задняя стопа стоит на носке.
		var heel := deg_to_rad(58.0) * smoothstep(0.25, 1.0, crouched) if foot.side < 0.0 else 0.0
		foot.pitch = lerpf(foot.pitch, heel, 1.0 - exp(-dt * (9.0 if crouched > 0.01 else 16.0)))
	if busy:
		return
	# Переступание: после остановки и при повороте на месте, по одной ноге.
	var worst: Foot = null
	var worst_error := 1.0
	for foot in _feet:
		var slack := 0.05 if _since_stop < 0.8 or crouched > 0.02 else (0.03 if seat else 0.11)
		var gap := foot.pos.distance_to(_neutral(foot, root, yaw)) / slack
		var turn := absf(wrapf(foot.yaw - yaw - toe_out * foot.side, -PI, PI)) / deg_to_rad(24.0)
		if maxf(gap, turn) > worst_error:
			worst_error = maxf(gap, turn)
			worst = foot
	if worst:
		worst.s = 0.0
		worst.lift = 0.0
		worst.goal = Vector3.INF
		_segment(worst, 0.30)
		worst.planted = false


## В воздухе ноги летят вместе с телом: чуть согнуты, одна впереди, носки вниз.
func _fly(dt: float, root: Vector3, yaw: float) -> void:
	if not _flying:
		_flying = true
		_fall = 0.0
	_fall = maxf(_fall, (_last_root.y - root.y) / dt)
	moving = false
	stairs = 0.0
	_tread = 0.0
	_hurry = 0.0
	var ahead := -Basis(UP, yaw).z
	for foot in _feet:
		var front := foot.side > 0.0
		var hang := _stand(foot, root, yaw) + ahead * (0.13 if front else -0.10) * _leg + UP * (0.15 if front else 0.05) * _leg
		foot.pos = (foot.pos + root - _last_root).lerp(hang, 1.0 - exp(-dt * 13.0))
		foot.yaw = lerp_angle(foot.yaw, yaw + deg_to_rad(tuning.toe_out) * foot.side, 1.0 - exp(-dt * 13.0))
		foot.pitch = lerpf(foot.pitch, deg_to_rad(16.0 if front else 30.0), 1.0 - exp(-dt * 12.0))
		foot.lift = lerpf(foot.lift, 0.0, 1.0 - exp(-dt * 13.0))
		foot.planted = false
		foot.s = 0.5
		foot.goal = Vector3.INF
		foot.shift = Vector3.ZERO
		foot.skip = 1.0
		foot.hop = false
		foot.air = 0.0


## Приземление: обе стопы встают под телом, колени гасят удар.
func _touch_down(root: Vector3, yaw: float) -> void:
	_flying = false
	_since_stop = 0.0
	_recoil = 0.0
	_recoil_deep = clampf((_fall - 0.8) * 0.045, 0.0, 0.20) * _leg
	for foot in _feet:
		foot.pos.y = root.y
		if footing:
			foot.pos = _on_step(foot, foot.pos, yaw)
		foot.lift = 0.0
		foot.planted = true


## На лестнице стопа не остаётся далеко позади или сбоку: опорная подтягивается коротким подшагом, летящая не заходит за другую ногу.
func _keep_close(dt: float, root: Vector3, yaw: float, velocity: Vector3) -> void:
	if footing == null or not seat.is_empty() or crouched > 0.3 or (not on_steps() and absf(stairs) < 0.1):
		for foot in _feet:
			foot.skip = 1.0
		_leash = 1.2 * _leg
		return
	var left := -Basis(UP, yaw).x
	# Предел сходится плавно, иначе стопа, вошедшая на лестницу с разбега, прыгнула бы к телу.
	_leash = lerpf(_leash, _leg * (LEASH.y if _leaping else LEASH.x), 1.0 - exp(-dt * 9.0))
	var limit := _leash
	# Вбок нога отходит меньше, чем назад.
	var wide := _hip_half + _leash * 0.55
	for foot in _feet:
		var rest := _stand(foot, root, yaw)
		var off := foot.pos - rest
		off.y = 0.0
		var aside := (foot.pos - root).dot(left) * foot.side
		if not foot.planted:
			foot.skip = 1.0
			var fix := left * foot.side * (clampf(aside, 0.35 * _hip_half, maxf(wide, 0.35 * _hip_half)) - aside)
			fix -= off.limit_length(maxf(off.length() - limit, 0.0))
			# Плавно: сразу после отрыва стопа ещё там, где стояла.
			foot.pos += fix.limit_length(4.0 * dt)
			_apart(foot, left)
			continue
		if foot.skip >= 1.0:
			var other := _feet[1] if foot == _feet[0] else _feet[0]
			var tight := other.planted and other.skip >= 1.0 and _flat(foot.pos - other.pos) < 0.10
			if off.length() < limit and aside > -0.2 * _hip_half and aside < wide and not tight:
				continue
			foot.skip = 0.0
		if foot.skip < 0.6:
			# Тело за время подшага уходит и поворачивается: цель идёт за ним.
			var rest_time := CATCH * (1.0 - foot.skip)
			var turn := yaw + clampf((_yaw_rate + _twist_rate) * rest_time, -0.9, 0.9)
			var was := foot.pos
			foot.pos = _stand(foot, root + velocity * rest_time, turn)
			_apart(foot, -Basis(UP, turn).x)
			foot.skip_to = _on_step(foot, foot.pos, turn)
			foot.pos = was
		# Доля оставшегося пути, а не всего: цель может смениться на соседнюю ступень без скачка.
		var done := smoothstep(0.0, 1.0, foot.skip)
		foot.skip = minf(foot.skip + dt / CATCH, 1.0)
		foot.pos = foot.pos.lerp(foot.skip_to, (smoothstep(0.0, 1.0, foot.skip) - done) / maxf(1.0 - done, 0.0001))
		foot.yaw = lerp_angle(foot.yaw, yaw + deg_to_rad(tuning.toe_out) * foot.side, 1.0 - exp(-dt * 20.0))
		foot.lift = 0.09 * sin(PI * foot.skip)


## Стопы рядом по высоте не проходят одна сквозь другую.
func _apart(foot: Foot, left: Vector3) -> void:
	var other := _feet[1] if foot == _feet[0] else _feet[0]
	var gap := foot.pos - other.pos
	var level := 1.0 - smoothstep(0.06, 0.20, absf(gap.y + foot.lift - other.lift))
	var along := gap.dot(left.cross(UP))
	var need := sqrt(maxf(0.0144 - along * along * 0.25, 0.0)) - gap.dot(left) * foot.side
	if need > 0.0:
		foot.pos += left * foot.side * need * level


func _flat(v: Vector3) -> float:
	return Vector2(v.x, v.z).length()


func _begin_walk(root: Vector3, yaw: float, duty: float) -> void:
	# Первой идёт уже поднятая нога, иначе та, что дальше позади по ходу движения.
	var first: Foot = _feet[1]
	var best := INF
	for foot in _feet:
		var behind := (foot.pos - root).dot(_dir) - 0.25 * absf(_dir.dot(Basis(UP, yaw).x)) * signf(_dir.dot(-Basis(UP, yaw).x)) * foot.side
		if not foot.planted:
			behind -= 10.0
		if behind < best:
			best = behind
			first = foot
	var s := first.s * 0.6 if not first.planted else 0.26
	first.s = s
	first.goal = Vector3.INF
	_segment(first, 0.0)
	first.planted = false
	phase = fposmod(duty + s * (1.0 - duty) - first.offset, 1.0)
	for foot in _feet:
		foot.p = fposmod(phase + foot.offset, 1.0)
		if foot != first and not foot.planted:
			foot.planted = true
			foot.lift = 0.0


## Новый отрезок переноса стартует из текущего положения, поэтому стопа не прыгает.
func _segment(foot: Foot, duration: float) -> void:
	if duration > 0.0 and not foot.planted:
		foot.s = clampf(foot.s, 0.0, 0.7)
	foot.from = foot.pos
	foot.from_yaw = foot.yaw
	foot.from_s = foot.s
	foot.from_lift = foot.lift
	foot.duration = duration


func _advance(foot: Foot, target: Vector3, yaw: float) -> void:
	var u := clampf((foot.s - foot.from_s) / maxf(1.0 - foot.from_s, 0.001), 0.0, 1.0)
	var e := lerpf(u, u * u * (3.0 - 2.0 * u), 0.78)
	foot.pos = foot.from.lerp(target, e)
	if footing:
		# Вверх стопа сначала поднимается, потом идёт вперёд. Вниз — сначала выходит за край, потом опускается.
		var climb := target.y - foot.from.y
		var ledge := smoothstep(0.02, 0.12, absf(climb))
		foot.ledge = ledge if u < 0.03 else move_toward(foot.ledge, ledge, _dt * 6.0)
		if foot.ledge > 0.0:
			var path := foot.from.lerp(target, smoothstep(0.10, 1.0, u) if climb > 0.0 else smoothstep(0.0, 0.88, u))
			# Через ступень путь идёт вдоль кромок: иначе бедро поднималось бы до пояса.
			var far := smoothstep(0.40, 0.68, absf(climb))
			path.y = foot.from.y + climb * (smoothstep(0.0, lerpf(0.55, 0.85, far), u) if climb > 0.0 else smoothstep(lerpf(0.45, 0.10, far), lerpf(1.0, 0.95, far), u))
			foot.pos = foot.pos.lerp(path, foot.ledge)
	foot.yaw = lerp_angle(foot.from_yaw, yaw, e)
	foot.lift = maxf(0.0, _arc(foot.s, foot.kick) + (foot.from_lift - _arc(foot.from_s, foot.kick)) * (1.0 - u))


## На резком развороте опорная нога оказывается по другую сторону тела. Тогда она коротким подшагом возвращается под своё бедро: отрывается, переносится и встаёт.
func _uncross(dt: float, root: Vector3, left: Vector3) -> void:
	# Боком нога ставится накрест намеренно, поэтому вне разворота запас больше.
	var spin := smoothstep(1.2, 4.0, absf(_yaw_rate + _twist_rate))
	for foot in _feet:
		if foot.planted:
			var side := (foot.pos - root).dot(left) * foot.side
			var lack := _hip_half * lerpf(-3.0, 0.55, spin) - side
			if lack > 0.03:
				foot.hop = true
			if foot.hop:
				foot.air = move_toward(foot.air, 1.0 if lack > 0.003 else 0.0, dt / 0.05)
				if foot.air > 0.3 and lack > 0.0:
					foot.pos += left * foot.side * minf(lack, 2.8 * dt)
				foot.lift = 0.028 * _leg * foot.air
				foot.hop = foot.air > 0.0
		else:
			foot.hop = false
			foot.air = 0.0


## Переносимая нога обходит опорную сбоку. Обход начинается заранее и копится плавно: на повороте стопа иначе прыгала бы вбок на 15 см за кадр.
func _part(dt: float, foot: Foot, left: Vector3) -> void:
	var other := _feet[1] if foot == _feet[0] else _feet[0]
	var gap := foot.pos - other.pos
	var beside := 1.0 - smoothstep(0.12, 0.60 + 0.29 * run, absf(gap.dot(left.cross(UP))))
	var lack: float = maxf(_hip_half * 1.45 * tuning.stance, skirt.calf[1] * 1.9 + 0.012) - gap.dot(left) * foot.side
	if dt > 0.0:
		var next := _follow(foot.around, foot.around_speed, maxf(lack, 0.0) * beside, dt, AROUND, 1.0)
		foot.around = next.x
		foot.around_speed = next.y
	foot.pos += left * foot.side * foot.around


func _arc(s: float, kick: float) -> float:
	var step := lerpf(0.052, 0.078, kick) * sin(PI * pow(clampf(s, 0.0, 1.0), lerpf(0.8, 0.72, kick))) * lerpf(0.65, 1.0, weight)
	# На бегу голень складывается под бедро в первой половине переноса.
	# Отрыв от пола набирает скорость постепенно, иначе стопа подпрыгивала бы за один кадр.
	# Пятка закидывается назад, пока бедро ещё позади. К выносу колена стопа уже ниже: поднятое бедро растягивало бы юбку.
	var back := sin(PI * clampf(s / 0.66, 0.0, 1.0))
	var stride: float = 0.30 * sin(PI * pow(clampf(s, 0.0, 1.0), lerpf(1.15, 0.72, smoothstep(0.0, 0.35, s)))) + look.kick * back * back * kick
	var flat := _leg * lerpf(step, stride * (1.0 - 0.55 * crouched) * (1.0 - 0.30 * tuning.narrow) * (1.0 - 0.6 * absf(stairs)), run)
	return flat + (STAIR_LIFT.y * stairs if stairs > 0.0 else -STAIR_LIFT.x * stairs) * sin(PI * clampf(s, 0.0, 1.0))


## Куда встать на самом деле. Во второй половине шага ступень уже не меняется, иначе стопа дёргалась бы перед касанием.
func _target(foot: Foot, at: Vector3, yaw: float, dt: float) -> Vector3:
	if footing == null:
		return at
	# Вдали от ступеней место приземления уточняется до самого конца, как на ровном полу.
	if not foot.stepped or foot.goal == Vector3.INF or foot.s < 0.5 or Vector2(at.x - foot.goal.x, at.z - foot.goal.z).length() > 0.45:
		foot.goal = _on_step(foot, at, yaw)
		foot.stepped = foot.goal != at
	foot.shift = foot.shift.lerp(foot.goal - at, 1.0 - exp(-dt * 28.0)) if dt != INF else foot.goal - at
	return at + foot.shift


func _on_step(foot: Foot, at: Vector3, yaw: float) -> Vector3:
	var fore := Basis(UP, yaw) * _flip * _toe_offset(foot) * 0.5
	var middle := at + fore
	var to: Vector3 = footing.settle(middle, _world.origin, -Basis(UP, yaw).z)
	return at if to.distance_to(middle) < 0.002 else to - fore


func _landing(foot: Foot, root: Vector3, left: Vector3, velocity: Vector3, time_left: float, lead: float) -> Vector3:
	var ahead := clampf(_bend * time_left, -1.2, 1.2)
	var path := root + velocity.rotated(UP, ahead * 0.5) * time_left
	return path + (_dir * lead).rotated(UP, ahead + _bend * 0.08) + left.rotated(UP, ahead) * foot.side * _hip_half * 0.80 * tuning.stance


## Если тело развернулось над опорой слишком сильно, стопа доворачивает на носке. Носок остаётся на месте.
func _pivot(foot: Foot, yaw: float) -> void:
	var twist := wrapf(yaw - foot.yaw, -PI, PI)
	var spare := deg_to_rad(34.0)
	if absf(twist) <= spare:
		return
	var toe := _toe_offset(foot)
	var before := Basis(UP, foot.yaw) * _flip * toe
	foot.yaw += twist - signf(twist) * spare
	foot.pos += before - Basis(UP, foot.yaw) * _flip * toe


func _toe_offset(foot: Foot) -> Vector3:
	var ankle: Vector3 = _rest[foot.name + "Foot"].origin
	var toe: Vector3 = _rest[foot.name + "Toes"].origin if _bone.has(foot.name + "Toes") else ankle + Vector3(0, 0, 0.12)
	return Vector3(toe.x - ankle.x, 0.0, toe.z - ankle.z)


## Где стопа стоит в покое. На лестнице — на ближайшей ступени.
func _neutral(foot: Foot, root: Vector3, yaw: float) -> Vector3:
	var at := _stand(foot, root, yaw)
	return _on_step(foot, at, yaw) if footing and seat.is_empty() else at


func _stand(foot: Foot, root: Vector3, yaw: float) -> Vector3:
	var basis := Basis(UP, yaw)
	var wide: float = _hip_half * 1.12 * tuning.stance
	var ahead := -0.018 * foot.side
	if seat:
		var sit := seated * seated * (3.0 - 2.0 * seated)
		root -= basis.z * sit_reach() * sit
		if seated >= 1.0 and _hang() <= 0.02:
			var step: Vector2 = WAYS[_way].left if foot.side > 0.0 else WAYS[_way].right
			root += (-basis.x * step.x - basis.z * step.y) * (_leg / 0.85)
	elif crouched > 0.0:
		# Левая стопа впереди, правая позади.
		wide *= 1.0 + 0.15 * crouched
		ahead += (LOW_STEP.x if foot.side > 0.0 else -LOW_STEP.y) * _leg * crouched
	return root - basis.x * foot.side * wide - basis.z * ahead


## Плюс — пятка вверх, опора на носок. Минус — носок вверх, опора на пятку.
static func _stance_pitch(q: float) -> float:
	var strike := deg_to_rad(-17.0) * (1.0 - smoothstep(0.0, 0.16, q))
	var rise := deg_to_rad(56.0) * pow(clampf((q - 0.50) / 0.50, 0.0, 1.0), 1.7)
	return strike + rise


static func _swing_pitch(s: float) -> float:
	if s < 0.70:
		return deg_to_rad(56.0) * (1.0 - smoothstep(0.08, 0.70, s))
	return deg_to_rad(-17.0) * smoothstep(0.70, 0.96, s)


## Поправка к касанию на лестнице. share — насколько стопа близка к касанию.
func _stair_pitch(share: float) -> float:
	var want := deg_to_rad(STAIR_STRIKE.x if stairs < 0.0 else STAIR_STRIKE.y)
	return (want + deg_to_rad(lerpf(17.0, 6.0, run))) * absf(stairs) * share


## На бегу нога встаёт почти плоско и раньше уходит на носок.
static func _run_stance_pitch(q: float) -> float:
	return deg_to_rad(-6.0) * (1.0 - smoothstep(0.0, 0.2, q)) + deg_to_rad(58.0) * pow(clampf((q - 0.38) / 0.62, 0.0, 1.0), 1.5)


static func _run_swing_pitch(s: float) -> float:
	return deg_to_rad(58.0 + 34.0 * sin(PI * clampf(s / 0.62, 0.0, 1.0))) * (1.0 - smoothstep(0.30, 0.82, s)) + deg_to_rad(-6.0) * smoothstep(0.8, 1.0, s)


# --- Поза -------------------------------------------------------------------

func _pose(dt: float, yaw: float, speed: float, look_yaw: float, look_pitch: float) -> void:
	var inv := _world.affine_inverse()
	var forward := _dir.dot(-Basis(UP, yaw + _twist).z)
	var fast := clampf(speed / 1.6, 0.0, 1.5)
	var wave := TAU * phase
	var accel := inv.basis * _accel
	var turn := clampf(_yaw_rate * speed * 0.018, -0.08, 0.08)
	var breath := sin(_time * TAU * 0.23)
	var calm := 1.0 - weight
	var shift := calm * (sin(_time * 0.53) * 0.7 + sin(_time * 0.31 + 1.7) * 0.3)

	# Жест: плавный вход и выход, на ходу остаются только те, что не мешают шагу.
	_advance_act(dt, speed)
	var stance := {}
	if _act_weight > 0.001:
		stance = Acts.pose(_act_last, act_time, self, _chest, _g["Head"])
	var tilt: Vector3 = stance.get("chest", Vector3.ZERO) * _act_weight
	var nod: Vector3 = stance.get("head", Vector3.ZERO) * _act_weight
	# Посадка: сначала корпус подаётся вперёд, потом таз уходит вниз, спина выпрямляется уже на сиденье. Вставая, всё идёт в обратном порядке.
	var sit := smoothstep(0.08, 0.88, seated)
	var rise := smoothstep(0.02, 0.50, seated) * (1.0 - smoothstep(0.60, 1.0, seated)) if seat else 0.0
	var rested := smoothstep(0.72, 1.0, seated)

	_onward = forward
	# На развороте, боком и спиной вперёд юбка идёт на руку быстрее, чем рука успевает отойти, поэтому отводится заранее.
	var askew := (1.0 - smoothstep(0.35, 0.85, forward)) * weight
	_aslant = lerpf(_aslant, askew, 1.0 - exp(-dt * (2.5 if askew > _aslant else 5.0)))
	var risk := maxf(smoothstep(1.5, 4.0, absf(_yaw_rate) + absf(_bend)) * weight, askew)
	_wary = lerpf(_wary, risk, 1.0 - exp(-dt * (16.0 if risk > _wary else 2.5)))
	# Таз.
	var hip_yaw := -deg_to_rad(6.5) * cos(wave) * weight * forward * minf(fast, 1.15)
	var hip_roll := deg_to_rad(3.6) * cos(wave - TAU * 0.14) * weight + deg_to_rad(1.3) * shift
	var lean := deg_to_rad(2.2 + look.run_lean * run + look.run_nod * run * cos(2.0 * (wave - TAU * 0.10))) * weight * forward + clampf(accel.z * 0.010, -0.07, 0.07)
	var side_lean := -clampf(accel.x * 0.008, -0.05, 0.05) - turn
	var pelvis := Basis(UP, _twist + hip_yaw) * Basis(Vector3.BACK, hip_roll + side_lean * 0.4) * Basis(Vector3.RIGHT, lean * lerpf(0.5, look.run_hips, run))
	var hips: Transform3D = _rest["Hips"]
	var centre := hips.origin
	centre.x += 0.020 * cos(wave - TAU * 0.30) * weight + 0.013 * shift
	centre.z += 0.006 * weight + look.run_fore * run * weight * forward
	# В покое вес держится между стопами.
	var mid := (inv * _feet[0].pos + inv * _feet[1].pos) * 0.5
	centre.x += clampf(mid.x, -0.09, 0.09) * calm * 0.6
	centre.z += clampf(mid.z, -0.09, 0.09) * calm * 0.6
	centre.y -= _leg * (0.005 + lerpf(0.031 * weight * minf(fast, 1.3), 0.062, run))
	# Шагая, таз выше всего над опорной ногой. На бегу наоборот: ниже всего над опорой, выше всего в полёте.
	centre.y -= lerpf(0.016 * weight * minf(fast, 1.3) * cos(2.0 * (wave - TAU * 0.045)), 0.034 * _leg * cos(2.0 * (wave - TAU * 0.16)), run)
	centre.y += 0.0015 * breath * calm
	centre.y -= float(stance.get("drop", 0.0)) * _act_weight
	centre.y -= _sink
	centre.z -= _hang_back
	if sit > 0.0:
		centre.y = lerpf(centre.y, float(seat.height) + thigh_top + _hip_height - _leg, sit)
		if seat.get("soft", false):
			# Подушка проминается и возвращается.
			centre.y -= 0.022 * sin(PI * smoothstep(0.80, 1.0, seated)) * (1.0 - 0.3 * seated)
		centre.x *= 1.0 - sit
		centre.z = lerpf(centre.z, hips.origin.z - (0.05 if seat.get("soft", false) else 0.0), sit)
		pelvis = pelvis * Basis(Vector3.RIGHT, 0.34 * rise - (0.20 if seat.get("soft", false) else 0.05) * rested)
	pelvis = pelvis * Basis(Vector3.RIGHT, 0.5 * _bow)

	centre.y -= _recoil_deep * sin(PI * pow(_recoil, 0.6))
	var goals := []
	for foot in _feet:
		goals.append(_ankle(foot, inv))
	# Таз опускается ровно настолько, чтобы обе ноги дотянулись до своих опор.
	# Полностью нога не выпрямляется: у самого предела колено проскакивало бы сантиметры за кадр.
	var reach := (_l1 + _l2) * lerpf(0.992, 0.982, run)
	var ceiling := centre.y
	var firm := centre.y
	var ahead := 0.0
	var drift := inv.basis * (_dir * speed + UP * _rise)
	for k in 2:
		var hip_local: Vector3 = (hips.affine_inverse() * (_rest[_feet[k].name + "UpperLeg"] as Transform3D)).origin
		var offset := pelvis * (hips.basis * hip_local)
		var joint := centre + offset
		var goal: Vector3 = goals[k].origin
		var flat := Vector2(goal.x - joint.x, goal.z - joint.z).length()
		# Нога в воздухе не тянет таз вниз: на бегу она догоняет корпус согнутой.
		var free := 0.0
		if not _feet[k].planted:
			free = 0.30 * run * smoothstep(0.0, 0.2, _feet[k].s) * (1.0 - smoothstep(0.7, 1.0, _feet[k].s))
		var allowed := free + goal.y + sqrt(maxf(reach * reach - flat * flat, 0.04)) - offset.y
		ceiling = _soft_min(ceiling, allowed, 0.012)
		if _feet[k].planted:
			firm = minf(firm, allowed)
			if moving:
				# Опора уходит из-под тела: таз начинает опускаться раньше, чем нога вытянется.
				for step: float in [0.034, 0.067, 0.1]:
					var t := minf(step, maxf(_duty - _feet[k].p, 0.0) / maxf(_rate, 0.05))
					var next: Vector3 = _ankle(_feet[k], inv, _stance_at(_feet[k].p + _rate * (t - 0.026))).origin - drift * t
					var away := Vector2(next.x - joint.x, next.z - joint.z).length()
					ahead = maxf(ahead, centre.y - (next.y + sqrt(maxf(reach * reach - away * away, 0.04)) - offset.y) - 0.45 * t)
		elif footing and _feet[k].goal != Vector3.INF and (_tread > 0.0 or _feet[k].goal.y < _feet[k].from.y - 0.02):
			# До ступени внизу нога достаёт только с опущенным тазом: он садится заранее, а не в момент касания.
			var t := (1.0 - _feet[k].p) / maxf(_rate, 0.05) if moving else (1.0 - _feet[k].s) * _feet[k].duration / maxf(1.0 - _feet[k].from_s, 0.05)
			var pos := _feet[k].pos
			var lift := _feet[k].lift
			_feet[k].pos = _feet[k].goal
			_feet[k].lift = 0.0
			var next: Vector3 = _ankle(_feet[k], inv, _stance_at(0.0)).origin - drift * t
			_feet[k].pos = pos
			_feet[k].lift = lift
			var away := Vector2(next.x - joint.x, next.z - joint.z).length()
			ahead = maxf(ahead, (centre.y - (next.y + sqrt(maxf(reach * reach - away * away, 0.04)) - offset.y) - 0.55 * t) * (1.0 if _tread > 0.0 else smoothstep(0.02, 0.10, _feet[k].from.y - _feet[k].goal.y)))
	var need := clampf(maxf(centre.y - ceiling, ahead), 0.0, 0.28 if on_steps() else 0.20) * (1.0 - sit)
	_drop = move_toward(_drop, need, dt * lerpf(0.7, 1.1, smoothstep(0.0, 0.3, absf(stairs)))) if need > _drop else lerpf(_drop, need, 1.0 - exp(-dt * 12.0))
	# Стопа на полу важнее плавности: промаха мимо опоры не бывает.
	_drop = maxf(_drop, clampf(centre.y - firm, 0.0, 0.28 if on_steps() else 0.20) * (1.0 - sit))
	centre.y -= _drop
	bob = Vector3(centre.x - hips.origin.x, centre.y - hips.origin.y + _sink, 0.0)

	if _bone.has("Root"):
		_put("Root", _rest["Root"].basis)
	_put("Hips", pelvis * hips.basis, centre)

	# Корпус: плечи идут навстречу тазу, взгляд чуть доворачивает грудь.
	var gaze := wrapf(look_yaw - yaw, -PI, PI)
	gaze *= 1.0 - smoothstep(deg_to_rad(95.0), deg_to_rad(145.0), absf(gaze))
	# Рука у подбородка: плечи поворачиваются вместе с головой, иначе кисть тянулась бы за ней сквозь грудь.
	var joined: float = float(stance.get("joined", 0.0)) * _act_weight
	var widest := deg_to_rad(lerpf(68.0, 52.0, joined))
	_head_yaw = lerpf(_head_yaw, clampf(gaze, -widest, widest), 1.0 - exp(-dt * 9.0))
	_head_pitch = lerpf(_head_pitch, clampf(look_pitch, deg_to_rad(-38), deg_to_rad(30)), 1.0 - exp(-dt * 9.0))
	var chest := Basis(UP, _twist * 0.22 + deg_to_rad(4.2) * lerpf(1.0, look.run_twist, run) * cos(wave) * weight * forward + _head_yaw * lerpf(0.22, 0.55, joined)) \
			* Basis(Vector3.BACK, -hip_roll * 0.45 + side_lean) \
			* Basis(Vector3.BACK, tilt.z) \
			* Basis(Vector3.RIGHT, lean + tilt.y + deg_to_rad(0.7) * breath * (0.5 + 0.5 * calm) - _head_pitch * 0.10 + 0.56 * rise + _seat_lean() * rested + _bow)
	for item: Array in [["Spine", 0.34], ["Chest", 0.70], ["UpperChest", 1.0]]:
		if _bone.has(item[0]):
			_put(item[0], pelvis.slerp(chest, item[1]) * _rest[item[0]].basis)
	var head := Basis(UP, _head_yaw + deg_to_rad(1.4) * calm * sin(_time * 0.41)) * Basis(Vector3.RIGHT, -_head_pitch + deg_to_rad(0.6) * calm * sin(_time * 0.67))
	if _bone.has("Neck"):
		_put("Neck", chest.slerp(head, 0.42) * _rest["Neck"].basis)
	head = head * Basis(UP, nod.x) * Basis(Vector3.RIGHT, -nod.y) * Basis(Vector3.BACK, nod.z)
	_put("Head", head * _rest["Head"].basis)
	_chest = chest

	for k in 2:
		_bend_knee(dt, _feet[k], goals[k].origin)
	_split_knees(dt, goals, pelvis, inv)
	for k in 2:
		_solve_leg(_feet[k], goals[k], pelvis, inv)
	_dress(dt)
	_plan_arms(dt, chest, stance)
	for k: int in [1, 0]:
		_solve_arm(dt, _arms[k], chest, wave, forward, fast, breath, calm)


func _advance_act(dt: float, speed: float) -> void:
	if act:
		act_time += dt
		var time: float = Acts.TIME.get(act, 1.0)
		if (time > 0.0 and act_time > time) or ((speed > 0.3 or (seat and seated > 0.0)) and not act in Acts.LIGHT and not (act == "look" and speed < 0.3)) or (speed > 0.3 and time == 0.0):
			act = ""
	if act and (act == _act_last or _act_weight < 0.02):
		_act_last = act
		_act_weight = move_toward(_act_weight, 1.0, dt / 0.32)
	else:
		_act_weight = move_toward(_act_weight, 0.0, dt / 0.30)


func _seat_lean() -> float:
	return -0.17 if seat.get("soft", false) else (0.09 if seat.has("keys") else 0.03)


## Чем заняты руки: жест важнее посадки, посадка важнее свободного маха.
func _plan_arms(dt: float, chest: Basis, stance: Dictionary) -> void:
	_tap = move_toward(_tap, 1.0 if typing and seated > 0.9 else 0.0, dt * 4.0)
	var eased := _act_weight * _act_weight * (3.0 - 2.0 * _act_weight)
	for k: int in [1, 0]:
		var arm := _arms[k]
		var name := "Left" if arm.side > 0.0 else "Right"
		var goal: Dictionary = stance.get(name.to_lower(), {})
		var ease := eased * float(goal.get("share", 1.0))
		var want := ease if goal else 0.0
		arm.clear = want
		if seat and seated > 0.0:
			var rest_goal := _seat_hand(arm.side, name, chest)
			var down := smoothstep(0.35, 0.95, seated)
			if goal:
				goal = _mix(rest_goal, goal, ease)
				want = maxf(down, ease)
			else:
				goal = rest_goal
				want = down
		elif crouched > 0.0:
			# На корточках ладони лежат у колен, на ходу руки свободны.
			var knees := _knee_hand(arm.side, name, chest)
			var down := smoothstep(0.30, 0.95, crouched) * (1.0 - smoothstep(0.05, 0.6, weight))
			if goal:
				goal = _mix(knees, goal, ease)
				want = maxf(down, ease)
			else:
				goal = knees
				want = down
		if goal:
			goal.raise = smoothstep(0.1, 0.8, ((goal.at as Vector3) - shoulder(arm.side)).dot(chest.y) / arm_length())
			arm.goal = goal
		arm.held = want


static func _mix(a: Dictionary, b: Dictionary, w: float) -> Dictionary:
	var out := {}
	for key: String in ["at", "pole", "tip", "palm"]:
		out[key] = (a[key] as Vector3).lerp(b[key], w)
	out.curl = lerpf(a.get("curl", 1.0), b.get("curl", 1.0), w)
	return out


## Сидя кисти лежат на бёдрах, за столом с клавиатурой — на ней.
func _seat_hand(side: float, name: String, chest: Basis) -> Dictionary:
	if seat.has("keys"):
		var keys: Vector3 = _world.affine_inverse() * (seat.keys as Vector3)
		var bob := 0.004 * _tap * sin(_time * 11.0 + side * 1.7)
		var drift := 0.012 * _tap * sin(_time * 1.9 + side)
		return {"at": keys + Vector3(side * 0.115 + drift, 0.055 + bob, -0.115), "pole": Vector3(side * 0.75, -0.8, -0.25), "tip": Vector3(-side * 0.16, -0.10, 1.0), "palm": Vector3(0, -1, 0.0), "curl": 0.75}
	var hip: Vector3 = _g[name + "UpperLeg"].origin
	var knee: Vector3 = _g[name + "LowerLeg"].origin
	var along := (knee - hip).normalized()
	var top := (UP - along * along.y).normalized()
	var apart := {"at": hip.lerp(knee, 0.50) + top * (thigh_top + 0.035) + Vector3(side * 0.012, 0, 0), "pole": chest * Vector3(side * 0.9, -0.5, -0.45),
		"tip": along + Vector3(-side * 0.30, -0.06, 0), "palm": -top, "curl": 0.55}
	var folded := _folded()
	if folded <= 0.0:
		return apart
	# Кисти вместе между бёдрами: левая снизу, правая накрывает её.
	var lap := (_origin("LeftUpperLeg") + _origin("RightUpperLeg")) * 0.5
	var over := 0.050 if side > 0.0 else 0.078
	var together := {"at": Vector3(lap.x, hip.y, hip.z) + along * _l1 * 0.46 * Vector3(0, 1, 1) + top * (thigh_top + over) + Vector3(side * 0.085, 0, 0), "pole": chest * Vector3(side * 0.95, -0.45, -0.35),
		"tip": Vector3(-side * 0.85, -0.10, 0.50), "palm": -top, "curl": 0.8}
	return _mix(apart, together, folded)


func _knee_hand(side: float, name: String, chest: Basis) -> Dictionary:
	var hip: Vector3 = _g[name + "UpperLeg"].origin
	var knee: Vector3 = _g[name + "LowerLeg"].origin
	var along := (knee - hip).normalized()
	var top := (UP - along * along.y).normalized()
	return {"at": hip.lerp(knee, 0.74) + top * (thigh_top * 0.9 + 0.035), "pole": chest * Vector3(side * 0.95, -0.45, -0.30),
		"tip": along + Vector3(-side * 0.35, -0.12, 0), "palm": -top, "curl": 0.7}


## Положение лодыжки с учётом переката через пятку и носок.
func _stance_at(p: float) -> float:
	var q := clampf(p / _duty, 0.0, 1.0)
	return (lerpf(_stance_pitch(q), _run_stance_pitch(q), run) + _stair_pitch(1.0 - smoothstep(0.0, 0.16, q))) * _roll


func _ankle(foot: Foot, inv: Transform3D, pitch := INF) -> Transform3D:
	if pitch == INF:
		pitch = foot.pitch
	var ankle: Vector3 = _rest[foot.name + "Foot"].origin
	var toe: Vector3 = _rest[foot.name + "Toes"].origin if _bone.has(foot.name + "Toes") else ankle + Vector3(0, 0.02 - ankle.y, 0.12)
	var under := Vector3(ankle.x, 0.0, ankle.z)
	var pivot := (toe - under) if pitch > 0.0 else Vector3(0, 0, -0.050)
	var roll := Basis(Vector3.RIGHT, pitch)
	var local := pivot + roll * (ankle - under - pivot) + Vector3(0, foot.lift, 0)
	if seat:
		# Сиденье жёсткое: бедро не опускается ниже него. Если голень короче, стопа висит.
		local.y = maxf(local.y, ankle.y + _hang() * smoothstep(0.45, 1.0, seated))
	var turn := Basis(UP, foot.yaw) * _flip
	return inv * Transform3D(turn * roll, foot.pos + turn * local)


## Линия ноги: бедро, направление и расстояние до лодыжки, куда смотрит колено и само колено.
func _leg_line(foot: Foot, goal: Transform3D, pelvis: Basis, inv: Transform3D) -> Dictionary:
	var hip := _origin(foot.name + "UpperLeg")
	var to := goal.origin - hip
	var n := to.normalized()
	var ahead := inv.basis * (Basis(UP, foot.yaw) * _flip) * Vector3(foot.side * 0.04, 0, 1)
	# В юбке колени в приседе держатся вместе.
	var apart := 0.22 if skirt == null or skirt.chains.is_empty() else -0.30
	var knee_dir := (pelvis * Vector3.BACK + ahead + Vector3(foot.side * apart * crouched, 0.3 * crouched, 0)).normalized()
	var out := (knee_dir - n * knee_dir.dot(n)).normalized().rotated(n, foot.splay)
	var dist := sqrt(_l1 * _l1 + _l2 * _l2 + 2.0 * _l1 * _l2 * cos(foot.flex))
	var along := (_l1 * _l1 + dist * dist - _l2 * _l2) / (2.0 * dist)
	var bent := sqrt(maxf(_l1 * _l1 - along * along, 0.0))
	return {"hip": hip, "n": n, "out": out, "bent": bent, "knee": hip + n * along + out * bent, "ankle": hip + n * dist}


## Сгиб колена. У опорной ноги он точный. В воздухе скорость сгиба меняется не быстрее KNEE_PUSH:
## при отрыве нога вытянута до предела, и без этого колено складывалось бы рывком за один кадр.
func _bend_knee(dt: float, foot: Foot, goal: Vector3) -> void:
	var to := goal - _origin(foot.name + "UpperLeg")
	var dist := clampf(to.length(), absf(_l1 - _l2) + 0.02, (_l1 + _l2) * 0.9995)
	if not foot.planted:
		# В воздухе нога подходит к пределу мягко.
		var full := _l1 + _l2
		var soft := full * 0.93
		if dist > soft:
			dist = lerpf(dist, soft + (full - soft) * (1.0 - exp(-(to.length() - soft) / (full - soft))), smoothstep(0.0, 0.22, foot.s) * (1.0 - smoothstep(0.78, 1.0, foot.s)))
	var want := acos(clampf((dist * dist - _l1 * _l1 - _l2 * _l2) / (2.0 * _l1 * _l2), -1.0, 1.0))
	var was := foot.flex
	if was < 0.0:
		foot.flex = want
		foot.flex_rate = 0.0
	elif foot.planted or not moving:
		foot.flex = want
		foot.flex_rate = (foot.flex - was) / dt
	else:
		var rate := (want - foot.flex_goal) / dt + (want - dt * foot.flex_rate - was) * 22.0
		foot.flex_rate += clampf(rate - foot.flex_rate, -KNEE_PUSH * dt, KNEE_PUSH * dt)
		# К касанию сгиб снова точный: стопа встаёт на своё место.
		foot.flex = lerpf(clampf(was + foot.flex_rate * dt, 0.03, 2.75), want, smoothstep(0.55, 0.92, foot.s))
	foot.flex_goal = want


## Ноги, идущие накрест, расходятся коленями. Колено поворачивается вокруг линии от бедра к лодыжке, стопа остаётся на месте.
func _split_knees(dt: float, goals: Array, pelvis: Basis, inv: Transform3D) -> void:
	if skirt == null:
		return
	var free := (1.0 - clampf(crouched, 0.0, 1.0)) * (1.0 - clampf(seated, 0.0, 1.0))
	var lines := [_leg_line(_feet[0], goals[0], pelvis, inv), _leg_line(_feet[1], goals[1], pelvis, inv)]
	for k in 2:
		var foot := _feet[k]
		var mine: Dictionary = lines[k]
		var other: Dictionary = lines[1 - k]
		var need := 0.0
		var way := Vector3.ZERO
		for u: float in KNEE_AT:
			# До единицы — бедро, дальше голень.
			var q: Vector3 = (mine.hip as Vector3).lerp(mine.knee, u) if u <= 1.0 else (mine.knee as Vector3).lerp(mine.ankle, u - 1.0)
			var own := Skirt._radius(skirt.thigh, u) if u < 1.0 else Skirt._radius(skirt.calf, u - 1.0)
			for part in 2:
				var a: Vector3 = other.hip if part == 0 else other.knee
				var b: Vector3 = other.knee if part == 0 else other.ankle
				var t := clampf((q - a).dot(b - a) / (b - a).length_squared(), 0.0, 1.0)
				if part == 0 and t < 0.4:
					continue
				var off := q - a.lerp(b, t)
				var lack := (own + Skirt._radius(skirt.thigh if part == 0 else skirt.calf, t)) * 0.9 + 0.008 - off.length()
				# Точка у середины бедра сдвигается вместе с коленом, но слабее.
				lack /= u if u < 1.0 else 2.0 - u
				if lack > need:
					need = lack
					way = off
		var goal := 0.0
		var most := KNEE_SPLIT if not foot.planted else KNEE_SPLIT * 0.35
		if need > 0.0 and float(mine.bent) > 0.02:
			var turn := (mine.n as Vector3).cross(mine.out)
			# Начав обходить с одной стороны, колено её не меняет, иначе оно перескакивало бы через ногу.
			var side := signf(foot.splay) if absf(foot.splay) > 0.04 else signf(way.dot(turn) + 0.02 * foot.side * turn.x)
			goal = clampf(foot.splay + side * need / float(mine.bent), -most, most)
		foot.splay = lerpf(foot.splay, goal * free, 1.0 - exp(-dt * (26.0 if need > 0.0 else 9.0)))


func _solve_leg(foot: Foot, goal: Transform3D, pelvis: Basis, inv: Transform3D) -> void:
	var up := foot.name + "UpperLeg"
	var low := foot.name + "LowerLeg"
	var end := foot.name + "Foot"
	var line := _leg_line(foot, goal, pelvis, inv)
	var hip: Vector3 = line.hip
	var knee: Vector3 = line.knee
	var ankle: Vector3 = line.ankle
	var hinge := (line.out as Vector3).cross(line.n)
	_aim(up, low, knee - hip, hinge, Vector3.RIGHT)
	_aim(low, end, ankle - knee, hinge, Vector3.RIGHT)
	_put(end, goal.basis * _rest[end].basis)
	var toes := foot.name + "Toes"
	if _bone.has(toes):
		# Пальцы лежат на полу, пока пятка поднимается, и распрямляются в переносе.
		var follow := 1.0 if foot.pitch < 0.0 else (0.0 if foot.planted else smoothstep(0.0, 0.35, foot.s) * 0.85)
		var turn := Basis(UP, foot.yaw) * _flip
		_put(toes, inv.basis * turn * Basis(Vector3.RIGHT, foot.pitch * follow) * _rest[toes].basis)


## Маятник с затуханием: возвращает новые угол и скорость.
static func _follow(value: float, speed: float, goal: float, dt: float, stiff: float, damp: float) -> Vector2:
	var steps := maxi(1, ceili(dt / 0.012))
	var h := dt / steps
	for k in steps:
		speed += ((goal - value) * stiff * stiff - speed * 2.0 * damp * stiff) * h
		value += speed * h
	return Vector2(value, speed)


func _solve_arm(dt: float, arm: Arm, chest: Basis, wave: float, forward: float, fast: float, breath: float, calm: float) -> void:
	var side := arm.side
	var name := "Left" if side > 0.0 else "Right"
	var up := name + "UpperArm"
	var low := name + "LowerArm"
	var hand := name + "Hand"
	var clav := name + "Shoulder"
	# Рука идёт вперёд вместе с противоположной ногой. Размах медленно меняется, левая и правая чуть разные: одинаковые махи выглядят механически.
	var vary := 1.0 + 0.13 * sin(_time * 0.83 + _seed + side) + 0.09 * sin(_time * 1.37 + _seed * 2.0 - side * 1.3) + 0.05 * side * cos(_seed)
	var beat := -side * cos(wave - 0.10)
	var gain := weight * minf(fast, 1.2) * lerpf(0.55, 1.0, clampf(forward, 0.0, 1.0)) * vary
	# Назад рука уходит дальше, чем вперёд.
	var stride := deg_to_rad(lerpf(look.walk_swing, look.run_swing, run)) * beat * lerpf(1.0, 0.6, crouched) - deg_to_rad(lerpf(look.walk_back, look.run_back, run))
	var rest_flex := deg_to_rad(1.5 + 1.2 * sin(_time * 0.55 + side * 1.4 + _seed))
	var flex := _follow(arm.flex, arm.flex_speed, stride * gain + (rest_flex + deg_to_rad(look.hand_ahead)) * calm + look.low_flex * crouched, dt, 24.0, 0.85)
	arm.flex = flex.x
	arm.flex_speed = flex.y
	# Локоть догоняет плечо и сгибается на махе вперёд, на махе назад рука почти распрямляется.
	var reach := 0.5 + 0.5 * -side * cos(wave - 0.45)
	var walk_bend: float = tuning.elbow * 0.72 + 19.0 * reach * reach * gain + 1.5 * calm * sin(_time * 0.47 + side * 2.0 + _seed)
	walk_bend += look.low_bend * crouched + minf(look.tuck * maxf(arm.wish - look.tuck_from, 0.0), look.tuck_most) * (1.0 - crouched) * (1.0 - _aslant) * lerpf(0.4, 1.0, weight)
	var run_bend: float = look.run_bend + 22.0 * reach
	var bend := _follow(arm.bend, arm.bend_speed, deg_to_rad(lerpf(walk_bend, run_bend, run)), dt, 15.0, 0.62)
	arm.bend = bend.x
	arm.bend_speed = bend.y
	var wrist := _follow(arm.wrist, arm.wrist_speed, clampf(-arm.flex_speed * 0.055 - arm.bend_speed * 0.02, -0.35, 0.35), dt, 12.0, 0.55)
	arm.wrist = wrist.x
	arm.wrist_speed = wrist.y
	# Впереди рука ближе к середине тела, сзади дальше. На бегу кисти выше одежды и разводить их незачем.
	var spread := deg_to_rad(_arm_limit() + 0.4 * breath * calm) - clampf(arm.flex, -0.3, 0.5) * 0.10 + arm.aside * _elbow_share()
	if _bone.has(clav):
		var raise: float = clampf(arm.goal.get("raise", 0.0), 0.0, 1.0) * arm.held
		var lift := Basis(Vector3.BACK, side * (deg_to_rad(0.5 * breath) + 0.42 * raise)) * Basis(UP, -side * 0.16 * arm.flex)
		_put(clav, chest * lift * _rest[clav].basis)
	var d := chest * Vector3(side * sin(spread), -cos(spread) * cos(arm.flex), cos(spread) * sin(arm.flex)).normalized()
	# Впереди предплечье идёт к середине тела, на отмахе смотрит прямо: иначе кисть заходит в поясницу.
	var ahead := smoothstep(-0.40, 0.30, arm.flex)
	var inward := deg_to_rad(lerpf(lerpf(4.0, 15.0, ahead), lerpf(-look.run_out, look.run_in, ahead), run) * (1.0 - crouched) + look.low_in * crouched) - arm.aside * _fore_share()
	var f := chest * Vector3(-side * sin(inward), 0, cos(inward))
	f = (f - d * d.dot(f)).normalized()
	var hinge := d.cross(f)
	var d2 := d * cos(arm.bend) + f * sin(arm.bend)
	# Расслабленная кисть немного свисает и отстаёт от предплечья.
	var hang := d2.lerp(-chest.y, 0.34 * (1.0 - run)).normalized()
	var d3 := (hang.rotated(hinge, arm.wrist * 0.8) + hinge * 0.04).normalized()
	var palm := hinge.rotated(d3, side * deg_to_rad(lerpf(-look.palm_back, 4.0, run)))
	_keep_aside(dt, arm, _origin(up), d, d2, d3, palm * side)
	var curl := lerpf(1.25, 2.3, run)
	if arm.held > 0.001 and arm.goal:
		var goal: Dictionary = arm.goal
		var from := _origin(up)
		var at: Vector3 = goal.at
		var joint := _bend_arm(from, at, goal.pole)
		var e := arm.held
		var aim := (joint[0] - from).normalized()
		var fore := (joint[1] - joint[0]).normalized()
		var fold := (fore - aim * aim.dot(fore))
		var turn := aim.cross(fold.normalized() if fold.length() > 0.05 else -(goal.pole as Vector3).normalized()).normalized()
		d = _sway(d, aim, e)
		d2 = _sway(d2, fore, e)
		hinge = _sway(hinge, turn, e)
		d3 = _sway(d3, (goal.tip as Vector3).normalized(), e)
		palm = _sway(palm, (goal.palm as Vector3).normalized() * side, e)
		curl = lerpf(curl, goal.get("curl", 1.0), e)
	if _torso and (arm.clear > 0.0 or arm.shifted):
		var free := _clear_body(dt, arm, _origin(up), d, d2, d3, palm * side)
		hinge = Quaternion(d, free[0]) * hinge
		palm = Quaternion(d3, free[2]) * palm
		d = free[0]
		d2 = free[1]
		d3 = free[2]
	arm.joint = _origin(up) + d * _a1
	_aim(up, low, d, hinge, Vector3.INF)
	# Предплечье проворачивается вслед за ладонью, иначе запястье перекручено.
	var roll := (palm - d2 * d2.dot(palm)).normalized()
	var level := (hinge - d2 * d2.dot(hinge)).normalized()
	_aim(low, hand, d2, _sway(level, roll, 0.45), Vector3.INF)
	var tip := name + "MiddleProximal"
	_aim(hand, tip if _bone.has(tip) else "", d3, palm, Vector3.INF)
	_curl(name, side, curl)


## Свободный отвод плеча, градусы. В покое рука висит, на ходу отводится сильнее: мах быстрее, чем одежда успевает её отодвинуть.
func _arm_limit() -> float:
	var wide := lerpf(tuning.arm_spread, minf(tuning.arm_spread, 13.0), run)
	return minf(wide, lerpf(lerpf(look.arm_rest, look.arm_walk, weight), wide, _aslant))


## Место для одежды на ходу даёт прежде всего предплечье: оно поворачивается наружу, а локоть остаётся у тела. Стоя согнутого локтя нет, и рука отводится от плеча.
func _elbow_share() -> float:
	return lerpf(1.0, lerpf(look.walk_elbow, look.run_elbow, run), weight * (1.0 - _aslant) * (1.0 - crouched))


func _fore_share() -> float:
	return look.fore * weight * (1.0 - _aslant) * (1.0 - crouched)


## Кисть и предплечье не заходят в корпус и в юбку. Форма юбки берётся из её текущего положения, поэтому отвод свой у каждой одежды.
func _keep_aside(dt: float, arm: Arm, from: Vector3, d: Vector3, d2: Vector3, d3: Vector3, inward: Vector3) -> void:
	var need := 0.0
	if arm.held < 0.8:
		var joint := from + d * _a1
		var wrist := joint + d2 * _a2
		# Пальцы согнуты к бедру, поэтому кончики ближе к одежде, чем ладонь. Большой палец впереди, мизинец сзади.
		var ahead := d3.cross(inward).normalized()
		ahead *= signf(ahead.z)
		# На бегу кисть собрана в кулак.
		var fist := 1.0 - 0.45 * run
		var tips := wrist + d3 * 0.155 * fist + inward * 0.066 * fist
		var way := _world.basis * (_chest.x * arm.side)
		for q: Vector3 in [joint.lerp(wrist, 0.6), wrist, wrist + d3 * 0.075 + inward * 0.036 + ahead * 0.045, wrist + d3 * 0.085 + inward * 0.018 - ahead * 0.035, tips + ahead * 0.030, tips - ahead * 0.035]:
			var local := on_hips_inverse(q)
			if local.y > _hip_height - 0.10 and local.y < waist.y + 0.12 and absf(local.z - waist.z) < 0.13:
				var wide := lerpf(_hip_half + thigh_top, waist.x, smoothstep(_hip_height, waist.y, local.y))
				wide *= lerpf(1.0, sqrt(1.0 - pow((local.z - waist.z) / 0.13, 2.0)), 1.0 - _wary)
				need = maxf(need, wide + lerpf(look.hand_gap, 0.035, _wary) - local.x * arm.side)
			need = maxf(need, skirt.lack(_world * q, way, lerpf(lerpf(look.cloth_gap, look.gap_walk, weight), 0.038, _wary)))
	# Опускаясь с колена или из жеста, рука отводится постепенно, а не в тот кадр, когда стала свободной.
	var most: float = (0.42 + deg_to_rad(lerpf(tuning.arm_spread, minf(tuning.arm_spread, 13.0), run) - _arm_limit())) * (1.0 - smoothstep(0.25, 0.8, arm.held))
	# Насколько кисть уходит от тела на единицу отвода: плечом и поворотом предплечья вместе.
	var lever := (_a1 + _a2) * _elbow_share() + (_a2 + 0.10) * sin(clampf(arm.bend, 0.0, PI * 0.5)) * _fore_share()
	most = minf(most * (_a1 + _a2) / lever, 0.75)
	var goal := clampf(arm.aside + need / lever, 0.0, most) if need > 0.0 else 0.0
	arm.wish = goal if goal > arm.wish else lerpf(arm.wish, goal, 1.0 - exp(-dt * lerpf(look.relax, 0.35, _wary)))
	# Отвод разгоняется и тормозит плавно: иначе кисть дёргалась бы, когда юбка подходит к ней рывком.
	var moved := _follow(arm.aside, arm.aside_speed, arm.wish, dt, ASIDE, 0.95)
	arm.aside = moved.x
	arm.aside_speed = moved.y


static func _sway(a: Vector3, b: Vector3, w: float) -> Vector3:
	if w <= 0.0:
		return a
	if a.dot(b) < -0.98:
		b = (b + a.cross(UP) * 0.3).normalized()
	return a.slerp(b, w).normalized() if a.is_normalized() and b.is_normalized() else a.lerp(b, w).normalized()


## Насколько точка с запасом gap зашла в корпус и куда её вывести. Ниже талии корпус идёт за тазом, выше — за грудью.
func _body_lack(p: Vector3, gap: float) -> Vector3:
	var top := "UpperChest" if _bone.has("UpperChest") else "Chest"
	var hips := (_g["Hips"] as Transform3D) * (_rest["Hips"] as Transform3D).affine_inverse()
	var ribs := (_g[top] as Transform3D) * (_rest[top] as Transform3D).affine_inverse()
	var low := hips.affine_inverse() * p
	var share := smoothstep(waist.y - 0.02, waist.y + 0.10, low.y)
	var q := low.lerp(ribs.affine_inverse() * p, share)
	var row := (q.y - _torso_from) / _torso_step
	if row < 0.0 or row > _torso.size():
		return Vector3.ZERO
	var off := Vector3(q.x, 0.0, q.z - _torso_z)
	var far := off.length()
	var out := off / far if far > 0.01 else Vector3.BACK
	var form := _torso if q.x >= 0.0 else _torso_right
	var sides := form[0].size() - 1
	var turn := absf(atan2(out.x, out.z)) / PI * sides
	var s := mini(int(turn), sides - 1)
	var r := int(row)
	var a := lerpf(form[r][s], form[r][s + 1], turn - s) if r < form.size() else 0.0
	var b := lerpf(form[r + 1][s], form[r + 1][s + 1], turn - s) if r + 1 < form.size() else 0.0
	var lack := lerpf(a, b, row - r) + gap - far
	if lack <= 0.0:
		return Vector3.ZERO
	# Выход по нормали к поверхности: спереди корпус плоский, и от оси руку сносило бы вбок.
	var wide := form[mini(r, form.size() - 1)]
	var slope := (wide[s + 1] - wide[s]) * sides / PI / maxf(lerpf(wide[s], wide[s + 1], turn - s), 0.05)
	var along := Vector3(out.z, 0.0, -out.x) * (1.0 if out.x >= 0.0 else -1.0)
	var normal := (out - along * clampf(slope, -1.0, 1.0)).normalized()
	return (hips.basis * normal).lerp(ribs.basis * normal, share) * (lack * normal.dot(out))


## Стоит ли персонаж спокойно: 1 — стоит, 0 — идёт, сидит или на корточках.
func at_ease() -> float:
	return (1.0 - smoothstep(0.05, 0.6, weight)) * (1.0 - smoothstep(0.05, 0.6, seated)) * (1.0 - smoothstep(0.05, 0.6, crouched))


## Ладонь на боку у пояса: turn — направление от «вперёд», dip — наклон пальцев вниз. Кисть ложится вдоль поверхности, пальцы вперёд.
func palm_on_body(side: float, turn: float, dip: float) -> Dictionary:
	var height := _belt()
	var spot := func(y: float, t: float) -> Vector3:
		var far := _girth(side, y, t)
		return Vector3(sin(t) * far * side, y, cos(t) * far + _torso_z)
	var here: Vector3 = spot.call(height, turn)
	var ahead := ((spot.call(height, turn - 0.35) as Vector3) - (spot.call(height, turn + 0.35) as Vector3)).normalized()
	var above := ((spot.call(height + 0.035, turn) as Vector3) - (spot.call(height - 0.035, turn) as Vector3)).normalized()
	var normal := above.cross(ahead).normalized() * side
	var tip := (ahead * cos(dip) - above * sin(dip)).normalized()
	var hips := (_g["Hips"] as Transform3D) * (_rest["Hips"] as Transform3D).affine_inverse()
	return {"at": hips * (here + normal * 0.031 - tip * _palm * 0.75), "tip": hips.basis * tip, "palm": -(hips.basis * normal)}


## Высота ладоней на боках. Над раструбом юбки или бантом они поднимаются к талии, обе одинаково.
func _belt() -> float:
	var height := waist.y - 0.030
	var wide := func(y: float) -> float: return maxf(_girth(1.0, y, 1.47), _girth(-1.0, y, 1.47))
	var enough := maxf(0.13, (wide.call(height + 0.100) as float) + 0.01)
	for turn in 5:
		if (wide.call(height) as float) < enough:
			break
		height += 0.020
	return height


## Радиус корпуса на высоте y в направлении turn от «вперёд», side — левая сторона или правая.
func _girth(side: float, y: float, turn: float) -> float:
	if _torso.is_empty():
		return waist.x
	var row := clampf((y - _torso_from) / _torso_step, 0.0, _torso.size() - 1.001)
	var at := clampf(absf(turn) / PI, 0.0, 0.9999) * (_torso[0].size() - 1)
	var r := int(row)
	var k := int(at)
	var form := _torso if side > 0.0 else _torso_right
	return lerpf(lerpf(form[r][k], form[r][k + 1], at - k), lerpf(form[r + 1][k], form[r + 1][k + 1], at - k), row - r)


## Рука в жесте лежит на теле, а не проходит сквозь него: запястье и локоть отходят на поверхность, длины костей сохраняются.
func _clear_body(dt: float, arm: Arm, from: Vector3, d: Vector3, d2: Vector3, d3: Vector3, inward: Vector3) -> Array[Vector3]:
	var share := smoothstep(0.0, 1.0, arm.clear)
	var joint := from + d * _a1
	var wrist := joint + d2 * _a2
	var joint_was := joint
	var wrist_was := wrist
	for turn in 4 if share > 0.0 else 0:
		var push := _body_lack(wrist, 0.024)
		# Ладонь, согнутые пальцы, край у мизинца и большой палец.
		var across := d3.cross(inward).normalized()
		for spot: Vector3 in [Vector3(0.065, 0.0, 0.0), Vector3(0.100, 0.006, 0.0), Vector3(0.060, 0.0, 0.030), Vector3(0.060, 0.0, -0.030)]:
			var here := _body_lack(wrist + d3 * spot.x + inward * spot.y + across * spot.z, 0.016)
			if here.length() > push.length():
				push = here
		var shove := _body_lack(joint, 0.035)
		for u: float in [0.25, 0.5, 0.75]:
			var here := _body_lack(joint.lerp(wrist, u), _sleeve)
			if here.length() > shove.length() * (1.0 - u):
				shove = here / maxf(1.0 - u, 0.5)
			if u > 0.4 and here.length() * u > push.length():
				push = here * u
		if push == Vector3.ZERO and shove == Vector3.ZERO:
			break
		var bent := _bend_arm(from, wrist + push, joint + shove - from)
		joint = bent[0]
		wrist = bent[1]
	# Кончики пальцев уходят с поверхности поворотом кисти.
	var tip := _body_lack(wrist + d3 * 0.13 + inward * 0.01, 0.010)
	var goal := [(joint - joint_was) * share, (wrist - wrist_was) * share, tip * share]
	var steps := maxi(1, ceili(dt / 0.012))
	var h := dt / steps
	var rest := 0.0
	for k in 3:
		for turn in steps:
			arm.off_speed[k] += (((goal[k] as Vector3) - arm.off[k]) * CLEAR * CLEAR - arm.off_speed[k] * 2.0 * CLEAR) * h
			arm.off[k] += arm.off_speed[k] * h
		rest = maxf(rest, arm.off[k].length() + arm.off_speed[k].length() * 0.1)
	arm.shifted = rest > 0.0005
	if not arm.shifted:
		arm.off.fill(Vector3.ZERO)
		arm.off_speed.fill(Vector3.ZERO)
		return [d, d2, d3]
	var moved := _bend_arm(from, wrist_was + arm.off[1], joint_was + arm.off[0] - from)
	return [(moved[0] - from).normalized(), (moved[1] - moved[0]).normalized(), (d3 * 0.13 + arm.off[2]).normalized()]


## Локоть и достижимое запястье: длины плеча и предплечья сохраняются.
func _bend_arm(from: Vector3, to: Vector3, pole: Vector3) -> Array[Vector3]:
	var way := to - from
	var dist := clampf(way.length(), absf(_a1 - _a2) + 0.03, (_a1 + _a2) * 0.995)
	var n := way.normalized()
	var side := (pole - n * n.dot(pole)).normalized()
	var along := (_a1 * _a1 + dist * dist - _a2 * _a2) / (2.0 * dist)
	return [from + n * along + side * sqrt(maxf(_a1 * _a1 - along * along, 0.0)), from + n * dist]


func _curl(name: String, side: float, amount: float) -> void:
	var hand := name + "Hand"
	var delta: Basis = _g[hand].basis * _rest[hand].basis.inverse()
	var d0 := _rest_dir(hand, name + "MiddleProximal" if _bone.has(name + "MiddleProximal") else "")
	# У правой руки кость смотрит в другую сторону, поэтому и ось сгиба обратная.
	var axis := d0.cross(_rest_hinge(d0)).normalized() * side
	var amounts := {"Index": [13.0, 20.0, 12.0], "Middle": [18.0, 24.0, 14.0], "Ring": [22.0, 27.0, 16.0], "Little": [24.0, 28.0, 16.0]}
	for finger: String in amounts:
		var total := 0.0
		var segments := ["Proximal", "Intermediate", "Distal"]
		for k in 3:
			var key: String = name + finger + segments[k]
			if not _bone.has(key):
				continue
			var key_press := maxf(0.0, sin(_time * 17.0 + amounts[finger][0] * 1.9 + side)) * 9.0 * _tap
			total += deg_to_rad(amounts[finger][k] * tuning.curl * amount + 1.5 * sin(_time * 0.7 + k + amounts[finger][0]) + (key_press if k == 0 else 0.0))
			_put(key, delta * Basis(axis, total) * _rest[key].basis)
	# Большой палец прижимается к ладони, в покое он отставлен.
	var thumb := name + "ThumbMetacarpal"
	var close := Basis.IDENTITY
	if _bone.has(thumb) and _bone.has(name + "ThumbProximal"):
		var out := _rest_dir(thumb, name + "ThumbProximal")
		var turn := out.cross(d0)
		if turn.length() > 0.05:
			close = Basis(turn.normalized(), minf(out.angle_to(d0) * 0.55, 0.45))
	var bend := 0.0
	for segment: String in ["Metacarpal", "Proximal", "Distal"]:
		var key: String = name + "Thumb" + segment
		if _bone.has(key):
			bend += deg_to_rad(9.0 * tuning.curl * minf(amount, 1.6))
			_put(key, delta * Basis(axis, bend) * close * _rest[key].basis)


# --- Кости ------------------------------------------------------------------

func _rest_dir(bone: String, child: String) -> Vector3:
	if child.is_empty():
		var parent: String = _parent[bone]
		return (_rest[bone].origin - _rest[parent].origin).normalized()
	return (_rest[child].origin - _rest[bone].origin).normalized()


## Для рук ось сгиба восстанавливается из позы покоя: локоть сгибается вперёд, к +Z.
static func _rest_hinge(d0: Vector3) -> Vector3:
	return d0.cross(Vector3.BACK).normalized()


## Поворачивает кость так, чтобы она смотрела вдоль dir, а ось сгиба совпала с hinge.
func _aim(bone: String, child: String, dir: Vector3, hinge: Vector3, rest_hinge: Vector3) -> void:
	var d0 := _rest_dir(bone, child)
	var h0 := rest_hinge if rest_hinge.is_finite() else _rest_hinge(d0)
	_put(bone, _frame(dir, hinge) * _frame(d0, h0).transposed() * _rest[bone].basis)


static func _frame(dir: Vector3, hinge: Vector3) -> Basis:
	var x := dir.normalized()
	var y := (hinge - x * x.dot(hinge)).normalized()
	return Basis(x, y, x.cross(y))


func _parent_frame(bone: String) -> Transform3D:
	var parent: String = _parent[bone]
	return (_g[parent] * _bridge[bone]) if parent else _bridge[bone]


func _origin(bone: String) -> Vector3:
	return _parent_frame(bone) * (_local[bone] as Vector3)


func _put(bone: String, basis: Basis, origin := Vector3.INF) -> void:
	var frame := _parent_frame(bone)
	var place := origin if origin.is_finite() else frame * (_local[bone] as Vector3)
	_g[bone] = Transform3D(basis, place)
	_sk.set_bone_pose_rotation(_bone[bone], (frame.basis.inverse() * basis).get_rotation_quaternion())
	if origin.is_finite():
		_sk.set_bone_pose_position(_bone[bone], frame.affine_inverse() * place)


static func _soft_min(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, h) - k * h * (1.0 - h)


# --- Измерения для проверок ---------------------------------------------------

## Стопы стоят не на высоте персонажа: под ним лестница или помост.
func on_steps() -> bool:
	return footing != null and (absf(_feet[0].pos.y - _world.origin.y) > 0.03 or absf(_feet[1].pos.y - _world.origin.y) > 0.03)


## Середины стоп в пространстве модели: x и z на полу, третье число — высота подъёма.
func footprints() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for foot in _feet:
		var ankle: Vector3 = _g[foot.name + "Foot"].origin
		var toe: Vector3 = _g[foot.name + "Toes"].origin if _bone.has(foot.name + "Toes") else ankle
		var middle := (ankle + toe) * 0.5
		out.append(Vector3(middle.x, middle.z, maxf(ankle.y - (_rest[foot.name + "Foot"] as Transform3D).origin.y, 0.0)))
	return out


func measure() -> Array:
	var out := []
	for foot in _feet:
		var ankle: Transform3D = _world * _g[foot.name + "Foot"]
		var toes: String = foot.name + "Toes"
		var goal := _world * _ankle(foot, _world.affine_inverse())
		var hip: Vector3 = _g[foot.name + "UpperLeg"].origin
		var knee: Vector3 = _g[foot.name + "LowerLeg"].origin
		var end: Vector3 = _g[foot.name + "Foot"].origin
		out.append({
			"name": foot.name,
			"planted": foot.planted and foot.air <= 0.0,
			"pitch": foot.pitch,
			"ankle": ankle.origin,
			"toe": (_world * (_g[toes] as Transform3D)).origin if _bone.has(toes) else ankle.origin,
			"miss": ankle.origin.distance_to(goal.origin),
			"knee": rad_to_deg(PI - (hip - knee).angle_to(end - knee)),
		})
	return out
