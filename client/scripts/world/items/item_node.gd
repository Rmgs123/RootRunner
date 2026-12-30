extends Node3D
## Базовый узел готового предмета комнаты сервера.
## Реализует договор: screens(), solids(), lever(), show_state(state, fresh), show_level(part).
## Ничего не отправляет на сервер; повторные show_state и show_level не пересоздают меши.

const Common := preload("res://scripts/world/items/common.gd")
const Graphics := preload("res://scripts/graphics.gd")

var item_kind := ""
var item_look := ""
var state := Common.STATE_UNKNOWN
var fresh := false
var level := -1.0

var _screens: Array[Dictionary] = []
var _solids: Array[AABB] = []
var _seats: Array[Dictionary] = []
var _lever: Node3D
var _state_cb: Callable
var _level_cb: Callable
var _target_cb: Callable
var _graphics_cb: Callable


func configure(kind: String, look: String, solid_boxes: Array[AABB], screen_slots: Array[Dictionary] = [], lever_node: Node3D = null, seat_slots: Array[Dictionary] = []) -> void:
	item_kind = kind
	item_look = look
	_solids = solid_boxes.duplicate()
	_screens = []
	for slot: Dictionary in screen_slots:
		_screens.append(slot.duplicate())
	_seats = []
	for slot: Dictionary in seat_slots:
		_seats.append(slot.duplicate())
	_lever = lever_node


func bind_handlers(on_state: Callable = Callable(), on_level: Callable = Callable(), on_target: Callable = Callable()) -> void:
	_state_cb = on_state
	_level_cb = on_level
	_target_cb = on_target


func bind_graphics(on_graphics: Callable) -> void:
	_graphics_cb = on_graphics
	if not is_in_group(Graphics.GROUP):
		add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)


func apply_graphics(settings: Dictionary) -> void:
	if _graphics_cb.is_valid():
		_graphics_cb.call(settings)


## Места для экранов: {at: Transform3D, size: Vector2, across: int}.
func screens() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for slot: Dictionary in _screens:
		out.append(slot.duplicate())
	return out


## Объёмы столкновений в локальных координатах предмета (все внутри footprint).
func solids() -> Array[AABB]:
	var out: Array[AABB] = []
	for box: AABB in _solids:
		out.append(box)
	return out


## Места для сидения (совместимо с room._seat и goods.gd). У не-сидячей мебели — пусто.
func seats() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for slot: Dictionary in _seats:
		out.append(slot.duplicate())
	return out


## Узел рубильника (с методом throw(to, part)) или null у остальных предметов.
func lever() -> Node3D:
	return _lever


## Обновляет индикаторы состояния и свежести без пересоздания мешей.
func show_state(value: String, is_fresh: bool) -> void:
	state = Common.normalize_state(value)
	fresh = is_fresh
	if _state_cb.is_valid():
		_state_cb.call(state, fresh)


## Обновляет внешний уровень заполнения (0…1; отрицательное или NaN — нет данных) без пересоздания мешей.
func show_level(part: float) -> void:
	if is_nan(part) or is_inf(part) or part < 0.0:
		level = -1.0
	else:
		level = clampf(part, 0.0, 1.0)
	if _level_cb.is_valid():
		_level_cb.call(level)


## Безопасно обновляет подпись цели/действия (если у предмета есть табличка).
func set_target(target_name: String, action_text := "") -> void:
	if _target_cb.is_valid():
		_target_cb.call(Common.clean(target_name), Common.clean(action_text))


## Совместимое имя метода для goods.gd: обновляет имя подключённого источника на табличке.
func show_name(text: String) -> void:
	set_target(text)


## Прокси для удобства, если throw вызовут на корне щита; основной интерфейс — lever().throw(...).
func throw(to: String, part: float) -> void:
	if _lever != null and _lever.has_method(&"throw"):
		_lever.call(&"throw", to, part)
