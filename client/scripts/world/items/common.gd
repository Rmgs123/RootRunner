extends RefCounted
## Общая палитра, очистка чужих подписей, состояния, кэш мешей и общие материалы предметов комнаты.

const Kit := preload("res://scripts/world/mesh_kit.gd")
const Fit := preload("res://scripts/world/fit.gd")
const STATUS_SHADER := preload("res://shaders/status.gdshader")
const HOLOGRAM_SHADER := preload("res://shaders/hologram.gdshader")

# Палитра готовых комнат (Home, вестибюль, комната проекта): дерево, тёмный металл, тёплый свет.
const OAK := Color(0.52, 0.39, 0.26)
const WALNUT := Color(0.38, 0.27, 0.18)
const STEEL := Color(0.18, 0.19, 0.205)
const DARK := Color(0.11, 0.118, 0.13)
const INK := Color(0.045, 0.050, 0.058)
const ALUMINUM := Color(0.58, 0.60, 0.63)
const BRASS := Color(0.72, 0.50, 0.26)
const COPPER := Color(0.68, 0.40, 0.22)
const TEAL := Color(0.11, 0.34, 0.37)
const SLATE := Color(0.24, 0.28, 0.33)
const ORANGE := Color(0.84, 0.40, 0.11)
const CRIMSON := Color(0.68, 0.14, 0.12)
const CREAM := Color(0.80, 0.75, 0.66)
const WARM := Color(1.0, 0.86, 0.66)
const CLAY := Color(0.58, 0.36, 0.25)
const SOIL := Color(0.16, 0.11, 0.08)
const LEAVES := [
	Color(0.18, 0.38, 0.16),
	Color(0.26, 0.47, 0.19),
	Color(0.35, 0.54, 0.22),
]

const STATE_UNKNOWN := "unknown"
# Порядок ключей совпадает с индексами status.gdshader (см. rack.gd).
const STATE_ORDER := ["running", "stopped", "unknown", "failed", "restarting", "changing", "completed"]
const STATE_TEXT := {
	"running": "РАБОТАЕТ",
	"stopped": "ОСТАНОВЛЕНО",
	"unknown": "НЕТ ДАННЫХ",
	"failed": "СБОЙ",
	"restarting": "ПЕРЕЗАПУСК",
	"changing": "ПЕРЕХОД",
	"completed": "ЗАВЕРШЕНО",
}
const STATE_TONE := {
	"running": Color(0.35, 1.0, 0.66),
	"stopped": Color(1.0, 0.66, 0.28),
	"unknown": Color(0.74, 0.80, 0.92),
	"failed": Color(1.0, 0.32, 0.30),
	"restarting": Color(1.0, 0.79, 0.30),
	"changing": Color(0.38, 0.82, 1.0),
	"completed": Color(0.58, 0.90, 0.86),
}

static var _meshes := {}
static var _status_mat: ShaderMaterial
static var _holo_mat: ShaderMaterial
static var _cover_mat: StandardMaterial3D
static var _unit_box_mesh: ArrayMesh
static var _shadow_box_mesh: ArrayMesh


static func normalize_state(state: String) -> String:
	var s := clean(state).to_lower()
	return s if STATE_TEXT.has(s) else STATE_UNKNOWN


static func state_index(state: String) -> int:
	var idx := STATE_ORDER.find(normalize_state(state))
	return idx if idx >= 0 else 2


static func state_caption(state: String, fresh: bool) -> String:
	var norm := normalize_state(state)
	var word: String = STATE_TEXT[norm]
	return word if fresh else "УСТАРЕЛО · " + word


static func state_color(state: String, fresh: bool) -> Color:
	var norm := normalize_state(state)
	var tone: Color = STATE_TONE[norm]
	# Устаревшие показания приглушены по насыщенности, но сохраняют читаемый контраст с 2 м.
	return tone if fresh else tone.lerp(Color(0.68, 0.73, 0.80), 0.56).darkened(0.08)


static func level_color(part: float, fresh := true) -> Color:
	var tone: Color
	if is_nan(part) or is_inf(part) or part < 0.0:
		tone = Color(0.45, 0.52, 0.62)
	elif part >= 0.90:
		tone = Color(0.95, 0.26, 0.22)
	elif part >= 0.75:
		tone = Color(0.96, 0.64, 0.20)
	else:
		tone = Color(0.24, 0.78, 0.76)
	return tone if fresh else tone.lerp(Color(0.68, 0.73, 0.80), 0.56).darkened(0.08)


