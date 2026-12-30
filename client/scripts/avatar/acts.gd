extends RefCounted
## Жесты: куда идут кисти, наклон корпуса и головы, мимика. Только цели, саму позу решает motion.gd.
## Точки заданы от замеров тела каждого персонажа, поэтому рука приходит к подбородку и к талии при любом росте.
## Сторона: +1 левая рука, −1 правая. Оси тела: X влево, Y вверх, Z вперёд.

## Порядок и названия для меню.
const LIST := [["wave", "Помахать"], ["nod", "Кивнуть"], ["shake", "Покачать головой"], ["clap", "Похлопать"], ["cheer", "Порадоваться"],
	["think", "Задуматься"], ["hips", "Руки в боки"], ["stretch", "Потянуться"], ["bow", "Поклониться"]]
## Длительность. Ноль — поза держится, пока персонаж стоит.
const TIME := {"wave": 2.4, "nod": 1.3, "shake": 1.5, "clap": 2.4, "cheer": 1.9, "think": 0.0, "hips": 0.0, "stretch": 3.4, "bow": 2.0, "look": 4.2, "tablet": 0.0}
## Можно на ходу и сидя: занимает только верх тела.
const LIGHT := ["wave", "nod", "shake", "clap", "think", "tablet"]
## Выражение лица к жесту, см. faces.gd. Выбранная пользователем эмоция важнее.
const FACE := {"wave": "smile", "clap": "joy", "cheer": "laugh", "stretch": "shut", "bow": "smile", "nod": "smile"}


## Ладонь на боку у пояса, локоть в сторону.
static func hip_hand(m: RefCounted, side: float, chest: Basis) -> Dictionary:
	var hand: Dictionary = m.palm_on_body(side, deg_to_rad(84.0), deg_to_rad(38.0))
	hand.pole = chest * Vector3(side, -0.05, -0.55)
	hand.curl = 0.45
	return hand


