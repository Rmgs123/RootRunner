extends Node3D
## Другой участник в этой комнате: его модель, эмоция, табличка с именем, посадка, жесты и планшет.
## Модель берётся со своего компьютера. Если её здесь нет, человек виден нейтральной фигурой в своей куртке.
## Вести приходят несколько раз в секунду. Фигура идёт с небольшим опозданием между двумя последними и поэтому не дёргается.

const Avatar := preload("res://scripts/avatar/avatar.gd")
const Profile := preload("res://scripts/avatar/avatar_profile.gd")
const Sitting := preload("res://scripts/player/sitting.gd")
const Tablet := preload("res://scripts/world/tablet.gd")
const People := preload("res://scripts/people.gd")

## На сколько секунд фигура отстаёт от последней вести.
const LAG := 0.18
## Дальше этого за один раз не ходят: человека перенесли.
const LEAP := 1.5
const PLATE := 0.0027

var id := 0
var person := {}
var room: Node3D
var avatar: Avatar
## Название показанной модели и сколько секунд она надета.
var model := ""
var worn := 0.0
## Сколько ткань ждёт своей очереди с учётом расстояния. Очередь ведёт crowd.gd.
var debt := 0.0
var sitting := Sitting.new()
## Участник ушёл из комнаты: фигура гаснет и удаляется.
var leaving := false

## Вести по порядку: [когда показать, место, поворот тела, взгляд].
var _trail: Array[Array] = []
var _clock := 0.0
var _at := Vector3.ZERO
var _yaw := 0.0
var _yaw_goal := 0.0
var _look := Vector2.ZERO
var _velocity := Vector3.ZERO
## Показанное место минус положенное. Гаснет сам, поэтому смена правил движения не видна рывком.
var _slip := Vector3.ZERO
var _seated := false
## Когда пришла весть, что человек опускается на место.
var _sat_at := INF
var _acts := -1
var _faded := 1.0
var _slate: MeshInstance3D
var _view := SubViewport.new()
var _sign := Sprite3D.new()
var _name: Label
var _more: Label
var _told := false
var _said := ""


func setup(who: Dictionary, where: Node3D, body: Profile = null) -> void:
	id = who.id
	room = where
	name = "Person%d" % id
	person = who
	_put_on(body)
	_plate()
	var stance: Dictionary = who.stance
	_at = room.to_global(stance.at)
	_yaw = stance.yaw
	_look = stance.look
	_trail = [[_clock, _at, _yaw, _look]]
	avatar.reset(_at, _yaw)
	_acts = stance.acts
	avatar.motion.act = stance.act if avatar.motion.Acts.TIME.has(stance.act) else ""
	avatar.motion.low = stance.low
	if stance.sat and _seat(stance):
		sitting.stage = Sitting.SEATED
		sitting.down = 1.0
		sitting.settle = 1.0 if sitting.seat.has("move") or sitting.seat.has("turn") else 0.0
		_seated = true
	avatar.fade(_faded)
	_write()


func _put_on(body: Profile) -> void:
	avatar = Avatar.new()
	add_child(avatar)
	avatar.jacket = People.colour(person.tint)
	avatar.wear(body, body.folder.path_join("profile.json") if body else "")
	avatar.set_shown(true)
	avatar.motion.typing = person.stance.typing
	model = person.stance.model
	worn = 0.0
	_feel()


## Человек сменил модель. Сидевший при этом встаёт, как и он сам.
func change(body: Profile) -> void:
	sitting.drop()
	_seated = false
	var old := avatar
	remove_child(old)
	old.queue_free()
	_put_on(body)
	avatar.reset(_at, _yaw)
	avatar.motion.low = person.stance.low
	# Пока читалась модель, жест уже начался или успел закончиться.
	avatar.motion.act = old.motion.act
	avatar.motion.act_time = old.motion.act_time
	avatar.fade(_faded)


## Лицо повторяет выбранную эмоцию. Незнакомая и лицо без мимики дают спокойное.
func _feel() -> void:
	if not avatar.express(person.stance.mood):
		avatar.express("")


## Насколько нужен свежий счёт ткани: ближе, в движении и на виду — чаще.
func urgency(camera: Camera3D) -> float:
	var away := camera.global_position.distance_to(_at)
	var lively := _velocity.length() > 0.05 or avatar.motion.act != "" or (sitting.busy() and sitting.settle < 1.0)
	var seen := away < 2.0 or camera.is_position_in_frustum(head()) or camera.is_position_in_frustum(_at)
	return (1.0 if lively else 0.3) * (1.0 if seen else 0.1) / maxf(away, 1.0)


