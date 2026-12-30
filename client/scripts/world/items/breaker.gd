extends RefCounted
## Электрический щит с крупным рубильником и защищённой кнопкой перезапуска под откидной крышкой.
## Главный предмет задания. Настенный: начало координат на стене в середине (z = 0), лицо смотрит в +Z.
## Сам щит ничего не отправляет на сервер — только отображает состояние, удержание рычага и перезапуск.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Common := preload("res://scripts/world/items/common.gd")
const ItemNode := preload("res://scripts/world/items/item_node.gd")

const FOOTPRINT := AABB(Vector3(-0.29, -0.42, 0.0), Vector3(0.58, 0.84, 0.28))
const CLEARANCE := AABB(Vector3(-0.32, -0.42, 0.28), Vector3(0.64, 0.84, 0.90))

const ANGLE_UP := -0.90     # Вверх: «работает» (~52°)
const ANGLE_MID := 0.0      # Нейтраль: «нет данных»
const ANGLE_DOWN := 0.90    # Вниз: «остановлено» (~52°)
const COVER_OPEN := -1.75   # Откидная крышка открыта вверх (~100°)
const BUTTON_PRESS := -0.016


## Узел рубильника, возвращаемый item.lever(). Управляет положением рычага, крышки и кнопки без пересоздания мешей.
class BreakerLever extends Node3D:
	var handle_pivot: Node3D
	var restart_cover: Node3D
	var restart_button: MeshInstance3D
	var progress_fill: MeshInstance3D
	var status_mesh: MeshInstance3D
	var body_mesh: MeshInstance3D
	var target_label: Label3D
	var action_label: Label3D
	var on_mark: Label3D
	var off_mark: Label3D

	var current_state := Common.STATE_UNKNOWN
	var is_fresh := false
	var target_name := "Не подключён"
	var custom_action := ""
	var rest_angle := ANGLE_MID
	var active_to := ""
	var active_part := 0.0

	func apply_state(st: String, fresh_flag: bool) -> void:
		current_state = Common.normalize_state(st)
		is_fresh = fresh_flag
		match current_state:
			"running":
				rest_angle = ANGLE_UP
			"stopped", "failed", "completed":
				rest_angle = ANGLE_DOWN
			_:
				rest_angle = ANGLE_MID
		if active_part <= 0.0:
			handle_pivot.rotation.x = rest_angle
		var tone := Common.state_color(current_state, is_fresh)
		status_mesh.set_instance_shader_parameter("state", Common.state_index(current_state))
		status_mesh.set_instance_shader_parameter("stale", 0.0 if is_fresh else 1.0)
		body_mesh.set_instance_shader_parameter("power", 1.0 if current_state == "running" else 0.0)
		body_mesh.set_instance_shader_parameter("fresh", 1.0 if is_fresh else 0.25)
		body_mesh.set_instance_shader_parameter("accent", tone)
		on_mark.modulate = Color(0.38, 0.98, 0.66) if current_state == "running" and is_fresh else Color(0.54, 0.60, 0.66)
		off_mark.modulate = Color(1.0, 0.66, 0.30) if current_state in ["stopped", "failed"] and is_fresh else Color(0.54, 0.60, 0.66)
		_refresh_text()

	func set_target(raw_name: String, raw_action := "") -> void:
		var clean_name := Common.clean(raw_name)
		target_name = clean_name if not clean_name.is_empty() else "Не подключён"
		custom_action = Common.clean(raw_action)
		Common.set_fitted_text(target_label, target_name, 0.37)
		_refresh_text()

	## Ставит рычаг (или крышку+кнопку перезапуска) в промежуточное положение 0…1.
	## При отпускании (возврате part к 0) всё возвращается на место. Ничего не отправляет на сервер.
	func throw(to: String, part: float) -> void:
		var t := 0.0 if (is_nan(part) or is_inf(part)) else clampf(part, 0.0, 1.0)
		var mode := _normalize_action(to)
		active_to = mode if t > 0.0 else ""
		active_part = t

		if mode == "restart":
			# Основной рычаг остаётся на месте; сначала откидывается защитная крышка, затем нажимается кнопка.
			handle_pivot.rotation.x = rest_angle
			var cover_t := clampf(t / 0.45, 0.0, 1.0)
			var cover_eased := cover_t * cover_t * (3.0 - 2.0 * cover_t)
			restart_cover.rotation.x = lerpf(0.0, COVER_OPEN, cover_eased)
			var btn_t := clampf((t - 0.40) / 0.60, 0.0, 1.0)
			restart_button.position.z = 0.156 + BUTTON_PRESS * btn_t
			var btn_tone := Color(1.0, 0.72, 0.20) if t >= 0.999 else Color(0.96, 0.48, 0.14).lerp(Color(1.0, 0.78, 0.24), btn_t)
			restart_button.set_instance_shader_parameter("accent", btn_tone if t > 0.0 else Color(0.76, 0.36, 0.12))
		else:
			# Защитная крышка и кнопка перезапуска закрыты и отпущены.
			restart_cover.rotation.x = 0.0
			restart_button.position.z = 0.156
			restart_button.set_instance_shader_parameter("accent", Color(0.76, 0.36, 0.12))
			if mode == "start":
				var from_a := rest_angle if absf(rest_angle - ANGLE_UP) > 0.05 else ANGLE_DOWN
				var eased := _detent_curve(t)
				handle_pivot.rotation.x = rest_angle if t <= 0.0 else lerpf(from_a, ANGLE_UP, eased)
			elif mode == "stop":
				var from_a := rest_angle if absf(rest_angle - ANGLE_DOWN) > 0.05 else ANGLE_UP
				var eased := _detent_curve(t)
				handle_pivot.rotation.x = rest_angle if t <= 0.0 else lerpf(from_a, ANGLE_DOWN, eased)
			else:
				handle_pivot.rotation.x = rest_angle

		# Полоса удержания на табличке.
		progress_fill.visible = t > 0.005
		if progress_fill.visible:
			var w := maxf(0.012, 0.42 * t)
			progress_fill.scale = Vector3(w, 0.011, 0.005)
			progress_fill.position.x = -0.21 + w * 0.5
			var bar_color := Color(0.35, 1.0, 0.66) if mode == "start" else (Color(1.0, 0.76, 0.24) if mode == "restart" else Color(1.0, 0.36, 0.26))
			progress_fill.set_instance_shader_parameter("accent", bar_color)
		_refresh_text()

	func _normalize_action(to: String) -> String:
		match Common.clean(to).to_lower():
			"start", "up", "on", "run", "running": return "start"
			"stop", "down", "off", "stopped": return "stop"
			"restart", "restarting", "reboot", "reset": return "restart"
			_: return ""

	## Небольшое механическое сопротивление в середине хода и чёткий щелчок у 1.0.
	func _detent_curve(t: float) -> float:
		return t * t * (3.0 - 2.0 * t)

	func _refresh_text() -> void:
		var line := ""
		var tone := Common.state_color(current_state, is_fresh)
		if active_part > 0.005 and not active_to.is_empty():
			var pct := roundi(active_part * 100.0)
			if active_to == "start":
				line = "ЗАПУСК · ГОТОВО" if active_part >= 0.999 else "↑ ЗАПУСТИТЬ · %d %%" % pct
				tone = Color(0.35, 1.0, 0.66)
			elif active_to == "stop":
				line = "ОСТАНОВКА · ГОТОВО" if active_part >= 0.999 else "↓ ОСТАНОВИТЬ · %d %%" % pct
				tone = Color(1.0, 0.44, 0.30)
			else:
				line = "ПЕРЕЗАПУСК · ГОТОВО" if active_part >= 0.999 else "↻ ПЕРЕЗАПУСК · %d %%" % pct
				tone = Color(1.0, 0.79, 0.30)
		elif not custom_action.is_empty():
			line = "%s · %s" % [Common.state_caption(current_state, is_fresh), custom_action]
		else:
			var hint := ""
			if current_state == "running":
				hint = " · ↓ СТОП"
			elif current_state in ["stopped", "failed", "completed"]:
				hint = " · ↑ ПУСК"
			line = Common.state_caption(current_state, is_fresh) + hint
		Common.set_fitted_text(action_label, line, 0.37)
		action_label.modulate = tone


