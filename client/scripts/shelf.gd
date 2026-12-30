extends "res://scripts/sheet.gd"
## Каталог предметов для обустройства комнаты на сервере.
## Слева плитки предметов по группам («Показывают сервер» и «Обстановка»),
## справа крупный живой 3D-вид выбранного предмета, варианты внешности, подключение, размер и опора.
## Ничего не отправляет на сервер: на вход получает каталог словарями, наружу отдаёт только сигнал picked.

signal picked(kind: String, look: String)

const Items := preload("res://scripts/world/items/items.gd")
const Kit := preload("res://scripts/widgets/kit.gd")
const Preview := preload("res://scripts/widgets/preview.gd")

const LOOK_NAMES := {
	"screen/wall": "На стену",
	"screen/stand": "На стойке",
	"screen/desk": "Со столом",
	"rack/tall": "Высокая",
	"rack/half": "Низкая",
	"cabinet/shelves": "Полки",
	"cabinet/tank": "Ёмкость",
	"breaker/wall": "Настенный",
	"table/work": "Рабочий",
	"table/round": "Круглый",
	"chair/wood": "Деревянный",
	"chair/office": "Офисный",
	"sofa/double": "Диван",
	"sofa/armchair": "Кресло",
	"plant/tall": "Дерево",
	"plant/pot": "Ящик",
	"lamp/floor": "Торшер",
	"lamp/arch": "На дуге",
	"divider/slats": "Рейки",
	"divider/panel": "Панель",
}

const BIND_NAMES := {
	"app": "приложения",
	"compose": "сервисы Compose",
	"container": "контейнеры",
	"unit": "службы",
	"process": "процессы",
	"folder": "папки",
}

const CARD_BG := Color(0.068, 0.084, 0.106)
const CARD_ACTIVE_BG := Color(0.132, 0.176, 0.226)
const CARD_BORDER := Color(0.165, 0.212, 0.264)
const CHIP_BG := Color(0.082, 0.102, 0.128)
const CHIP_ACTIVE_BG := Color(0.165, 0.220, 0.278)
const INSPECTOR_BG := Color(0.052, 0.066, 0.086)

var _all_items: Array[Dictionary] = []
var _visible_items: Array[Dictionary] = []
var _chosen_looks: Dictionary = {} # kind -> look_index
var _nav_rows: Array[Array] = []
var _at := -1
var _grid_cols := 3
var _wait_release_e := false
var _suppress_search := false

## Кэш текущих плиток для обновления подсветки и картинок по ключу.
var _cards: Array[PanelContainer] = []
var _card_thumbs: Array[TextureRect] = []
var _card_keys: Array[String] = []
var _look_chips: Array[Button] = []
var _shown_looks_kind := ""

var _count_label: Label
var _search: LineEdit
var _body: HBoxContainer
var _left_scroll: ScrollContainer
var _left_box: VBoxContainer
var _server_head: Label
var _server_grid: GridContainer
var _decor_head: Label
var _decor_grid: GridContainer
var _empty_box: PanelContainer
var _empty_title: Label
var _empty_note: Label
var _clear_btn: Button

var _right_panel: PanelContainer
var _right_col: VBoxContainer
var _preview_frame: PanelContainer
var _preview: Preview
var _preview_hint: Label
var _item_title: Label
var _place_badge: Label
var _looks_row: HBoxContainer
var _looks_label: Label
var _looks_box: HFlowContainer
var _note_label: Label
var _info_card: PanelContainer
var _binds_value: Label
var _size_value: Label
var _place_value: Label
var _pick_btn: Button
var _cancel_btn: Button
var _foot: Label


