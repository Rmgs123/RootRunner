extends CharacterBody3D
## Ввод, перемещение и взгляд. Тело и камера только читают результат.

const Avatar := preload("res://scripts/avatar/avatar.gd")
const CameraRig := preload("res://scripts/player/camera_rig.gd")
const Sitting := preload("res://scripts/player/sitting.gd")
const Roster := preload("res://scripts/avatar/roster.gd")
const People := preload("res://scripts/people.gd")
const Footing := preload("res://scripts/world/footing.gd")

signal control_changed(active: bool)
signal view_changed(third: bool)

const WALK := 1.6
const RUN := 3.6
## От первого лица назад и вбок бегом не ходят: там Shift даёт быстрый шаг.
const BRISK := 2.3
const CREEP := 1.05
## Самая большая скорость на лестнице. Быстрее ноги не успевали бы на каждую ступень.
const STAIRS := {"walk": 0.95, "up": 2.1, "down": 1.5, "low": 0.70}
const ACCELERATION := 8.0
const BRAKING := 12.0
const MOUSE := 0.0021
const KEY_LOOK := 1.8
const PITCH_LIMIT := 1.45
const RADIUS := 0.27
const HEIGHT := 1.70
const LOW_HEIGHT := 1.15
## Радиус и высота щупа для пути к сиденью.
const SLIM := Vector2(0.16, 1.5)
## Короткое нажатие оставляет в приседе, долгое держит присед до отпускания.
const TAP := 0.28

var yaw := 0.0
var pitch := 0.0
var body_yaw := 0.0
## Пока управление не захвачено, персонаж стоит, а курсор свободен.
var active := false
## Переход между мирами: взгляд свободен, шаги не принимаются.
var hold := false

var avatar := Avatar.new()
## Для позы в общем мире. Папку гардероба сверяем при выборе модели, а не на каждой отправке.
var model_name := ""
var camera := CameraRig.new()
## Ступени нынешней комнаты, пусто — пол везде ровный.
var footing: Footing
## Сколько персонаж уже не касается пола, секунды.
var _aloft := 0.0

var _previous := Vector3.ZERO
var _current := Vector3.ZERO
var _smooth_velocity := Vector3.ZERO
var _skip_motion := false
var _capsule := CapsuleShape3D.new()
var _collision := CollisionShape3D.new()
var _low_held := 0.0
var _turning := false
## Скорость поворота корпуса: он разгоняется и тормозит, а не трогается рывком.
var _spin := 0.0
## Сидение: подход, посадка и выход.
var sitting := Sitting.new()
## Пользователь сам повёл взгляд, камера больше не доворачивает к сиденью.
var _looked := false
var _idle := 0.0
var _probe := PhysicsShapeQueryParameters3D.new()
var _slim := PhysicsShapeQueryParameters3D.new()


func _ready() -> void:
	_capsule.radius = RADIUS
	_collision.shape = _capsule
	_fit(HEIGHT)
	add_child(_collision)
	# Проверка места всегда в полный рост: от неё зависит, можно ли здесь встать.
	var tall := CapsuleShape3D.new()
	tall.radius = RADIUS
	tall.height = HEIGHT
	_probe.shape = tall
	_probe.exclude = [get_rid()]
	_probe.margin = 0.0
	_probe.collision_mask = 1
	var thin := CapsuleShape3D.new()
	thin.radius = SLIM.x
	thin.height = SLIM.y
	_slim.shape = thin
	_slim.exclude = [get_rid()]
	_slim.margin = 0.0
	_slim.collision_mask = 1
	floor_snap_length = 0.15
	add_child(avatar)
	avatar.name = "Avatar"
	avatar.jacket = People.colour(People.saved().tint)
	avatar.setup(Roster.first())
	model_name = Roster.word(avatar.source)
	add_child(camera)
	camera.name = "Camera"
	camera.current = true
	place(global_position, rotation.y)
	rotation = Vector3.ZERO