## m — motion.gd: замеры, поза груди и головы. Возвращает {"left": рука, "right": рука, "head": Vector3(поворот, наклон, крен), "chest": Vector3, "drop": опускание таза}.
## Рука: at — запястье, pole — куда смотрит локоть, tip — пальцы, palm — куда смотрит ладонь, curl — сгиб пальцев, share — доля жеста у этой руки.
static func pose(name: String, t: float, m: RefCounted, chest: Basis, head: Transform3D) -> Dictionary:
	var out := {"head": Vector3.ZERO, "chest": Vector3.ZERO, "drop": 0.0}
	var arm: float = m.arm_length()
	match name:
		"wave":
			var swing := sin(t * TAU * 1.9) * smoothstep(0.15, 0.5, t)
			var tilt := Vector3(-0.32 + 0.42 * swing, 0.90, 0.12).normalized()
			out.right = {"at": m.shoulder(-1.0) + chest * (Vector3(-0.36 + 0.11 * swing, 0.26, 0.30) * arm), "pole": chest * Vector3(-0.75, -0.75, 0.05), "tip": chest * tilt, "palm": chest * Vector3(0.10, 0.0, 1.0), "curl": 0.25}
			out.head = Vector3(-0.06, 0.02, 0.05)
		"nod":
			out.head = Vector3(0, -0.22 * maxf(sin(t * TAU * 1.55), -0.25) * (1.0 - smoothstep(0.95, 1.3, t)), 0)
		"shake":
			out.head = Vector3(0.30 * sin(t * TAU * 1.45) * (1.0 - smoothstep(1.0, 1.5, t)), -0.03, 0)
		"clap":
			var open := 0.5 + 0.5 * cos(t * TAU * 2.7)
			for side: float in [1.0, -1.0]:
				out["left" if side > 0.0 else "right"] = {"at": m.middle() + chest * Vector3(side * (0.030 + 0.085 * open), -0.30 * arm + 0.01 * side, 0.60 * arm),
					"pole": chest * Vector3(side * 0.8, -0.7, -0.1), "tip": chest * Vector3(-side * 0.10, 0.55, 0.80), "palm": chest * Vector3(-side, 0.05, 0.0), "curl": 0.15}
			out.head = Vector3(0, 0.02, 0.03 * sin(t * 4.0))
		"cheer":
			var hop := absf(sin(t * TAU * 1.05))
			for side: float in [1.0, -1.0]:
				out["left" if side > 0.0 else "right"] = {"at": m.shoulder(side) + chest * (Vector3(side * 0.20, 0.74 + 0.08 * hop, 0.20) * arm), "pole": chest * Vector3(side * 0.9, -0.2, 0.25),
					"tip": chest * Vector3(-side * 0.05, 1.0, 0.05), "palm": chest * Vector3(-side * 0.6, 0.0, 0.8), "curl": 2.6}
			out.drop = 0.045 * (1.0 - hop)
			out.chest = Vector3(0, -0.06, 0)
			out.head = Vector3(0, 0.10, 0)
		"think":
			var chin: Vector3 = head * (m.chin as Vector3)
			# Голова опущена — кисть стоит прямее и ниже, иначе пальцы уходят в ворот и закрывают лицо.
			var bowed := clampf(m.head_down() / 0.6, 0.0, 1.0)
			var touch := chin + chest * Vector3(-0.045, lerpf(-0.038, -0.046, bowed), 0.060)
			out.right = {"at": touch, "pole": chest * Vector3(-0.22, -1.0, 0.20), "tip": chest * Vector3(0.25, 0.85, lerpf(-0.50, 0.0, bowed)), "palm": chest * Vector3(0.70, -0.20, -0.68), "curl": 2.2}
			# Вторая ладонь лежит на боку. На ходу, сидя и на корточках эта рука свободна.
			out.left = hip_hand(m, 1.0, chest)
			out.left.share = m.at_ease()
			out.joined = 1.0
			out.head = Vector3(-0.10 + 0.05 * sin(t * 0.7), -0.10, 0.07)
			out.chest = Vector3(0.0, 0.05, 0)
		"hips":
			for side: float in [1.0, -1.0]:
				out["left" if side > 0.0 else "right"] = hip_hand(m, side, chest)
			out.chest = Vector3(0, -0.03, 0)
		"stretch":
			var up := smoothstep(0.1, 1.1, t) * (1.0 - smoothstep(2.7, 3.4, t))
			for side: float in [1.0, -1.0]:
				out["left" if side > 0.0 else "right"] = {"at": m.middle() + chest * Vector3(side * 0.055, 0.93 * arm, -0.02), "pole": chest * Vector3(side, 0.0, 0.35),
					"tip": chest * Vector3(-side * 0.75, 0.55, 0.1), "palm": chest * Vector3(0, 1.0, 0.1), "curl": 1.0}
			out.chest = Vector3(0.0, -0.13 * up, 0.05 * sin(t * 1.9) * up)
			out.head = Vector3(0, 0.16 * up, 0)
		"bow":
			var down := smoothstep(0.0, 0.6, t) * (1.0 - smoothstep(1.2, 1.95, t))
			out.chest = Vector3(0, 0.55 * down, 0)
			out.head = Vector3(0, -0.22 * down, 0)
		"tablet":
			# Планшет держат обеими руками за края перед грудью, см. world/tablet.gd.
			for side: float in [1.0, -1.0]:
				out["left" if side > 0.0 else "right"] = {"at": m.middle() + chest * Vector3(side * 0.150, -0.36 * arm, 0.52 * arm), "pole": chest * Vector3(side * 0.7, -1.0, -0.1),
					"tip": chest * Vector3(-side * 0.15, 0.45, 0.88), "palm": chest * Vector3(-side, 0.10, -0.05), "curl": 0.9}
			out.head = Vector3(0, -0.24, 0)
		"look":
			out.head = Vector3(0.55 * sin(t * TAU / 4.2) * smoothstep(0.0, 0.6, t), 0.05 * sin(t * 2.1), 0)
	return out
