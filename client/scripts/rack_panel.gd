extends "res://scripts/sheet.gd"
## Снимок и последние изменения в этом сеансе. Управления службой или контейнером здесь нет.

signal help_requested(query: String)

const Monitor := preload("res://scripts/rack_monitor.gd")
const Rack := preload("res://scripts/world/rack.gd")
const PROBLEMS := {
	"waiting": "Запрашиваем сведения…", "lost": "Связь потеряна",
	"absent": "Источник не установлен", "denied": "У пользователя SSH нет доступа",
	"unavailable": "Источник не ответил",
}

var _monitor: Monitor
var _host: Label
var _tabs: Array[Button] = []
var _filter: LineEdit
var _status: Label
var _tree := Tree.new()
var _title: Label
var _state: Label
var _detail: Label
var _cpu: Label
var _memory: Label
var _more: Label
var _history: VBoxContainer
var _group: Dictionary
var _id := ""
var _code := ""
var _name := ""
var _drawing := false
var _lines: Array = []


func setup(who: Node) -> void:
	_frame(who, 1050)
	var heading := row(column, 18)
	heading.add_child(_text("Инженерный этаж", 26, INK))
	_host = _single(heading, 17, SOFT)
	_host.size_flags_horizontal = SIZE_EXPAND_FILL
	_host.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var bar := row(column)
	for tab: String in ["A", "B"]:
		var key := button(bar, "", _switch.bind(tab))
		key.toggle_mode = true
		key.custom_minimum_size.x = 225
		_tabs.append(key)
	_filter = edit(bar, "Найти по имени или состоянию")
	_filter.clear_button_enabled = true
	_filter.text_changed.connect(func(_value: String) -> void: _reset())
	_filter.text_submitted.connect(func(_value: String) -> void: _tree.grab_focus())
	var body := row(column, 22)
	_tree.columns = 3
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.custom_minimum_size = Vector2(554, 456)
	_tree.set_column_expand(0, false)
	_tree.set_column_custom_minimum_width(0, 60)
	_tree.set_column_expand(2, false)
	_tree.set_column_custom_minimum_width(2, 146)
	_tree.add_theme_constant_override("v_separation", 6)
	_tree.add_theme_font_size_override("font_size", 17)
	_tree.add_theme_stylebox_override("panel", _box(Color(0.076, 0.084, 0.095), 6, 8))
	_tree.item_selected.connect(_picked)
	body.add_child(_tree)
	var side := VBoxContainer.new()
	side.size_flags_horizontal = SIZE_EXPAND_FILL
	side.add_theme_constant_override("separation", 9)
	body.add_child(side)
	_title = _single(side, 24, INK)
	_state = _single(side, 19, SOFT)
	_detail = _single(side, 16, SOFT)
	side.add_child(gap(4))
	var stats := row(side, 16)
	_cpu = _metric(stats, "CPU")
	_memory = _metric(stats, "Память")
	_more = _single(side, 16, SOFT)
	side.add_child(HSeparator.new())
	side.add_child(_text("События за сеанс", 18, INK))
	_history = VBoxContainer.new()
	_history.add_theme_constant_override("separation", 7)
	var log_view := scroll(side, _history, 184, 184)
	log_view.custom_minimum_size.y = 184
	var foot := row(column)
	_status = _single(foot, 16, SOFT)
	_status.size_flags_horizontal = SIZE_EXPAND_FILL
	button(foot, "Справочник", _help)
	button(foot, "Esc   закрыть", open.bind(false))


func _single(parent: Control, size: int, tone: Color) -> Label:
	var label := _text("", size, tone)
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.clip_text = true
	label.mouse_filter = MOUSE_FILTER_PASS
	parent.add_child(label)
	return label


func _metric(parent: Control, title: String) -> Label:
	var face := PanelContainer.new()
	face.add_theme_stylebox_override("panel", _box(Color(0.101, 0.110, 0.125), 6, 12))
	face.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(face)
	var col := VBoxContainer.new()
	face.add_child(col)
	col.add_child(_text(title, 15, SOFT))
	return _single(col, 23, INK)


func show_for(feeds: RefCounted, code: String) -> void:
	_monitor = feeds.racks
	_monitor.changed.connect(_refresh)
	_host.text = ("" if feeds.live() else "Учебный пример   ·   ") + plain(feeds.record.get("name", "")) + "   ·   " + plain(feeds.record.get("address", ""))
	_host.tooltip_text = _host.text
	open(true)
	_switch(code)
	_tree.grab_focus()


func _leaving() -> void:
	_monitor.changed.disconnect(_refresh)
	_monitor = null
	_group = {}
	_lines.clear()
	_tree.clear()


func _switch(code: String) -> void:
	_group = _monitor.source(code)
	_filter.text = ""
	_reset(code if code.length() == 3 else "")