static func footprint() -> AABB:
	return FOOTPRINT


static func clearance() -> AABB:
	return CLEARANCE


static func build() -> Node3D:
	var root := ItemNode.new()
	root.name = "BreakerWall"

	var body := Common.mesh_node("Shape", _mesh_body(), false)
	root.add_child(body)
	var status := Common.mesh_node("Status", _mesh_status(), false)
	root.add_child(status)

	var lever_node := BreakerLever.new()
	lever_node.name = "Lever"
	lever_node.body_mesh = body
	lever_node.status_mesh = status
	root.add_child(lever_node)

	# 1. Подвижный крупный рычаг-рубильник (слева-посередине).
	var handle_pivot := Node3D.new()
	handle_pivot.name = "HandlePivot"
	handle_pivot.position = Vector3(-0.060, -0.075, 0.132)
	lever_node.add_child(handle_pivot)
	handle_pivot.add_child(Common.mesh_node("Handle", _mesh_handle(), false))
	lever_node.handle_pivot = handle_pivot

	# 2. Защищённая кнопка перезапуска (справа-внизу) и откидная прозрачная крышка над ней.
	var restart_btn := Common.mesh_node("RestartButton", _mesh_restart_button(), false)
	restart_btn.position = Vector3(0.160, -0.075, 0.156)
	restart_btn.set_instance_shader_parameter("accent", Color(0.76, 0.36, 0.12))
	lever_node.add_child(restart_btn)
	lever_node.restart_button = restart_btn

	var cover_pivot := Node3D.new()
	cover_pivot.name = "RestartCover"
	cover_pivot.position = Vector3(0.160, -0.005, 0.136)
	lever_node.add_child(cover_pivot)
	cover_pivot.add_child(Common.mesh_node("CoverFrame", _mesh_cover_frame(), false))
	var cover_pane := Common.mesh_node("CoverGlass", _mesh_cover_glass(), false)
	cover_pane.material_override = Common.cover_material()
	cover_pivot.add_child(cover_pane)
	lever_node.restart_cover = cover_pivot

	# 3. Индикатор удержания (полоса внизу таблички).
	var progress := Common.mesh_node("ProgressFill", Common.unit_glow_bar(), false)
	progress.position = Vector3(-0.21, 0.150, 0.151)
	progress.scale = Vector3(0.01, 0.011, 0.005)
	progress.visible = false
	lever_node.add_child(progress)
	lever_node.progress_fill = progress

	# 4. Читаемая с двух метров табличка (цель + состояние/действие) и подписи у рычага и кнопки.
	var target_lbl := Common.make_label("TargetLabel", "Не подключён", 44, Color(0.96, 0.98, 1.0), 0.00090, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	target_lbl.position = Vector3(-0.156, 0.285, 0.152)
	Common.set_fitted_text(target_lbl, "Не подключён", 0.37)
	lever_node.add_child(target_lbl)
	lever_node.target_label = target_lbl

	var action_lbl := Common.make_label("ActionLabel", "НЕТ ДАННЫХ", 32, Common.STATE_TONE[Common.STATE_UNKNOWN], 0.00088, HORIZONTAL_ALIGNMENT_LEFT, 10.0)
	action_lbl.position = Vector3(-0.156, 0.218, 0.152)
	lever_node.add_child(action_lbl)
	lever_node.action_label = action_lbl

	var on_lbl := Common.make_label("OnMark", "ВКЛ", 28, Color(0.54, 0.60, 0.66), 0.00082, HORIZONTAL_ALIGNMENT_RIGHT, 7.0)
	on_lbl.position = Vector3(-0.145, 0.055, 0.144)
	lever_node.add_child(on_lbl)
	lever_node.on_mark = on_lbl

	var off_lbl := Common.make_label("OffMark", "СТОП", 28, Color(0.54, 0.60, 0.66), 0.00082, HORIZONTAL_ALIGNMENT_RIGHT, 7.0)
	off_lbl.position = Vector3(-0.145, -0.205, 0.144)
	lever_node.add_child(off_lbl)
	lever_node.off_mark = off_lbl

	var rst_lbl := Common.make_label("RestartMark", "ПЕРЕЗАПУСК", 22, Color(0.84, 0.87, 0.90), 0.00072, HORIZONTAL_ALIGNMENT_CENTER, 7.0)
	rst_lbl.position = Vector3(0.160, -0.190, 0.144)
	lever_node.add_child(rst_lbl)

	root.configure("breaker", "wall", [FOOTPRINT], [], lever_node)
	root.bind_handlers(
		func(st: String, fresh_flag: bool) -> void:
			lever_node.apply_state(st, fresh_flag),
		Callable(),
		func(t_name: String, t_action: String) -> void:
			lever_node.set_target(t_name, t_action)
	)
	root.show_state(Common.STATE_UNKNOWN, false)
	root.bind_graphics(func(s: Dictionary) -> void:
		var main_r := Common.label_range(10.0, s)
		var sub_r := Common.label_range(7.0, s)
		target_lbl.visibility_range_end = main_r
		action_lbl.visibility_range_end = main_r
		on_lbl.visibility_range_end = sub_r
		off_lbl.visibility_range_end = sub_r
		rst_lbl.visibility_range_end = sub_r
	)
	return root


static func _mesh_body() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/body", func() -> ArrayMesh:
		var kit := Kit.new()
		# Монтажная плита вплотную к стене z = 0 (0.58 × 0.84).
		kit.paint(Common.STEEL, 0.48, true).box(Vector3(0.0, 0.0, 0.009), Vector3(0.58, 0.84, 0.018), 0.004)
		# Четыре монтажных болта по углам.
		kit.paint(Common.ALUMINUM, 0.34, true)
		for sx: float in [-1.0, 1.0]:
			for sy: float in [-1.0, 1.0]:
				kit.cylinder(Vector3(sx * 0.258, sy * 0.388, 0.016), Vector3(sx * 0.258, sy * 0.388, 0.028), 0.011, 6)

		# Основной тяжёлый стальной корпус щита (z: 0.018 .. 0.136).
		kit.paint(Common.DARK, 0.44, true).box(Vector3(0.0, 0.0, 0.077), Vector3(0.52, 0.74, 0.118), 0.012)
		# Верхние и нижние кабельные вводы (сальники), в пределах y: [-0.42, +0.42].
		kit.paint(Common.STEEL, 0.40, true)
		for sx: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * 0.14, 0.365, 0.068), Vector3(sx * 0.14, 0.415, 0.068), 0.024, 10)
			kit.cylinder(Vector3(sx * 0.14, -0.415, 0.068), Vector3(sx * 0.14, -0.365, 0.068), 0.024, 10)
		kit.paint(Common.BRASS, 0.32, true)
		for sx: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * 0.14, 0.382, 0.068), Vector3(sx * 0.14, 0.396, 0.068), 0.030, 8)
			kit.cylinder(Vector3(sx * 0.14, -0.396, 0.068), Vector3(sx * 0.14, -0.382, 0.068), 0.030, 8)

		# Вентиляционные жалюзи по бокам корпуса.
		kit.paint(Common.STEEL * 0.8, 0.55, false, Kit.LOUVER)
		kit.box(Vector3(0.0, -0.305, 0.137), Vector3(0.42, 0.048, 0.006))

		# Верхняя рамка таблички (y: 0.140..0.340, z: 0.136..0.148).
		kit.paint(Common.STEEL, 0.42, true).box(Vector3(0.0, 0.240, 0.141), Vector3(0.47, 0.20, 0.012), 0.004)
		kit.paint(Color(0.016, 0.022, 0.030), 0.86).box(Vector3(0.0, 0.242, 0.146), Vector3(0.445, 0.175, 0.006))
		# Дорожка индикатора удержания внизу таблички.
		kit.paint(Color(0.07, 0.09, 0.11), 0.65).box(Vector3(0.0, 0.155, 0.149), Vector3(0.42, 0.012, 0.003))

		# Прорезь и защитные направляющие рычага-рубильника (x = -0.060, y = -0.075).
		kit.paint(Common.INK, 0.90).box(Vector3(-0.060, -0.075, 0.136), Vector3(0.056, 0.270, 0.008))
		kit.paint(Common.STEEL.lightened(0.08), 0.38, true)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(-0.060 + sx * 0.042, -0.075, 0.142), Vector3(0.018, 0.285, 0.016))
		# Верхний и нижний механические упоры-фиксаторы хода.
		kit.paint(Color(0.18, 0.52, 0.34), 0.55).box(Vector3(-0.060, 0.070, 0.141), Vector3(0.102, 0.016, 0.010))
		kit.paint(Common.ORANGE * 0.85, 0.55).box(Vector3(-0.060, -0.220, 0.141), Vector3(0.102, 0.016, 0.010))

		# Разделительное ребро между основным рычагом и зоной перезапуска.
		kit.paint(Common.STEEL, 0.42, true).box(Vector3(0.062, -0.075, 0.144), Vector3(0.016, 0.305, 0.020))

		# Защитная зона кнопки перезапуска (x = +0.160, y = -0.075).
		kit.paint(Common.ORANGE * 0.78, 0.55).box(Vector3(0.160, -0.075, 0.138), Vector3(0.132, 0.146, 0.006))
		kit.paint(Common.DARK, 0.55).box(Vector3(0.160, -0.075, 0.141), Vector3(0.114, 0.128, 0.006))
		# Стальной колодец вокруг кнопки (защита от случайного касания).
		kit.paint(Common.ALUMINUM * 0.72, 0.36, true).cylinder(Vector3(0.160, -0.075, 0.142), Vector3(0.160, -0.075, 0.158), 0.045, 14)
		kit.paint(Common.INK, 0.85).cylinder(Vector3(0.160, -0.075, 0.144), Vector3(0.160, -0.075, 0.159), 0.038, 12)
		# Петля крышки сверху.
		kit.paint(Common.STEEL, 0.38, true).cylinder(Vector3(0.115, -0.005, 0.140), Vector3(0.205, -0.005, 0.140), 0.008, 8)

		# Заземляющая медная клемма и декоративная дубовая накладка снизу.
		kit.paint(Common.OAK, 0.50).box(Vector3(0.0, -0.352, 0.138), Vector3(0.46, 0.020, 0.008))
		kit.paint(Common.COPPER, 0.32, true).cylinder(Vector3(0.215, -0.305, 0.136), Vector3(0.215, -0.305, 0.152), 0.011, 8)
		return kit.commit()
	)


