extends RefCounted
## Юбка, полы пальто и куртки: цепочки костей вокруг ног.
## Каждая цепочка догоняет своё место с запаздыванием и выталкивается наружу, если нога оказалась внутри неё или перед ней.
## Общий пружинный симулятор здесь не подходит: он разводит ткань и ногу в ближайшую сторону, поэтому бедро проходило насквозь.

const UP := Vector3.UP
## Запас между ногой и костью ткани: середина между двумя цепочками провисает внутрь.
const GAP := 0.018
## Дальше ткань ногу не ищет.
const FAR := 0.55
const PASSES := 3
## С этой длины полы считаются пальто.
const COAT := 0.48
## С этой длины юбку при посадке не откидывают назад, а сидят на ней.
const SIT_ON := 0.36
## Насколько ткань может быть круче самого поднятого бедра, радианы.
const LIFT := 0.16
## Во сколько раз ткань между соседними цепочками может разойтись против покоя: складки расправляются, но полотно не рвётся.
const STRETCH := 1.4
## Какую долю подъёма бедра на бегу перед юбки проходит сам, без выталкивания из ноги. Короткая юбка поднимается слабее, длинная лежит до колена и идёт с ним.
const RISE := Vector2(0.65, 1.0)
const RISE_LONG := Vector2(0.32, 0.42)
## Доля выступа ткани над костями, на которую сидя цепочка опускается в бедро: выступ там смотрит вверх, и юбка парила бы над ногой.
const SETTLE := 0.5
## Высота костей полы, лежащей на сиденье.
const ON_SEAT := 0.022
## Запас до края сиденья, за которым пола свисает: угол сиденья не должен протыкать полотно между двумя полами.
const HANG := 0.035
## Как широко расходятся полы, распахнутые сзади. На длинной скамье сбоку края нет, и они идут вперёд вдоль бёдер.
const SIDES := 2.6
const SIDES_WIDE := 1.0
## Сколько направлений пробует пола, опускаясь на сиденье.
const LANDINGS := 13

## Сетка наружной поверхности: ячеек поперёк и вдоль кости, как в prepare.py. NONE — в ячейке ткани нет.
const ACROSS := 6
const ALONG := 4
const NONE := -0.9
## Поля вокруг детали: палец толще точки, а край ткани качается.
const EDGE := 0.035
## Глубже точка относится уже к другой стороне тела.
const DEEP := 0.16


class Chain:
	var bones := PackedInt32Array()
	## Точки в позе покоя: суставы и край ткани.
	var rest := PackedVector3Array()
	var length := PackedFloat32Array()
	var basis: Array[Basis] = []
	var root_basis := Basis.IDENTITY
	var anchor := ""
	var out := Vector3.BACK
	var angle := 0.0
	## Соседние цепочки по кругу, −1 — разрыв ткани.
	var left := -1
	var right := -1
	## Расстояние до правой соседки в покое на каждом суставе.
	var span := PackedFloat32Array()
	## Край распахнутого пальто: сидя он не лежит на коленях, а свисает сбоку.
	var open := false
	## Слой одежды по именам костей: юбка, куртка, накладной пояс.
	var layer := ""
	## Накладной слой поверх цельной юбки.
	var over := false
	## Полная длина.
	var long := 0.0
	## Часть пальто: сидя ткань лежит на сиденье рядом с бедром и свисает за край. Короткий зад пальто — тоже пальто, если держится за длинные полы.
	var coat := false
	## Зад длинной юбки, на котором сидят: он уходит под бёдра и свисает спереди.
	var below := false
	## Лента или бант сзади, намного длиннее самой юбки: уходит за сидящего, а юбку полами пальто не делает.
	var tail := false
	## Куда пола ложится по сиденью: 0 — вперёд, вдоль бедра, PI — назад. Полы расходятся веером.
	var fan := 0.0
	## Куда смотрит лицевая сторона каждого звена сидящего. Без этого боковая пола, повёрнутая вперёд, вставала бы на ребро.
	var face := PackedVector3Array()
	var pos := PackedVector3Array()
	var vel := PackedVector3Array()
	var goal := PackedVector3Array()
	var outward := Vector3.BACK
	## Насколько ткань с оборками выступает за кости у каждой точки.
	var puff := PackedFloat32Array()
	## Сидя: на сколько сустав может уйти внутрь ноги, чтобы на неё легла сама ткань.
	var sink := PackedFloat32Array()
	## Сидя: место точки ниже сиденья, за его краем. Сиденье её не поднимает, иначе пола застревала бы на нём сверху.
	var past := PackedByteArray()
	var pushes: Array[Push] = []


## Нога, от которой ткань уходит в одну заданную сторону. Сторона цепочки за кадр не меняется, поэтому счёт общий для всех её суставов и проходов.
class Push:
	var a := Vector3.ZERO
	var axis := Vector3.DOWN
	var len := 0.0
	var radii := PackedFloat32Array()
	## Куда уходит точка, её доля вдоль ноги, часть поперёк и квадрат этой части.
	var way := Vector3.ZERO
	var along := 0.0
	var side := Vector3.ZERO
	var steep := 0.0
	## Квадрат наибольшего радиуса с запасом: дальше точный счёт не нужен.
	var most := 0.0