## Очищает чужой текст от ANSI-последовательностей, управляющих символов и знаков направления.
static func clean(value: Variant) -> String:
	if not value is String:
		return ""
	var src: String = value
	if src.is_empty():
		return ""
	var out := ""
	var i := 0
	var n := src.length()
	while i < n:
		var code := src.unicode_at(i)
		# ANSI ESC последовательности: CSI (ESC [ ... @..~) и OSC (ESC ] ... BEL/ST)
		if code == 0x1B:
			i += 1
			if i < n:
				var nxt := src.unicode_at(i)
				if nxt == 0x5B: # '['
					i += 1
					while i < n:
						var c2 := src.unicode_at(i)
						i += 1
						if c2 >= 0x40 and c2 <= 0x7E:
							break
				elif nxt == 0x5D: # ']'
					i += 1
					while i < n:
						var c2 := src.unicode_at(i)
						i += 1
						if c2 == 0x07:
							break
						if c2 == 0x1B and i < n and src.unicode_at(i) == 0x5C:
							i += 1
							break
				else:
					i += 1
			continue
		# Управляющие символы, C1, невидимые BiDi-маркеры и BOM.
		if code < 0x20 or (code >= 0x7F and code <= 0x9F):
			if code == 0x09 or code == 0x0A or code == 0x0D:
				out += " "
			i += 1
			continue
		if code in [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0xFEFF]:
			i += 1
			continue
		out += src.substr(i, 1)
		i += 1
	return out.strip_edges()


static func status_material() -> ShaderMaterial:
	if _status_mat == null:
		_status_mat = ShaderMaterial.new()
		_status_mat.shader = STATUS_SHADER
	return _status_mat


static func hologram_material() -> ShaderMaterial:
	if _holo_mat == null:
		_holo_mat = ShaderMaterial.new()
		_holo_mat.shader = HOLOGRAM_SHADER
	return _holo_mat


static func cover_material() -> StandardMaterial3D:
	if _cover_mat == null:
		_cover_mat = StandardMaterial3D.new()
		_cover_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_cover_mat.albedo_color = Color(0.76, 0.86, 0.94, 0.28)
		_cover_mat.roughness = 0.16
		_cover_mat.metallic = 0.08
		_cover_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return _cover_mat


## Кэш общих мешей: одинаковые предметы делят один и тот же ArrayMesh.
static func cached_mesh(key: String, builder: Callable) -> ArrayMesh:
	if not _meshes.has(key):
		var mesh: ArrayMesh = builder.call()
		_meshes[key] = mesh
	return _meshes[key]


static func mesh_node(node_name: String, mesh: Mesh, shadows := true) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = node_name
	node.mesh = mesh
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return node


## Простой единичный светящийся куб [0..1] по Y, [-0.5..0.5] по X и Z (цвет задаётся instance uniform accent).
static func unit_glow_bar() -> ArrayMesh:
	if _unit_box_mesh == null:
		var kit := Kit.new()
		kit.paint(Color.WHITE, 0.36, false, Kit.GLOW, 1.0).box(Vector3(0, 0.5, 0), Vector3(1.0, 1.0, 1.0), 0.0)
		_unit_box_mesh = kit.commit()
	return _unit_box_mesh


## Простой единичный куб [-0.5..0.5] для лёгкого отбрасывания теней (12 треуг., общий для всех шкафов/стоек).
static func unit_shadow_box() -> ArrayMesh:
	if _shadow_box_mesh == null:
		var kit := Kit.new()
		kit.paint(Color.BLACK, 1.0).box(Vector3.ZERO, Vector3.ONE, 0.0)
		_shadow_box_mesh = kit.commit()
	return _shadow_box_mesh


## Узел-заместитель тени (как в rack.gd): отбрасывает тень простым 12-треугольным коробом.
static func shadow_proxy(center: Vector3, size: Vector3) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = "Shadow"
	node.mesh = unit_shadow_box()
	node.position = center
	node.scale = size
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	return node


## Плоская лицевая грань, смотрящая в +Z.
static func front_quad(kit: Kit, center: Vector3, size: Vector2, uvs := []) -> void:
	var x := size.x * 0.5
	var y := size.y * 0.5
	kit.quad(
		center + Vector3(-x, -y, 0.0),
		center + Vector3(-x, y, 0.0),
		center + Vector3(x, y, 0.0),
		center + Vector3(x, -y, 0.0),
		Vector3.BACK,
		uvs
	)


## Прямоугольник со значком состояния (COLOR.r = 1, UV [-1..1]), лицом в +Z.
static func status_icon_quad(kit: Kit, center: Vector3, half: float) -> void:
	kit.paint(Color.WHITE)
	front_quad(kit, center, Vector2(half * 2.0, half * 2.0), [
		Vector2(-1.0, -1.0),
		Vector2(-1.0, 1.0),
		Vector2(1.0, 1.0),
		Vector2(1.0, -1.0),
	])