static func _mesh_status() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/status", func() -> ArrayMesh:
		var kit := Kit.new()
		# Крупный значок состояния слева на верхней табличке (+Z) и вертикальная полоса слева на корпусе.
		Common.status_icon_quad(kit, Vector3(-0.196, 0.252, 0.152), 0.020)
		Common.status_bar_quad(kit, Vector3(-0.244, 0.0, 0.139), Vector2(0.014, 0.68))
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.status_material())
		return mesh
	)


## Крупная рукоятка рубильника (в локальных координатах HandlePivot, направлена вдоль +Z).
static func _mesh_handle() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/handle", func() -> ArrayMesh:
		var kit := Kit.new()
		# Мощная ось и ступица.
		kit.paint(Common.STEEL, 0.36, true).cylinder(Vector3(-0.040, 0.0, 0.0), Vector3(0.040, 0.0, 0.0), 0.022, 10)
		# Две кованые стальные тяги вперёд по +Z.
		kit.paint(Common.ALUMINUM * 0.72, 0.34, true)
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * 0.026, 0.0, 0.056), Vector3(0.013, 0.026, 0.106))
		# Поперечная перемычка и массивная Т-образная рукоятка (ширина 0.172, z_center = 0.108, r = 0.021).
		kit.paint(Common.CRIMSON, 0.42).cylinder(Vector3(-0.082, 0.0, 0.108), Vector3(0.082, 0.0, 0.108), 0.021, 14)
		# Латунные торцы и рифлёные тёмные кольца хвата.
		kit.paint(Common.BRASS, 0.30, true)
		for sx: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * 0.080, 0.0, 0.108), Vector3(sx * 0.090, 0.0, 0.108), 0.022, 10)
		kit.paint(Common.DARK, 0.55)
		for gx: float in [-0.052, -0.026, 0.026, 0.052]:
			kit.cylinder(Vector3(gx - 0.004, 0.0, 0.108), Vector3(gx + 0.004, 0.0, 0.108), 0.0222, 10)
		return kit.commit()
	)