## Наружная поверхность одежды у одной кости: сетка высот над ней. Снимается с модели при подготовке, поэтому у сумки, банта и оборки она своя.
class Cover:
	var anchor := ""
	var chain: Chain
	var part := 0
	var rest := Transform3D.IDENTITY
	var size := Vector2.ONE
	var top := PackedFloat32Array()
	var inverse := Transform3D.IDENTITY

	func height(p: Vector3) -> float:
		if p.x < -EDGE or p.y < -EDGE or p.x > size.x + EDGE or p.y > size.y + EDGE:
			return NONE
		return top[clampi(int(p.y / size.y * ALONG), 0, ALONG - 1) * ACROSS + clampi(int(p.x / size.x * ACROSS), 0, ACROSS - 1)]


var chains: Array[Chain] = []
var covers: Array[Cover] = []
var thigh := PackedFloat32Array([0.075, 0.075, 0.065, 0.055])
var calf := PackedFloat32Array([0.055, 0.060, 0.050, 0.040])
## Сиденье: frame — середина поверхности в мире, half — полуширина и полуглубина, back — есть ли спинка. Пусто, пока персонаж стоит.
var seat := {}
## 0 — стоя, 1 — сидя: перед юбки ложится на бёдра, зад — на сиденье.
var lap := 0.0
## Насколько ткань сзади уходит назад: 1 — лежит на сиденье, 0 — свисает.
var rear := 1.0

var _sk: Skeleton3D
var _long := false
## Насколько перед юбки идёт за бедром. Меньше единицы — для подола, который едва прикрывает бедро. Ключ rise в tuning профиля.
var rise := 1.0
## Спина пальто цельная.
var _closed := false
## Юбка длинная и цельная: сзади на ней сидят, перед целиком лежит на бёдрах.
var _sat_on := false
var _fresh := true
## Где стояло тело, когда ткань считалась, и насколько оно ушло с тех пор.
var _world := Transform3D.IDENTITY
var _gone := Transform3D.IDENTITY
var _late := false
## Насколько тело замерло, от 0 до 1. В покое ткань сползает на место без разгона, иначе у сидящего она прыгала бы между двумя положениями.
var still := 0.0


## bone: имя в профиле человека → кость, rest: то же → поза покоя.
func setup(skeleton: Skeleton3D, items: Array, bone: Dictionary, limbs: Dictionary, sheets: Array = []) -> void:
	_sk = skeleton
	if limbs.has("thigh"):
		thigh = PackedFloat32Array(limbs.thigh)
		calf = PackedFloat32Array(limbs.calf)
	var owner := {}
	for key: String in bone:
		owner[bone[key]] = key
	var knee: float = _sk.get_bone_global_rest(bone["LeftLowerLeg"]).origin.y
	for item: Dictionary in items:
		var chain := Chain.new()
		for name: String in item.bones:
			var id := _sk.find_bone(name)
			if id < 0:
				break
			chain.bones.append(id)
			var rest := _sk.get_bone_global_rest(id)
			chain.rest.append(rest.origin)
			chain.basis.append(rest.basis)
		if chain.bones.is_empty():
			continue
		chain.layer = "_".join(String(item.bones[0]).split("_").slice(0, 3))
		var count := chain.rest.size()
		var ahead := (chain.rest[count - 1] - chain.rest[count - 2]).normalized() if count > 1 else Vector3.DOWN
		chain.rest.append(chain.rest[count - 1] + ahead * float(item.get("tip", 0.05)))
		for k in count:
			chain.length.append(maxf(chain.rest[k].distance_to(chain.rest[k + 1]), 0.005))
			chain.long += chain.length[k]
		var up := _sk.get_bone_parent(chain.bones[0])
		chain.root_basis = _sk.get_bone_global_rest(up).basis
		while up >= 0 and not owner.has(up):
			up = _sk.get_bone_parent(up)
		chain.anchor = owner.get(up, "Hips")
		var hips := _sk.get_bone_global_rest(bone["Hips"]).origin
		var mean := (chain.rest[0] + chain.rest[count]) * 0.5
		chain.out = Vector3(mean.x - hips.x, 0, mean.z - hips.z * 0.5).normalized()
		chain.angle = atan2(chain.out.x, chain.out.z)
		chain.pos = chain.rest.duplicate()
		chain.goal = chain.rest.duplicate()
		chain.vel.resize(count + 1)
		var puff: Array = item.get("puff", [])
		for k in count + 1:
			chain.puff.append(float(puff[k]) if k < puff.size() else 0.0)
		chain.sink.resize(count + 1)
		chain.past.resize(count + 1)
		_long = _long or chain.rest[count].y < knee + 0.05
		chains.append(chain)
	chains.sort_custom(func(a: Chain, b: Chain) -> bool: return a.angle < b.angle)
	_join(_layers())
	for chain in chains:
		chain.open = not chain.over and ((chain.left < 0 and chain.angle > 0.0 and chain.angle < 1.4) or (chain.right < 0 and chain.angle < 0.0 and chain.angle > -1.4))
	_find_coats()
	for item: Dictionary in sheets:
		var id := _sk.find_bone(item.bone)
		if id < 0 or (item.top as Array).size() != ACROSS * ALONG:
			continue
		var cover := Cover.new()
		for chain in chains:
			var part := chain.bones.find(id)
			if part >= 0:
				cover.chain = chain
				cover.part = part
		while id >= 0 and not owner.has(id):
			id = _sk.get_bone_parent(id)
		cover.anchor = owner.get(id, "Hips")
		var down := Vector3(item.down[0], item.down[1], item.down[2]).normalized()
		var out := Vector3(item.out[0], item.out[1], item.out[2]).normalized()
		cover.rest = Transform3D(Basis(down.cross(out).normalized(), down, out), Vector3(item.at[0], item.at[1], item.at[2]))
		cover.size = Vector2(item.size[0], item.size[1])
		cover.top = PackedFloat32Array(item.top)
		covers.append(cover)


