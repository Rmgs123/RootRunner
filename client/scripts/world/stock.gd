extends RefCounted
## Каталог для расстановки и названия предметов. Сами предметы собирает items/items.gd.

const Items := preload("res://scripts/world/items/items.gd")

const NAMES := {
	"screen/wall": "Экран на стену", "screen/stand": "Экран на стойке", "screen/desk": "Стол с монитором",
	"rack/tall": "Стойка", "rack/half": "Низкая стойка", "cabinet/shelves": "Шкаф для папки", "cabinet/tank": "Ёмкость для папки",
	"breaker/wall": "Рубильник", "table/work": "Рабочий стол", "table/round": "Круглый стол", "chair/wood": "Стул", "chair/office": "Кресло на колёсах",
	"sofa/double": "Диван", "sofa/armchair": "Кресло", "plant/tall": "Дерево в кашпо", "plant/pot": "Растение в ящике",
	"lamp/floor": "Торшер", "lamp/arch": "Лампа на дуге", "divider/slats": "Перегородка из реек", "divider/panel": "Глухая перегородка",
}


## Каталог для shelf.gd: предмет вместе с вариантами внешности.
static func groups() -> Array[Dictionary]:
	return Items.kinds()


## Запись предмета: kind, look, title, note, on, binds. Пусто, если эта версия такого не знает.
static func find(kind: String, look: String) -> Dictionary:
	for group in Items.kinds():
		if group.kind == kind and look in group.looks:
			return {"kind": kind, "look": look, "title": NAMES.get(kind + "/" + look, group.title), "note": "Подключается к серверу" if group.binds else "Обстановка",
				"on": Items.placed_on(kind, look), "binds": group.binds}
	return {}


static func footprint(kind: String, look: String) -> AABB:
	return Items.footprint(kind, look)


static func build(kind: String, look: String) -> Node3D:
	return Items.build(kind, look)


static func ghost(kind: String, look: String) -> Node3D:
	return Items.ghost(kind, look)


static func tint_ghost(node: Node3D, ok: bool) -> void:
	Items.tint_ghost(node, ok)
