extends Node
## Окно и подключения ИИ принадлежат программе. Мир и личные сеансы живут до сворачивания.
const Main := preload("res://scripts/main.gd")
const Core := preload("res://scripts/core.gd")
const Tray := preload("res://scripts/tray.gd")
const Leave := preload("res://scripts/leave_panel.gd")
const Scene := preload("res://scenes/main.tscn")
const Updater := preload("res://scripts/updater.gd")
const Update := preload("res://scripts/update_panel.gd")
## Первая проверка обновлений после запуска и повтор, мс.
const UPDATE_FIRST := 4000
const UPDATE_AGAIN := 12 * 3600 * 1000

var desktop := DisplayServer.get_name() != "headless"
var data := Main._folder()
var demo := "--demo" in OS.get_cmdline_user_args()
var core := Core.new()
var tray: Tray
var main: Main
var settings := ConfigFile.new()
var _path := ""
var _next := 0
var _moving := false
var _return := false
var _access := false
var _watch := {}
var _waiting := false
var _quitting := false
var _ask_quit := false
var updater := Updater.new()
var _update_at := UPDATE_FIRST
var _update_said := false


func _ready() -> void:
	if not desktop:
		main = Scene.instantiate()
		main.demo = demo
		main.data = data
		add_child(main)
		return
	get_tree().auto_accept_quit = false
	data = ProjectSettings.globalize_path(data).simplify_path()
	core.open(demo, data, true)
	if core.duplicate_instance:
		get_tree().quit()
		return
	_path = data.path_join("tray-demo.cfg" if demo else "tray.cfg")
	settings.load(_path)
	tray = Tray.new()
	if core.native:
		tray.native_hide = Callable(core.native, "native_hide")
		tray.native_show = Callable(core.native, "native_show")
	add_child(tray)
	tray.setup()
	tray.open_wanted.connect(restore)
	tray.access_wanted.connect(restore.bind(true))
	tray.quit_wanted.connect(request_close.bind(true))
	tray.update_wanted.connect(func() -> void:
		restore()
		show_update())
	add_child(updater)
	updater.setup(core.api.release(), data.path_join("updates"))
	updater.changed.connect(_update_news)
	_create(false)


func _create(home: bool) -> void:
	main = Scene.instantiate()
	main.managed = true
	main.core = core
	main.demo = demo
	main.data = data
	if home:
		main.first = Main.HANGAR
	add_child(main)
	var hud := main.hud
	hud.leave.chosen.connect(_chosen)
	hud.access.allow_wanted.connect(func(id: String, on: bool) -> void: _change(id, "allow" if on else "revoke"))
	hud.access.about_wanted.connect(func(id: String, about: String) -> void: _change(id, "about", about))
	hud.access.close_sessions_wanted.connect(func(id: String) -> void: _change(id, "disconnect"))
	hud.inventory.access.visible = core.live
	hud.inventory.cross.get_parent().visible = _can_hide()
	hud.inventory.opened.connect(func(item: String) -> void:
		if item == "access":
			show_access())
	hud.inventory.close_mode.connect(_toggle)
	hud.inventory.opened.connect(func(item: String) -> void:
		if item == "update":
			show_update())
	hud.inventory.auto_update.connect(func() -> void: _keep("updates", "auto", not _auto_update()))
	hud.update.check_wanted.connect(updater.check)
	hud.update.download_wanted.connect(updater.download)
	hud.update.cancel_wanted.connect(updater.cancel)
	hud.update.install_wanted.connect(_install)
	hud.update.page_wanted.connect(func() -> void: OS.shell_open(updater.page()))
	hud.inventory.updates.visible = core.live
	_mode()
	if core.live:
		hud.form.access_wanted.connect(show_access)
	_update()


func _can_hide() -> bool:
	return tray._indicator != null or DisplayServer.get_name() == "headless"


func _mode() -> void:
	main.hud.inventory.cross.text = "Крестик: в трей" if settings.get_value("window", "tray", true) else "Крестик: выйти"
	main.hud.inventory.show_updates(updater.version, _auto_update())


func _toggle() -> void:
	_keep("window", "tray", not settings.get_value("window", "tray", true))


