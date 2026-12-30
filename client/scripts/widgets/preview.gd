extends Control
## Живой 3D-предпросмотр выбранного предмета и разовое снятие картинок для плиток каталога.
## Держит ровно один постоянный SubViewport для крупного вращающегося вида;
## картинки плиток снимаются по одной во временном вьюпорте, кэшируются до закрытия
## программы и больше не требуют живых сцен.

signal thumb_ready(key: String, texture: Texture2D)
signal thumbs_finished

const Items := preload("res://scripts/world/items/items.gd")

const STUDIO_BG := Color(0.052, 0.068, 0.090)
const THUMB_BG := Color(0.046, 0.060, 0.080)
const THUMB_SIZE := Vector2i(224, 156)
const LIVE_SIZE := Vector2i(512, 360)
const FLOOR_SPIN_SPEED := 0.48
const WALL_SWAY_SPEED := 0.82
const WALL_SWAY_RAD := 0.44
const THUMB_YAW_FLOOR := 0.54
const THUMB_YAW_WALL := 0.24

## Кэш картинок плиток на время жизни программы: "kind/look" (или "__unknown__") -> Texture2D.
static var _thumb_cache: Dictionary = {}
static var _known_set: Dictionary = {}
static var _fallback_thumb: ImageTexture
static var _plinth_mesh: CylinderMesh
static var _plinth_mat: StandardMaterial3D
static var _wall_mesh: BoxMesh
static var _wall_mat: StandardMaterial3D

var _live_vp: SubViewport
var _live_stage: Node3D
var _live_holder: Node3D
var _live_cam: Camera3D
var _live_plinth: MeshInstance3D
var _live_wall: MeshInstance3D
var _live_rect: TextureRect
var _live_model: Node3D

var _cur_kind := ""
var _cur_look := ""
var _cur_wall := false
var _phase := 0.0
var _drag_yaw := 0.0
var _dragging := false
var _active := false

## Временный съёмщик для ещё не снятых плиток: существует только пока очередь не пуста.
var _bake_vp: SubViewport
var _bake_stage: Node3D
var _bake_holder: Node3D
var _bake_cam: Camera3D
var _bake_plinth: MeshInstance3D
var _bake_wall: MeshInstance3D
var _bake_model: Node3D
var _bake_queue: Array[Dictionary] = []
var _bake_pending: Dictionary = {}
var _bake_current_key := ""
var _bake_wait := 0


func _init() -> void:
	mouse_filter = MOUSE_FILTER_STOP
	clip_contents = true

	var bg := ColorRect.new()
	bg.color = STUDIO_BG
	bg.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	bg.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(bg)

	_live_rect = TextureRect.new()
	_live_rect.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_live_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_live_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_live_rect.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(_live_rect)

	var rig := _make_rig(LIVE_SIZE, STUDIO_BG, Viewport.MSAA_4X)
	_live_vp = rig.vp
	_live_stage = rig.stage
	_live_holder = rig.holder
	_live_cam = rig.cam
	_live_plinth = rig.plinth
	_live_wall = rig.wall
	_live_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_live_vp)
	_live_rect.texture = _live_vp.get_texture()
	set_process(false)


func _exit_tree() -> void:
	_stop_baker()
	_clear_live_model()


## Текущий угол поворота модели (удобно для проверок вращения).
func current_yaw() -> float:
	return _live_holder.rotation.y if _live_holder != null else 0.0


## Количество активных SubViewport внутри этого узла (1 в установившемся состоянии).
func viewport_count() -> int:
	return 1 + (1 if _bake_vp != null else 0)


## Ключ кэша плитки: все незнакомые предметы делят один снимок запасного куба.
static func cache_key(kind: String, look: String) -> String:
	return "%s/%s" % [kind, look] if _is_known(kind, look) else "__unknown__"


## Возвращает готовую картинку плитки из кэша или null, если ещё не снималась.
static func cached_thumb(kind: String, look: String) -> Texture2D:
	return _thumb_cache.get(cache_key(kind, look), null)


static func cached_thumb_count() -> int:
	return _thumb_cache.size()


## Есть ли неснятые плитки в очереди.
func is_baking() -> bool:
	return not _bake_queue.is_empty() or not _bake_current_key.is_empty()


## Включает или ставит на паузу живой SubViewport и съёмку плиток.
func set_active(on: bool) -> void:
	_active = on
	if not on:
		_dragging = false
		_live_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		_stop_baker()
		set_process(false)
		return
	var headless := _is_headless()
	_live_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED if headless else SubViewport.UPDATE_ALWAYS
	if not _bake_queue.is_empty() and _bake_current_key.is_empty():
		_start_next_bake()
	set_process(true)