## Номера цепочек по полотнам. Куртка поверх цельной юбки — отдельное полотно: иначе соседями становились бы разные слои и тянули друг друга.
## Если по кругу ни один слой не замкнут, все они части одного полотна.
func _layers() -> Array:
	var named := {}
	for k in chains.size():
		if not named.has(chains[k].layer):
			named[chains[k].layer] = []
		named[chains[k].layer].append(k)
	var main := ""
	for name: String in named:
		var ring: Array = named[name]
		var closed := true
		for k in ring.size():
			closed = closed and ring.size() > 3 and _near(ring[k], ring[(k + 1) % ring.size()])
		if closed and (main.is_empty() or chains[ring[0]].long > chains[named[main][0]].long):
			main = name
	if main.is_empty():
		return [range(chains.size())]
	for chain in chains:
		chain.over = chain.layer != main
	return named.values()


func _near(a: int, b: int) -> bool:
	return a != b and fposmod(chains[b].angle - chains[a].angle, TAU) < deg_to_rad(80.0)


func _join(layers: Array) -> void:
	for ring: Array in layers:
		for k in ring.size():
			var a: int = ring[k]
			var b: int = ring[(k + 1) % ring.size()]
			if not _near(a, b):
				continue
			chains[a].right = b
			chains[b].left = a
			for j in mini(chains[a].rest.size(), chains[b].rest.size()):
				chains[a].span.append(chains[a].rest[j].distance_to(chains[b].rest[j]))


func _find_coats() -> void:
	_sat_on = _is_dress()
	if _sat_on:
		for chain in chains:
			chain.below = absf(chain.angle) > 2.0 and not chain.over
			chain.coat = chain.below
			chain.fan = PI if chain.below else 0.0
		_closed = true
		return
	for chain in chains:
		chain.coat = chain.long > COAT
		chain.tail = chain.coat and absf(chain.angle) > 1.9 and [chain.left, chain.right].all(func(id: int) -> bool: return id < 0 or chains[id].long < chain.long * 0.7)
	# Зад короче бортов идёт вместе с ними, короткий перед пиджака остаётся юбкой.
	for turn in chains.size():
		for chain in chains:
			for id: int in [chain.left, chain.right]:
				if id >= 0 and chains[id].coat and not chains[id].tail and chain.long > COAT * 0.6 and absf(chain.angle) > 1.4:
					chain.coat = true
	# Закрытая спина расходится по кругу, распахнутые сзади полы свисают по бокам сиденья.
	_closed = chains.any(func(c: Chain) -> bool: return c.coat and not c.tail and absf(c.angle) > 2.9)
	for chain in chains:
		chain.fan = clampf((absf(chain.angle) - 1.3) / (PI - 1.3), 0.0, 1.0) * (PI if _closed else SIDES) if not chain.tail else PI


## Длинная юбка сшита по кругу и везде одной длины: сзади на ней сидят. Полам пальто расходиться можно, а его перед остаётся на коленях.
func _is_dress() -> bool:
	var least := INF
	var most := 0.0
	for chain in chains:
		if chain.over:
			continue
		if chain.right < 0:
			return false
		least = minf(least, chain.long)
		most = maxf(most, chain.long)
	return most > SIT_ON and least > most * 0.8


func reset() -> void:
	_fresh = true
	_late = false


## Можно ли пропустить кадр. Без полос ткани считать почти нечего, а первый кадр нужен всегда.
func patient() -> bool:
	return not chains.is_empty() and not _fresh


## В этом кадре ткань не считается и едет вместе с телом. Так живут далёкие участники, когда их много.
func wait(world: Transform3D) -> void:
	_gone = world * _world.affine_inverse()
	_late = true


## Перед счётом ткань догоняет тело, поэтому пропущенные кадры не выглядят рывком.
func _catch_up() -> void:
	_late = false
	for chain in chains:
		for k in chain.pos.size():
			chain.pos[k] = _gone * chain.pos[k]
			chain.goal[k] = _gone * chain.goal[k]
			chain.vel[k] = _gone.basis * chain.vel[k]


## Поверхность едет за своим звеном ткани, накладка — за бедром или тазом.
func _lay_covers(world: Transform3D, g: Dictionary, rest: Dictionary) -> void:
	for cover in covers:
		var at := world * (g[cover.anchor] as Transform3D) * (rest[cover.anchor] as Transform3D).affine_inverse()
		if cover.chain:
			var a := cover.chain.rest[cover.part]
			var from := (at.basis * (cover.chain.rest[cover.part + 1] - a)).normalized()
			var to := (cover.chain.pos[cover.part + 1] - cover.chain.pos[cover.part]).normalized()
			var turned := Basis(Quaternion(from, to)) * at.basis
			at = Transform3D(turned, cover.chain.pos[cover.part] - turned * a)
		cover.inverse = (at * cover.rest).affine_inverse()