func setup(who: Node) -> void:
	_frame(who)
	column.add_theme_constant_override("separation", 12)

	# Верхняя строка: заголовок, счётчик и поиск по названию.
	var top := row(column, 14)
	top.alignment = BoxContainer.ALIGNMENT_CENTER
	var title := _text("Каталог предметов", 25, INK)
	top.add_child(title)
	_count_label = _text("", 15, SOFT)
	_count_label.size_flags_vertical = SIZE_SHRINK_CENTER
	top.add_child(_count_label)
	var spacer := Control.new()
	spacer.size_flags_horizontal = SIZE_EXPAND_FILL
	spacer.mouse_filter = MOUSE_FILTER_IGNORE
	top.add_child(spacer)
	_search = edit(top, "Поиск по названию…")
	_search.size_flags_horizontal = SIZE_FILL
	_search.custom_minimum_size = Vector2(310, 38)
	_search.select_all_on_focus = false
	_search.clear_button_enabled = true
	_search.keep_editing_on_text_submit = false
	_search.text_changed.connect(_on_search_changed)
	_search.text_submitted.connect(func(_v: String) -> void: _pick())

	# Основная двухколоночная область.
	_body = row(column, 18)
	_body.size_flags_vertical = SIZE_EXPAND_FILL
	_body.size_flags_horizontal = SIZE_EXPAND_FILL

	# Левая часть: скролл с двумя группами плиток.
	_left_scroll = ScrollContainer.new()
	_left_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_left_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	_left_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_left_scroll.size_flags_stretch_ratio = 1.48
	_left_scroll.follow_focus = false
	_body.add_child(_left_scroll)

	var left_margin := MarginContainer.new()
	left_margin.size_flags_horizontal = SIZE_EXPAND_FILL
	left_margin.add_theme_constant_override("margin_right", 10)
	left_margin.add_theme_constant_override("margin_top", 2)
	left_margin.add_theme_constant_override("margin_bottom", 4)
	_left_scroll.add_child(left_margin)

	_left_box = VBoxContainer.new()
	_left_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_left_box.add_theme_constant_override("separation", 10)
	left_margin.add_child(_left_box)

	_server_head = _group_heading("Показывают сервер", GO)
	_left_box.add_child(_server_head)
	_server_grid = GridContainer.new()
	_server_grid.columns = _grid_cols
	_server_grid.size_flags_horizontal = SIZE_EXPAND_FILL
	_server_grid.add_theme_constant_override("h_separation", 10)
	_server_grid.add_theme_constant_override("v_separation", 10)
	_left_box.add_child(_server_grid)

	_decor_head = _group_heading("Обстановка", AMBER)
	_left_box.add_child(_decor_head)
	_decor_grid = GridContainer.new()
	_decor_grid.columns = _grid_cols
	_decor_grid.size_flags_horizontal = SIZE_EXPAND_FILL
	_decor_grid.add_theme_constant_override("h_separation", 10)
	_decor_grid.add_theme_constant_override("v_separation", 10)
	_left_box.add_child(_decor_grid)

	# Заглушка для пустого каталога или пустого результата поиска.
	_empty_box = PanelContainer.new()
	_empty_box.add_theme_stylebox_override("panel", _card_style(INSPECTOR_BG, CARD_BORDER, 8, 22))
	_empty_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_empty_box.visible = false
	var empty_col := VBoxContainer.new()
	empty_col.add_theme_constant_override("separation", 8)
	_empty_title = line(empty_col, 20, INK, "Каталог пуст")
	_empty_note = line(empty_col, 15, SOFT, "")
	var clear_row := row(empty_col, 8)
	_clear_btn = button(clear_row, "Сбросить поиск", _clear_search, false)
	_empty_box.add_child(empty_col)
	_left_box.add_child(_empty_box)

	# Правая часть: карточка крупного предпросмотра и сведений о предмете.
	_right_panel = PanelContainer.new()
	_right_panel.size_flags_horizontal = SIZE_EXPAND_FILL
	_right_panel.size_flags_vertical = SIZE_EXPAND_FILL
	_right_panel.size_flags_stretch_ratio = 1.0
	_right_panel.add_theme_stylebox_override("panel", _card_style(INSPECTOR_BG, CARD_BORDER, 8, 16))
	_body.add_child(_right_panel)

	_right_col = VBoxContainer.new()
	_right_col.size_flags_horizontal = SIZE_EXPAND_FILL
	_right_col.size_flags_vertical = SIZE_EXPAND_FILL
	_right_col.add_theme_constant_override("separation", 10)
	_right_panel.add_child(_right_col)

	_preview_frame = PanelContainer.new()
	_preview_frame.size_flags_horizontal = SIZE_EXPAND_FILL
	_preview_frame.size_flags_vertical = SIZE_EXPAND_FILL
	_preview_frame.custom_minimum_size = Vector2(300, 200)
	var pbox := _card_style(Preview.STUDIO_BG, CARD_BORDER, 6, 2)
	_preview_frame.add_theme_stylebox_override("panel", pbox)
	_right_col.add_child(_preview_frame)

	var preview_stack := Control.new()
	preview_stack.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	preview_stack.size_flags_horizontal = SIZE_EXPAND_FILL
	preview_stack.size_flags_vertical = SIZE_EXPAND_FILL
	preview_stack.mouse_filter = MOUSE_FILTER_PASS
	_preview_frame.add_child(preview_stack)

	_preview = Preview.new()
	_preview.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_preview.thumb_ready.connect(_on_thumb_ready)
	preview_stack.add_child(_preview)

	_preview_hint = _text("Мышь — повернуть", 12, DIM)
	_preview_hint.set_anchors_and_offsets_preset(PRESET_BOTTOM_RIGHT, PRESET_MODE_MINSIZE, 8)
	_preview_hint.grow_horizontal = GROW_DIRECTION_BEGIN
	_preview_hint.grow_vertical = GROW_DIRECTION_BEGIN
	preview_stack.add_child(_preview_hint)

	# Название и бейдж поверхности установки.
	var title_row := row(_right_col, 10)
	title_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_item_title = line(title_row, 22, INK, "")
	_item_title.size_flags_horizontal = SIZE_EXPAND_FILL
	_item_title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_place_badge = _text("", 14, GO)
	_place_badge.size_flags_vertical = SIZE_SHRINK_CENTER
	_place_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.08, 0.16, 0.21), GO))
	title_row.add_child(_place_badge)

	# Переключатель вариантов внешности (looks).
	_looks_row = row(_right_col, 8)
	_looks_row.alignment = BoxContainer.ALIGNMENT_BEGIN
	_looks_label = _text("Вид:", 15, SOFT)
	_looks_label.size_flags_vertical = SIZE_SHRINK_CENTER
	_looks_row.add_child(_looks_label)
	_looks_box = HFlowContainer.new()
	_looks_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_looks_box.add_theme_constant_override("h_separation", 6)
	_looks_box.add_theme_constant_override("v_separation", 6)
	_looks_row.add_child(_looks_box)

	# Краткое пояснение.
	_note_label = line(_right_col, 15, SOFT, "")

	# Блок характеристик: что подключается, размер в метрах, куда ставится.
	_info_card = PanelContainer.new()
	_info_card.add_theme_stylebox_override("panel", _card_style(Color(0.042, 0.054, 0.070), Color(0.13, 0.17, 0.22), 6, 11))
	_right_col.add_child(_info_card)
	var info_grid := GridContainer.new()
	info_grid.columns = 2
	info_grid.size_flags_horizontal = SIZE_EXPAND_FILL
	info_grid.add_theme_constant_override("h_separation", 12)
	info_grid.add_theme_constant_override("v_separation", 5)
	_info_card.add_child(info_grid)

	_binds_value = _info_row(info_grid, "Подключается")
	_size_value = _info_row(info_grid, "Размер")
	_place_value = _info_row(info_grid, "Установка")

	# Кнопки выбора.
	var actions := row(_right_col, 10)
	_pick_btn = button(actions, "Выбрать   Enter", _pick, false)
	_pick_btn.size_flags_horizontal = SIZE_EXPAND_FILL
	_cancel_btn = button(actions, "Отмена   Esc", open.bind(false), false)

	# Нижняя подсказка клавиш.
	_foot = line(column, 14, SOFT, "↑ ↓ ← →  выбрать      Q / E или Tab  вид      Буквы  поиск      Enter  выбрать      Esc  закрыть")