func _keep(section: String, key: String, value: Variant) -> void:
	settings.set_value(section, key, value)
	if settings.save(_path) != OK:
		main.hud.say("Не удалось сохранить настройку. Она действует до выхода.")
	_mode()


func _auto_update() -> bool:
	return settings.get_value("updates", "auto", true)


## Окно обновления. Если о новой версии ещё не известно, сначала спрашивает GitHub.
func show_update(unasked := false) -> void:
	if main == null or main.hud.leave.visible or _moving:
		return
	if not updater.offered() and not updater.busy():
		updater.check()
	main.hud.update.show_update(updater, _about(), unasked)


func _update_news() -> void:
	tray.show_update(updater.version)
	if main == null:
		return
	_mode()
	if not main.hud.update.visible:
		return
	var about := _about()
	main.hud.update.update(about)
	# Согласие уже дано кнопкой «Обновить». Ещё раз спрашиваем, только если есть что терять.
	if updater.state == "ready" and not Update.losses(about):
		_install()


## Сам предлагает каждую версию один раз, дома и пока человек никуда не идёт. На сервере не отвлекает.
func _offer_update() -> void:
	if updater.state != "found" or settings.get_value("updates", "seen", "") == updater.version:
		return
	if main.place != main.HANGAR or main.hud.busy():
		return
	if not main.player.active:
		_keep("updates", "seen", updater.version)
		show_update(true)
	elif not _update_said:
		_update_said = true
		main.hud.say("Вышла RootRunner %s. Обновить: инвентарь, клавиша %s" % [updater.version, main.hud.Keys.name_of("inventory")], 5.0)


func _install() -> void:
	if _moving or _quitting or main == null:
		return
	# Установщик ждёт, пока программа закроется.
	if updater.launch():
		_finish(true)


func _state(details := false) -> Dictionary:
	var state := {"running": false, "servers": [] if details else 0, "sessions": 0, "busy": false}
	if core.live:
		var reply: Variant = core.api.ai_state(details)
		if reply is Dictionary:
			state = reply
	if details:
		var path := OS.get_executable_path().get_base_dir().path_join("rootrunner-connect.exe")
		state.connector = path if core.live and FileAccess.file_exists(path) else ""
		state.dir = data if data != ProjectSettings.globalize_path("user://").simplify_path() else ""
		if not core.live:
			state.problem = core.problem if core.problem else "В учебном режиме доступ ИИ отключён."
	return state


func show_access(id := "") -> void:
	if main == null or main.hud.leave.visible or _moving:
		return
	var state := _state(true)
	state.focus = id
	main.hud.access.show_access(state)


func _change(id: String, action: String, text := "") -> void:
	if not core.live:
		return
	var problem: String = core.api.ai_change(id, action, text)
	_update()
	if problem:
		main.hud.access.report_error(id, problem)


func _update() -> void:
	var state := _state()
	if state != tray._state:
		tray.show_state(state)
	if main and main.hud.access.visible:
		main.hud.access.update(_state(true))


func _process(_dt: float) -> void:
	if tray == null or _quitting:
		return
	if core.native and core.native.wake_requested():
		restore()
	if _moving:
		return
	if Time.get_ticks_msec() >= _next:
		_next = Time.get_ticks_msec() + 300
		_update()
		if core.live and _auto_update() and Time.get_ticks_msec() >= _update_at:
			_update_at = Time.get_ticks_msec() + UPDATE_AGAIN
			updater.check()
		if main:
			_offer_update()
			if main.hud.update.visible:
				main.hud.update.update(_about())
		if main and main.hud.leave.visible:
			var about := _about()
			if _waiting and about.copies.is_empty() and not about.failed:
				_finish(false)
			else:
				if about.failed:
					_waiting = false
				main.hud.leave.update(about)


## Не считаем исчезновение строки, байты или окончание передачи подтверждением записи на сервер.
static func copies(rows: Array, watch: Dictionary) -> Dictionary:
	var pending := []
	var missing := watch.duplicate()
	var failed := false
	for item: Dictionary in rows:
		missing.erase(item.id)
		if item.active or item.busy or item.stuck > 0:
			watch[item.id] = true
			pending.append({"name": item.from + " → " + item.to, "server": item.get("to_user", ""), "done": item.done, "total": item.total})
		if watch.has(item.id):
			failed = failed or item.failed > 0 or item.cancelled > 0 or item.stuck > 0 or item.uncertain > 0
			if not item.active and not item.busy:
				failed = failed or item.ready != item.count
	return {"copies": pending, "failed": failed or not missing.is_empty()}


