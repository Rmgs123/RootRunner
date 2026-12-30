extends RefCounted
## Входная точка виджетов для экранов комнаты сервера (формат rootrunner.room.v1).
## Чистая отрисовка внутри area: ничего не хранит, узлов не создаёт, в сеть и файлы не ходит, словари не меняет.

const Kit := preload("res://scripts/widgets/kit.gd")
const Space := preload("res://scripts/widgets/space.gd")
const State := preload("res://scripts/widgets/state.gd")
const Load := preload("res://scripts/widgets/load.gd")
const Log := preload("res://scripts/widgets/log.gd")
const App := preload("res://scripts/widgets/app.gd")


## Какие виды виджетов подходят указанному типу источника.
static func views(kind: String) -> PackedStringArray:
	match Kit.clean(kind):
		"folder":
			return PackedStringArray(["space"])
		"compose", "container", "unit":
			return PackedStringArray(["state", "load", "log"])
		"process":
			return PackedStringArray(["state", "load"])
		"app":
			return PackedStringArray(["app"])
		_:
			return PackedStringArray()


## Рисует виджет внутри area и возвращает написанный текст в порядке рисования.
static func paint(canvas: CanvasItem, area: Rect2, widget: Dictionary, extra: Dictionary = {}) -> PackedStringArray:
	if canvas == null or area.size.x <= 0.0 or area.size.y <= 0.0:
		return PackedStringArray()
	var c := Kit.ctx(canvas, area)
	var view := Kit.clean(widget.get("view", ""))
	match view:
		"space":
			Space.paint(c, widget, extra)
		"state":
			State.paint(c, widget, extra)
		"load":
			Load.paint(c, widget, extra)
		"log":
			Log.paint(c, widget, extra)
		"app":
			App.paint(c, widget, extra)
		_:
			_unknown(c, widget)
	return c.said


static func _unknown(c: Dictionary, widget: Dictionary) -> void:
	var t := Kit.tier(c.area)
	var fresh := Kit.freshness_of(widget)
	var title := Kit.clean(widget.get("title", ""))
	if title.is_empty():
		title = "Экран"
	if fresh == "denied":
		var body := Kit.frame(c, title, "", "denied", Kit.DENIED, "", t, "middle")
		Kit.draw_denied(c, body, t)
		return
	var body := Kit.frame(c, title, "", fresh, Kit.SLATE, "", t, "middle")
	Kit.draw_notice(c, body, t, "unknown", "Неизвестный вид", Kit.DASH, Kit.SLATE)
