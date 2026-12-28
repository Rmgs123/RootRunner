extends RefCounted
## Мягкая и столовая мебель. Лицом предмет смотрит вдоль −Z, начало координат — на полу под серединой.
## Рисунок, столкновения и места для сидения согласованы: комната вызывает _couch, _chairs и _pouf из room.gd.

const Kit := preload("res://scripts/world/mesh_kit.gd")

## Верх подушки, глубина дивана, ширина подлокотника, сдвиг и полуглубина места.
const COUCH_TOP := 0.45
const COUCH_DEEP := 0.86
const ARM := 0.15
const COUCH_SEAT := -0.187
const COUCH_HALF := 0.237
const CHAIR_TOP := 0.455
const POUF_TOP := 0.43
const WOOD := Color(0.46, 0.33, 0.21)


## Ширина места: в кресле просторнее, чем на диване.
static func place(count: int) -> float:
	return 0.60 if count == 1 else 0.66


static func couch_width(count: int) -> float:
	return place(count) * count + ARM * 2.0


## Диван на count мест, одно место — кресло. pillows — цвета подушек по краям.
static func couch(kit: Kit, at: Transform3D, count: int, cloth: Color, wood := WOOD, pillows := []) -> void:
	var wide := place(count)
	var inner := wide * count
	var width := couch_width(count)
	kit.at = at
	kit.paint(wood, 0.5)
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			kit.cylinder(Vector3(sx * (width * 0.5 - 0.09), 0, sz * 0.33), Vector3(sx * (width * 0.5 - 0.10), 0.125, sz * 0.32), 0.022, 12)
	kit.paint(cloth.darkened(0.16), 0.95)
	kit.soft(Vector3(0, 0.205, 0), Vector3(width, 0.17, COUCH_DEEP), 0.04)
	kit.soft(Vector3(0, 0.51, 0.365), Vector3(width - 0.02, 0.56, 0.13), 0.062)
	for s: float in [-1.0, 1.0]:
		kit.soft(Vector3(s * (inner + ARM) * 0.5, 0.41, -0.005), Vector3(ARM, 0.42, COUCH_DEEP - 0.03), 0.07)
	kit.paint(cloth, 0.95)
	for k in count:
		var x := (k - (count - 1) * 0.5) * wide
		kit.at = at
		kit.soft(Vector3(x, COUCH_TOP - 0.085, -0.075), Vector3(wide - 0.012, 0.17, 0.70), 0.06)
		kit.at = at * Transform3D(Basis(Vector3.RIGHT, 0.16), Vector3(x, 0.635, 0.19))
		kit.soft(Vector3.ZERO, Vector3(wide - 0.02, 0.40, 0.23), 0.10)
	for k in pillows.size():
		var s := -1.0 if k % 2 == 0 else 1.0
		kit.at = at * Transform3D(Basis(Vector3.UP, -s * 0.40) * Basis(Vector3.RIGHT, 0.34) * Basis(Vector3.BACK, s * 0.10), Vector3(s * (inner * 0.5 - 0.10), 0.60, 0.0))
		kit.paint(pillows[k], 0.95).soft(Vector3.ZERO, Vector3(0.32, 0.32, 0.11), 0.054)
	kit.at = Transform3D.IDENTITY