func _ready() -> void:
	if get_viewport() != null:
		get_viewport().size_changed.connect(_fit)
	_fit()


## Открывает каталог с переданным списком предметов (в формате Items.kinds()) и прошлым выбором "kind/look".
func show_shelf(kinds: Array[Dictionary], last := "") -> void:
	_all_items = _normalize_catalog(kinds)
	_chosen_looks.clear()
	for entry: Dictionary in _all_items:
		_chosen_looks[entry.kind] = 0

	var want_kind := ""
	var want_look := ""
	var clean_last := Kit.clean(last)
	if not clean_last.is_empty():
		var slash := clean_last.find("/")
		if slash >= 0:
			want_kind = clean_last.left(slash)
			want_look = clean_last.substr(slash + 1)
		else:
			want_kind = clean_last

	if not want_kind.is_empty():
		for entry: Dictionary in _all_items:
			if entry.kind == want_kind:
				var idx: int = entry.looks.find(want_look)
				_chosen_looks[want_kind] = idx if idx >= 0 else 0
				break

	_suppress_search = true
	_search.text = ""
	_suppress_search = false

	_wait_release_e = Input.is_physical_key_pressed(KEY_E) or Input.is_action_pressed("interact")
	_fit()
	_apply_filter(want_kind)
	open(true)
	if get_viewport() != null and get_viewport().gui_get_focus_owner() == _search:
		_search.release_focus()


