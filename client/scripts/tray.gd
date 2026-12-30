extends Node
## Значок RootRunner в области уведомлений Windows и скрытие главного окна в трей.
## Сам ничего не отключает и программу не завершает: только показывает состояние,
## скрывает/возвращает окно и отдаёт сигналы open_wanted, access_wanted, quit_wanted.
##
## Ограничение Godot 4.8 на Windows: движок запрещает скрывать главное окно через
## Window.visible = false (scene/main/window.cpp:1075) и делать его WINDOW_FLAG_POPUP
## (display_server_windows.cpp:3062). Без нативного вызова Win32 ShowWindow(hwnd, SW_HIDE)
## доступно только сворачивание (WINDOW_MODE_MINIMIZED), которое оставляет кнопку на панели задач.
## Поэтому hide_window()/show_window() принимают необязательные обработчики native_hide / native_show
## (мост Rust вызывает ShowWindow(SW_HIDE/SW_SHOW) по HWND из DisplayServer.window_get_native_handle).
## Отрисовка при этом останавливается средствами движка (RenderingServer.render_loop_enabled = false).

signal open_wanted
signal access_wanted
signal quit_wanted
signal update_wanted

const ICON_PATH := "res://icon.svg"

const ITEM_OPEN := 1
const ITEM_ACCESS := 2
const ITEM_STATUS := 3
const ITEM_QUIT := 4
const ITEM_UPDATE := 5

## Частота тиков _process в трее: хватает для опроса событий моста и MCP при почти нулевой нагрузке CPU.
const TRAY_FPS := 10
const TRAY_SLEEP_USEC := 50000

## Необязательные нативные обработчики скрытия/показа окна (из моста Rust по Win32 HWND):
##   native_hide.call(hwnd: int) -> bool
##   native_show.call(hwnd: int, maximized: bool) -> bool
var native_hide: Callable
var native_show: Callable

## Находится ли окно сейчас в трее.
var in_tray := false
## Использовалось ли нативное скрытие без кнопки на панели задач при последнем hide_window().
var used_native_hide := false

var _indicator: StatusIndicator
var _menu: PopupMenu
var _ready_done := false
var _state := {"servers": 0, "sessions": 0, "busy": false}
var _icon_key := ""
## Версия, до которой можно обновиться.
var _update := ""
var _icon_cache := {}
static var _svg_source := ""

## Сохранённая геометрия окна до сворачивания в трей.
var _saved := {}
var _last_windowed := {}
var _prev_max_fps := 0
var _prev_low_cpu := false
var _prev_low_sleep := 6900


func setup() -> void:
	if _ready_done:
		return
	_ready_done = true
	_build_menu()
	if DisplayServer.has_feature(DisplayServer.FEATURE_STATUS_INDICATOR):
		_indicator = StatusIndicator.new()
		_indicator.name = "TrayIndicator"
		_indicator.tooltip = "RootRunner — ИИ не подключён"
		# Не привязываем _indicator.menu напрямую: в Godot 4 при заполненном menu сигнал pressed
		# может не приходить, а на Windows правый клик завязан на Shell_NotifyIconGetRect
		# (который возвращает пустой прямоугольник, когда значок скрыт в меню переполнения «^»).
		# Обработка pressed гарантирует левый клик → open_wanted и правый → нативное меню в точке клика.
		_indicator.pressed.connect(_on_indicator_pressed)
		add_child(_indicator)
	_remember_window()
	show_state(_state)


func _build_menu() -> void:
	_menu = PopupMenu.new()
	_menu.name = "TrayMenu"
	_menu.prefer_native_menu = true
	_fill_menu()
	_menu.id_pressed.connect(_on_menu_id)
	add_child(_menu)


func _fill_menu() -> void:
	_menu.clear()
	_menu.add_item("Открыть RootRunner", ITEM_OPEN)
	if _update:
		_menu.add_item("Обновить до %s…" % _update, ITEM_UPDATE)
	_menu.add_item("Доступ ИИ…", ITEM_ACCESS)
	_menu.add_separator()
	_menu.add_item("ИИ не подключён", ITEM_STATUS)
	_menu.set_item_disabled(_menu.get_item_index(ITEM_STATUS), true)
	_menu.add_separator()
	_menu.add_item("Полностью выйти", ITEM_QUIT)