## Полоса состояния (COLOR.r = 0, UV.y в метрах вдоль полосы), лицом в +Z.
static func status_bar_quad(kit: Kit, center: Vector3, size: Vector2) -> void:
	kit.paint(Color.BLACK)
	front_quad(kit, center, size, [
		Vector2(0.0, 0.0),
		Vector2(0.0, size.y),
		Vector2(size.x, size.y),
		Vector2(size.x, 0.0),
	])


## Создаёт чёткую MSDF-надпись (лицом в +Z). Надписи стоят на тёмной матовой подложке,
## поэтому контур не нужен (экономит второй проход отрисовки на каждый Label3D, как в rack.gd).
static func make_label(node_name: String, text: String, font_size: int, color: Color, pixel_size := 0.00085, align := HORIZONTAL_ALIGNMENT_CENTER, seen_from := 12.0) -> Label3D:
	var label := Label3D.new()
	label.name = node_name
	label.text = clean(text)
	label.font_size = font_size
	label.pixel_size = pixel_size
	label.outline_size = 0
	label.modulate = color
	label.double_sided = false
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Fit.sharp(label)
	label.visibility_range_end = seen_from
	return label


## Дальность показа Label3D по уровню графики (с 2 м надписи всегда видны на любом уровне).
static func label_range(base_range: float, settings: Dictionary) -> float:
	var near := float(settings.get("near", 9.0))
	if near >= 8.5:
		return base_range
	if base_range <= 7.5:
		return minf(base_range, 3.4 if near <= 4.5 else 4.6)
	return minf(base_range, 4.6 if near <= 4.5 else 6.2)


## Безопасно ставит чужой текст в Label3D с очисткой и вписыванием через Fit.line.
static func set_fitted_text(label: Label3D, raw_text: String, max_width: float) -> void:
	if label == null:
		return
	var text := clean(raw_text)
	Fit.line(label, text, max_width)


## Рамка занятого места для голограммы (на полу для напольных, на стене для настенных).
static func ghost_frame_mesh(key: String, box: AABB, on_wall: bool) -> ArrayMesh:
	return cached_mesh("ghost_frame/" + key, func() -> ArrayMesh:
		var kit := Kit.new()
		kit.paint(Color.WHITE, 0.5)
		var inset := 0.003
		if on_wall:
			var x0 := box.position.x + inset
			var x1 := box.end.x - inset
			var y0 := box.position.y + inset
			var y1 := box.end.y - inset
			var z := box.position.z + 0.005
			var t := clampf(minf(x1 - x0, y1 - y0) * 0.045, 0.014, 0.032)
			# Четыре стороны рамки на плоскости стены (лицом в +Z).
			front_quad(kit, Vector3((x0 + x1) * 0.5, y0 + t * 0.5, z), Vector2(x1 - x0, t))
			front_quad(kit, Vector3((x0 + x1) * 0.5, y1 - t * 0.5, z), Vector2(x1 - x0, t))
			front_quad(kit, Vector3(x0 + t * 0.5, (y0 + y1) * 0.5, z), Vector2(t, maxf(0.01, (y1 - y0) - t * 2.0)))
			front_quad(kit, Vector3(x1 - t * 0.5, (y0 + y1) * 0.5, z), Vector2(t, maxf(0.01, (y1 - y0) - t * 2.0)))
			# Угловые засечки для выразительного контура.
			var c_len := minf(0.14, minf(x1 - x0, y1 - y0) * 0.25)
			var ct := t * 1.35
			for sx: float in [-1.0, 1.0]:
				for sy: float in [-1.0, 1.0]:
					var cx := x1 - c_len * 0.5 if sx > 0.0 else x0 + c_len * 0.5
					var cy := y1 - ct * 0.5 if sy > 0.0 else y0 + ct * 0.5
					front_quad(kit, Vector3(cx, cy, z + 0.001), Vector2(c_len, ct))
		else:
			var x0 := box.position.x + inset
			var x1 := box.end.x - inset
			var z0 := box.position.z + inset
			var z1 := box.end.z - inset
			var y := box.position.y + 0.005
			var t := clampf(minf(x1 - x0, z1 - z0) * 0.055, 0.018, 0.038)
			# Четыре стороны рамки на полу (нормаль +Y).
			_floor_quad(kit, Vector3((x0 + x1) * 0.5, y, z0 + t * 0.5), Vector2(x1 - x0, t))
			_floor_quad(kit, Vector3((x0 + x1) * 0.5, y, z1 - t * 0.5), Vector2(x1 - x0, t))
			_floor_quad(kit, Vector3(x0 + t * 0.5, y, (z0 + z1) * 0.5), Vector2(t, maxf(0.01, (z1 - z0) - t * 2.0)))
			_floor_quad(kit, Vector3(x1 - t * 0.5, y, (z0 + z1) * 0.5), Vector2(t, maxf(0.01, (z1 - z0) - t * 2.0)))
			# Треугольная метка «лица» вдоль +Z внутри передней кромки.
			var arrow_w := minf(0.18, (x1 - x0) * 0.28)
			var arrow_d := minf(0.09, (z1 - z0) * 0.16)
			var tip_z := z1 - t - 0.012
			var base_z := maxf(z0 + t + 0.01, tip_z - arrow_d)
			var xm := (x0 + x1) * 0.5
			var a := kit._push(Vector3(xm - arrow_w * 0.5, y + 0.001, base_z), Vector3.UP, Vector2(0, 0))
			var b := kit._push(Vector3(xm + arrow_w * 0.5, y + 0.001, base_z), Vector3.UP, Vector2(1, 0))
			var c := kit._push(Vector3(xm, y + 0.001, tip_z), Vector3.UP, Vector2(0.5, 1))
			kit._tri(a, b, c)
		var mesh := kit.commit()
		mesh.surface_set_material(0, hologram_material())
		return mesh
	)