## g и rest — текущая поза и поза покоя в пространстве модели, world — её место в мире.
func update(dt: float, world: Transform3D, g: Dictionary, rest: Dictionary) -> void:
	if chains.is_empty():
		_lay_covers(world, g, rest)
		return
	dt = minf(dt, 0.034)
	if _late:
		_catch_up()
	_world = world
	var legs: Array[Dictionary] = []
	for side: String in ["Left", "Right"]:
		var hip: Vector3 = world * (g[side + "UpperLeg"] as Transform3D).origin
		var knee: Vector3 = world * (g[side + "LowerLeg"] as Transform3D).origin
		var ankle: Vector3 = world * (g[side + "Foot"] as Transform3D).origin
		legs.append(_leg(hip, knee, thigh))
		if _long or lap > 0.0:
			legs.append(_leg(knee, ankle, calf))
	var moves := {}
	var thighs := []
	if lap > 0.0:
		for side: String in ["Left", "Right"]:
			thighs.append(world * (g[side + "UpperLeg"] as Transform3D) * (rest[side + "UpperLeg"] as Transform3D).affine_inverse())
	var raised := [_raised(world, g, rest, legs[legs.size() / 2], "Right"), _raised(world, g, rest, legs[0], "Left")]
	for chain in chains:
		if not moves.has(chain.anchor):
			moves[chain.anchor] = world * (g[chain.anchor] as Transform3D) * (rest[chain.anchor] as Transform3D).affine_inverse()
		var at: Transform3D = moves[chain.anchor]
		# Над поднятым бедром ткань уходит ещё и вверх: горизонтальный путь шёл бы вдоль ноги.
		var back := smoothstep(1.75, 2.5, absf(chain.angle)) * lap * rear
		chain.outward = (at.basis * chain.out + UP * lerpf(0.22, 0.7, lap)).normalized()
		for k in chain.puff.size():
			chain.sink[k] = chain.puff[k] * SETTLE * minf(lap * 2.05, 1.0) if not chain.coat else 0.0
		var before := Vector3.ZERO
		# Перед короткой юбки поднимается вместе с бедром. Висящую полосу нога выталкивала бы вбок, и та складывалась бы гармошкой.
		var front := (1.0 - smoothstep(1.1, 2.0, absf(chain.angle))) * (1.0 - minf(lap * 2.05, 1.0)) * lerpf(RISE.x, RISE.y, smoothstep(RISE_LONG.x, RISE_LONG.y, chain.long)) * rise if not chain.coat and not chain.open else 0.0
		var turn: Vector3 = (raised[0] as Vector3).lerp(raised[1], smoothstep(-0.08, 0.08, chain.rest[0].x)) * front
		var lifted := Basis(turn.normalized(), turn.length()) if turn.length() > 0.001 else Basis.IDENTITY
		var laid := _spread(chain, at, legs) if seat and lap > 0.0 and chain.coat else PackedVector3Array()
		for k in chain.rest.size():
			var goal := at * chain.rest[0] + lifted * (at.basis * (chain.rest[k] - chain.rest[0]))
			if lap > 0.0 and k > 0:
				if laid:
					goal = goal.lerp(laid[k], smoothstep(0.1, 0.45, lap))
				elif not chain.open:
					goal = goal.lerp(_on_lap(chain, k, at, thighs, back, legs), minf(lap * 2.05, 1.0) if _sat_on and seat else lap)
				# Середина между двумя местами короче настоящей ткани. Без полной длины край складывался бы назад, под юбку.
				var raw := goal
				# Длинные полы уже отмерены по длине, их место не трогается.
				if not chain.coat and raw.distance_squared_to(before) > 0.000001:
					goal = chain.goal[k - 1] + (raw - before).normalized() * chain.length[k - 1]
				before = raw
			else:
				before = goal
			if _fresh:
				chain.pos[k] = goal
				chain.vel[k] = Vector3.ZERO
			elif k > 0:
				# Пружина к своему месту. Сопротивление воздуха слегка отводит ткань назад на бегу.
				var speed := (goal - chain.goal[k]) / dt
				var gone := chain.pos[k] - goal
				var push := gone * -330.0 - (chain.vel[k] - speed) * 17.0 - chain.vel[k] * 2.6
				chain.vel[k] = (chain.vel[k] + push * dt) * (1.0 - 0.9 * still)
				chain.pos[k] += chain.vel[k] * dt
				var loose := 0.30 * chain.rest[0].distance_to(chain.rest[k])
				gone = chain.pos[k] - goal
				if gone.length() > loose:
					chain.pos[k] = goal + gone.normalized() * loose
			chain.goal[k] = goal
			chain.past[k] = 1 if laid and ((seat.frame as Transform3D).affine_inverse() * goal).y < 0.0 else 0
		chain.pos[0] = chain.goal[0]
	_fresh = false
	# Ткань лежит на поднятом бедре, но не встаёт круче него: иначе звено складывалось бы вверх и открывало изнанку.
	var steep := sin(minf(asin(clampf(maxf((legs[0].axis as Vector3).y, (legs[legs.size() / 2].axis as Vector3).y), -1.0, 1.0)) + LIFT, 0.5))
	# Сидя бедро уводит сустав далеко от его места. Остаток ткани едет за ним, иначе край подворачивался бы под юбку.
	var follow := minf(lap * 2.5, 1.0)
	var between: Array = []
	for chain in chains:
		chain.pushes = _pushes(chain.outward, legs) if not _under(chain) else ([] as Array[Push])
	if lap < 0.5:
		for chain in chains:
			between.append(_pushes((chain.outward + chains[chain.right].outward).normalized(), legs) if chain.right >= 0 else [])
	for turn in PASSES:
		if lap < 0.5:
			_hold()
		for chain in chains:
			var near := chain.pushes
			var gone := Vector3.ZERO
			for k in range(1, chain.pos.size()):
				var from := chain.pos[k - 1]
				var was := chain.pos[k]
				var p := _clear(was + gone * (follow if not chain.coat else 0.0), near, chain.sink[k], chain.past[k] > 0)
				# Между суставами ткань прямая, а бедро круглое: середина отрезка проверяется отдельно.
				var half := (from + p) * 0.5
				p += (_clear(half, near, (chain.sink[k - 1] + chain.sink[k]) * 0.5, chain.past[k] > 0) - half) * 2.0
				var way := p - from
				if k > 1 and seat and not chain.coat:
					# Звено не складывается назад на предыдущее.
					var ahead := (from - chain.pos[k - 2]).normalized()
					way -= ahead * minf(way.dot(ahead), 0.0)
				if lap < 0.5 and way.y > steep * way.length():
					var flat := Vector3(way.x, 0, way.z).normalized()
					way = (flat * sqrt(1.0 - steep * steep) + UP * steep) * way.length()
				chain.pos[k] = _above(from, from + way.normalized() * chain.length[k - 1], chain, world.origin.y) if way.length() > 0.001 else chain.pos[k]
				gone = chain.pos[k] - was
		if lap < 0.5:
			_bridge(between)
		if _sat_on and seat:
			_over_corners()
		# Сидя соседей не выравниваем: ткань уже разложена по бёдрам и сиденью.
		if turn < PASSES - 1 and lap < 0.5:
			_even()
	_off_hips(world * (g["Hips"] as Transform3D) * (rest["Hips"] as Transform3D).affine_inverse())
	for chain in chains:
		var at: Transform3D = moves[chain.anchor]
		var up := at.basis * chain.root_basis
		for k in chain.bones.size():
			# Скорость после выталкивания берётся из фактического места, иначе ткань дрожала бы на ноге.
			var from := (at.basis * (chain.rest[k + 1] - chain.rest[k])).normalized()
			var to := (chain.pos[k + 1] - chain.pos[k]).normalized()
			var turned := Basis(Quaternion(from, to)) * at.basis
			if chain.coat and seat and k < chain.face.size():
				var now := turned * chain.out
				now = (now - to * now.dot(to)).normalized()
				var goal := chain.face[k] - to * chain.face[k].dot(to)
				if goal.length() > 0.1:
					turned = Basis(to, now.signed_angle_to(goal.normalized(), to) * smoothstep(0.1, 0.45, lap) * _twist(chain)) * turned
			turned *= chain.basis[k]
			_sk.set_bone_pose_rotation(chain.bones[k], (up.inverse() * turned).get_rotation_quaternion())
			up = turned
			var out := chain.vel[k + 1].dot(chain.outward)
			if (chain.pos[k + 1] - chain.goal[k + 1]).dot(chain.outward) > 0.01 and out < 0.0:
				chain.vel[k + 1] -= chain.outward * out * 0.5
	_lay_covers(world, g, rest)