func _about() -> Dictionary:
	var about := copies(core.api.transfers() if core.live else [], _watch)
	about.merge(core.api.personal() if core.live else {"terminals": 0, "servers": 0})
	about.sessions = _state().sessions
	about.waiting = _waiting
	about.quitting = _ask_quit
	about.running = core.live and _state().running
	return about


func request_close(quit_all := false) -> void:
	if tray == null or _quitting or _moving:
		return
	if tray.in_tray:
		if quit_all:
			_quit()
		return
	if main.hud.leave.visible:
		return
	_watch.clear()
	_waiting = false
	_ask_quit = quit_all or not _can_hide() or not settings.get_value("window", "tray", true)
	var about := _about()
	if _ask_quit:
		if not Leave.needs_ask(about):
			_finish(true)
			return
	main.hud.leave.ask(about)


func _chosen(what: String) -> void:
	match what:
		"wait":
			_waiting = true
			var about := _about()
			if about.copies.is_empty() and not about.failed:
				_finish(false)
			else:
				main.hud.leave.ask(about)
		"tray", "quit":
			_finish(what == "quit")
		_:
			_waiting = false
			_watch.clear()


func _finish(quit_all: bool) -> void:
	if _moving:
		return
	_moving = true
	main.process_mode = Node.PROCESS_MODE_DISABLED
	_waiting = false
	var todo: Array = main.hud.farewell.unfinished()
	if todo:
		for item: Dictionary in todo:
			core.api.transfer_do(item.id, "cancel")
		var until: int = Time.get_ticks_msec() + main.hud.farewell.TIDY
		while not main.hud.farewell.unfinished().is_empty() and Time.get_ticks_msec() < until:
			await get_tree().process_frame
	# Не удаляем узлы внутри их обработчиков клавиш, нажатий и уведомлений окна.
	await get_tree().process_frame
	main.detach()
	main.free()
	main = null
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if quit_all or (core.live and not core.api.close_personal()):
		_quit()
		return
	if not core.live:
		core.api = Core.Demo.new()
		core.api.open(data)
	get_window().msaa_3d = Viewport.MSAA_DISABLED
	get_window().positional_shadow_atlas_size = 0
	if not settings.get_value("window", "hint", false):
		var hint := Label.new()
		hint.text = Leave.first_tray_hint()
		hint.add_theme_font_size_override("font_size", 22)
		hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
		hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
		add_child(hint)
		settings.set_value("window", "hint", true)
		settings.save(_path)
		await create_tween().tween_interval(1.7).finished
		hint.free()
	for i in 3:
		await get_tree().process_frame
	tray.hide_window()
	_moving = false
	if _return:
		restore(_access)
	else:
		_rest()


## Отдаёт Windows память движка. Второй раз — когда драйвер видеокарты закончил свои дела после скрытия.
func _rest() -> void:
	for pause: float in [0.3, 4.0]:
		await get_tree().create_timer(pause).timeout
		if not tray.in_tray or _moving or _quitting or core.native == null:
			return
		core.native.native_rest()


func restore(access := false) -> void:
	if _moving:
		_return = true
		_access = _access or access
		return
	_return = false
	_access = false
	tray.show_window()
	if main == null:
		_create(true)
	if access:
		show_access()


func _quit() -> void:
	_quitting = true
	if core.live:
		core.api.shutdown()
	get_tree().quit()


func _notification(what: int) -> void:
	if tray == null or _moving or tray.in_tray:
		return
	match what:
		NOTIFICATION_WM_CLOSE_REQUEST:
			request_close()
		NOTIFICATION_APPLICATION_FOCUS_OUT:
			Engine.max_fps = 20
		NOTIFICATION_APPLICATION_FOCUS_IN:
			Engine.max_fps = 0
			if core.live:
				core.api.refresh_profiles()