func selected_kind() -> String:
	return _visible_items[_at].kind if _at >= 0 and _at < _visible_items.size() else ""


func selected_look() -> String:
	if _at < 0 or _at >= _visible_items.size():
		return ""
	var entry := _visible_items[_at]
	var looks: Array[String] = entry.looks
	var idx := clampi(int(_chosen_looks.get(entry.kind, 0)), 0, maxi(looks.size() - 1, 0))
	return looks[idx] if not looks.is_empty() else ""


func visible_count() -> int:
	return _visible_items.size()


func is_thumbs_ready() -> bool:
	return not _preview.is_baking()


func preview_control() -> Preview:
	return _preview


func _opened() -> void:
	_preview.set_active(true)
	_refresh_inspector()


func _leaving() -> void:
	_wait_release_e = false
	_preview.set_active(false)
	_preview.clear_item()


func _fit() -> void:
	var win := get_viewport_rect().size
	if win.x <= 0.0 or win.y <= 0.0:
		win = Vector2(1600.0, 900.0)
	var wide := clampf(win.x - 72.0, 920.0, 1580.0)
	if win.x <= 1680.0:
		wide = minf(wide, 1360.0)
	var tall := clampf(win.y - 56.0, 560.0, 940.0)
	panel.custom_minimum_size = Vector2(wide, tall)
	column.custom_minimum_size = Vector2(wide - 44.0, tall - 44.0)

	var new_cols := 4 if wide >= 1420.0 else 3
	_preview_frame.custom_minimum_size = Vector2(300.0, clampf(tall * 0.36, 200.0, 340.0))
	_search.custom_minimum_size = Vector2(clampf(wide * 0.27, 250.0, 380.0), 38.0)

	if new_cols != _grid_cols:
		_grid_cols = new_cols
		_server_grid.columns = _grid_cols
		_decor_grid.columns = _grid_cols
		_rebuild_nav_rows()


func _normalize_catalog(raw_kinds: Array[Dictionary]) -> Array[Dictionary]:
	var server_group: Array[Dictionary] = []
	var decor_group: Array[Dictionary] = []
	for raw: Dictionary in raw_kinds:
		var kind := Kit.clean(raw.get("kind", ""))
		if kind.is_empty():
			continue
		var looks: Array[String] = []
		var raw_looks: Variant = raw.get("looks", [])
		if raw_looks is Array:
			for v: Variant in raw_looks:
				var cleaned := Kit.clean(v)
				if not cleaned.is_empty() and not (cleaned in looks):
					looks.append(cleaned)
		elif raw.has("look"):
			var one := Kit.clean(raw.get("look", ""))
			if not one.is_empty():
				looks.append(one)
		if looks.is_empty():
			looks.append("default")

		var title := Kit.clean(raw.get("title", ""))
		if title.is_empty():
			title = kind
		var note := Kit.clean(raw.get("note", ""))
		var on_default := Kit.clean(raw.get("on", ""))
		var on_by_look: Dictionary = {}
		if raw.get("on_by_look", null) is Dictionary:
			for lk: Variant in (raw.on_by_look as Dictionary).keys():
				on_by_look[Kit.clean(lk)] = Kit.clean((raw.on_by_look as Dictionary)[lk])

		var binds: Array[String] = []
		if raw.get("binds", null) is Array:
			for b: Variant in raw.binds:
				var cb := Kit.clean(b)
				if not cb.is_empty() and not (cb in binds):
					binds.append(cb)

		var entry := {
			"kind": kind,
			"looks": looks,
			"title": title,
			"search_key": _fold(title),
			"note": note,
			"on": on_default,
			"on_by_look": on_by_look,
			"binds": binds,
		}
		if binds.is_empty():
			decor_group.append(entry)
		else:
			server_group.append(entry)

	var out: Array[Dictionary] = []
	out.append_array(server_group)
	out.append_array(decor_group)
	return out


func _on_search_changed(_text: String) -> void:
	if _suppress_search:
		return
	var keep_kind := selected_kind()
	_apply_filter(keep_kind)


func _clear_search() -> void:
	_search.text = ""
	_on_search_changed("")
	if get_viewport() != null and get_viewport().gui_get_focus_owner() == _search:
		_search.release_focus()


## Программно задаёт строку поиска и сразу обновляет выдачу.
func set_search(query: String) -> void:
	_search.text = query
	_on_search_changed(query)