static func _mesh_restart_button() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/restart_btn", func() -> ArrayMesh:
		var kit := Kit.new()
		# Шток и выпуклая светящаяся кнопка (цвет управляется accent).
		kit.paint(Common.DARK, 0.45, true).cylinder(Vector3(0.0, 0.0, -0.018), Vector3(0.0, 0.0, 0.004), 0.024, 10)
		kit.paint(Color.WHITE, 0.42, false, Kit.GLOW, 1.0).cylinder(Vector3(0.0, 0.0, 0.002), Vector3(0.0, 0.0, 0.016), 0.032, 14)
		kit.paint(Color.WHITE, 0.25, false, Kit.PLAIN, 0.90).cylinder(Vector3(0.0, 0.0, 0.014), Vector3(0.0, 0.0, 0.019), 0.027, 14)
		return kit.commit()
	)


## Рамка откидной защитной крышки (в координатах RestartCover: шарнир в (0, 0, 0), свисает вниз до y = -0.136).
static func _mesh_cover_frame() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/cover_frame", func() -> ArrayMesh:
		var kit := Kit.new()
		var w := 0.122
		var h := 0.128
		var d := 0.040
		# Тонкие стальные боковые и верхняя/нижняя кромки крышки.
		kit.paint(Common.DARK, 0.42, true)
		kit.box(Vector3(0.0, -0.006, d * 0.5), Vector3(w, 0.012, d))
		kit.box(Vector3(0.0, -h + 0.006, d * 0.5), Vector3(w, 0.012, d))
		for sx: float in [-1.0, 1.0]:
			kit.box(Vector3(sx * (w * 0.5 - 0.005), -h * 0.5, d * 0.5), Vector3(0.010, h, d))
		# Яркий язычок снизу крышки, за который её откидывают.
		kit.paint(Common.ORANGE, 0.45).box(Vector3(0.0, -h + 0.005, d + 0.005), Vector3(0.056, 0.014, 0.012))
		return kit.commit()
	)


static func _mesh_cover_glass() -> ArrayMesh:
	return Common.cached_mesh("breaker/wall/cover_glass", func() -> ArrayMesh:
		var kit := Kit.new()
		kit.paint(Color.WHITE, 0.15)
		Common.front_quad(kit, Vector3(0.0, -0.064, 0.039), Vector2(0.104, 0.108))
		var mesh := kit.commit()
		mesh.surface_set_material(0, Common.cover_material())
		return mesh
	)