## Пустая версия убирает пункт.
func show_update(version: String) -> void:
	if version != _update:
		_update = version
		_fill_menu()
		show_state(_state)


## Обновляет строку состояния в меню, подсказку и значок. data: {servers, sessions, busy}.
func show_state(data: Dictionary) -> void:
	var servers := maxi(int(data.get("servers", 0)), 0)
	var sessions := maxi(int(data.get("sessions", 0)), 0)
	var busy := bool(data.get("busy", false)) and sessions > 0
	_state = {"servers": servers, "sessions": sessions, "busy": busy}
	if data.has("running"):
		_state.running = data.running

	var status_line := format_status(sessions, busy)
	var tip := format_tooltip(servers, sessions, busy)
	if not _state.get("running", true):
		status_line = "Шлюз ИИ не запущен"
		tip = "RootRunner — " + status_line

	if _menu != null:
		var idx := _menu.get_item_index(ITEM_STATUS)
		if idx >= 0:
			_menu.set_item_text(idx, status_line)
			_menu.set_item_disabled(idx, true)

	if _indicator != null:
		_indicator.tooltip = tip
		var px := target_icon_size()
		var key := "%d:%d:%d" % [px, int(sessions > 0), int(busy)]
		if key != _icon_key:
			_icon_key = key
			if not _icon_cache.has(key):
				var img := build_icon(px, sessions > 0, busy)
				_icon_cache[key] = ImageTexture.create_from_image(img)
			_indicator.icon = _icon_cache[key]


## Скрывает главное окно в трей и останавливает отрисовку.
## Возвращает true, если окно скрыто полностью без кнопки на панели задач (через native_hide).
func hide_window() -> bool:
	if in_tray:
		return used_native_hide
	_remember_window()
	# Освобождаем курсор, чтобы он не остался захваченным после ухода окна.
	if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_prev_max_fps = Engine.max_fps
	_prev_low_cpu = OS.low_processor_usage_mode
	_prev_low_sleep = OS.low_processor_usage_mode_sleep_usec

	in_tray = true
	used_native_hide = false

	# Останавливаем рендер до скрытия, чтобы видеокарта сразу перестала получать кадры.
	RenderingServer.render_loop_enabled = false
	OS.low_processor_usage_mode = true
	OS.low_processor_usage_mode_sleep_usec = TRAY_SLEEP_USEC
	Engine.max_fps = TRAY_FPS

	if _has_real_window():
		var hwnd := _main_hwnd()
		if native_hide.is_valid() and hwnd != 0:
			used_native_hide = bool(native_hide.call(hwnd))
		if not used_native_hide:
			# Лучший допустимый в чистом Godot 4.8 вариант без ошибки движка:
			# сворачивание (window_can_draw -> false), но кнопка на панели задач остаётся.
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MINIMIZED, 0)
	return used_native_hide


## Возвращает главное окно на прежний монитор, размер, положение и режим (обычный/развёрнутый).
func show_window() -> void:
	if not in_tray:
		if _has_real_window():
			if DisplayServer.window_get_mode(0) == DisplayServer.WINDOW_MODE_MINIMIZED:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED, 0)
			DisplayServer.window_move_to_foreground(0)
		return
	in_tray = false
	var was_native := used_native_hide
	used_native_hide = false

	OS.low_processor_usage_mode = _prev_low_cpu
	OS.low_processor_usage_mode_sleep_usec = _prev_low_sleep
	Engine.max_fps = _prev_max_fps
	RenderingServer.render_loop_enabled = true

	if not _has_real_window():
		return

	var target_screen := _clamped_screen(int(_saved.get("screen", 0)))
	var saved_mode := int(_saved.get("mode", DisplayServer.WINDOW_MODE_WINDOWED))
	if saved_mode == DisplayServer.WINDOW_MODE_MINIMIZED:
		saved_mode = DisplayServer.WINDOW_MODE_WINDOWED

	var hwnd := _main_hwnd()
	var shown_native := false
	if was_native and native_show.is_valid() and hwnd != 0:
		shown_native = bool(native_show.call(hwnd, saved_mode == DisplayServer.WINDOW_MODE_MAXIMIZED))

	if not shown_native:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED, 0)

	if saved_mode == DisplayServer.WINDOW_MODE_WINDOWED:
		var rect := _fit_window_rect(target_screen, _saved.get("pos", Vector2i(100, 100)), _saved.get("size", Vector2i(1600, 900)))
		DisplayServer.window_set_current_screen(target_screen, 0)
		DisplayServer.window_set_size(rect.size, 0)
		DisplayServer.window_set_position(rect.position, 0)
	else:
		# Если до разворачивания помним обычную геометрию — сначала убедимся, что окно на том же мониторе.
		if not _last_windowed.is_empty():
			var base_rect := _fit_window_rect(target_screen, _last_windowed.pos, _last_windowed.size)
			if not shown_native:
				DisplayServer.window_set_position(base_rect.position, 0)
				DisplayServer.window_set_size(base_rect.size, 0)
		DisplayServer.window_set_current_screen(target_screen, 0)
		DisplayServer.window_set_mode(saved_mode as DisplayServer.WindowMode, 0)

	DisplayServer.window_move_to_foreground(0)