func _apply_filter(prefer_kind := "") -> void:
	var q := _fold(Kit.clean(_search.text))
	_visible_items.clear()
	for entry: Dictionary in _all_items:
		if q.is_empty() or (entry.search_key as String).contains(q):
			_visible_items.append(entry)

	_rebuild_tiles()
	_rebuild_nav_rows()

	if _visible_items.is_empty():
		_at = -1
	else:
		_at = 0
		if not prefer_kind.is_empty():
			for i in _visible_items.size():
				if _visible_items[i].kind == prefer_kind:
					_at = i
					break

	_update_count_label(q)
	_mark_tiles()
	_refresh_inspector()


func _update_count_label(q: String) -> void:
	var total := _all_items.size()
	var shown := _visible_items.size()
	if total == 0:
		_count_label.text = "Нет предметов"
	elif q.is_empty():
		_count_label.text = _plural_items(total)
	else:
		_count_label.text = "Найдено: %d из %d" % [shown, total]


func _rebuild_tiles() -> void:
	for grid: GridContainer in [_server_grid, _decor_grid]:
		for child in grid.get_children():
			grid.remove_child(child)
			child.free()
	_cards.clear()
	_card_thumbs.clear()
	_card_keys.clear()

	var server_n := 0
	var decor_n := 0
	for i in _visible_items.size():
		var entry := _visible_items[i]
		var is_server := not (entry.binds as Array).is_empty()
		var grid := _server_grid if is_server else _decor_grid
		if is_server:
			server_n += 1
		else:
			decor_n += 1

		var look := _look_for(entry)
		var tile := _build_tile(i, entry, look)
		grid.add_child(tile.card)
		_cards.append(tile.card)
		_card_thumbs.append(tile.thumb)
		_card_keys.append(tile.key)

	_server_head.visible = server_n > 0
	_server_grid.visible = server_n > 0
	_decor_head.visible = decor_n > 0
	_decor_grid.visible = decor_n > 0

	var is_empty := _visible_items.is_empty()
	_empty_box.visible = is_empty
	if is_empty:
		if _all_items.is_empty():
			_empty_title.text = "Каталог пуст"
			_empty_note.text = "Сейчас нет доступных предметов для расстановки."
			_clear_btn.visible = false
		else:
			_empty_title.text = "Ничего не найдено"
			_empty_note.text = "По запросу «%s» подходящих предметов нет." % Kit.clean(_search.text)
			_clear_btn.visible = true


func _build_tile(idx: int, entry: Dictionary, look: String) -> Dictionary:
	var card := PanelContainer.new()
	card.size_flags_horizontal = SIZE_EXPAND_FILL
	card.custom_minimum_size = Vector2(150, 146)
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	card.tooltip_text = entry.title
	card.add_theme_stylebox_override("panel", _tile_style(false))

	var box := VBoxContainer.new()
	box.mouse_filter = MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 6)
	card.add_child(box)

	var pic_frame := PanelContainer.new()
	pic_frame.mouse_filter = MOUSE_FILTER_IGNORE
	pic_frame.custom_minimum_size = Vector2(0, 96)
	pic_frame.add_theme_stylebox_override("panel", _card_style(Preview.THUMB_BG, Color(0.11, 0.14, 0.18), 5, 2))
	box.add_child(pic_frame)

	var thumb := TextureRect.new()
	thumb.mouse_filter = MOUSE_FILTER_IGNORE
	thumb.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	thumb.custom_minimum_size = Vector2(0, 92)
	thumb.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	thumb.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	var key := Preview.cache_key(entry.kind, look)
	var tex := _preview.request_thumb(entry.kind, look)
	if tex != null:
		thumb.texture = tex
	pic_frame.add_child(thumb)

	var cap_row := row(box, 6)
	cap_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var lbl := _text(entry.title, 15, INK)
	lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lbl.clip_text = true
	cap_row.add_child(lbl)

	var look_count: int = (entry.looks as Array).size()
	if look_count > 1:
		var badge := _text("%d" % look_count, 12, SOFT)
		badge.add_theme_stylebox_override("normal", _pill_style(Color(0.10, 0.13, 0.17), Color(0.22, 0.28, 0.35)))
		cap_row.add_child(badge)

	card.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			if get_viewport() != null and get_viewport().gui_get_focus_owner() == _search:
				_search.release_focus()
			_select_index(idx)
			if event.double_click:
				_pick())

	return {"card": card, "thumb": thumb, "key": key}


func _on_thumb_ready(key: String, texture: Texture2D) -> void:
	for i in _card_keys.size():
		if _card_keys[i] == key and i < _card_thumbs.size():
			_card_thumbs[i].texture = texture