## Показывает выбранный предмет крупно в единственном живом SubViewport.
func show_item(kind: String, look: String) -> void:
	if kind == _cur_kind and look == _cur_look and _live_model != null:
		return
	_cur_kind = kind
	_cur_look = look
	_phase = 0.0
	_drag_yaw = 0.0
	_clear_live_model()
	if kind.is_empty():
		_live_plinth.visible = false
		_live_wall.visible = false
		_live_rect.visible = false
		return

	_live_rect.visible = true
	var known := _is_known(kind, look)
	var on_wall := known and Items.placed_on(kind, look) == "wall"
	_cur_wall = on_wall
	_live_model = _build_showcase_item(kind, look)
	var foot := Items.footprint(kind, look)
	_mount_model(_live_model, foot, on_wall, _live_holder, _live_plinth, _live_wall)
	_live_holder.rotation.y = 0.0 if on_wall else 0.42
	_frame_camera(_live_cam, foot, on_wall, float(LIVE_SIZE.x) / float(LIVE_SIZE.y), 0.76, not on_wall, 0.0)


## Убирает модель из живого окна (например, при пустом поиске или закрытии).
func clear_item() -> void:
	_cur_kind = ""
	_cur_look = ""
	_clear_live_model()
	_live_plinth.visible = false
	_live_wall.visible = false
	_live_rect.visible = false


## Запрашивает разовый снимок плитки. Если уже есть в кэше — возвращает сразу, иначе ставит в очередь.
func request_thumb(kind: String, look: String) -> Texture2D:
	var key := cache_key(kind, look)
	var hit: Texture2D = _thumb_cache.get(key, null)
	if hit != null:
		return hit
	if _is_headless():
		var stub := _headless_thumb()
		_thumb_cache[key] = stub
		return stub
	if not _bake_pending.has(key):
		_bake_pending[key] = true
		_bake_queue.append({"key": key, "kind": kind, "look": look})
	if _active and _bake_current_key.is_empty():
		_start_next_bake()
	return null


func _gui_input(event: InputEvent) -> void:
	if not _active or _live_model == null:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging = event.pressed
		accept_event()
	elif event is InputEventMouseMotion and _dragging:
		_drag_yaw += event.relative.x * 0.012
		if _cur_wall:
			_drag_yaw = clampf(_drag_yaw, -0.85, 0.85)
		accept_event()


func _process(dt: float) -> void:
	if not _active:
		return
	if _live_model != null:
		if not _dragging:
			_phase += dt
		if _cur_wall:
			_live_holder.rotation.y = clampf(sin(_phase * WALL_SWAY_SPEED) * WALL_SWAY_RAD + _drag_yaw, -0.95, 0.95)
		else:
			_live_holder.rotation.y = fposmod(0.42 + _phase * FLOOR_SPIN_SPEED + _drag_yaw, TAU)
	_tick_baker()


func _tick_baker() -> void:
	if _bake_current_key.is_empty():
		if not _bake_queue.is_empty():
			_start_next_bake()
		return
	_bake_wait -= 1
	if _bake_wait > 0:
		return
	var tex: Texture2D = null
	if _bake_vp != null:
		var img := _bake_vp.get_texture().get_image()
		if img != null and not img.is_empty():
			tex = ImageTexture.create_from_image(img)
	if tex == null:
		tex = _headless_thumb()
	var finished_key := _bake_current_key
	_thumb_cache[finished_key] = tex
	_bake_pending.erase(finished_key)
	_bake_current_key = ""
	thumb_ready.emit(finished_key, tex)
	if _bake_queue.is_empty():
		_stop_baker()
		thumbs_finished.emit()
	else:
		_start_next_bake()


func _start_next_bake() -> void:
	while not _bake_queue.is_empty():
		var job: Dictionary = _bake_queue.pop_front()
		var key: String = job.key
		if _thumb_cache.has(key):
			_bake_pending.erase(key)
			continue
		_ensure_baker()
		_clear_bake_model()
		var kind: String = job.kind
		var look: String = job.look
		var known := _is_known(kind, look)
		var on_wall := known and Items.placed_on(kind, look) == "wall"
		_bake_model = _build_showcase_item(kind, look)
		var foot := Items.footprint(kind, look)
		var yaw := THUMB_YAW_WALL if on_wall else THUMB_YAW_FLOOR
		_mount_model(_bake_model, foot, on_wall, _bake_holder, _bake_plinth, _bake_wall)
		_bake_holder.rotation.y = yaw
		_frame_camera(_bake_cam, foot, on_wall, float(THUMB_SIZE.x) / float(THUMB_SIZE.y), 0.80, false, yaw)
		_bake_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		_bake_current_key = key
		# Двух кадров хватает, чтобы SubViewport с UPDATE_ONCE гарантированно обновил текстуру на GPU.
		_bake_wait = 2
		return
	if _bake_current_key.is_empty():
		_stop_baker()
		thumbs_finished.emit()