## Насколько бедро поднято вперёд относительно таза: ось и угол поворота в мире. Отведённая назад нога перед юбки не тянет.
static func _raised(world: Transform3D, g: Dictionary, rest: Dictionary, leg: Dictionary, side: String) -> Vector3:
	var hips := world.basis * (g["Hips"] as Transform3D).basis * (rest["Hips"] as Transform3D).basis.inverse()
	var bone := side + "UpperLeg"
	var hung := hips * ((rest[side + "LowerLeg"] as Transform3D).origin - (rest[bone] as Transform3D).origin).normalized()
	var axis: Vector3 = leg.axis
	var way := hung.cross(axis)
	if way.length() < 0.001:
		return Vector3.ZERO
	return way.normalized() * hung.angle_to(axis) * smoothstep(0.2, 0.7, axis.dot(hips.z))


## Длинные полы ложатся на пол: звено, упёршееся в него, отклоняется наружу и сохраняет длину.
static func _above(from: Vector3, p: Vector3, chain: Chain, ground: float) -> Vector3:
	var least := ground + 0.012
	if p.y >= least:
		return p
	var long := from.distance_to(p)
	var drop := clampf(from.y - least, 0.0, long)
	var way := Vector3(p.x - from.x, 0, p.z - from.z) + Vector3(chain.outward.x, 0, chain.outward.z) * 0.02
	return from + way.normalized() * sqrt(long * long - drop * drop) - UP * drop