## Возвращает снимок текущего состояния меню и подсказки (удобно для проверок и диагностики).
func menu_snapshot() -> Dictionary:
	var items: Array[Dictionary] = []
	if _menu != null:
		for i in _menu.item_count:
			items.append({
				"id": _menu.get_item_id(i),
				"text": _menu.get_item_text(i),
				"disabled": _menu.is_item_disabled(i),
				"separator": _menu.is_item_separator(i),
			})
	return {
		"in_tray": in_tray,
		"used_native_hide": used_native_hide,
		"has_indicator": _indicator != null,
		"tooltip": _indicator.tooltip if _indicator != null else format_tooltip(_state.servers, _state.sessions, _state.busy),
		"status_line": format_status(_state.sessions, _state.busy) if _state.get("running", true) else "Шлюз ИИ не запущен",
		"state": _state.duplicate(),
		"items": items,
		"saved_window": _saved.duplicate(),
	}


## Имитация нажатия на значок (также вызывается самим StatusIndicator.pressed).
func _on_indicator_pressed(mouse_button: int, mouse_position: Vector2i) -> void:
	if mouse_button == MOUSE_BUTTON_LEFT:
		open_wanted.emit()
	elif mouse_button == MOUSE_BUTTON_RIGHT:
		_open_menu_at(mouse_position)


func _open_menu_at(pos: Vector2i) -> void:
	if _menu == null:
		return
	_menu.popup(Rect2i(pos, Vector2i.ZERO))


func _on_menu_id(id: int) -> void:
	match id:
		ITEM_OPEN:
			open_wanted.emit()
		ITEM_ACCESS:
			access_wanted.emit()
		ITEM_QUIT:
			quit_wanted.emit()
		ITEM_UPDATE:
			update_wanted.emit()


func _remember_window() -> void:
	if not _has_real_window():
		return
	var mode := DisplayServer.window_get_mode(0)
	if mode == DisplayServer.WINDOW_MODE_MINIMIZED:
		return
	var screen := DisplayServer.window_get_current_screen(0)
	var pos := DisplayServer.window_get_position(0)
	var sz := DisplayServer.window_get_size(0)
	_saved = {"screen": screen, "mode": mode, "pos": pos, "size": sz}
	if mode == DisplayServer.WINDOW_MODE_WINDOWED:
		_last_windowed = {"screen": screen, "pos": pos, "size": sz}


func _has_real_window() -> bool:
	return DisplayServer.get_name() != "headless" and DisplayServer.get_screen_count() > 0


func _main_hwnd() -> int:
	if not _has_real_window():
		return 0
	return DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE, 0)


static func _clamped_screen(screen: int) -> int:
	var count := DisplayServer.get_screen_count()
	if count <= 0:
		return 0
	return clampi(screen, 0, count - 1)


## Гарантирует, что возвращаемое окно не окажется за пределами экрана, если монитор отключили.
static func _fit_window_rect(screen: int, pos: Vector2i, sz: Vector2i) -> Rect2i:
	var usable := DisplayServer.screen_get_usable_rect(screen)
	if usable.size.x <= 0 or usable.size.y <= 0:
		return Rect2i(pos, sz)
	var w := clampi(sz.x, 320, usable.size.x)
	var h := clampi(sz.y, 240, usable.size.y)
	var max_x := usable.position.x + maxi(usable.size.x - w, 0)
	var max_y := usable.position.y + maxi(usable.size.y - h, 0)
	var x := clampi(pos.x, usable.position.x, max_x)
	var y := clampi(pos.y, usable.position.y, max_y)
	return Rect2i(Vector2i(x, y), Vector2i(w, h))


