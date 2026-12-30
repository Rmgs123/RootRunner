extends Node3D
## Экран любого размера: телевизор, монитор на стене или на столе. Начало координат — середина стекла, лицо +Z.
## Рисует источник только после его изменения и только пока экран в кадре.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Page := preload("res://scripts/page.gd")
const Feeds := preload("res://scripts/feeds.gd")
const Graphics := preload("res://scripts/graphics.gd")
const SCREEN := preload("res://shaders/screen.gdshader")
const SHRINK := preload("res://shaders/shrink.gdshader")

var id := ""
var size := Vector2.ONE
## Сколько раз содержимое нарисовано заново. Нужно проверкам.
var drawn := 0

var _feeds: Feeds
var _page := Page.new()
var _view := SubViewport.new()
var _tiny := SubViewport.new()
var _panel := MeshInstance3D.new()
var _dirty := true
## Сколько секунд до следующего кадра этого экрана.
var _rest := 0.0

## Кадр, в котором уже перерисован какой-нибудь терминал: за кадр меняется один.
static var _busy := -1
## Остальные экраны после общего обновления показаний перерисовываются по несколько за кадр.
const PER_FRAME := 3
static var _frame := -1
static var _count := 0


## across — точек по ширине, columns — знаков в строке терминала, rim — ширина рамки.
func setup(name_id: String, area: Vector2, across: int, columns: int, rim := 0.02) -> void:
	id = name_id
	size = area
	var pixels := Vector2i(across, roundi(across * area.y / area.x / 8.0) * 8)
	_tiny.size = pixels / 8
	_view.size = pixels
	for view: SubViewport in [_view, _tiny]:
		view.disable_3d = true
		view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_tiny)
	# Вложенное изображение готовится раньше внешнего, поэтому копия берётся с того же кадра.
	_tiny.add_child(_view)
	_view.size_2d_override = pixels
	_view.size_2d_override_stretch = true
	add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)
	_page.columns = columns
	_page.size = pixels
	_view.add_child(_page)
	var copy := TextureRect.new()
	copy.texture = _view.get_texture()
	copy.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	copy.size = _tiny.size
	copy.material = ShaderMaterial.new()
	copy.material.shader = SHRINK
	_tiny.add_child(copy)

	var kit := Kit.new()
	kit.paint(Color(0.055, 0.060, 0.068), 0.45).box(Vector3(0, 0, -0.026), Vector3(area.x + rim * 2.0, area.y + rim * 2.0, 0.05), 0.008)
	var shell := kit.instance("Case")
	shell.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(shell)
	var quad := QuadMesh.new()
	quad.size = area
	_panel.name = "Screen"
	_panel.mesh = quad
	_panel.position.z = 0.0012
	_panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var glass := ShaderMaterial.new()
	glass.shader = SCREEN
	glass.set_shader_parameter("page", _view.get_texture())
	glass.set_shader_parameter("tiny", _tiny.get_texture())
	_panel.material_override = glass
	add_child(_panel)


## На лёгком уровне картинка экрана занимает меньше видеопамяти, раскладка на ней прежняя.
func apply_graphics(settings: Dictionary) -> void:
	var pixels := Vector2i(Vector2(_view.size_2d_override) * settings.screens)
	if pixels != _view.size:
		_view.size = pixels
		_dirty = true


func bind(feeds: Feeds) -> void:
	if feeds == _feeds and not _page.note:
		return
	_leave()
	_feeds = feeds
	_page.feeds = feeds
	_page.note = {}
	feeds.changed.connect(_on_feed)
	feeds.arranged.connect(refresh)
	refresh()


## Экран дома переходит от одного сервера к другому, прежний он больше не слушает.
func _leave() -> void:
	if _feeds:
		_feeds.changed.disconnect(_on_feed)
		_feeds.arranged.disconnect(refresh)
	_feeds = null
	_page.feeds = null
	_page.feed = ""


func _on_feed(feed: String) -> void:
	if feed == _page.feed:
		_dirty = true


## Сведения или раскладка изменились.
func refresh() -> void:
	_page.feed = _feeds.on(id)
	_dirty = true


func feed() -> String:
	return _page.feed


## Надпись без источника: экран дома показывает список серверов.
func write(title: String, rows: Array) -> void:
	_leave()
	_page.note = {"title": title, "rows": rows}
	_dirty = true


func _process(dt: float) -> void:
	_rest -= dt
	if not _dirty or _rest > 0.0:
		return
	var now := Engine.get_process_frames()
	var running := drawn > 0 and _feeds != null and _feeds.terminal(_page.feed) != null
	if running and _busy == now:
		return
	if _frame != now:
		_frame = now
		_count = 0
	if drawn > 0 and not running and _count >= PER_FRAME:
		return
	var camera := get_viewport().get_camera_3d()
	if camera and not _seen(camera):
		return
	if running:
		_busy = now
	elif drawn > 0:
		_count += 1
	# Бегущий вывод терминала дальний экран обновляет реже: разницы не видно, а кадр легче.
	_rest = 0.12 if camera and _nearest(to_local(camera.global_position)) > maxf(size.x, size.y) * 2.5 else 0.03
	_dirty = false
	drawn += 1
	_page.queue_redraw()
	_view.render_target_update_mode = SubViewport.UPDATE_ONCE
	_tiny.render_target_update_mode = SubViewport.UPDATE_ONCE


func _seen(camera: Camera3D) -> bool:
	if to_local(camera.global_position).z <= 0.0:
		return false
	if camera.is_position_in_frustum(global_position):
		return true
	# Большой экран виден и тогда, когда его середина за краем кадра.
	var near := _nearest(to_local(camera.global_position))
	for plane in camera.get_frustum():
		if plane.distance_to(global_position) > size.length() * 0.5:
			return false
	return near < 60.0


func _nearest(at: Vector3) -> float:
	return at.distance_to(Vector3(clampf(at.x, -size.x * 0.5, size.x * 0.5), clampf(at.y, -size.y * 0.5, size.y * 0.5), 0.0))


## С какого расстояния экран можно открыть: маленький — в шаге, телевизор — через ползала.
func reach() -> float:
	return 1.5 + maxf(size.x, size.y) * 1.1


## Расстояние по взгляду до стекла. INF — взгляд мимо или игрок слишком далеко.
func aim(from: Vector3, direction: Vector3, body: Vector3) -> float:
	var a := to_local(from)
	var d := global_basis.inverse() * direction
	if a.z <= 0.0 or d.z > -0.05 or _nearest(to_local(body)) > reach():
		return INF
	var hit := a - d * (a.z / d.z)
	return -a.z / d.z if absf(hit.x) < size.x * 0.5 + 0.06 and absf(hit.y) < size.y * 0.5 + 0.06 else INF