## Место ткани у сидящего. Спереди и сбоку она складывается от пояса вдоль бедра и за коленом свисает, сзади ложится назад на сиденье.
func _on_lap(chain: Chain, k: int, at: Transform3D, thighs: Array, back: float, legs: Array[Dictionary]) -> Vector3:
	var top := chain.rest[0]
	var span := chain.rest[k] - top
	var share := smoothstep(-0.05, 0.05, chain.rest[k].x)
	var step := legs.size() / 2
	var axis := ((legs[step].axis as Vector3).lerp(legs[0].axis, share)).normalized()
	var turned := ((thighs[1] as Transform3D).basis * span).lerp((thighs[0] as Transform3D).basis * span, share)
	var start := at * top
	var knee: float = float(legs[0].len) + 0.04 - maxf((start - (legs[0].a as Vector3)).dot(axis), 0.0)
	var over := turned.dot(axis) - knee
	if over > 0.0:
		turned -= axis * over
	var front := start + turned
	# От пояса ткань опускается на бедро и сбоку огибает его. Между бёдрами она натянута.
	var leg: Dictionary = legs[0] if share > 0.5 else legs[step]
	var side := UP.cross(leg.axis as Vector3).normalized() * (1.0 if share > 0.5 else -1.0)
	var lift := (leg.axis as Vector3).cross(side) * (1.0 if share > 0.5 else -1.0)
	var off: Vector3 = front - leg.a
	var r := _radius(leg.r, off.dot(leg.axis) / float(leg.len))
	var out := maxf(off.dot(side), 0.0)
	var high := sqrt(maxf(r * r - out * out, 0.0)) + GAP + 0.004 - maxf(out - r, 0.0) * 1.6 - chain.sink[k]
	front += lift * minf(high - off.dot(lift), 0.0) + Vector3.DOWN * maxf(over, 0.0)
	if back <= 0.0:
		return front
	return front.lerp(at * (top + Basis(Vector3.RIGHT, 1.15) * span), back)


## Место длинной полы у сидящего: вниз до сиденья, по нему от бедра и за край вниз.
## Каждая точка отстоит от прошлой ровно на длину звена. Точки, отмеренные по дуге, звенья на перегибах проскакивали бы, и пола складывалась гармошкой.
func _spread(chain: Chain, at: Transform3D, legs: Array[Dictionary]) -> PackedVector3Array:
	var frame: Transform3D = seat.frame
	var q := frame.affine_inverse() * (at * chain.rest[0])
	var side := signf(chain.rest[0].x)
	var hip := frame.affine_inverse() * ((legs[0] if side > 0.0 else legs[legs.size() / 2]).a as Vector3)
	# В спинку ткань не уходит: задние полы ложатся вбок, середина спины — под сидящего.
	# На диване и в кресле сбоку подлокотник или сосед, поэтому полы идут вперёд вдоль бедра, задние дальше от него.
	var walled: bool = seat.soft
	var under := _under(chain)
	var fan := 0.0 if under else (minf(chain.fan, PI * 0.5) if seat.back else chain.fan)
	if seat.get("wide", false) and not _closed and not chain.tail:
		fan *= SIDES_WIDE / SIDES
	var near := thigh[0] + 0.045
	if walled and not under:
		fan = minf(fan, 0.2)
		near += 0.09 * smoothstep(1.1, 2.5, absf(chain.angle))
	var way := Vector3(side * sin(fan), 0, cos(fan))
	# Вдоль бедра пола идёт рядом с сиденьем, даже если оно узкое, и свисает впереди.
	var half := Vector2(100.0 if fan < 0.1 or seat.get("wide", false) else float(seat.half.x), seat.half.y) + Vector2.ONE * HANG
	var out := PackedVector3Array([frame * q])
	chain.face.clear()
	var on := false
	for k in chain.length.size():
		var long := chain.length[k]
		var high := q.y - ON_SEAT
		var flat := way
		var fall := PI * 0.5
		if on:
			var left := _to_edge(q, way, half)
			if long > left:
				fall = _over_edge(left)
				on = false
			else:
				fall = 0.0
		elif long > high and high > 0.001:
			on = true
			fall = asin(high / long)
			var reach := sqrt(long * long - high * high)
			# Куда сесть на сиденье, выбирается так, чтобы дальше один из суставов пришёлся на край. Иначе за краем пола торчит полкой.
			var least := INF
			for turn in LANDINGS:
				var angle := PI * turn / (LANDINGS - 1.0)
				var to := Vector3(side * sin(angle), 0, cos(angle))
				var end := q + to * reach
				var miss := _shelf(chain, k + 1, end, way, half) + 0.02 * absf(angle - fan) + 2.0 * maxf(near - (end.x - hip.x) * side, 0.0)
				if walled:
					miss += 4.0 * maxf(absf(end.x) - float(seat.half.x) - 0.03, 0.0)
				if seat.back:
					miss += maxf(-half.y + 0.05 - end.z, 0.0)
				if miss < least:
					least = miss
					flat = to
			if under:
				flat = way
		q += (flat * cos(fall) + Vector3.DOWN * sin(fall)) * long
		chain.face.append(frame.basis * (flat * sin(fall) + UP * cos(fall)) * (-1.0 if under else 1.0))
		out.append(frame * q)
	return out


## Середина спины пальто на сиденье со спинкой: на ней сидят, ноги её не выталкивают.
func _under(chain: Chain) -> bool:
	return chain.coat and not seat.is_empty() and (bool(seat.back) or chain.below) and chain.fan > 2.5 and lap > 0.25


## Насколько пола поворачивается лицом вверх. Задняя на диване уходит вперёд через полкруга: полный поворот скручивал бы полотно и открывал изнанку.
func _twist(chain: Chain) -> float:
	return 0.5 if seat.soft and absf(chain.angle) > 2.0 and not _under(chain) else 1.0


## Сколько по ходу полы до края сиденья.
static func _to_edge(q: Vector3, way: Vector3, half: Vector2) -> float:
	var left := INF
	if absf(way.x) > 0.01:
		left = (half.x - q.x * signf(way.x)) / absf(way.x)
	if absf(way.z) > 0.01:
		left = minf(left, (half.y - q.z * signf(way.z)) / absf(way.z))
	return maxf(left, 0.0)