## Размер значка под масштаб основного экрана Windows (16 / 24 / 32 точки).
static func target_icon_size() -> int:
	if DisplayServer.get_name() == "headless" or DisplayServer.get_screen_count() <= 0:
		return 32
	var scale := float(DisplayServer.screen_get_scale(0))
	if scale <= 1.1:
		return 16
	if scale <= 1.65:
		return 24
	return 32


## Строит чёткий значок трея нужного размера (16, 24 или 32) из client/icon.svg.
## Светлый тонкий кант вокруг тёмного поля делает значок различимым и на тёмной, и на светлой панели задач.
static func build_icon(pixel_size := 32, active := false, busy := false) -> Image:
	var px := clampi(pixel_size, 16, 64)
	if _svg_source.is_empty():
		_svg_source = FileAccess.get_file_as_string(ICON_PATH)
	var svg := _prepare_svg(_svg_source, px, active, busy)
	var img := Image.new()
	var err := img.load_svg_from_string(svg, float(px) / 256.0)
	if err != OK or img.is_empty():
		img = Image.create(px, px, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.06, 0.09, 0.13, 1.0))
	if img.get_width() != px or img.get_height() != px:
		img.resize(px, px, Image.INTERPOLATE_LANCZOS)
	return img


static func _prepare_svg(raw: String, px: int, active: bool, busy: bool) -> String:
	if raw.is_empty() or not raw.contains("</svg>"):
		return raw
	var s := raw
	# На 16 точках слегка утолщаем линии, чтобы арка, «>» и «_» не размывались.
	if px <= 16:
		s = s.replace('stroke-width="18"', 'stroke-width="23"')
	elif px <= 24:
		s = s.replace('stroke-width="18"', 'stroke-width="20"')
	# Кант вокруг тёмной подложки — чёткий край на тёмной панели Windows 10 и аккуратная рамка на светлой.
	var rim_w := 16 if px <= 16 else (12 if px <= 24 else 10)
	var inset := int(rim_w / 2)
	var side := 256 - rim_w
	var rx := maxi(52 - inset, 28)
	var extras := '<rect x="%d" y="%d" width="%d" height="%d" rx="%d" fill="none" stroke="#9ab8cc" stroke-opacity="0.72" stroke-width="%d"/>' % [inset, inset, side, side, rx, rim_w]
	# Индикатор активных подключений ИИ в правом нижнем углу (не перекрывает «>» и «_»).
	if active:
		var dot_fill := "#ffaa33" if busy else "#42e6a4"
		var r_out := 44 if px <= 16 else 38
		var r_in := 30 if px <= 16 else 26
		extras += '<circle cx="210" cy="210" r="%d" fill="#0b1016"/><circle cx="210" cy="210" r="%d" fill="%s"/>' % [r_out, r_in, dot_fill]
	return s.replace("</svg>", extras + "\n</svg>")


static func format_status(sessions: int, busy: bool) -> String:
	if sessions <= 0:
		return "ИИ не подключён"
	var text := "ИИ: %d %s" % [sessions, _plural_conn(sessions)]
	if busy:
		text += " · работает"
	return text


static func format_tooltip(servers: int, sessions: int, busy: bool) -> String:
	if sessions > 0:
		return "RootRunner — %s" % format_status(sessions, busy)
	if servers > 0:
		return "RootRunner — ИИ не подключён (разрешено серверов: %d)" % servers
	return "RootRunner — ИИ не подключён"


static func _plural_conn(n: int) -> String:
	var m100 := absi(n) % 100
	var m10 := absi(n) % 10
	if m100 >= 11 and m100 <= 14:
		return "подключений"
	if m10 == 1:
		return "подключение"
	if m10 >= 2 and m10 <= 4:
		return "подключения"
	return "подключений"


func _exit_tree() -> void:
	if in_tray:
		in_tray = false
		OS.low_processor_usage_mode = _prev_low_cpu
		OS.low_processor_usage_mode_sleep_usec = _prev_low_sleep
		Engine.max_fps = _prev_max_fps
		RenderingServer.render_loop_enabled = true
	if _indicator != null:
		_indicator.visible = false
	_icon_cache.clear()
