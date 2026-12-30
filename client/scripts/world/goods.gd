extends Node3D
## Предметы, которые расставили редакторы сервера. Список хранит агент, здесь только их вид, преграды, экраны и места.
## Повтор тех же сведений ничего не пересобирает.

const Stock := preload("res://scripts/world/stock.gd")
const Display := preload("res://scripts/world/display.gd")

## С какого расстояния достают до рычага, м.
const LEVER := 2.2

var room: Node3D
var _feeds: RefCounted
## ID → {good, node}.
var _shown := {}
## Предмет, который редактор сейчас держит: на прежнем месте его не видно.
var _lifted := ""


func setup(owner_room: Node3D) -> void:
	room = owner_room
	_feeds = room.feeds
	_feeds.furnished.connect(refresh)
	_feeds.changed.connect(_on_changed)
	refresh()


func refresh() -> void:
	var now := {}
	for good: Dictionary in _feeds.goods_of(room.project):
		now[good.id] = good
	for id: String in _shown.keys():
		var good: Dictionary = now.get(id, {})
		if good.is_empty() or good.kind != _shown[id].good.kind or good.look != _shown[id].good.look:
			_drop(id)
	for id: String in now:
		if not _shown.has(id):
			_make(now[id])
		_shown[id].good = now[id]
		var node: Node3D = _shown[id].node
		node.position = now[id].at
		node.rotation.y = deg_to_rad(now[id].yaw)
		_tell(id)
	_seats()


func node_of(id: String) -> Node3D:
	return _shown[id].node if _shown.has(id) else null


## Предмет, на который смотрят с расстояния до девяти метров.
func aimed(eye: Transform3D, skip: RID) -> String:
	var ray := PhysicsRayQueryParameters3D.create(eye.origin, eye.origin - eye.basis.z * 9.0, 1 | 4, [skip])
	var hit := get_world_3d().direct_space_state.intersect_ray(ray)
	return hit.collider.get_meta("item", "") if hit else ""


## ID рубильника, перед которым стоят и на который смотрят. Со спины и издали его не достать.
func lever_near(eye: Transform3D, body: Vector3) -> String:
	var best := ""
	var most := 0.90
	for id: String in _shown:
		var node: Node3D = _shown[id].node
		if _shown[id].good.kind != "breaker" or not node.visible:
			continue
		var to := node.global_position - eye.origin
		var out := body - node.global_position
		out.y = 0
		var straight := to.normalized().dot(-eye.basis.z)
		if out.length() < LEVER and out.dot(node.global_basis.z) > 0.15 and straight > most:
			most = straight
			best = id
	return best


func lift(id: String) -> void:
	for one: String in [_lifted, id]:
		if _shown.has(one):
			var node: Node3D = _shown[one].node
			node.visible = one != id
			for body: StaticBody3D in [node.get_node("Body"), node.get_node("Sights")]:
				body.collision_layer = 0 if one == id else int(body.get_meta("layer"))
	_lifted = id


func _make(good: Dictionary) -> void:
	var node := Stock.build(good.kind, good.look)
	node.name = "Item_" + good.id
	add_child(node)
	var body := StaticBody3D.new()
	body.name = "Body"
	for block: AABB in node.solids():
		var shape := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = block.size
		shape.shape = box
		shape.position = block.get_center()
		body.add_child(shape)
	node.add_child(body)
	var places: Array[Dictionary] = node.screens()
	for k in places.size():
		var screen := Display.new()
		screen.name = "Display%d" % k
		screen.transform = places[k].at
		node.add_child(screen)
		screen.setup("item:%s" % good.id if k == 0 else "item:%s/%d" % [good.id, k], places[k].size, places[k].across, 54 if places[k].across < 1900 else 100)
		screen.bind(_feeds)
		screen.add_keys(true)
		room.screens.append(screen)
	var sights: StaticBody3D = room.skin_of(node)
	node.add_child(sights)
	for one: StaticBody3D in [body, sights]:
		one.collision_mask = 0
		one.set_meta("item", good.id)
		one.set_meta("layer", one.collision_layer)
	room.light_up(node)
	_shown[good.id] = {"good": good, "node": node}


func _drop(id: String) -> void:
	var node: Node3D = _shown[id].node
	for screen: Node3D in node.find_children("Display*", "", false, false):
		room.screens.erase(screen)
	_shown.erase(id)
	remove_child(node)
	node.queue_free()


## Номер места уходит другим участникам, поэтому порядок одинаков у всех: по ID предмета.
func _seats() -> void:
	room.seats.clear()
	var ids := _shown.keys()
	ids.sort()
	for id: String in ids:
		var node: Node3D = _shown[id].node
		for seat: Dictionary in node.seats():
			var more := seat.duplicate()
			more.erase("at")
			more.erase("yaw")
			more.erase("half")
			room._seat(node.transform * (seat.at as Vector3), wrapf(node.rotation.y + seat.yaw, -PI, PI), seat.half, more)


func _on_changed(feed: String) -> void:
	if feed.begins_with("widget:") and _shown.has(feed.get_slice(":", 1)):
		_tell(feed.get_slice(":", 1))


## Лампа стойки и полнота шкафа.
func _tell(id: String) -> void:
	var node: Node3D = _shown[id].node
	var look: Dictionary = _feeds.reading(id)
	node.show_name(_feeds.name_of(_shown[id].good.source))
	node.show_state(look.state, look.fresh)
	node.show_level(look.level)
