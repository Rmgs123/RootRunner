extends RefCounted
## Куда встаёт стопа там, где пол не ровный. Коллизия лестницы — гладкий наклон, поэтому настоящие ступени походка узнаёт здесь.
## Точка у входа и ответа — середина стопы. Высота точки на входе — высота персонажа: по ней отличается другой этаж.

## Дальше такой разницы высот ступень принадлежит другому этажу, метры.
const NEAR := 0.55
## Стоя у самого края, персонаж ещё держится на марше.
const BRINK := 0.02
## Ближе к боковому краю стопа не ставится.
const RIM := 0.08
## Половина длины и ширины стопы: по ним видно, где она ещё целиком на ступени.
const SOLE := Vector2(0.155, 0.045)
## На сколько за краем лестницы высота пола ещё известна.
const PAST := 1.2
## Сколько оставить от середины стопы до ступени, стоя на полу перед ней.
const SHY := 0.10
## За сколько до марша шаг и скорость уже подстраиваются под ступени.
const BEFORE := 0.80

## Марши: low, high — точки линии наклона, way — направление вверх, run, tread, rise, steps, half.
var _flights: Array[Dictionary] = []
## Круглые помосты: at, radii — края ступеней снаружи внутрь, rise.
var _discs: Array[Dictionary] = []


func flight(low: Vector3, high: Vector3, steps: int, wide: float) -> void:
	var flat := Vector3(high.x - low.x, 0, high.z - low.z)
	_flights.append({"low": low, "high": high, "way": flat.normalized(), "run": flat.length(), "tread": flat.length() / steps, "rise": (high.y - low.y) / steps, "steps": steps, "half": wide * 0.5})


func disc(at: Vector3, radii: Array[float], tall: float) -> void:
	_discs.append({"at": at, "radii": radii, "rise": tall / radii.size()})


## Ближайшее место, где стопа целиком лежит на одной ступени. Вне лестниц точка не меняется.
## body — где сам персонаж: рядом с маршем, но не на нём, ступени не притягивают.
func settle(p: Vector3, body: Vector3, facing: Vector3) -> Vector3:
	for item in _flights:
		var from: Vector3 = p - item.low
		var way: Vector3 = item.way
		var s := from.dot(way)
		var out_way := way.cross(Vector3.UP)
		if s < -PAST or s > item.run + PAST or absf((body - item.low).dot(out_way)) > item.half + BRINK:
			continue
		var k := floori(s / item.tread)
		var y: float = item.high.y
		var to := s
		if k < 0:
			y = item.low.y
			to = minf(s, -SHY)
		elif k < item.steps:
			y = item.low.y + item.rise * (k + 1)
			# Поперёк ступени стопа короче, поэтому места больше: иначе обе ноги вставали бы в одну точку.
			var along := absf(facing.dot(way))
			var spare := maxf(item.tread * 0.5 - SOLE.x * along - SOLE.y * sqrt(maxf(1.0 - along * along, 0.0)), 0.0)
			to = clampf(s, (k + 0.5) * item.tread - spare, (k + 0.5) * item.tread + spare)
			if k == item.steps - 1:
				# Верхняя ступень вровень с площадкой.
				to = maxf(s, to)
		if absf(y - p.y) < NEAR:
			var out := p + way * (to - s)
			if k >= 0 and k < item.steps:
				var aside := from.dot(out_way)
				# У самого края сдвигаются обе стопы сразу, иначе они сошлись бы в одну точку.
				var middle: float = (body - item.low).dot(out_way)
				var inside: float = item.half - RIM * 1.5
				var to_side: float = aside + clampf(middle, -inside, inside) - middle
				out += out_way * (clampf(to_side, -item.half + RIM, item.half - RIM) - aside)
			out.y = y
			return out
	for item in _discs:
		var from: Vector3 = p - item.at
		from.y = 0.0
		var r := from.length()
		var radii: Array = item.radii
		if r > radii[0] + PAST or r < 0.01 or absf(p.y - item.at.y) > NEAR:
			continue
		var k := 0
		while k < radii.size() and r < radii[k]:
			k += 1
		var to := r
		if k == 0:
			to = maxf(r, radii[0] + SHY)
		elif k == radii.size():
			to = minf(r, radii[-1] - SHY)
		else:
			to = (radii[k - 1] + radii[k]) * 0.5
		var out := p + from / r * (to - r)
		out.y = item.at.y + item.rise * k
		return out
	return p


## Марш под персонажем или прямо перед ним: {tread — глубина ступени вдоль хода, up — от −1 (вниз) до 1 (вверх)}. Пусто — марша нет.
func climb(p: Vector3, dir: Vector3) -> Dictionary:
	for item in _flights:
		var from: Vector3 = p - item.low
		var way: Vector3 = item.way
		var s := from.dot(way)
		var along := dir.dot(way)
		if s < -(BEFORE if along > 0.3 else 0.1) or s > item.run + (BEFORE if along < -0.3 else -item.tread * 0.5) or absf(from.dot(way.cross(Vector3.UP))) > item.half + BRINK:
			continue
		if absf(lerpf(item.low.y, item.high.y, clampf(s / item.run, 0.0, 1.0)) - p.y) > 0.5:
			continue
		return {"tread": item.tread / maxf(absf(along), 0.001), "up": along, "rise": item.rise}
	return {}