func _ensure_baker() -> void:
	if _bake_vp != null:
		return
	var rig := _make_rig(THUMB_SIZE, THUMB_BG, Viewport.MSAA_2X)
	_bake_vp = rig.vp
	_bake_stage = rig.stage
	_bake_holder = rig.holder
	_bake_cam = rig.cam
	_bake_plinth = rig.plinth
	_bake_wall = rig.wall
	add_child(_bake_vp)


func _stop_baker() -> void:
	_clear_bake_model()
	_bake_queue.clear()
	_bake_pending.clear()
	_bake_current_key = ""
	_bake_wait = 0
	if _bake_vp != null:
		if _bake_vp.get_parent() == self:
			remove_child(_bake_vp)
		_bake_vp.free()
		_bake_vp = null
		_bake_stage = null
		_bake_holder = null
		_bake_cam = null
		_bake_plinth = null
		_bake_wall = null


func _clear_live_model() -> void:
	if _live_model != null:
		if _live_model.get_parent() == _live_holder:
			_live_holder.remove_child(_live_model)
		_live_model.free()
		_live_model = null


func _clear_bake_model() -> void:
	if _bake_model != null:
		if _bake_model.get_parent() == _bake_holder:
			_bake_holder.remove_child(_bake_model)
		_bake_model.free()
		_bake_model = null


static func _is_headless() -> bool:
	return DisplayServer.get_name() == "headless"


static func _is_known(kind: String, look: String) -> bool:
	if _known_set.is_empty():
		for entry: Dictionary in Items.kinds():
			var k := str(entry.kind)
			for l: String in entry.looks:
				_known_set["%s/%s" % [k, l]] = true
	return _known_set.has("%s/%s" % [kind, look])


static func _headless_thumb() -> ImageTexture:
	if _fallback_thumb == null:
		var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
		img.fill(THUMB_BG.lightened(0.08))
		_fallback_thumb = ImageTexture.create_from_image(img)
	return _fallback_thumb


static func _build_showcase_item(kind: String, look: String) -> Node3D:
	var node := Items.build(kind, look)
	if kind == "rack":
		node.call(&"set_target", "shop/api" if look == "tall" else "redis-cache")
		node.call(&"show_state", "running", true)
	elif kind == "cabinet":
		node.call(&"set_target", "/srv/media" if look == "shelves" else "/var/backups")
		node.call(&"show_state", "running", true)
		node.call(&"show_level", 0.72 if look == "shelves" else 0.78)
	elif kind == "breaker":
		node.call(&"set_target", "nginx.service")
		node.call(&"show_state", "running", true)
	elif kind == "screen":
		node.call(&"show_state", "running", true)
	return node


static func _mount_model(model: Node3D, foot: AABB, on_wall: bool, holder: Node3D, plinth: MeshInstance3D, wall: MeshInstance3D) -> void:
	var center := foot.get_center()
	model.position = Vector3(-center.x, -foot.position.y if not on_wall else -center.y, -center.z)
	holder.add_child(model)

	plinth.visible = not on_wall
	wall.visible = on_wall
	if not on_wall:
		var rad := clampf(Vector2(foot.size.x, foot.size.z).length() * 0.54, 0.42, 1.38)
		plinth.scale = Vector3(rad, 1.0, rad)
		plinth.position = Vector3(0.0, -0.022, 0.0)
	else:
		wall.scale = Vector3(maxf(foot.size.x * 1.18, 0.80), maxf(foot.size.y * 1.18, 0.90), 1.0)
		wall.position = Vector3(0.0, 0.0, -foot.size.z * 0.5 - 0.032)