## Насколько звено, которое лежит на сиденье только началом, опускается через кромку.
static func _over_edge(left: float) -> float:
	return atan2(0.008, left)


## На сколько пола, севшая на сиденье в точке q, выступит полкой за его край.
static func _shelf(chain: Chain, from: int, q: Vector3, way: Vector3, half: Vector2) -> float:
	var left := _to_edge(q, way, half)
	for k in range(from, chain.length.size()):
		if chain.length[k] > left:
			return maxf(chain.length[k] * cos(_over_edge(left)) - left - 0.05, 0.0)
		left -= chain.length[k]
	return 0.0


## top — куда уходит ткань над поднятым бедром: поперёк ноги вверх. Вбок она соскальзывала бы, открывая бедро.
static func _leg(from: Vector3, to: Vector3, radii: PackedFloat32Array) -> Dictionary:
	var axis := (to - from).normalized()
	var flat := Vector3(axis.x, 0, axis.z)
	var tilt := flat.length()
	var top := UP - axis * axis.y
	var wide := 0.0
	for r in radii:
		wide = maxf(wide, r)
	return {"most": (wide + GAP) * (wide + GAP), "a": from, "axis": axis, "len": from.distance_to(to), "r": radii, "way": flat / maxf(tilt, 0.001), "tilt": smoothstep(0.15, 0.55, tilt), "top": top.normalized() if tilt > 0.05 else UP}


## Сидя место полы пальто задано сиденьем: соседей она не тянет, иначе короткий перед уезжал бы с бёдер, а сами полы — с края.
func _tied(a: Chain, b: Chain) -> float:
	return maxf(1.0 - lap * 2.5, 0.0) if a.coat != b.coat or (a.coat and seat) else 1.0


## Соседние цепочки держат друг друга: ткань не тянется, поэтому рядом с поднятой не может висеть опущенная.
func _even() -> void:
	var shift := []
	for chain in chains:
		var row := PackedFloat32Array()
		for k in chain.pos.size():
			row.append((chain.pos[k] - chain.goal[k]).dot(chain.outward))
		shift.append(row)
	for i in chains.size():
		var chain := chains[i]
		if chain.left < 0 or chain.right < 0:
			continue
		var tied := _tied(chain, chains[chain.left]) * _tied(chain, chains[chain.right])
		for k in range(1, chain.pos.size()):
			var a: PackedFloat32Array = shift[chain.left]
			var b: PackedFloat32Array = shift[chain.right]
			var want := maxf(a[mini(k, a.size() - 1)], b[mini(k, b.size() - 1)]) - 0.028 * k
			if want > shift[i][k]:
				chain.pos[k] += chain.outward * (want - shift[i][k]) * tied


## Полотно не рвётся: разошедшиеся края тянут друг друга. Поднятая над коленом цепочка опускается, соседняя идёт за ней поверх ноги.
func _hold() -> void:
	for chain in chains:
		if chain.right < 0:
			continue
		var next := chains[chain.right]
		var tied := _tied(chain, next)
		for k in range(1, chain.span.size()):
			var way := next.pos[k] - chain.pos[k]
			var far := way.length()
			var most := chain.span[k] * STRETCH + 0.01
			if far > most:
				var pull := way * (0.5 * tied * (far - most) / far)
				chain.pos[k] += pull
				next.pos[k] -= pull


## Ткань между соседними цепочками тоже не пропускает ногу: иначе колено выходило бы в просвет между ними.
func _bridge(between: Array) -> void:
	for i in chains.size():
		var chain := chains[i]
		if chain.right < 0:
			continue
		var next := chains[chain.right]
		# Место полов сидящего уже обходит ноги. Полотно под сидящим шло бы сквозь бёдра и сдёргивало соседние полы.
		if seat and lap > 0.25 and (chain.coat and next.coat or chain.below or next.below or chain.tail or next.tail):
			continue
		var near: Array[Push] = between[i]
		for k in range(1, mini(chain.pos.size(), next.pos.size())):
			for u: float in [0.5, 0.25, 0.75]:
				var q := chain.pos[k].lerp(next.pos[k], u)
				var gone := _clear(q, near, lerpf(chain.sink[k], next.sink[k], u), chain.past[k] + next.past[k] > 0) - q
				if gone.length_squared() < 0.000001:
					continue
				# Ближняя цепочка сдвигается сильнее, середина уходит ровно на нужное расстояние.
				var share := 1.0 / ((1.0 - u) * (1.0 - u) + u * u)
				chain.pos[k] += gone * (1.0 - u) * share
				next.pos[k] += gone * u * share


## Рубашка и жакет висят на пояснице, а под ними таз со своей одеждой. Наклон спины вдавливал бы их в него, поэтому к тазу они не ближе, чем в покое.
func _off_hips(hips: Transform3D) -> void:
	var back := hips.affine_inverse()
	for chain in chains:
		if chain.anchor == "Hips" or chain.coat:
			continue
		for k in range(1, chain.pos.size()):
			var q := back * chain.pos[k]
			# Место этой же ткани в покое на той же высоте.
			var part := 0
			while part < chain.rest.size() - 2 and chain.rest[part + 1].y > q.y:
				part += 1
			var a := chain.rest[part]
			var b := chain.rest[part + 1]
			var calm := a.lerp(b, clampf((a.y - q.y) / maxf(a.y - b.y, 0.001), 0.0, 1.0))
			var lack := (calm - q).dot(chain.out)
			if lack > 0.0:
				var from := chain.pos[k - 1]
				chain.pos[k] = from + (hips * (q + chain.out * lack) - from).normalized() * chain.length[k - 1]