func _rebuild_nav_rows() -> void:
	_nav_rows.clear()
	var server_indices: Array[int] = []
	var decor_indices: Array[int] = []
	for i in _visible_items.size():
		if (_visible_items[i].binds as Array).is_empty():
			decor_indices.append(i)
		else:
			server_indices.append(i)
	for group: Array[int] in [server_indices, decor_indices]:
		var pos := 0
		while pos < group.size():
			var end := mini(pos + _grid_cols, group.size())
			_nav_rows.append(group.slice(pos, end))
			pos = end


func _select_index(idx: int) -> void:
	if _visible_items.is_empty():
		_at = -1
		_refresh_inspector()
		return
	_at = clampi(idx, 0, _visible_items.size() - 1)
	_mark_tiles()
	_refresh_inspector()


func _mark_tiles() -> void:
	for i in _cards.size():
		_cards[i].add_theme_stylebox_override("panel", _tile_style(i == _at))
	if _at >= 0 and _at < _cards.size():
		_reveal_selected.call_deferred()


func _reveal_selected() -> void:
	if visible and _at >= 0 and _at < _cards.size() and _cards[_at].is_inside_tree():
		_left_scroll.ensure_control_visible(_cards[_at])


func _refresh_inspector() -> void:
	if _at < 0 or _at >= _visible_items.size():
		_clear_look_chips()
		_preview.clear_item()
		_preview_hint.visible = false
		_item_title.text = "Нет выбранного предмета"
		_place_badge.visible = false
		_looks_row.visible = false
		_note_label.text = ""
		_info_card.visible = false
		_pick_btn.disabled = true
		return

	var entry := _visible_items[_at]
	var kind: String = entry.kind
	var looks: Array[String] = entry.looks
	var look_idx := clampi(int(_chosen_looks.get(kind, 0)), 0, looks.size() - 1)
	var look := looks[look_idx]

	_preview_hint.visible = true
	_preview.show_item(kind, look)

	# Синхронизируем картинку плитки с выбранным вариантом внешности.
	if _at < _card_keys.size():
		var key := Preview.cache_key(kind, look)
		_card_keys[_at] = key
		var tex := _preview.request_thumb(kind, look)
		if tex != null:
			_card_thumbs[_at].texture = tex

	_item_title.text = entry.title
	_item_title.tooltip_text = entry.title

	var surface := _surface_for(entry, look)
	var is_wall := surface == "wall"
	_place_badge.visible = true
	_place_badge.text = "На стену" if is_wall else "На пол"
	var badge_color := GO if is_wall else AMBER
	_place_badge.add_theme_color_override("font_color", badge_color)
	_place_badge.add_theme_stylebox_override("normal", _pill_style(Color(0.07, 0.14, 0.19) if is_wall else Color(0.16, 0.12, 0.07), badge_color))

	# Переключатель вариантов (looks): перестраиваем только при смене типа предмета.
	_looks_row.visible = looks.size() > 1
	if looks.size() <= 1:
		_clear_look_chips()
	else:
		if _shown_looks_kind != kind or _look_chips.size() != looks.size():
			_clear_look_chips()
			_shown_looks_kind = kind
			for j in looks.size():
				var lk := looks[j]
				var chip := Button.new()
				chip.text = _look_title(kind, lk)
				chip.focus_mode = FOCUS_NONE
				chip.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
				chip.add_theme_font_size_override("font_size", 14)
				chip.add_theme_color_override("font_hover_color", INK)
				chip.add_theme_stylebox_override("pressed", _chip_style(true))
				var captured_j := j
				chip.pressed.connect(func() -> void: _set_look(captured_j))
				_looks_box.add_child(chip)
				_look_chips.append(chip)
		for j in _look_chips.size():
			var active := j == look_idx
			var chip := _look_chips[j]
			chip.add_theme_color_override("font_color", INK if active else SOFT)
			chip.add_theme_stylebox_override("normal", _chip_style(active))
			chip.add_theme_stylebox_override("hover", _chip_style(active, true))

	_note_label.text = entry.note
	_note_label.visible = not (entry.note as String).is_empty()

	_info_card.visible = true
	_binds_value.text = _binds_text(entry.binds)
	var foot := Items.footprint(kind, look)
	_size_value.text = "%s × %s × %s м  (Ш × Г × В)" % [_fmt_m(foot.size.x), _fmt_m(foot.size.z), _fmt_m(foot.size.y)]
	_place_value.text = "Крепится на стену" if is_wall else "Ставится на пол"
	_pick_btn.disabled = false


