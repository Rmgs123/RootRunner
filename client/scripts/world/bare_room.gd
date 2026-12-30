extends "res://scripts/world/room.gd"
## Комната проекта без готовой обстановки: пол, стены, свет, двери. Остальное ставят редакторы, см. goods.gd и builder.gd.

const Goods := preload("res://scripts/world/goods.gd")
const ProjectDoor := preload("res://scripts/world/project_door.gd")
const Keys := preload("res://scripts/keys.gd")
const GRID := preload("res://shaders/grid.gdshader")

const HALF := 6.5
const BACK := -5.0
const FRONT := 5.0
const CEILING := 3.6
const NEXT_DOOR_Z := -2.3
## Слой проходов: в него нельзя ставить предметы, персонажу и камере он не мешает.
const KEEP := 8
const DAY := Color(1.0, 0.95, 0.88)
const INK := Color(0.13, 0.17, 0.20)

var item := {}
var next := {}
var goods := Goods.new()
## Разметка пола, видна только при расстановке.
var grid := MeshInstance3D.new()
var _empty: Label3D


func _ready() -> void:
	ambient = Color(0.82, 0.82, 0.81)
	sight = 18.0
	item = feeds.overview.find(project)
	var all := feeds.overview.projects
	if all.size() > 1:
		next = all[(all.find(item) + 1) % all.size()]
	spawns = {"start": [Vector3(0, 0, FRONT - 1.35), 0.0], "next": [Vector3(HALF - 1.2, 0, NEXT_DOOR_Z), PI * 0.5]}
	spots = [{"id": "lobby", "kind": "go", "place": LOBBY, "spawn": "door:" + project, "point": Vector3(0, 1.1, FRONT), "reach": 1.35, "title": "В вестибюль", "note": "1 · главный этаж"}]
	if next:
		spots.append({"id": "next", "kind": "go", "place": PROJECT, "project": next.name, "spawn": "next", "point": Vector3(HALF, 1.1, NEXT_DOOR_Z), "reach": 1.45, "title": "Соседний проект: " + next.name, "note": "%s · этаж %d" % [next.room, next.floor]})
	_shell()
	_lights()
	_layers()
	_mirror(Vector3(0, CEILING * 0.5, 0), Vector3(HALF * 2.0, CEILING, FRONT - BACK), 1 << zone, 1 << zone)
	add_child(goods)
	goods.setup(self)
	feeds.furnished.connect(_invite)
	_invite()


func _shell() -> void:
	var depth := FRONT - BACK
	_slab(Vector3(0, -0.1, 0), Vector3(HALF * 2.0 + 0.4, 0.2, depth + 0.4), Surfaces.planks())
	var wall := Surfaces.wall({"upper": Color(0.80, 0.79, 0.76), "lower": Color(0.80, 0.79, 0.76), "split": -1.0, "panel": Vector2(9.0, 9.0), "base_rough": 0.88, "mottle": 0.25})
	var deep := Surfaces.wall({"upper": Color(0.20, 0.27, 0.31), "lower": Color(0.20, 0.27, 0.31), "split": -1.0, "panel": Vector2(1.625, 1.8), "base_rough": 0.8, "mottle": 0.25})
	for s: float in [-1.0, 1.0]:
		_slab(Vector3(s * (HALF + 0.1), CEILING * 0.5, 0), Vector3(0.2, CEILING, depth + 0.4), wall)
	_slab(Vector3(0, CEILING * 0.5, FRONT + 0.1), Vector3(HALF * 2.0, CEILING, 0.2), wall)
	_slab(Vector3(0, CEILING * 0.5, BACK - 0.1), Vector3(HALF * 2.0, CEILING, 0.2), deep)
	_slab(Vector3(0, CEILING + 0.1, 0), Vector3(HALF * 2.0 + 0.4, 0.2, depth + 0.4), Surfaces.wall({"upper": Color(0.88, 0.88, 0.86), "panel": Vector2(1.2, 1.2), "base_rough": 0.9, "mottle": 0.2}))
	var kit := Kit.new()
	kit.paint(Color(0.26, 0.28, 0.30), 0.6)
	for s: float in [-1.0, 1.0]:
		kit.box(Vector3(s * (HALF - 0.005), 0.05, 0), Vector3(0.010, 0.10, depth), 0.002)
		kit.box(Vector3(0, 0.05, s * (FRONT - 0.005)), Vector3(HALF * 2.0, 0.10, 0.010), 0.002)
	_door(kit, Vector3(0, 0, FRONT), PI, "ВЕСТИБЮЛЬ", Color(0.52, 0.40, 0.28))
	var frame := kit.instance("Structure")
	frame.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(frame)
	_way(Vector3(0, 1.1, FRONT - 0.65), Vector3(1.3, 2.2, 1.3))
	if next:
		var door := ProjectDoor.new()
		door.name = "NextDoor"
		door.position = Vector3(HALF, 0, NEXT_DOOR_Z)
		door.rotation.y = -PI * 0.5
		add_child(door)
		door.setup(feeds.overview.projects.find(next))
		door.bind(next, feeds.status())
		_way(Vector3(HALF - 0.65, 1.1, NEXT_DOOR_Z), Vector3(1.3, 2.2, 1.5))
		# Табличка справа от двери.
		_way(Vector3(HALF - 0.2, ProjectDoor.PLATE.y, NEXT_DOOR_Z + ProjectDoor.PLATE.x), Vector3(0.40, ProjectDoor.PLATE_SIZE.y, ProjectDoor.PLATE_SIZE.x))
	# Название над дверью и под потолком: стены остаются свободными для экранов.
	var name_label := _sign(Vector3(0, 3.22, BACK + 0.004), 0.0, "", 130, Color(0.92, 0.95, 0.98), 0.0026)
	Fit.line(name_label, project if item.get("room", project) == project else "%s   ·   %s" % [project, item.room], 8.0)
	_empty = _sign(Vector3(0, 1.7, BACK + 0.004), 0.0, "", 84, Color(0.62, 0.80, 0.90), 0.0026)
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var plane := PlaneMesh.new()
	plane.size = Vector2(HALF * 2.0, depth)
	grid.mesh = plane
	grid.position.y = 0.006
	grid.name = "Grid"
	grid.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	grid.material_override = ShaderMaterial.new()
	grid.material_override.shader = GRID
	grid.visible = false
	add_child(grid)


