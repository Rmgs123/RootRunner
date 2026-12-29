extends Node3D
## Планшет в руках персонажа. Экран настоящий: показывает тот же терминал, что и крупный план.
## Место берётся из кистей каждый кадр. Самой позой рук занимается acts.gd.

const Display := preload("res://scripts/world/display.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Avatar := preload("res://scripts/avatar/avatar.gd")
const ID := "tablet"
const ACT := "tablet"
const AREA := Vector2(0.255, 0.165)

var player: Node

var _screen: Display
var _bound: Feeds
var _held := false


func setup(who: Node) -> void:
	player = who
	name = "Tablet"
	top_level = true
	visible = false


## Достать. Без feeds, то есть дома, на экране rows — список серверов.
func take(feeds: Feeds, rows := []) -> void:
	if _screen == null or feeds != _bound:
		_make(feeds)
	if feeds == null:
		_screen.write("Серверы", rows)
	_held = true
	visible = true


## Экран слушает только один сервер, для другого он собирается заново.
func _make(feeds: Feeds) -> void:
	if _screen:
		_screen.queue_free()
	_bound = feeds
	_screen = Display.new()
	add_child(_screen)
	_screen.setup(ID, AREA, 768, 60, 0.012)
	# Корпус монитора слишком толстый для рук.
	_screen.scale.z = 0.24
	for node: VisualInstance3D in _screen.find_children("*", "VisualInstance3D", true, false):
		node.layers = Avatar.LAYER
	if feeds:
		_screen.bind(feeds)


func put() -> void:
	_held = false
	if player.avatar.motion.act == ACT:
		player.avatar.motion.act = ""


func held() -> bool:
	return _held


func _process(_dt: float) -> void:
	if not visible:
		return
	var motion: RefCounted = player.avatar.motion
	if _held:
		# Пока смотрят в планшет, персонаж не потягивается от скуки.
		player._idle = 0.0
		motion.act = ACT
	elif motion._act_weight < 0.3 or motion._act_last != ACT:
		visible = false
		return
	global_transform = grip(motion, motion.eye_at(player.avatar.eye), player.body_yaw)


## Где планшет относительно поднятых рук. Другим участникам он нужен без экрана, см. figure.gd.
static func grip(motion: RefCounted, eye: Vector3, body_yaw: float) -> Transform3D:
	var out: Transform3D = motion._world
	var left: Vector3 = out * (motion._g["LeftHand"] as Transform3D).origin
	var right: Vector3 = out * (motion._g["RightHand"] as Transform3D).origin
	var ahead := Basis(Vector3.UP, body_yaw) * Vector3.FORWARD
	var centre := (left + right) * 0.5 + ahead * 0.085 + Vector3(0, 0.045, 0)
	var z := (eye - centre).normalized()
	var x := (right - left).normalized()
	x = (x - z * x.dot(z)).normalized()
	# Пока руки не поднялись, планшет ещё не виден целиком: он вырастает из ладоней.
	var grown := smoothstep(0.25, 0.85, motion._act_weight)
	return Transform3D(Basis(x, z.cross(x), z).scaled(Vector3.ONE * maxf(grown, 0.01)), centre)