## Перенос без следов прежней позы: вход в комнату и портал.
func place(point: Vector3, new_yaw: float) -> void:
	sitting.drop()
	avatar.motion.seat = {}
	avatar.motion.seated = 0.0
	avatar.motion.act = ""
	_fit(HEIGHT)
	global_position = point
	velocity = Vector3.ZERO
	yaw = new_yaw
	body_yaw = new_yaw
	_previous = point
	_current = point
	_smooth_velocity = Vector3.ZERO
	_spin = 0.0
	_aloft = 0.0
	avatar.motion.footing = footing
	avatar.reset(point, new_yaw)


## Смена персонажа на ходу: место, взгляд и вид камеры остаются.
func wear(next: Avatar) -> void:
	sitting.drop()
	var old := avatar
	remove_child(old)
	old.queue_free()
	if next.get_parent():
		next.get_parent().remove_child(next)
	avatar = next
	model_name = Roster.word(avatar.source)
	add_child(next)
	next.name = "Avatar"
	next.express(old.mood)
	_fit(HEIGHT)
	next.motion.footing = footing
	next.reset(global_position, body_yaw)
	_idle = 0.0


## Сесть на место, которое описала комната.
func sit(seat: Dictionary) -> void:
	if sitting.busy() or hold or seat.is_empty():
		return
	velocity = Vector3.ZERO
	_looked = false
	avatar.motion.act = ""
	avatar.motion.low = false
	_fit(HEIGHT)
	sitting.start(seat, global_position, avatar.motion.sit_reach(), avatar.motion.sit_calf(), _clear)


func stand() -> void:
	sitting.leave()


## Жест. На ходу и сидя доступны только жесты руками и головой.
func gesture(name: String) -> bool:
	if (sitting.busy() or low() or _smooth_velocity.length() > 0.3) and not name in avatar.motion.Acts.LIGHT:
		return false
	_idle = 0.0
	avatar.motion.play(name)
	return true


func low() -> bool:
	return avatar.motion.low


func _fit(height: float) -> void:
	_capsule.height = height
	_collision.position.y = height * 0.5


## Присесть или встать. Встать под низким потолком нельзя: персонаж остаётся в приседе, пока не выйдет.
func crouch(value: bool) -> bool:
	if value == low() or sitting.busy() or (value and hold):
		return false
	if not value and not _free(global_position):
		return false
	avatar.motion.low = value
	if value and not avatar.motion.act in avatar.motion.Acts.LIGHT:
		avatar.motion.act = ""
	_fit(LOW_HEIGHT if value else HEIGHT)
	_idle = 0.0
	return true


## Ctrl: коротко — присесть или встать, удерживая — сидеть, пока держится. Бег без Ctrl поднимает сам.
func _read_crouch(dt: float, moving: bool) -> void:
	var held := active and not hold and Input.is_action_pressed("crouch")
	if active and not hold and Input.is_action_just_pressed("crouch"):
		if low():
			crouch(false)
			_low_held = -INF
		else:
			crouch(true)
			_low_held = 0.0
	elif held:
		_low_held += dt
	elif low() and (_low_held > TAP or (moving and active and Input.is_action_pressed("move_fast"))):
		crouch(false)


func _free(point: Vector3) -> bool:
	_probe.transform = Transform3D(Basis.IDENTITY, point + Vector3(0, HEIGHT * 0.5 + 0.03, 0))
	return get_world_3d().direct_space_state.intersect_shape(_probe, 1).is_empty()


## Можно ли пройти от точки к точке по прямой. Щуп тоньше тела: в проход между креслом и столиком персонаж проходит боком.
func _clear(from: Vector3, to: Vector3) -> bool:
	_slim.transform = Transform3D(Basis.IDENTITY, from + Vector3(0, SLIM.y * 0.5 + 0.06, 0))
	_slim.motion = to - from
	var space := get_world_3d().direct_space_state
	return space.cast_motion(_slim)[0] >= 1.0 and space.intersect_shape(_slim, 1).is_empty()


func set_active(value: bool) -> void:
	if value == active:
		return
	active = value
	_skip_motion = value
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if value else Input.MOUSE_MODE_VISIBLE
	control_changed.emit(value)


func toggle_view() -> void:
	camera.third = not camera.third
	view_changed.emit(camera.third)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		set_active(false)