## Свежая весть о том же человеке.
func hear(who: Dictionary) -> void:
	if who.tint != person.tint:
		avatar.paint(People.colour(who.tint))
	if who.stance.sat != person.stance.sat:
		_sat_at = _clock if who.stance.sat else INF
	var felt: String = person.stance.mood
	person = who
	if who.stance.mood != felt:
		_feel()
	var stance: Dictionary = who.stance
	var last: Array = _trail[-1]
	var at: Vector3 = room.to_global(stance.at)
	if at.distance_to(last[1]) > LEAP and not stance.sat:
		_leap(at, stance)
	elif at != last[1] or stance.yaw != last[2] or stance.look != last[3]:
		# Человек стоял, вестей не было: движение начинается сейчас, а не тогда, когда он остановился.
		if _clock - float(last[0]) > 0.25:
			_trail.append([_clock - 0.1, last[1], last[2], last[3]])
		_trail.append([_clock, at, stance.yaw, stance.look])
	var motion := avatar.motion
	motion.low = stance.low
	motion.typing = stance.typing
	if stance.acts != _acts:
		_acts = stance.acts
		if stance.act:
			motion.act = stance.act if motion.Acts.TIME.has(stance.act) else ""
			motion.act_time = 0.0
	# Короткий жест доигрывается сам, поза держится, пока её держат там.
	if stance.act.is_empty() and motion.Acts.TIME.get(motion.act, 1.0) == 0.0:
		motion.act = ""
	_write()


func _leap(at: Vector3, stance: Dictionary) -> void:
	sitting.drop()
	_seated = false
	_at = at
	_slip = Vector3.ZERO
	_velocity = Vector3.ZERO
	_yaw = stance.yaw
	_look = stance.look
	_trail = [[_clock, at, _yaw, _look]]
	avatar.motion.seat = {}
	avatar.motion.seated = 0.0
	avatar.reset(at, _yaw)
	_faded = 1.0


## Место, которое назвал сам человек. Если здесь на нём сидит кто-то ещё, фигура остаётся стоять.
func _seat(stance: Dictionary) -> bool:
	var seat := seat_of(room, stance)
	if seat.is_empty() or room.taken.get(seat.id, id) != id:
		return false
	sitting.attend(seat, avatar.motion.sit_reach(), avatar.motion.sit_calf())
	return true


static func seat_of(where: Node3D, stance: Dictionary) -> Dictionary:
	var number: int = stance.get("seat", -1)
	return where.seats[number] if number >= 0 and number < where.seats.size() else {}


func tick(dt: float, eye: Vector3) -> void:
	_clock += dt
	worn += dt
	var goal := _walk()
	var before := _at - _slip
	var turn := _yaw_goal
	_sit()
	if sitting.busy():
		if sitting.stage == Sitting.GO:
			sitting.approach(dt)
		else:
			goal = sitting.tick(dt, _at, _yaw, false, func(_point: Vector3) -> bool: return true)
			if sitting.busy():
				turn = sitting.yaw()
	else:
		sitting.rest(dt)
	var sat := sitting.busy() and sitting.stage != Sitting.GO
	if sat != _seated:
		_seated = sat
		_slip += before - goal
	_slip *= exp(-dt * 7.0)
	var was := _at
	_at = goal + _slip
	_yaw = lerp_angle(_yaw, turn, 1.0 - exp(-dt * 16.0))
	var real := (_at - was) / maxf(dt, 0.001)
	real.y = 0.0
	_velocity = _velocity.lerp(real, 1.0 - exp(-dt * 16.0))
	sitting.pose(avatar.motion, _at.y)
	avatar.tick(dt, _at, _yaw, Vector3.ZERO if sat or _velocity.length() < 0.05 else _velocity, _look.x, _look.y)
	var want := 1.0 if leaving else (0.55 if person.quiet else 0.0)
	# Ровно ноль: при любой прозрачности фигура рисуется дороже.
	if _faded != want:
		_faded = move_toward(_faded, want, dt / 0.45)
		avatar.fade(_faded)
	_hold_tablet()
	var head := avatar.motion.eye_at(avatar.eye)
	_sign.global_position = Vector3(_at.x, 0.0, _at.z).lerp(Vector3(head.x, 0.0, head.z), 0.7) + Vector3(0, head.y + 0.23 + _sign.texture.get_height() * PLATE * 0.5, 0)
	# Вплотную табличка закрыла бы весь вид.
	_sign.modulate.a = (1.0 - _faded) * smoothstep(0.5, 0.9, eye.distance_to(_sign.global_position)) if not person.quiet or leaving else 0.6
	_sign.visible = _sign.modulate.a > 0.01