## Рубильник действует как экран: подойти, посмотреть, нажать.
func screen_aimed(eye: Transform3D, body: Vector3) -> Dictionary:
	var spot := super(eye, body)
	var id := goods.lever_near(eye, body)
	if spot or id.is_empty():
		return spot
	var good: Dictionary = feeds.good(id)
	var note := "Запустить, остановить или перезапустить" if good.source else "Не подключён. %s — расстановка, там его можно подключить" % Keys.name_of("build")
	return {"id": "breaker:%s:%d" % [id, good.revision], "kind": "breaker", "good": id, "title": "Рубильник · " + feeds.name_of(good.source) if good.source else "Рубильник", "note": note if feeds.may_build() or not good.source else "Переключать может редактор, когда есть связь"}


## Проход у двери остаётся свободным.
func _way(center: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	body.collision_layer = KEEP
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = center
	add_child(body)


## Разметка пола появляется вместе с режимом расстановки, приглашение на стене в это время мешало бы.
func mark(value: bool) -> void:
	grid.visible = value
	_invite()


## Пустая комната сама говорит, что с ней делать. Наблюдателю клавиша не поможет, поэтому слова другие.
func _invite() -> void:
	_empty.visible = feeds.goods_of(project).is_empty() and not grid.visible
	_empty.text = "Комната пустая\n%s — расставить предметы" % Keys.name_of("build") if feeds.may_build() else "Комната пустая\nОбставить её может редактор сервера"


func _lights() -> void:
	var kit := Kit.new()
	for x: float in [-3.9, 0.0, 3.9]:
		for z: float in [-2.4, 2.2]:
			_lamp(kit, Vector3(x, 3.28, z), Vector2(1.9, 0.14), DAY, 2.5, x == 0.0, CEILING)
	var lamps := kit.instance("Lamps")
	lamps.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(lamps)
	for at: Array in [[Vector3(-4.4, 2.6, 0), 0.9, 5.2], [Vector3(4.4, 2.6, 0), 0.9, 5.2], [Vector3(0, 2.8, 2.6), 0.9, 4.8], [Vector3(0, 2.6, BACK + 1.6), 0.8, 5.0], [Vector3(-4.6, 2.2, BACK + 1.4), 0.6, 3.6], [Vector3(4.6, 2.2, BACK + 1.4), 0.6, 3.6]]:
		var fill := OmniLight3D.new()
		fill.position = at[0]
		fill.light_color = Color(0.94, 0.96, 1.0)
		fill.light_energy = at[1]
		fill.light_specular = 0.05
		fill.omni_range = at[2]
		add_child(fill)
