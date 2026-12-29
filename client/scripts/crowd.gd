extends Node3D
## Общий мир: рассказывает другим, где вы и чем заняты, и показывает тех, кто в той же комнате.
## Команды, вывод терминалов, имена файлов и другие ваши серверы сюда не попадают. О модели уходит только её название.

const Figure := preload("res://scripts/world/figure.gd")
const People := preload("res://scripts/people.gd")
const Link := preload("res://scripts/link.gd")
const Graphics := preload("res://scripts/graphics.gd")
const Sitting := preload("res://scripts/player/sitting.gd")
const Models := preload("res://scripts/avatar/models.gd")

const PACE := 0.1
## Сколько фигур рисуется сразу. Остальные есть в списке.
const MOST := {"low": 6, "medium": 10, "high": 16}
## Скольким за кадр пересчитывается ткань, остальные ждут очереди. Это самая дорогая часть персонажа.
const CLOTH := {"low": 2, "medium": 3, "high": 4}
## Чаще этого, в секундах, фигура модель не меняет.
const CHANGE := 0.5
## Насколько мимо человека можно смотреть и всё ещё видеть, кто это.
const AIM := 0.35
const SIGHT := 9.0
## Сколько секунд без вестей от сервера фигуры ещё стоят на прежних местах.
const MEMORY := 20.0

## Кто-то появился на сервере, где вы находитесь, или доступ закрыли.
signal said(text: String)

var core: RefCounted
var link: RefCounted
var player: Node
## Имя и цвет, которые видят другие.
var me := People.saved()
## Идёт ли ввод в терминал вблизи. Задаёт main.gd.
var terminal := false

## Номер → фигура.
var figures := {}
## Кому нужна фигура или другая модель. Сборка тела заметна на кадре, поэтому на ходу появляется по одной.
var _coming := {}
var _models := Models.new()
var _room: Node3D
var _server := ""
var _place := ""
var _wait := 0.0
var _acts := 0
var _act := ""
var _act_time := 0.0
## Кого уже видели на этом сервере. null — первый список ещё не пришёл.
var _met: Variant = null
var _state := ""
## Сколько секунд сервер ничего не сообщает.
var _silent := 0.0


func setup(source: RefCounted, links: RefCounted, who: Node) -> void:
	core = source
	link = links
	player = who
	name = "Crowd"
	core.people_changed.connect(func(id: String) -> void:
		if id == _server:
			_read())
	core.lost.connect(func(id: String) -> void:
		if id == _server:
			_state = "lost"
			_coming.clear()
			for one: Figure in figures.values():
				one.person.quiet = true)


## Комната на проводе: пусто, если вы не в мире этого сервера.
static func word(place: String, project: String) -> String:
	match place:
		"lobby", "server":
			return place
		"project":
			return "project:" + project
	return ""


## Смена комнаты. Вызывается после постройки новой и до удаления прежней не держит её узлов.
func enter(room: Node3D, server: String, place: String) -> void:
	for id: int in figures:
		remove_child(figures[id])
		figures[id].queue_free()
	figures.clear()
	_coming.clear()
	if server != _server:
		_met = null
		_state = ""
		_silent = 0.0
		_models.forget()
	_room = room
	_server = server
	_place = place
	_wait = 0.0
	_read()
	# Переход ещё закрыт затемнением. Непрочитанные модели подойдут сами.
	while _come():
		pass


func look(name: String, tint: int) -> void:
	me = {"name": People.neat(name), "tint": tint}
	_wait = 0.0


## {state, people}: все на сервере, вы тоже.
func on_server() -> Dictionary:
	return core.api.people(_server) if _server else {"state": "", "people": []}


func _read() -> void:
	if _room == null or _server.is_empty():
		return
	var now := on_server()
	if now.state == "fresh":
		_silent = 0.0
	if now.state != _state:
		_state = now.state
		if _state == "denied":
			said.emit("Доступ к общему миру закрыт, сведения больше не обновляются. Терминалы работают до выхода")
		elif _state == "full":
			said.emit("Общий мир заполнен: других участников не видно")
	var here := {}
	var all := {}
	for person: Dictionary in now.people:
		all[person.id] = true
		if person.you:
			continue
		if now.state != "fresh":
			person.quiet = true
		if _met != null and not _met.has(person.id):
			said.emit("%s: %s" % [People.title(person), People.where(person) if person.place else "на этом сервере"])
		if person.place == _place and _place and person.stance and now.state != "denied" and _silent < MEMORY:
			here[person.id] = person
	if now.state == "fresh":
		_met = all
	_room.taken.clear()
	var ids := here.keys()
	ids.sort()
	for id: int in ids:
		var seat := Figure.seat_of(_room, here[id].stance)
		if seat and not _room.taken.has(seat.id):
			_room.taken[seat.id] = id
			_yield_seat(seat.id, id)
	var room_left: int = MOST[Graphics.level]
	ids.sort_custom(func(a: int, b: int) -> bool: return _far(here[a]) < _far(here[b]))
	for k in ids.size():
		var id: int = ids[k]
		if k >= room_left:
			here.erase(id)
		elif figures.has(id):
			figures[id].leaving = false
			figures[id].hear(here[id])
			if figures[id].model != here[id].stance.model:
				_coming[id] = here[id]
			else:
				_coming.erase(id)
		else:
			_coming[id] = here[id]
	for id: int in _coming.keys():
		if not here.has(id):
			_coming.erase(id)
	for id: int in figures:
		if not here.has(id):
			figures[id].leaving = true