## Угол сиденья приходится между цепочками и рядами суставов и протыкал бы широкий подол. Полотно приподнимается целиком.
func _over_corners() -> void:
	var frame: Transform3D = seat.frame
	var back := frame.affine_inverse()
	for chain in chains:
		if chain.right < 0 or chain.below or chains[chain.right].below:
			continue
		var next := chains[chain.right]
		for k in range(1, mini(chain.pos.size(), next.pos.size())):
			for u: float in [0.0, 0.25, 0.5, 0.75, 1.0]:
				for v: float in [0.25, 0.5, 0.75]:
					var q := back * chain.pos[k - 1].lerp(next.pos[k - 1], u).lerp(chain.pos[k].lerp(next.pos[k], u), v)
					if q.y >= ON_SEAT or q.y < -HANG * 3.0 or absf(q.x) > float(seat.half.x) + 0.01 or absf(q.z) > float(seat.half.y) + 0.01:
						continue
					var lift := frame.basis.y * ((ON_SEAT - q.y) / ((1.0 - u) * (1.0 - u) + u * u))
					chain.pos[k] += lift * (1.0 - u)
					next.pos[k] += lift * u


## Как далеко точке мира уйти в сторону way, чтобы между ней и одеждой остался запас spare. Ноль — уже свободно.
func lack(q: Vector3, way: Vector3, spare: float) -> float:
	if _late:
		var back := _gone.affine_inverse()
		q = back * q
		way = back.basis * way
	var best := 0.0
	for cover in covers:
		var p := cover.inverse * q
		var top := cover.height(p)
		var deep := top + spare - p.z
		if top <= NONE or deep <= 0.0 or deep > DEEP:
			continue
		var to := cover.inverse.basis * way
		var far := deep / to.z if to.z > 0.3 else INF
		# Из-под поднятого переднего полотна рука выходит вбок, а не сквозь него.
		if absf(to.x) > 0.3:
			far = minf(far, ((cover.size.x + EDGE if to.x > 0.0 else -EDGE) - p.x) / to.x)
		if far < INF:
			best = maxf(best, far)
	return best


## Насколько точка мира глубже наружной поверхности одежды. Отрицательное — снаружи, −1 — одежды там нет.
func inside(q: Vector3) -> float:
	if _late:
		q = _gone.affine_inverse() * q
	var best := -1.0
	for cover in covers:
		var p := cover.inverse * q
		var top := cover.height(p)
		if top > NONE and top - p.z < DEEP:
			best = maxf(best, top - p.z)
	return best


## Ноги, от которых точка уходит в сторону out. Идущие вдоль неё пропускаются.
func _pushes(out: Vector3, legs: Array[Dictionary]) -> Array[Push]:
	var list: Array[Push] = []
	for leg in legs:
		var push := Push.new()
		push.axis = leg.axis
		push.way = out.lerp(leg.top, clampf(out.dot(leg.way) * 1.3, 0.0, 1.0) * float(leg.tilt)).normalized()
		push.along = push.way.dot(push.axis)
		push.side = push.way - push.axis * push.along
		push.steep = push.side.length_squared()
		if push.steep < 0.02:
			continue
		push.a = leg.a
		push.len = leg.len
		push.radii = leg.r
		push.most = leg.most
		list.append(push)
	return list


func _clear(p: Vector3, near: Array[Push], sink: float, past := false) -> Vector3:
	for push in near:
		var w := p - push.a
		var h := w.dot(push.axis)
		var v := w - push.axis * h
		var b := v.dot(push.side)
		var far := v.length_squared()
		# Точка снаружи и уходит от ноги, либо её путь проходит мимо самого толстого места.
		if far >= push.most and (b >= 0.0 or b * b <= push.steep * (far - push.most)):
			continue
		var r := _radius(push.radii, h / push.len) + GAP
		r = maxf(r - sink, r * 0.4)
		var root := b * b - push.steep * (far - r * r)
		if root <= 0.0:
			continue
		var s := (sqrt(root) - b) / push.steep
		if s <= 0.0 or s > FAR:
			continue
		var end := h + push.along * s
		if end < -0.03 or end > push.len + r * 0.6:
			continue
		p += push.way * s
	if seat and not past:
		# Сидя ткань лежит на сиденье и не проходит в спинку. Скамья сбоку продолжается, широкий подол не должен в неё уходить.
		var local: Vector3 = (seat.frame as Transform3D).affine_inverse() * p
		if absf(local.x) < (FAR if seat.get("wide", false) else float(seat.half.x)) and local.z < seat.half.y and local.z > -seat.half.y and local.y < 0.012:
			p += UP * (0.012 - local.y)
		if seat.back and local.z < -seat.half.y + 0.03 and local.y > -0.05:
			p += (seat.frame as Transform3D).basis.z * (-seat.half.y + 0.03 - local.z)
	return p


static func _radius(samples: PackedFloat32Array, u: float) -> float:
	var at := clampf(u * samples.size() - 0.5, 0.0, samples.size() - 1.0)
	var k := int(at)
	return lerpf(samples[k], samples[mini(k + 1, samples.size() - 1)], at - k)