func _reset(code := "") -> void:
	_id = ""
	_name = ""
	_code = code
	_lines.clear()
	_refresh()


func _refresh() -> void:
	var service: bool = _group.prefix == "A"
	for k in 2:
		var group := _monitor.services if k == 0 else _monitor.docker
		var amount := str(group.rows.size()) + ("+" if group.cut else "") if group.status == "ok" else "—"
		_tabs[k].text = ("A    Службы" if k == 0 else "B    Docker") + "    ·    " + amount
		_tabs[k].set_pressed_no_signal(service == (k == 0))
	var fresh: bool = _group.status == "ok"
	if fresh:
		_status.text = "Снимок в " + _group.time + ("    ·    Показана часть списка" if _group.cut else "    ·    Только чтение")
	else:
		_status.text = PROBLEMS[_group.status] + ("    ·    Устарело с " + _group.time if _group.time else "")
	_status.add_theme_color_override("font_color", SOFT if fresh else AMBER)
	var query := _filter.text.strip_edges().to_lower()
	var rows: Dictionary = _group.rows
	var wanted: String = _group.slots.get(_code, "") if _code else _id
	var ids: Array[String] = []
	for id: String in _group.order:
		var item: Dictionary = rows[id]
		var text: String = item.name + " " + Monitor.STATES[item.state] + " " + item.detail
		if query.is_empty() or text.to_lower().contains(query):
			ids.append(id)
	if not wanted and not _code and ids:
		wanted = ids[0]
	# Снимок с изменениями только в показателях не сбивает прокрутку списка.
	var lines := [fresh]
	for id: String in ids:
		lines.append([id, rows[id].name, rows[id].state, _group.slots.find_key(id)])
	if _lines == lines:
		_display()
		return
	_lines = lines
	_drawing = true
	_tree.clear()
	var root := _tree.create_item()
	for id: String in ids:
		var item: Dictionary = rows[id]
		var node := _tree.create_item(root)
		node.set_metadata(0, id)
		var code: Variant = _group.slots.find_key(id)
		node.set_text(0, code if code != null else "")
		node.set_custom_color(0, DIM)
		node.set_text(1, item.name)
		node.set_tooltip_text(1, item.name)
		node.set_text(2, Monitor.STATES[item.state] if fresh else "Устарело")
		node.set_custom_color(2, Rack.TONE[item.state] if fresh else DIM)
		if id == wanted:
			node.select(0)
			_id = id
			_name = item.name
			_code = ""
	_drawing = false
	if _tree.get_selected():
		_tree.scroll_to_item(_tree.get_selected())
	_display()


func _picked() -> void:
	if not _drawing and _tree.get_selected():
		_id = _tree.get_selected().get_metadata(0)
		_name = _group.rows[_id].name
		_code = ""
		_display()


func _display() -> void:
	for child in _history.get_children():
		_history.remove_child(child)
		child.queue_free()
	var item: Dictionary = _group.rows.get(_id, {})
	var fresh: bool = _group.status == "ok"
	_title.text = _name if _name else ("Службы systemd" if _group.prefix == "A" else "Контейнеры Docker")
	_title.tooltip_text = _title.text
	_state.add_theme_color_override("font_color", Rack.TONE[item.state] if fresh and item else AMBER)
	_cpu.text = "—"
	_memory.text = "—"
	_detail.text = ""
	_more.text = ""
	if not item:
		if not fresh:
			_state.text = PROBLEMS[_group.status]
		elif _group.rows.is_empty():
			_state.text = "Список пуст"
		elif _id:
			_state.text = "В текущей выборке нет этого объекта"
		elif _code:
			_state.text = "Стойка %s свободна" % _code
		else:
			_state.text = "Совпадений нет"
		return
	_state.text = ("" if fresh else "Устарело   ·   ") + Monitor.STATES[item.state]
	_detail.text = item.detail
	_detail.tooltip_text = item.detail
	if item.get("cpu_pct") != null:
		_cpu.text = "%.2f %%" % item.cpu_pct
	if item.get("memory") != null:
		_memory.text = "%.1f МиБ" % (item.memory / 1048576.0)
	elif item.get("usage") != null:
		_memory.text = item.usage
	if _group.prefix == "B":
		_more.text = "ID    " + _id.left(12)
	elif item.get("restarts") != null:
		_more.text = "Автоперезапусков    " + str(item.restarts)
	for event: String in item.events:
		line(_history, 16, SOFT, event)


func _help() -> void:
	var query := "службы" if _group.prefix == "A" else "docker"
	if _group.status == "denied":
		query += " нет прав"
	elif _group.rows.get(_id, {}).get("state") == "restarting":
		query = "контейнер постоянно перезапускается" if _group.prefix == "B" else "служба перезапускается"
	open(false)
	help_requested.emit(query)