## Диагональное перечёркивание запрещённой рамки голограммы (лежит строго внутри footprint).
static func ghost_cross_mesh(key: String, box: AABB, on_wall: bool) -> ArrayMesh:
	return cached_mesh("ghost_cross/" + key, func() -> ArrayMesh:
		var kit := Kit.new()
		kit.paint(Color.WHITE, 0.5)
		var inset := 0.018
		if on_wall:
			var x0 := box.position.x + inset
			var x1 := box.end.x - inset
			var y0 := box.position.y + inset
			var y1 := box.end.y - inset
			var z := box.position.z + 0.007
			var half_w := clampf(minf(x1 - x0, y1 - y0) * 0.028, 0.010, 0.022)
			_wall_ribbon(kit, Vector2(x0, y0), Vector2(x1, y1), z, half_w)
			_wall_ribbon(kit, Vector2(x1, y0), Vector2(x0, y1), z + 0.001, half_w)
		else:
			var x0 := box.position.x + inset
			var x1 := box.end.x - inset
			var z0 := box.position.z + inset
			var z1 := box.end.z - inset
			var y := box.position.y + 0.007
			var half_w := clampf(minf(x1 - x0, z1 - z0) * 0.032, 0.012, 0.026)
			_floor_ribbon(kit, Vector2(x0, z0), Vector2(x1, z1), y, half_w)
			_floor_ribbon(kit, Vector2(x1, z0), Vector2(x0, z1), y + 0.001, half_w)
		var mesh := kit.commit()
		mesh.surface_set_material(0, hologram_material())
		return mesh
	)


static func _floor_quad(kit: Kit, center: Vector3, size: Vector2) -> void:
	var x := size.x * 0.5
	var z := size.y * 0.5
	kit.quad(
		center + Vector3(-x, 0.0, -z),
		center + Vector3(x, 0.0, -z),
		center + Vector3(x, 0.0, z),
		center + Vector3(-x, 0.0, z),
		Vector3.UP
	)


static func _floor_ribbon(kit: Kit, a: Vector2, b: Vector2, y: float, half_w: float) -> void:
	var d := b - a
	if d.length_squared() < 1e-6:
		return
	var dir := d.normalized()
	var perp := Vector2(-dir.y, dir.x) * half_w
	# Укорачиваем концы так, чтобы углы ленты не выходили за прямоугольник рамки.
	var trim := minf(d.length() * 0.2, half_w * 1.45)
	var p0 := a + dir * trim
	var p1 := b - dir * trim
	kit.quad(
		Vector3(p0.x - perp.x, y, p0.y - perp.y),
		Vector3(p0.x + perp.x, y, p0.y + perp.y),
		Vector3(p1.x + perp.x, y, p1.y + perp.y),
		Vector3(p1.x - perp.x, y, p1.y - perp.y),
		Vector3.UP
	)


static func _wall_ribbon(kit: Kit, a: Vector2, b: Vector2, z: float, half_w: float) -> void:
	var d := b - a
	if d.length_squared() < 1e-6:
		return
	var dir := d.normalized()
	var perp := Vector2(-dir.y, dir.x) * half_w
	var trim := minf(d.length() * 0.2, half_w * 1.45)
	var p0 := a + dir * trim
	var p1 := b - dir * trim
	kit.quad(
		Vector3(p0.x - perp.x, p0.y - perp.y, z),
		Vector3(p0.x + perp.x, p0.y + perp.y, z),
		Vector3(p1.x + perp.x, p1.y + perp.y, z),
		Vector3(p1.x - perp.x, p1.y - perp.y, z),
		Vector3.BACK
	)