func _clear_look_chips() -> void:
	_shown_looks_kind = ""
	for chip in _looks_box.get_children():
		_looks_box.remove_child(chip)
		chip.free()
	_look_chips.clear()


func _set_look(look_idx: int) -> void:
	if _at < 0 or _at >= _visible_items.size():
		return
	var entry := _visible_items[_at]
	var looks: Array[String] = entry.looks
	if looks.size() <= 1:
		return
	var wrapped := posmod(look_idx, looks.size())
	if int(_chosen_looks.get(entry.kind, 0)) == wrapped:
		return
	_chosen_looks[entry.kind] = wrapped
	_refresh_inspector()


func _step_look(delta: int) -> void:
	if _at < 0 or _at >= _visible_items.size():
		return
	var entry := _visible_items[_at]
	var cur := int(_chosen_looks.get(entry.kind, 0))
	_set_look(cur + delta)


func _move_grid(dx: int, dy: int) -> void:
	if _visible_items.is_empty():
		return
	if _at < 0:
		_select_index(0)
		return
	if dx != 0:
		_select_index(posmod(_at + dx, _visible_items.size()))
		return
	if dy != 0 and not _nav_rows.is_empty():
		var row_i := 0
		var col_i := 0
		for r in _nav_rows.size():
			var c: int = _nav_rows[r].find(_at)
			if c >= 0:
				row_i = r
				col_i = c
				break
		var next_r := posmod(row_i + dy, _nav_rows.size())
		var next_row: Array = _nav_rows[next_r]
		var next_c := mini(col_i, next_row.size() - 1)
		_select_index(int(next_row[next_c]))


func _pick() -> void:
	if _at < 0 or _at >= _visible_items.size():
		return
	var kind := selected_kind()
	var look := selected_look()
	open(false)
	picked.emit(kind, look)


func _input(event: InputEvent) -> void:
	if not visible or not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.is_action("cycle_graphics"):
		return
	if not key.pressed:
		if key.physical_keycode == KEY_E or key.keycode == KEY_E or key.is_action("interact"):
			_wait_release_e = false
		return

	if key.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		open(false)
		return

	if key.is_action_pressed("ui_accept"):
		get_viewport().set_input_as_handled()
		_pick()
		return

	# Tab / Shift+Tab всегда переключают вариант внешности выбранного предмета.
	if key.keycode == KEY_TAB or key.physical_keycode == KEY_TAB:
		get_viewport().set_input_as_handled()
		if not key.echo:
			_step_look(-1 if key.shift_pressed else 1)
		return

	# Стрелки вверх и вниз всегда ведут по плиткам, даже если фокус в строке поиска.
	if key.is_action_pressed("ui_up", true):
		get_viewport().set_input_as_handled()
		_move_grid(0, -1)
		return
	if key.is_action_pressed("ui_down", true):
		get_viewport().set_input_as_handled()
		_move_grid(0, 1)
		return

	var search_focused := get_viewport() != null and get_viewport().gui_get_focus_owner() == _search

	# Влево/вправо ходят по плиткам, если строка поиска не редактирует непустой текст.
	if key.is_action_pressed("ui_left", true):
		if not search_focused or _search.text.is_empty():
			get_viewport().set_input_as_handled()
			_move_grid(-1, 0)
		return
	if key.is_action_pressed("ui_right", true):
		if not search_focused or _search.text.is_empty():
			get_viewport().set_input_as_handled()
			_move_grid(1, 0)
		return

	# Ctrl+F фокусирует строку поиска.
	if key.ctrl_pressed and (key.physical_keycode == KEY_F or key.keycode == KEY_F):
		get_viewport().set_input_as_handled()
		_search.grab_focus()
		_search.select_all()
		return

	if search_focused:
		# Остальной ввод букв, Backspace и редактирование принадлежат LineEdit поиска.
		return

	# Q / E переключают варианты внешности (когда вводят именно латинские Q/E или код клавиши без кириллицы).
	var is_q := (key.keycode == KEY_Q or key.physical_keycode == KEY_Q) and (key.unicode == 0 or key.unicode == 113 or key.unicode == 81)
	var is_e := (key.keycode == KEY_E or key.physical_keycode == KEY_E) and (key.unicode == 0 or key.unicode == 101 or key.unicode == 69)
	if is_q and not key.ctrl_pressed and not key.alt_pressed:
		get_viewport().set_input_as_handled()
		if not key.echo:
			_step_look(-1)
		return
	if is_e and not key.ctrl_pressed and not key.alt_pressed:
		get_viewport().set_input_as_handled()
		if not _wait_release_e and not key.echo:
			_step_look(1)
		return

	# Backspace при непустом поиске удаляет последний символ, даже если фокус был на плитках.
	if key.keycode == KEY_BACKSPACE and not _search.text.is_empty():
		get_viewport().set_input_as_handled()
		_search.text = _search.text.left(_search.text.length() - 1)
		_search.caret_column = _search.text.length()
		_on_search_changed(_search.text)
		return

	# Любые печатные буквы и цифры сразу начинают поиск по названию.
	if not key.ctrl_pressed and not key.alt_pressed and not key.meta_pressed and key.unicode >= 32:
		var ch := char(key.unicode)
		if ch != " " or not _search.text.is_empty():
			get_viewport().set_input_as_handled()
			_search.grab_focus()
			_search.text += ch
			_search.caret_column = _search.text.length()
			_on_search_changed(_search.text)
			return