## Деревянный стул с мягким сиденьем.
static func chair(kit: Kit, cloth: Color, wood := WOOD) -> void:
	kit.paint(wood, 0.5)
	for s: float in [-1.0, 1.0]:
		kit.tube(PackedVector3Array([Vector3(s * 0.205, 0, -0.195), Vector3(s * 0.175, 0.42, -0.165)]), 0.0165, 10)
		kit.tube(PackedVector3Array([Vector3(s * 0.205, 0, 0.215), Vector3(s * 0.178, 0.42, 0.180), Vector3(s * 0.178, 0.86, 0.255)]), 0.0165, 10)
		kit.box(Vector3(s * 0.177, 0.395, 0.008), Vector3(0.022, 0.05, 0.33), 0.005)
	kit.box(Vector3(0, 0.395, -0.165), Vector3(0.33, 0.05, 0.022), 0.005)
	kit.box(Vector3(0, 0.395, 0.180), Vector3(0.33, 0.05, 0.022), 0.005)
	kit.paint(cloth, 0.93).soft(Vector3(0, CHAIR_TOP - 0.024, -0.005), Vector3(0.42, 0.048, 0.40), 0.022)
	# Спинка слегка откинута, как задние стойки.
	kit.at = Transform3D(Basis(Vector3.RIGHT, 0.169), Vector3(0, 0.745, 0.232))
	kit.soft(Vector3.ZERO, Vector3(0.37, 0.20, 0.034), 0.016)
	kit.at = Transform3D.IDENTITY


## Круглый стол на одной ноге. high — высота столешницы.
static func round_table(kit: Kit, at: Vector3, radius: float, high: float, wood: Color, steel: Color) -> void:
	kit.paint(wood, 0.5).cylinder(at + Vector3(0, high - 0.03, 0), at + Vector3(0, high, 0), radius, 48)
	kit.paint(steel, 0.45, true).cylinder(at + Vector3(0, 0.02, 0), at + Vector3(0, high - 0.03, 0), 0.036, 18)
	kit.cylinder(at, at + Vector3(0, 0.02, 0), radius * 0.55, 36)


## Пуф: мягкий валик с кантом на низкой подставке.
static func pouf(kit: Kit, at: Vector3, radius: float, cloth: Color, wood := WOOD) -> void:
	kit.paint(wood, 0.5).cylinder(at, at + Vector3(0, 0.05, 0), radius - 0.05, 36)
	kit.paint(cloth.darkened(0.16), 0.95).cylinder(at + Vector3(0, 0.05, 0), at + Vector3(0, POUF_TOP - 0.10, 0), radius - 0.012, 40)
	var high := POUF_TOP
	kit.paint(cloth, 0.95).turned(at, PackedVector2Array([Vector2(radius - 0.012, high - 0.115), Vector2(radius - 0.002, high - 0.105), Vector2(radius, high - 0.085), Vector2(radius, high - 0.055),
		Vector2(radius - 0.006, high - 0.032), Vector2(radius - 0.022, high - 0.014), Vector2(radius - 0.050, high - 0.004), Vector2(radius - 0.085, high)]))


## Чашка с блюдцем.
static func cup(kit: Kit, at: Vector3, color: Color) -> void:
	kit.paint(color, 0.35)
	kit.cylinder(at, at + Vector3(0, 0.008, 0), 0.068, 28)
	kit.cylinder(at + Vector3(0, 0.008, 0), at + Vector3(0, 0.068, 0), 0.036, 24)
	kit.tube(Kit.smooth([at + Vector3(0.034, 0.058, 0), at + Vector3(0.058, 0.052, 0), at + Vector3(0.056, 0.028, 0), at + Vector3(0.034, 0.020, 0)], 4), 0.0045, 7)
	kit.paint(Color(0.09, 0.045, 0.02), 0.15).cylinder(at + Vector3(0, 0.0681, 0), at + Vector3(0, 0.0688, 0), 0.032, 20)


## Прямоугольный ковёр вровень с полом: о него нельзя запнуться.
static func rug(kit: Kit, centre: Vector3, half: Vector2, tones: Array) -> void:
	for k in tones.size():
		var h := half - Vector2.ONE * 0.075 * k
		var y := 0.0012 + 0.0009 * k
		kit.paint(tones[k], 0.97).quad(centre + Vector3(-h.x, y, -h.y), centre + Vector3(h.x, y, -h.y), centre + Vector3(h.x, y, h.y), centre + Vector3(-h.x, y, h.y), Vector3.UP)
