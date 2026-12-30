extends "res://scripts/sheet.gd"
## Простой список поверх мира: стрелки или мышь выбирают, Enter подтверждает, Esc закрывает.

signal picked(item: Dictionary)

var items: Array[Dictionary] = []
var at := 0

var _title: Label
var _rows := VBoxContainer.new()
var _scroll: ScrollContainer
var _cards: Array[PanelContainer] = []


func setup(who: Node) -> void:
	_frame(who, 560)
	_title = _text("", 26, INK)
	column.add_child(_title)
	_rows.add_theme_constant_override("separation", 6)
	_scroll = scroll(column, _rows, 560.0)
	column.add_child(_text("↑ ↓  выбрать      Enter  подтвердить      Esc  закрыть", 15, SOFT))


## Ключи пункта: title, note, sign — короткая метка слева, here — пункт, где игрок уже находится, now — слова об этом вместо «вы здесь».
func show_items(title: String, list: Array[Dictionary]) -> void:
	items = list
	_title.text = title
	_leaving()
	at = 0
	for k in items.size():
		var item := items[k]
		if item.get("here", false):
			at = k
		var card := PanelContainer.new()
		card.gui_input.connect(func(event: InputEvent) -> void:
			if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
				at = k
				_mark()
				if event.double_click:
					_pick())
		var strip := row(card, 14)
		var sign_label := _text(item.get("sign", ""), 22, AMBER)
		sign_label.custom_minimum_size.x = 44
		sign_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		strip.add_child(sign_label)
		var words := VBoxContainer.new()
		words.mouse_filter = MOUSE_FILTER_IGNORE
		words.add_theme_constant_override("separation", 1)
		words.add_child(_text(item.title + (" · " + item.get("now", "вы здесь") if item.get("here", false) else ""), 20, INK))
		words.add_child(_text(item.get("note", ""), 15, SOFT))
		strip.add_child(words)
		_rows.add_child(card)
		_cards.append(card)
	_mark()
	open(true)


func _leaving() -> void:
	for card in _cards:
		_rows.remove_child(card)
		card.queue_free()
	_cards.clear()


func _mark() -> void:
	for k in _cards.size():
		mark(_cards[k], k == at)
	if _cards:
		_reveal.call_deferred()


func _reveal() -> void:
	if at < _cards.size() and _cards[at].is_inside_tree():
		_scroll.ensure_control_visible(_cards[at])


func _pick() -> void:
	if items.is_empty():
		return
	open(false)
	if not items[at].get("here", false):
		picked.emit(items[at])


func _input(event: InputEvent) -> void:
	if not visible or not event is InputEventKey:
		return
	if event.is_action_pressed("ui_up", true):
		at = posmod(at - 1, items.size())
		_mark()
	elif event.is_action_pressed("ui_down", true):
		at = posmod(at + 1, items.size())
		_mark()
	elif event.is_action_pressed("ui_accept"):
		_pick()
	elif event.is_action_pressed("ui_cancel") or event.is_action_pressed("places"):
		open(false)
	elif event.is_action("cycle_graphics"):
		return
	get_viewport().set_input_as_handled()