func _look_for(entry: Dictionary) -> String:
	var looks: Array[String] = entry.looks
	var idx := clampi(int(_chosen_looks.get(entry.kind, 0)), 0, maxi(looks.size() - 1, 0))
	return looks[idx] if not looks.is_empty() else "default"


static func _surface_for(entry: Dictionary, look: String) -> String:
	var map: Dictionary = entry.get("on_by_look", {})
	if map.has(look) and not str(map[look]).is_empty():
		return str(map[look])
	var on_val := str(entry.get("on", ""))
	if on_val == "wall" or on_val == "floor":
		# Если у стандартного предмета есть on_by_look внутри Items (например screen/stand -> floor), учтём и его.
		var item_on := Items.placed_on(entry.kind, look)
		if entry.kind == "screen":
			return item_on
		return on_val
	return Items.placed_on(entry.kind, look)


static func _look_title(kind: String, look: String) -> String:
	return LOOK_NAMES.get("%s/%s" % [kind, look], look)


static func _binds_text(binds: Array) -> String:
	if binds.is_empty():
		return "Только обстановка"
	var parts: PackedStringArray = []
	for b: Variant in binds:
		var key := str(b)
		parts.append(BIND_NAMES.get(key, key))
	var joined := ", ".join(parts)
	return joined.left(1).to_upper() + joined.substr(1) if not joined.is_empty() else "Только обстановка"


static func _fmt_m(val: float) -> String:
	return ("%.2f" % maxf(val, 0.0)).replace(".", ",")


static func _fold(text: String) -> String:
	return text.to_lower().replace("ё", "е")


static func _plural_items(n: int) -> String:
	var mod100 := n % 100
	var mod10 := n % 10
	if mod100 >= 11 and mod100 <= 14:
		return "%d предметов" % n
	if mod10 == 1:
		return "%d предмет" % n
	if mod10 >= 2 and mod10 <= 4:
		return "%d предмета" % n
	return "%d предметов" % n


static func _group_heading(text: String, tone: Color) -> Label:
	var lbl := _text(text, 15, tone)
	lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	return lbl


static func _info_row(grid: GridContainer, label_text: String) -> Label:
	var key_lbl := _text(label_text, 14, SOFT)
	key_lbl.custom_minimum_size.x = 112
	grid.add_child(key_lbl)
	var val_lbl := line(grid, 14, INK, "")
	val_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	return val_lbl


static func _card_style(bg: Color, border: Color, radius: int, margin: float) -> StyleBoxFlat:
	var box := _box(bg, radius, margin)
	box.set_border_width_all(1)
	box.border_color = border
	return box


static func _tile_style(active: bool) -> StyleBoxFlat:
	var box := _box(CARD_ACTIVE_BG if active else CARD_BG, 7, 8)
	box.set_border_width_all(2 if active else 1)
	box.border_color = CHOSEN if active else CARD_BORDER
	if active:
		box.border_width_left = 5
	return box


static func _chip_style(active: bool, hover := false) -> StyleBoxFlat:
	var bg := CHIP_ACTIVE_BG if active else (CHIP_BG.lightened(0.06) if hover else CHIP_BG)
	var box := _box(bg, 5, 5)
	box.content_margin_left = 11
	box.content_margin_right = 11
	box.set_border_width_all(2 if active else 1)
	box.border_color = CHOSEN if active else CARD_BORDER
	return box


static func _pill_style(bg: Color, border: Color) -> StyleBoxFlat:
	var box := _box(bg, 5, 3)
	box.content_margin_left = 9
	box.content_margin_right = 9
	box.set_border_width_all(1)
	box.border_color = border.darkened(0.25)
	return box