static func _frame_camera(cam: Camera3D, foot: AABB, on_wall: bool, aspect: float, fill: float, account_spin: bool, fixed_yaw: float) -> void:
	var center_y := foot.size.y * 0.5 if not on_wall else 0.0
	var target := Vector3(0.0, center_y, 0.0)
	var el_deg := 7.0 if on_wall else 17.0
	var el := deg_to_rad(el_deg)
	var cam_dir := Vector3(0.0, sin(el), cos(el)).normalized()
	var right := Vector3.RIGHT
	var up := right.cross(cam_dir).normalized()

	var hx := foot.size.x * 0.5
	var hy := foot.size.y * 0.5
	var hz := foot.size.z * 0.5
	var rot := Basis(Vector3.UP, fixed_yaw)
	if account_spin:
		var horiz := Vector2(hx, hz).length()
		hx = horiz
		hz = horiz
		rot = Basis.IDENTITY

	var vtan := tan(deg_to_rad(cam.fov * 0.5)) * fill
	var htan := vtan * maxf(aspect, 0.5)
	var dist := 0.8
	for sx: float in [-1.0, 1.0]:
		for sy: float in [-1.0, 1.0]:
			for sz: float in [-1.0, 1.0]:
				var p := rot * Vector3(sx * hx, sy * hy, sz * hz)
				var px := absf(p.dot(right))
				var py := absf(p.dot(up))
				var pz := p.dot(cam_dir)
				dist = maxf(dist, pz + px / htan)
				dist = maxf(dist, pz + py / vtan)

	cam.look_at_from_position(target + cam_dir * dist, target, Vector3.UP)


static func _ensure_shared_props() -> void:
	if _plinth_mesh == null:
		_plinth_mesh = CylinderMesh.new()
		_plinth_mesh.top_radius = 1.0
		_plinth_mesh.bottom_radius = 1.04
		_plinth_mesh.height = 0.044
		_plinth_mesh.radial_segments = 36
		_plinth_mat = StandardMaterial3D.new()
		_plinth_mat.albedo_color = Color(0.115, 0.148, 0.190)
		_plinth_mat.roughness = 0.68
		_plinth_mat.metallic = 0.15
	if _wall_mesh == null:
		_wall_mesh = BoxMesh.new()
		_wall_mesh.size = Vector3(1.0, 1.0, 0.04)
		_wall_mat = StandardMaterial3D.new()
		_wall_mat.albedo_color = Color(0.125, 0.158, 0.200)
		_wall_mat.roughness = 0.78
		_wall_mat.metallic = 0.10


static func _make_rig(vp_size: Vector2i, bg: Color, msaa: Viewport.MSAA) -> Dictionary:
	_ensure_shared_props()
	var vp := SubViewport.new()
	vp.size = vp_size
	vp.own_world_3d = true
	vp.msaa_3d = msaa
	vp.transparent_bg = true

	var stage := Node3D.new()
	vp.add_child(stage)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(bg.r, bg.g, bg.b, 0.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.80, 0.86, 0.94)
	env.ambient_light_energy = 0.82
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = env
	stage.add_child(we)

	# Три студийных источника: тёплый ключевой, холодный заполняющий и контровой по силуэту.
	var key := DirectionalLight3D.new()
	key.light_color = Color(1.0, 0.96, 0.90)
	key.light_energy = 1.56
	key.shadow_enabled = false
	key.rotation_degrees = Vector3(-38.0, 32.0, 0.0)
	stage.add_child(key)

	var fill := DirectionalLight3D.new()
	fill.light_color = Color(0.74, 0.86, 1.0)
	fill.light_energy = 0.72
	fill.shadow_enabled = false
	fill.rotation_degrees = Vector3(-18.0, -128.0, 0.0)
	stage.add_child(fill)

	var rim := DirectionalLight3D.new()
	rim.light_color = Color(0.68, 0.90, 1.0)
	rim.light_energy = 0.68
	rim.shadow_enabled = false
	rim.rotation_degrees = Vector3(-22.0, 165.0, 0.0)
	stage.add_child(rim)

	var holder := Node3D.new()
	holder.name = "Holder"
	stage.add_child(holder)

	var plinth := MeshInstance3D.new()
	plinth.name = "Plinth"
	plinth.mesh = _plinth_mesh
	plinth.material_override = _plinth_mat
	plinth.visible = false
	holder.add_child(plinth)

	var wall := MeshInstance3D.new()
	wall.name = "WallBack"
	wall.mesh = _wall_mesh
	wall.material_override = _wall_mat
	wall.visible = false
	holder.add_child(wall)

	var cam := Camera3D.new()
	cam.fov = 34.0
	cam.near = 0.05
	cam.far = 40.0
	stage.add_child(cam)
	cam.current = true

	return {
		"vp": vp,
		"stage": stage,
		"holder": holder,
		"cam": cam,
		"plinth": plinth,
		"wall": wall,
	}