func _unhandled_input(event: InputEvent) -> void:
	if not active:
		var click: bool = event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT
		if click or event.is_action_pressed("ui_accept"):
			set_active(true)
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion:
		# Первое событие после захвата содержит скачок курсора в центр окна.
		if _skip_motion:
			_skip_motion = false
			return
		_looked = _looked or event.screen_relative.length() > 3.0
		look(event.screen_relative * MOUSE)
	elif event.is_action_pressed("ui_cancel"):
		set_active(false)
	elif event.is_action_pressed("toggle_view"):
		toggle_view()
	elif event is InputEventMouseButton and event.pressed and camera.third:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			camera.zoom(-1.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			camera.zoom(1.0)


func look(delta: Vector2) -> void:
	yaw = wrapf(yaw - delta.x, -PI, PI)
	pitch = clampf(pitch - delta.y, -PITCH_LIMIT, PITCH_LIMIT)
	_idle = 0.0


func _physics_process(dt: float) -> void:
	var stick := Vector2.ZERO
	if active and not hold:
		stick = Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	if sitting.busy():
		var press := active and not hold and (Input.is_action_just_pressed("move_left") or Input.is_action_just_pressed("move_right")
				or Input.is_action_just_pressed("move_forward") or Input.is_action_just_pressed("move_back"))
		if press and sitting.stage == Sitting.GO:
			sitting.leave()
		_previous = global_position
		global_position = sitting.tick(dt, global_position, body_yaw, press, _free)
		_current = global_position
		velocity = Vector3.ZERO
		return
	sitting.rest(dt)
	_read_crouch(dt, stick != Vector2.ZERO)
	var pace := WALK
	if low():
		pace = CREEP
	elif active and Input.is_action_pressed("move_fast"):
		pace = RUN if camera.third or stick.y < -0.1 else BRISK
	if footing and stick != Vector2.ZERO:
		var flight := footing.climb(global_position, (Basis(Vector3.UP, yaw) * Vector3(stick.x, 0, stick.y)).normalized())
		if flight:
			pace = minf(pace, STAIRS.low if low() else (STAIRS.walk if pace <= WALK else (STAIRS.up if flight.up > 0.0 else STAIRS.down)))
	var wish := Basis(Vector3.UP, yaw) * Vector3(stick.x, 0, stick.y) * pace
	var flat := Vector3(velocity.x, 0, velocity.z)
	flat = flat.move_toward(wish, (ACCELERATION if wish.length() > flat.length() - 0.01 else BRAKING) * dt)
	velocity.x = flat.x
	velocity.z = flat.z
	velocity.y = 0.0 if is_on_floor() else velocity.y - 9.8 * dt
	_previous = global_position
	move_and_slide()
	_current = global_position
	_aloft = 0.0 if is_on_floor() else _aloft + dt
	# У стены походка следует за фактическим сдвигом, а не за нажатой клавишей.
	# На наклоне сдвиг по горизонтали короче и без преграды: если брать его за скорость, подъём сам себя тормозит.
	if get_floor_normal().y < 0.999 and is_on_floor() and not is_on_wall():
		return
	var real := (_current - _previous) / dt
	real.y = 0.0
	velocity.x = real.x if absf(real.x) < absf(velocity.x) else velocity.x
	velocity.z = real.z if absf(real.z) < absf(velocity.z) else velocity.z


func _process(dt: float) -> void:
	if active:
		var keys := Input.get_vector("look_left", "look_right", "look_up", "look_down")
		if keys != Vector2.ZERO:
			look(keys * KEY_LOOK * dt)
	var root := _previous.lerp(_current, Engine.get_physics_interpolation_fraction())
	var real := (_current - _previous) * Engine.physics_ticks_per_second
	real.y = 0.0
	_smooth_velocity = _smooth_velocity.lerp(real, 1.0 - exp(-dt * 22.0))
	_turn_body(dt)
	_seat_pose(dt)
	_pass_time(dt)
	var still := sitting.busy() and not sitting.walking()
	# Мелкий отрыв на стыке пола — ещё не падение.
	avatar.motion.aloft = _aloft > 0.07 and not sitting.busy()
	avatar.tick(dt, root, body_yaw, Vector3.ZERO if still else _smooth_velocity, yaw, pitch)
	var sway := avatar.motion.bob
	var sunk := avatar.motion.eye_shift
	var head := root + Vector3(0, avatar.eye.y + sway.y * 0.45 - sunk.x, 0) - Basis(Vector3.UP, body_yaw).x * sway.x * 0.35 - Basis(Vector3.UP, body_yaw).z * sunk.y
	if sitting.down > 0.0:
		var eye := avatar.motion.eye_at(avatar.eye)
		head = head.lerp(eye + Basis(Vector3.UP, yaw).z * (avatar.eye.z + 0.02), Sitting.ease_in_out(sitting.down))
	camera.follow(dt, head, avatar.eye.z + 0.02, yaw, pitch, get_rid())
	var gap := camera.global_position.distance_to(head)
	# Камера, прижатая стеной к голове, видела бы фигуру изнутри.
	avatar.set_shown(gap > 0.42, camera.blend < 0.5 or gap > 0.62)


## Сидя без движения мыши взгляд сам доворачивает к месту.
func _seat_pose(dt: float) -> void:
	sitting.pose(avatar.motion, global_position.y)
	if not sitting.busy() or sitting.walking():
		return
	if not _looked and not camera.third:
		yaw = lerp_angle(yaw, sitting.yaw(), 1.0 - exp(-dt * 4.0))
	if sitting.down > 0.5 and not camera.third:
		yaw = sitting.yaw() + clampf(wrapf(yaw - sitting.yaw(), -PI, PI), -1.75, 1.75)


## Со стороны видно, что персонаж живой: постояв, он осматривается, потягивается или задумывается.
func _pass_time(dt: float) -> void:
	if not camera.third or (sitting.busy() and not sitting.seated()) or low() or _smooth_velocity.length() > 0.1 or hold:
		_idle = 0.0
		return
	_idle += dt
	if _idle > 14.0:
		_idle = -randf_range(6.0, 12.0)
		avatar.motion.play((["look", "look", "think"] if sitting.seated() else ["look", "look", "stretch", "hips", "think"]).pick_random())
	elif _idle > -3.0 and _idle < 0.0 and avatar.motion.act in ["hips", "think"]:
		avatar.motion.play(avatar.motion.act)


## Куда повёрнут корпус на ходу. Дальше таз доворачивает сам, см. motion.gd.
static func body_goal(look_yaw: float, motion: Vector3, third: bool) -> float:
	var heading := atan2(-motion.x, -motion.z)
	if third:
		return heading
	var relative := wrapf(heading - look_yaw, -PI, PI)
	if absf(relative) > deg_to_rad(100.0):
		return look_yaw + clampf(wrapf(relative - PI, -PI, PI), deg_to_rad(-40), deg_to_rad(40))
	return look_yaw + clampf(relative, deg_to_rad(-52), deg_to_rad(52))


## Первое лицо: ноги доворачивают к направлению шага, корпус держится взгляда.
## Третье лицо: тело поворачивается туда, куда идёт.
func _turn_body(dt: float) -> void:
	var speed := _smooth_velocity.length()
	var goal := body_yaw
	if sitting.busy() and not sitting.walking():
		goal = sitting.yaw()
	elif sitting.walking() and speed > 0.25:
		goal = body_goal(yaw, _smooth_velocity, true)
	elif speed > 0.25:
		goal = body_goal(yaw, _smooth_velocity, camera.third)
		_turning = false
	elif not camera.third:
		# На месте тело ждёт заметного поворота головы и затем переступает.
		var offset := absf(wrapf(yaw - body_yaw, -PI, PI))
		if offset > deg_to_rad(52.0):
			_turning = true
		elif offset < deg_to_rad(4.0):
			_turning = false
		if _turning:
			goal = yaw
	var gap := wrapf(goal - body_yaw, -PI, PI)
	_spin = steer(_spin, gap, 10.5 if speed > 0.25 else 6.5, dt)
	body_yaw = wrapf(body_yaw + _spin * dt, -PI, PI)


## Новая скорость поворота к цели, до которой осталось gap.
static func steer(spin: float, gap: float, rate: float, dt: float) -> float:
	return lerpf(spin, clampf(gap * rate, -9.0, 9.0), 1.0 - exp(-dt * rate * 3.4))