## Показывает одного из ожидающих, чья модель уже прочитана. false — пока некого.
func _come() -> bool:
	for id: int in _coming:
		var model: String = _coming[id].stance.model
		if (figures.has(id) and figures[id].worn < CHANGE) or not _models.ready(model):
			continue
		if figures.has(id):
			figures[id].change(_models.take(model))
		else:
			var one := Figure.new()
			add_child(one)
			one.setup(_coming[id], _room, _models.take(model))
			figures[id] = one
		_coming.erase(id)
		return true
	return false


## Ткань в этом кадре получают те, кому она нужнее всего. Без очереди восемь человек в юбках занимали бы весь кадр.
func _share_cloth() -> void:
	var waiting: Array[Figure] = []
	for one: Figure in figures.values():
		if one.avatar.motion.skirt.patient():
			one.debt += one.urgency(player.camera)
			waiting.append(one)
	waiting.sort_custom(func(a: Figure, b: Figure) -> bool: return a.debt > b.debt)
	for k in waiting.size():
		var now: bool = k < CLOTH[Graphics.level]
		waiting[k].avatar.motion.dress = now
		if now:
			waiting[k].debt = 0.0


## Двое сели одновременно: место остаётся за тем, кто вошёл раньше.
func _yield_seat(seat: String, other: int) -> void:
	if not player.sitting.busy() or player.sitting.seat.get("id", "") != seat or player.sitting.stage == Sitting.AWAY:
		return
	for person: Dictionary in on_server().people:
		if person.you and other < int(person.id):
			player.stand()
			said.emit("Место уже занято")


func _far(person: Dictionary) -> float:
	return _room.to_global(person.stance.at).distance_squared_to(player.global_position)


func _process(dt: float) -> void:
	if core == null or _room == null:
		return
	_count_acts()
	_wait -= dt
	if _wait <= 0.0:
		_wait = PACE
		_tell()
	if _coming:
		_come()
	if _state == "lost":
		_silent += dt
		if _silent >= MEMORY and (figures or _coming):
			_coming.clear()
			_room.taken.clear()
			for one: Figure in figures.values():
				one.leaving = true
	var eye: Vector3 = player.camera.global_position
	var chosen := _aimed()
	_share_cloth()
	for id: int in figures.keys():
		var one: Figure = figures[id]
		one.tell(id == chosen)
		one.tick(dt, eye)
		if one.gone():
			figures.erase(id)
			remove_child(one)
			one.queue_free()


## На кого смотрит игрок: ближайший, мимо головы или груди которого проходит взгляд.
func _aimed() -> int:
	var from: Vector3 = player.camera.global_position
	var ray: Vector3 = -player.camera.global_basis.z
	var best := -1
	var least := SIGHT
	for id: int in figures:
		var head: Vector3 = figures[id].head()
		for point: Vector3 in [head, head - Vector3(0, 0.45, 0)]:
			var along := (point - from).dot(ray)
			if along > 0.3 and along < least and (from + ray * along).distance_to(point) < AIM:
				least = along
				best = id
	return best


## Каждый новый жест увеличивает счётчик: повтор того же жеста другие тоже увидят.
func _count_acts() -> void:
	var motion: RefCounted = player.avatar.motion
	if motion.act != _act or (motion.act and motion.act_time < _act_time):
		_act = motion.act
		_acts += 1
	_act_time = motion.act_time


func _tell() -> void:
	var elsewhere := {"name": me.name, "tint": me.tint, "place": "", "terminal": false, "stance": {}}
	for id: String in link.sessions:
		if link.sessions[id] == Link.SHARED and (id != _server or _place.is_empty()):
			core.api.here(id, elsewhere)
	if _server and _place and link.sessions.get(_server) == Link.SHARED:
		core.api.here(_server, {"name": me.name, "tint": me.tint, "place": _place, "terminal": terminal, "stance": stance()})


## Поза игрока относительно комнаты.
func stance() -> Dictionary:
	var sitting: Sitting = player.sitting
	var motion: RefCounted = player.avatar.motion
	var number := -1
	if sitting.busy() and sitting.stage != Sitting.AWAY:
		number = (sitting.seat.id as String).get_slice(":", 1).to_int()
	return {"at": _room.to_local(player.global_position), "yaw": wrapf(player.body_yaw, -PI, PI), "look": Vector2(wrapf(player.yaw, -PI, PI), player.pitch), "low": motion.low, "typing": motion.typing,
		"seat": number, "sat": sitting.stage in [Sitting.DOWN, Sitting.SEATED], "act": motion.act, "acts": _acts,
		"model": player.model_name, "mood": player.avatar.mood if player.model_name else ""}


func _exit_tree() -> void:
	_models.forget()