func gone() -> bool:
	return leaving and _faded >= 1.0


## Где голова: по ней узнают, на кого смотрит игрок.
func head() -> Vector3:
	return avatar.motion.eye_at(avatar.eye)


## Место между двумя вестями вокруг показываемого времени.
func _walk() -> Vector3:
	var now := _clock - LAG
	while _trail.size() > 1 and float(_trail[1][0]) <= now:
		_trail.pop_front()
	var a: Array = _trail[0]
	if _trail.size() == 1:
		_yaw_goal = a[2]
		_look = a[3]
		return a[1]
	var b: Array = _trail[1]
	var part := clampf((now - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.001), 0.0, 1.0)
	_yaw_goal = lerp_angle(a[2], b[2], part)
	_look = Vector2(lerp_angle(a[3].x, b[3].x, part), lerpf(a[3].y, b[3].y, part))
	return (a[1] as Vector3).lerp(b[1], part)


func _sit() -> void:
	var stance: Dictionary = person.stance
	var wanted: Dictionary = {} if leaving else seat_of(room, stance)
	if not sitting.busy():
		if wanted and _seat(stance) and stance.sat:
			_sat_at = minf(_sat_at, _clock)
	elif sitting.seat.id != wanted.get("id", ""):
		sitting.leave()
	elif stance.sat and sitting.stage == Sitting.GO and _clock - _sat_at > LAG:
		sitting.sink()
	elif not stance.sat and sitting.stage in [Sitting.DOWN, Sitting.SEATED]:
		sitting.leave()


func _hold_tablet() -> void:
	var motion := avatar.motion
	var held: bool = motion._act_last == Tablet.ACT and motion._act_weight > 0.25
	if held and _slate == null:
		var box := BoxMesh.new()
		box.size = Vector3(Tablet.AREA.x + 0.02, Tablet.AREA.y + 0.02, 0.010)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.05, 0.055, 0.065)
		mat.roughness = 0.5
		box.material = mat
		_slate = MeshInstance3D.new()
		_slate.mesh = box
		_slate.layers = Avatar.LAYER
		_slate.top_level = true
		add_child(_slate)
	if _slate:
		_slate.visible = held
		_slate.transparency = _faded
		if held:
			_slate.global_transform = Tablet.grip(motion, head(), _yaw)


func _plate() -> void:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", -2)
	_name = _line(44, Color.WHITE)
	_more = _line(27, Color(0.72, 0.82, 0.90))
	box.add_child(_name)
	box.add_child(_more)
	var plate := PanelContainer.new()
	plate.name = "Plate"
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.07, 0.10, 0.88)
	style.set_corner_radius_all(14)
	style.border_width_bottom = 6
	style.content_margin_left = 22
	style.content_margin_right = 22
	style.content_margin_top = 6
	style.content_margin_bottom = 10
	plate.add_theme_stylebox_override("panel", style)
	plate.add_child(box)
	_view.transparent_bg = true
	_view.disable_3d = true
	_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_view.add_child(plate)
	add_child(_view)
	_sign.texture = _view.get_texture()
	_sign.pixel_size = PLATE
	_sign.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_sign.top_level = true
	_sign.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_sign)


static func _line(size: int, color: Color) -> Label:
	var out := Label.new()
	out.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	out.add_theme_font_size_override("font_size", size)
	out.add_theme_color_override("font_color", color)
	return out


## Смотрят ли на этого человека: тогда видны учётная запись и занятие.
func tell(on: bool) -> void:
	if on != _told:
		_told = on
		_write()


func _write() -> void:
	var words := ["вход: " + People.account(person), People.doing(person)]
	var more := " · ".join(words.filter(func(word: String) -> bool: return word != ""))
	var said := "%s|%s|%s|%d" % [People.title(person), more, _told, person.tint]
	if said == _said:
		return
	_said = said
	_name.text = People.title(person)
	_more.text = more
	_more.visible = _told
	var plate: PanelContainer = _view.get_node("Plate")
	(plate.get_theme_stylebox("panel") as StyleBoxFlat).border_color = People.colour(person.tint).lightened(0.25)
	plate.size = Vector2.ZERO
	var size := plate.get_combined_minimum_size()
	plate.size = size
	_view.size = Vector2i(size)
	_view.render_target_update_mode = SubViewport.UPDATE_ONCE


## Комната уходит вместе с креслами, фигуре отпускать нечего.
func _exit_tree() -> void:
	sitting.drop()
