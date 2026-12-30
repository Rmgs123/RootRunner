extends "res://scripts/sheet.gd"
## Окно «Доступ ИИ к серверам»: один флажок на сервер, описание для модели и готовые настройки подключения.
## Само окно ничего не сохраняет и никого не отключает: отправляет сигналы allow_wanted, about_wanted,
## close_sessions_wanted, а подтверждённое состояние и ошибки получает через show_access / update / report_error.
## Файлы настроек Claude Code, Codex и Antigravity не читаются и не изменяются.

signal allow_wanted(id: String, on: bool)
signal about_wanted(id: String, text: String)
signal close_sessions_wanted(id: String)

const Kit := preload("res://scripts/widgets/kit.gd")

const APPS := ["claude", "codex", "antigravity"]
const APP_TITLES := {
	"claude": "Claude Code",
	"codex": "Codex",
	"antigravity": "Antigravity",
}
const APP_DOCS := {
	"claude": "code.claude.com/docs/en/mcp · 29.12.2026",
	"codex": "developers.openai.com/codex/mcp · 29.12.2026",
	"antigravity": "antigravity.google/docs/mcp · 29.12.2026",
}

const MAX_ABOUT_LEN := 120

const CARD_BG := Color(0.056, 0.070, 0.090)
const CARD_OPEN_BG := Color(0.054, 0.082, 0.096)
const CARD_BORDER := Color(0.165, 0.215, 0.270)
const CODE_BG := Color(0.018, 0.024, 0.033)
const SIDE_BG := Color(0.046, 0.058, 0.076)
const DANGER_RED := Color(0.96, 0.38, 0.32)
const WARN_BG := Color(0.165, 0.110, 0.052)
const ERR_BG := Color(0.180, 0.068, 0.068)
const OK_BG := Color(0.052, 0.118, 0.092)
const INFO_BG := Color(0.046, 0.086, 0.112)

const MAX_PANEL_W := 1120.0
const MAX_PANEL_H := 760.0

var _ready_done := false
var _running := false
var _connector := ""
var _dir := ""
var _servers: Array[Dictionary] = []
var _servers_by_id := {}

## Ожидающие ответа переключения: id -> {target: bool, prev: bool, sessions: int}
var _pending := {}
## Ошибки переключения / описания по серверу: id -> String
var _errors := {}
## Последнее подтверждённое действие отзыва, чтобы показать сколько сеансов закрылось: id -> String
var _notes := {}

## Узлы строк серверов, переиспользуемые на месте: id -> Dictionary
var _rows := {}
var _order: Array[String] = []
var _card_styles := {}
var _pill_styles := {}
static var _chk_on: ImageTexture
static var _chk_off: ImageTexture
static var _chk_dis_on: ImageTexture
static var _chk_dis_off: ImageTexture
var _selected_app := "claude"
var _filter_text := ""
var _copied_until := 0
var last_copied_text := ""

var _body_box: VBoxContainer
var _title_lbl: Label
var _status_pill: PanelContainer
var _status_lbl: Label
var _counts_lbl: Label
var _btn_close: Button
var _intro_lbl: Label
var _split: HBoxContainer
var _left_col: VBoxContainer
var _filter_row: HBoxContainer
var _filter_edit: LineEdit
var _filter_count: Label
var _list_scroll: ScrollContainer
var _list_box: VBoxContainer
var _empty_card: PanelContainer
var _empty_title: Label
var _empty_note: Label

var _right_card: PanelContainer
var _app_tabs := {}
var _app_where: Label
var _no_conn_card: PanelContainer
var _no_conn_lbl: Label
var _code_edit: TextEdit
var _copy_btn: Button
var _command_btn: Button
var _copy_status: Label
var _doc_lbl: Label
var _foot_lbl: Label


func setup(who: Node) -> void:
	if _ready_done:
		player = who
		return
	_ready_done = true
	_frame(who, MAX_PANEL_W)
	column.add_theme_constant_override("separation", 10)

	# Шапка окна
	var head := row(column, 12)
	head.alignment = BoxContainer.ALIGNMENT_CENTER
	_title_lbl = _text("Доступ ИИ к серверам", 24, INK)
	head.add_child(_title_lbl)

	_status_pill = _pill_box(INFO_BG, CARD_BORDER)
	_status_lbl = _text("", 14, SOFT)
	_status_pill.add_child(_status_lbl)
	head.add_child(_status_pill)

	_counts_lbl = _text("", 14, DIM)
	_counts_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(_counts_lbl)

	_btn_close = button(head, "Закрыть", _back)
	_btn_close.add_theme_font_size_override("font_size", 14)

	# Две строки понятным языком, без термина MCP (ровно 2 строки без висячих слов)
	_intro_lbl = line(column, 14, SOFT,
		"Откройте нужные серверы ИИ-помощнику — он сможет запускать команды от вашей учётной записи без паролей и ключей.\nПо умолчанию все серверы закрыты. Снимите галочку — доступ и активные сеансы ИИ сразу прекратятся.")

	# Основная двухколоночная область
	_split = row(column, 16)
	_split.size_flags_vertical = SIZE_EXPAND_FILL

	# Левая колонка: список серверов
	_left_col = VBoxContainer.new()
	_left_col.size_flags_horizontal = SIZE_EXPAND_FILL
	_left_col.size_flags_stretch_ratio = 1.48
	_left_col.size_flags_vertical = SIZE_EXPAND_FILL
	_left_col.add_theme_constant_override("separation", 8)
	_split.add_child(_left_col)

	_filter_row = row(_left_col, 8)
	_filter_edit = edit(_filter_row, "Поиск по названию, адресу или описанию…")
	_filter_edit.add_theme_font_size_override("font_size", 15)
	_filter_edit.select_all_on_focus = false
	_filter_edit.text_changed.connect(_on_filter_changed)
	_filter_count = _text("", 13, DIM)
	_filter_count.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_filter_row.add_child(_filter_count)

	_list_scroll = ScrollContainer.new()
	_list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_list_scroll.follow_focus = true
	_list_scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_list_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	_left_col.add_child(_list_scroll)

	_list_box = VBoxContainer.new()
	_list_box.size_flags_horizontal = SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override("separation", 8)
	var list_inset := MarginContainer.new()
	list_inset.size_flags_horizontal = SIZE_EXPAND_FILL
	list_inset.add_theme_constant_override("margin_right", 8)
	list_inset.add_child(_list_box)
	_list_scroll.add_child(list_inset)

	_empty_card = _card_box(CARD_BG, CARD_BORDER, 4, 16.0)
	_empty_card.visible = false
	_list_box.add_child(_empty_card)
	var empty_col := VBoxContainer.new()
	empty_col.add_theme_constant_override("separation", 4)
	_empty_card.add_child(empty_col)
	_empty_title = line(empty_col, 17, INK, "Сохранённых серверов пока нет")
	_empty_note = line(empty_col, 14, SOFT, "Добавьте сервер в списке серверов (клавиша Tab или на терминале в Home), и здесь появится переключатель доступа для ИИ.")

	# Правая колонка: «Как подключить»
	_right_card = _card_box(SIDE_BG, CARD_BORDER, 1, 14.0)
	_right_card.size_flags_horizontal = SIZE_EXPAND_FILL
	_right_card.size_flags_stretch_ratio = 1.0
	_right_card.size_flags_vertical = SIZE_EXPAND_FILL
	_split.add_child(_right_card)

	var side := VBoxContainer.new()
	side.size_flags_vertical = SIZE_EXPAND_FILL
	side.add_theme_constant_override("separation", 10)
	_right_card.add_child(side)

	line(side, 18, INK, "Как подключить")
	line(side, 13, SOFT, "Выберите приложение с ИИ, скопируйте настройку и перезапустите его, если оно уже открыто.")

	var tabs := row(side, 6)
	var grp := ButtonGroup.new()
	for app_id: String in APPS:
		var b := button(tabs, APP_TITLES[app_id], _select_app.bind(app_id))
		b.toggle_mode = true
		b.button_group = grp
		b.size_flags_horizontal = SIZE_EXPAND_FILL
		b.add_theme_font_size_override("font_size", 14)
		_app_tabs[app_id] = b

	_app_where = line(side, 13, SOFT, "")

	_no_conn_card = _card_box(WARN_BG, AMBER, 4, 12.0)
	_no_conn_card.visible = false
	side.add_child(_no_conn_card)
	_no_conn_lbl = line(_no_conn_card, 13, Color(1.0, 0.86, 0.68),
		"Коннектор в этой сборке RootRunner не найден. Подключить внешние программы с ИИ пока нельзя — положите рядом файл коннектора или используйте полную сборку.")

	_code_edit = TextEdit.new()
	_code_edit.editable = false
	_code_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_code_edit.scroll_fit_content_height = false
	_code_edit.size_flags_vertical = SIZE_EXPAND_FILL
	_code_edit.size_flags_horizontal = SIZE_EXPAND_FILL
	_code_edit.custom_minimum_size = Vector2(260, 148)
	_code_edit.add_theme_font_override("font", Kit.mono_font())
	_code_edit.add_theme_font_size_override("font_size", 13)
	_code_edit.add_theme_color_override("font_readonly_color", INK)
	_code_edit.add_theme_color_override("font_color", INK)
	var code_sb := _box(CODE_BG, 6, 10)
	code_sb.set_border_width_all(1)
	code_sb.border_color = CARD_BORDER
	_code_edit.add_theme_stylebox_override("normal", code_sb)
	_code_edit.add_theme_stylebox_override("read_only", code_sb)
	side.add_child(_code_edit)

	var copy_row := row(side, 10)
	_copy_btn = button(copy_row, "Скопировать", _copy_config)
	_copy_btn.add_theme_font_size_override("font_size", 15)
	_command_btn = button(copy_row, "Команда для терминала", func() -> void: _copy(command_for(_selected_app, _connector, _dir)))
	_command_btn.add_theme_font_size_override("font_size", 15)
	_copy_status = _text("", 13, DONE)
	_copy_status.size_flags_horizontal = SIZE_EXPAND_FILL
	_copy_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	copy_row.add_child(_copy_status)

	_doc_lbl = line(side, 12, DIM, "")

	_foot_lbl = line(column, 13, DIM, "Tab  переход по полям    Пробел  флажок    Enter в описании  сохранить    Esc  закрыть")

	_app_tabs[_selected_app].set_pressed_no_signal(true)
	_refresh_connect_section()


## Открывает окно доступа ИИ.
## data: {servers: [{id, name, address, about, allowed, sessions, busy}], running, connector}
func show_access(data: Dictionary) -> void:
	_pending.clear()
	_errors.clear()
	_notes.clear()
	_filter_text = ""
	if _filter_edit != null:
		_filter_edit.text = ""
	_fit_to_viewport()
	_apply_data(data, true)
	open(true)
	var id: String = data.get("focus", "")
	if _rows.has(id):
		(_rows[id].check as CheckBox).grab_focus()
		_list_scroll.ensure_control_visible.call_deferred(_rows[id].card)
	else:
		_focus_initial()


## Обновляет данные на лету без потери фокуса, прокрутки и набранного текста в описании или поиске.
func update(data: Dictionary) -> void:
	var prev_scroll := _list_scroll.scroll_vertical if _list_scroll != null else 0
	_apply_data(data, false)
	if _list_scroll != null:
		_list_scroll.scroll_vertical = prev_scroll


## Сообщает об ошибке изменения допуска для сервера id: снимает ожидание, возвращает прежнее состояние и показывает причину.
func report_error(id: String, reason: String) -> void:
	var clean_id := _clean_cap(id, 128)
	var clean_reason := _clean_cap(reason, 220)
	if clean_reason.is_empty():
		clean_reason = "Не удалось применить изменение."
	_pending.erase(clean_id)
	_notes.erase(clean_id)
	_errors[clean_id] = clean_reason
	if _rows.has(clean_id) and _servers_by_id.has(clean_id):
		_update_row(_rows[clean_id], _servers_by_id[clean_id], false)


func _focus_initial() -> void:
	for id: String in _order:
		if _rows.has(id) and _rows[id].card.visible:
			(_rows[id].check as CheckBox).grab_focus()
			return
	_btn_close.grab_focus()


func _fit_to_viewport() -> void:
	var vp := get_viewport()
	if vp == null:
		return
	var sz := vp.get_visible_rect().size
	if sz.x <= 0.0 or sz.y <= 0.0:
		return
	var w := minf(MAX_PANEL_W, maxf(680.0, sz.x - 84.0))
	var h := minf(MAX_PANEL_H, maxf(460.0, sz.y - 92.0))
	column.custom_minimum_size = Vector2(w, h)


func _apply_data(data: Dictionary, reset_edits: bool) -> void:
	_running = bool(data.get("running", false))
	_dir = data.get("dir", "")
	if data.has("problem"):
		_intro_lbl.text = data.problem if data.problem else "ИИ выполняет команды с правами выбранной учётной записи. Снимите флажок, чтобы сразу закрыть доступ и сеансы ИИ.\nПароль или фразу ключа введите при личном входе по маршруту записи. После перезапуска их нужно ввести снова."
		_intro_lbl.add_theme_color_override("font_color", AMBER if data.problem else SOFT)
	var new_conn: String = data.get("connector", "")
	var conn_changed := new_conn != _connector
	_connector = new_conn

	var parsed: Array[Dictionary] = []
	var seen := {}
	var raw_servers: Variant = data.get("servers", [])
	if raw_servers is Array:
		for item: Variant in raw_servers:
			if not item is Dictionary:
				continue
			var d: Dictionary = item
			var id := _clean_cap(d.get("id", ""), 128)
			if id.is_empty() or seen.has(id):
				continue
			seen[id] = true
			var name := _clean_cap(d.get("name", ""), 96)
			var address := _clean_cap(d.get("address", ""), 128)
			var about := _clean_cap(d.get("about", ""), MAX_ABOUT_LEN)
			var user := _clean_cap(d.get("user", ""), 64)
			if user.is_empty():
				user = extract_user(address)
			var allowed := bool(d.get("allowed", false))
			var sessions := maxi(int(d.get("sessions", 0)), 0)
			var busy := bool(d.get("busy", false)) and sessions > 0
			var err := _clean_cap(d.get("error", ""), 220)
			var has_pending_flag := d.has("pending")
			var pending_flag := bool(d.get("pending", false))
			parsed.append({
				"id": id,
				"name": name,
				"address": address,
				"user": user,
				"about": about,
				"allowed": allowed,
				"sessions": sessions,
				"busy": busy,
				"error": err,
				"has_pending": has_pending_flag,
				"pending": pending_flag,
			})

	_servers = parsed
	_servers_by_id.clear()
	for s: Dictionary in _servers:
		_servers_by_id[s.id] = s
		_reconcile_pending(s)

	# Удаляем строки серверов, которых больше нет в списке (без оставления сирот).
	var removed_ids: Array[String] = []
	for old_id: String in _rows.keys():
		if not _servers_by_id.has(old_id):
			removed_ids.append(old_id)
	for old_id: String in removed_ids:
		var rec: Dictionary = _rows[old_id]
		var card: PanelContainer = rec.card
		if card.get_parent() != null:
			card.get_parent().remove_child(card)
		card.free()
		_rows.erase(old_id)
		_pending.erase(old_id)
		_errors.erase(old_id)
		_notes.erase(old_id)

	# Переиспользуем или создаём строки по порядку.
	_order.clear()
	for idx in _servers.size():
		var s: Dictionary = _servers[idx]
		_order.append(s.id)
		var rec: Dictionary
		if _rows.has(s.id):
			rec = _rows[s.id]
		else:
			rec = _make_row(s.id)
			_rows[s.id] = rec
		_update_row(rec, s, reset_edits)
		# +1 из-за _empty_card на позиции 0
		if rec.card.get_index() != idx + 1:
			_list_box.move_child(rec.card, idx + 1)

	_apply_filter()
	_refresh_header()
	if conn_changed or reset_edits:
		_refresh_connect_section()


func _reconcile_pending(s: Dictionary) -> void:
	var id: String = s.id
	if not s.error.is_empty():
		_pending.erase(id)
		_notes.erase(id)
		_errors[id] = s.error
		return
	if _pending.has(id):
		var p: Dictionary = _pending[id]
		var target: bool = p.target
		if s.allowed == target:
			_pending.erase(id)
			_errors.erase(id)
			if not target:
				var closed_n: int = p.sessions
				_notes[id] = ("Доступ закрыт. Прервано подключений ИИ: %d." % closed_n) if closed_n > 0 else "Доступ закрыт. Активных подключений не было."
			else:
				_notes.erase(id)
		elif s.has_pending and not s.pending:
			# Сервер явно снял ожидание без переключения — откат к подтверждённому значению.
			_pending.erase(id)
			_errors[id] = "Изменение не подтверждено."


func _make_row(id: String) -> Dictionary:
	_ensure_check_icons()
	var card := _card_box(CARD_BG, CARD_BORDER, 4, 9.0)
	card.size_flags_horizontal = SIZE_EXPAND_FILL
	_list_box.add_child(card)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 5)
	card.add_child(col)

	# Строка 1: название, адрес и бейдж состояния
	var top := row(col, 8)
	var name_box := VBoxContainer.new()
	name_box.size_flags_horizontal = SIZE_EXPAND_FILL
	name_box.add_theme_constant_override("separation", 1)
	top.add_child(name_box)

	var name_lbl := _text("", 17, INK)
	name_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_lbl.clip_text = true
	name_box.add_child(name_lbl)

	var addr_lbl := _text("", 13, SOFT)
	addr_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	addr_lbl.clip_text = true
	name_box.add_child(addr_lbl)

	var badge_pill := _pill_box(INFO_BG, CARD_BORDER)
	badge_pill.size_flags_vertical = SIZE_SHRINK_CENTER
	var badge_lbl := _text("", 13, DIM)
	badge_pill.add_child(badge_lbl)
	top.add_child(badge_pill)

	# Строка 2: флажок «Разрешить доступ ИИ» + кнопка «Закрыть сеансы» при открытых сеансах
	var ctrl_row := row(col, 10)
	var check := CheckBox.new()
	check.text = "Разрешить доступ ИИ"
	check.theme = skin()
	check.focus_mode = FOCUS_ALL
	check.add_theme_font_size_override("font_size", 15)
	check.add_theme_color_override("font_color", INK)
	check.add_theme_color_override("font_hover_color", INK)
	check.add_theme_color_override("font_focus_color", CHOSEN)
	check.add_theme_color_override("font_pressed_color", DONE)
	check.add_theme_color_override("font_hover_pressed_color", DONE)
	check.add_theme_color_override("font_disabled_color", AMBER)
	check.add_theme_icon_override("checked", _chk_on)
	check.add_theme_icon_override("unchecked", _chk_off)
	check.add_theme_icon_override("checked_disabled", _chk_dis_on)
	check.add_theme_icon_override("unchecked_disabled", _chk_dis_off)
	check.toggled.connect(_on_allow_toggled.bind(id))
	ctrl_row.add_child(check)

	var wait_lbl := _text("", 13, AMBER)
	wait_lbl.size_flags_horizontal = SIZE_EXPAND_FILL
	wait_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	ctrl_row.add_child(wait_lbl)

	var close_btn := button(ctrl_row, "Закрыть сеансы", _on_close_sessions.bind(id))
	close_btn.add_theme_font_size_override("font_size", 13)
	close_btn.visible = false
	_style_danger_btn(close_btn)

	# Строка 3: описание для модели
	var about_row := row(col, 8)
	var about_cap := _text("Для модели", 13, DIM)
	about_cap.custom_minimum_size.x = 84.0
	about_cap.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	about_row.add_child(about_cap)

	var about_edit := edit(about_row, "Например: Основной сайт")
	about_edit.max_length = MAX_ABOUT_LEN
	about_edit.select_all_on_focus = false
	about_edit.add_theme_font_size_override("font_size", 14)
	about_edit.text_submitted.connect(_on_about_commit.bind(id))
	about_edit.focus_exited.connect(_on_about_blur.bind(id))

	# Строка 4: пояснение прав / отзыва / ошибки (видна по делу)
	var note_card := _card_box(INFO_BG, CARD_BORDER, 3, 8.0)
	note_card.visible = false
	col.add_child(note_card)
	var note_lbl := line(note_card, 13, SOFT, "")

	return {
		"id": id,
		"card": card,
		"name_lbl": name_lbl,
		"addr_lbl": addr_lbl,
		"badge_pill": badge_pill,
		"badge_lbl": badge_lbl,
		"check": check,
		"wait_lbl": wait_lbl,
		"close_btn": close_btn,
		"about_edit": about_edit,
		"about_confirmed": "",
		"about_sent": "",
		"note_card": note_card,
		"note_lbl": note_lbl,
		"card_key": "",
		"pill_key": "",
		"note_key": "",
	}


func _update_row(rec: Dictionary, s: Dictionary, reset_edits: bool) -> void:
	var id: String = s.id
	var title: String = s.name if not s.name.is_empty() else "Без названия"
	(rec.name_lbl as Label).text = title
	(rec.name_lbl as Label).tooltip_text = title
	(rec.addr_lbl as Label).text = s.address
	(rec.addr_lbl as Label).tooltip_text = s.address

	var is_pending: bool = _pending.has(id) or (s.has_pending and s.pending)
	var err_text: String = _errors.get(id, "")
	var note_text: String = _notes.get(id, "")
	var is_root: bool = s.user.to_lower() == "root"

	# Флажок ВСЕГДА показывает подтверждённое состояние!
	var check: CheckBox = rec.check
	check.set_pressed_no_signal(s.allowed)
	check.disabled = is_pending or not _running

	var wait_lbl: Label = rec.wait_lbl
	if is_pending:
		var want_on: bool = _pending[id].target if _pending.has(id) else not s.allowed
		wait_lbl.text = "Открываем доступ…" if want_on else "Закрываем доступ…"
		wait_lbl.visible = true
	else:
		wait_lbl.text = ""
		wait_lbl.visible = false

	# Кнопка закрытия активных сеансов
	var close_btn: Button = rec.close_btn
	close_btn.visible = s.sessions > 0
	if s.sessions > 0:
		close_btn.text = "Закрыть сеансы (%d)" % s.sessions

	# Бейдж состояния и цвет левой полосы карточки
	var badge_lbl: Label = rec.badge_lbl
	var badge_pill: PanelContainer = rec.badge_pill
	var card_bg := CARD_OPEN_BG if s.allowed else CARD_BG
	var edge_col := CARD_BORDER
	if not err_text.is_empty():
		edge_col = DANGER_RED
		badge_lbl.text = "Ошибка"
		badge_lbl.add_theme_color_override("font_color", DANGER_RED)
		_set_pill_cached(badge_pill, ERR_BG, DANGER_RED, rec, "err")
	elif is_pending:
		edge_col = AMBER
		badge_lbl.text = "Ожидание"
		badge_lbl.add_theme_color_override("font_color", AMBER)
		_set_pill_cached(badge_pill, WARN_BG, AMBER, rec, "pend")
	elif s.allowed and s.sessions > 0:
		edge_col = AMBER if s.busy else GO
		badge_lbl.text = ("Работает · %d" % s.sessions) if s.busy else ("Подключений: %d" % s.sessions)
		badge_lbl.add_theme_color_override("font_color", AMBER if s.busy else GO)
		_set_pill_cached(badge_pill, WARN_BG if s.busy else INFO_BG, edge_col, rec, "busy" if s.busy else "sess")
	elif s.allowed:
		edge_col = DANGER_RED if is_root else DONE
		badge_lbl.text = "Открыт (root)" if is_root else "Открыт для ИИ"
		badge_lbl.add_theme_color_override("font_color", DANGER_RED if is_root else DONE)
		_set_pill_cached(badge_pill, ERR_BG if is_root else OK_BG, edge_col, rec, "open_root" if is_root else "open")
	elif s.sessions > 0:
		edge_col = AMBER
		badge_lbl.text = "Закрывается · %d" % s.sessions
		badge_lbl.add_theme_color_override("font_color", AMBER)
		_set_pill_cached(badge_pill, WARN_BG, AMBER, rec, "closing")
	else:
		badge_lbl.text = "Закрыт"
		badge_lbl.add_theme_color_override("font_color", DIM)
		_set_pill_cached(badge_pill, CARD_BG, CARD_BORDER, rec, "closed")
	var card_k := "%s:%s" % [card_bg.to_html(false), edge_col.to_html(false)]
	if rec.card_key != card_k:
		rec.card_key = card_k
		_set_card_style_cached(rec.card, card_bg, edge_col, 4, 9.0, card_k)

	# Описание для модели: НЕ затираем, пока пользователь печатает в этом поле!
	var about_edit: LineEdit = rec.about_edit
	rec.about_confirmed = s.about
	if reset_edits:
		about_edit.text = s.about
		rec.about_sent = s.about
	elif not about_edit.has_focus():
		if about_edit.text == rec.about_sent or rec.about_sent == s.about:
			about_edit.text = s.about
			rec.about_sent = s.about

	# Контекстная подсказка: ошибка > ожидание > права при открытом доступе > итог закрытия
	var note_card: PanelContainer = rec.note_card
	var note_lbl: Label = rec.note_lbl
	if not err_text.is_empty():
		note_card.visible = true
		note_lbl.text = "Не удалось изменить доступ: %s (сейчас доступ «%s»)." % [err_text, "открыт" if s.allowed else "закрыт"]
		note_lbl.add_theme_color_override("font_color", Color(1.0, 0.78, 0.74))
		if rec.note_key != "err":
			rec.note_key = "err"
			_set_card_style_cached(note_card, ERR_BG, DANGER_RED, 3, 8.0, "n_err")
	elif is_pending:
		var want_on: bool = _pending[id].target if _pending.has(id) else not s.allowed
		note_card.visible = true
		if want_on:
			note_lbl.text = _permission_text(s.user, true)
			note_lbl.add_theme_color_override("font_color", Color(1.0, 0.82, 0.72) if is_root else Color(0.84, 0.94, 0.98))
			var nk := "p_root" if is_root else "p_on"
			if rec.note_key != nk:
				rec.note_key = nk
				_set_card_style_cached(note_card, ERR_BG if is_root else INFO_BG, DANGER_RED if is_root else AMBER, 3, 8.0, nk)
		else:
			var n_close: int = _pending[id].sessions if _pending.has(id) else s.sessions
			note_lbl.text = ("Закрываем доступ немедленно — прервётся подключений ИИ: %d." % n_close) if n_close > 0 else "Закрываем доступ немедленно — активных подключений ИИ нет."
			note_lbl.add_theme_color_override("font_color", Color(1.0, 0.86, 0.68))
			if rec.note_key != "p_off":
				rec.note_key = "p_off"
				_set_card_style_cached(note_card, WARN_BG, AMBER, 3, 8.0, "p_off")
	elif s.allowed:
		note_card.visible = true
		note_lbl.text = _permission_text(s.user, false)
		note_lbl.add_theme_color_override("font_color", Color(1.0, 0.78, 0.72) if is_root else SOFT)
		var nk := "a_root" if is_root else "a_usr"
		if rec.note_key != nk:
			rec.note_key = nk
			_set_card_style_cached(note_card, ERR_BG if is_root else INFO_BG, DANGER_RED if is_root else Color(0.24, 0.56, 0.64), 3, 8.0, nk)
	elif not note_text.is_empty():
		note_card.visible = true
		note_lbl.text = note_text
		note_lbl.add_theme_color_override("font_color", SOFT)
		if rec.note_key != "closed_note":
			rec.note_key = "closed_note"
			_set_card_style_cached(note_card, INFO_BG, CARD_BORDER, 3, 8.0, "closed_note")
	else:
		note_card.visible = false


func _on_allow_toggled(pressed: bool, id: String) -> void:
	if not _servers_by_id.has(id) or _pending.has(id):
		return
	var s: Dictionary = _servers_by_id[id]
	if pressed == s.allowed:
		return
	# Сохраняем подтверждённое состояние на флажке до ответа от моста!
	_errors.erase(id)
	_notes.erase(id)
	_pending[id] = {"target": pressed, "prev": s.allowed, "sessions": s.sessions}
	_update_row(_rows[id], s, false)
	allow_wanted.emit(id, pressed)


func _on_close_sessions(id: String) -> void:
	if not _servers_by_id.has(id):
		return
	close_sessions_wanted.emit(id)


func _on_about_commit(_text: String, id: String) -> void:
	_commit_about(id)


func _on_about_blur(id: String) -> void:
	_commit_about(id)


func _commit_about(id: String) -> void:
	if not _rows.has(id):
		return
	var rec: Dictionary = _rows[id]
	var edit_box: LineEdit = rec.about_edit
	var cleaned := _clean_cap(edit_box.text, MAX_ABOUT_LEN)
	if cleaned != edit_box.text:
		var caret := mini(edit_box.caret_column, cleaned.length())
		edit_box.text = cleaned
		edit_box.caret_column = caret
	if cleaned == rec.about_sent:
		return
	rec.about_sent = cleaned
	about_wanted.emit(id, cleaned)


func _on_filter_changed(text: String) -> void:
	_filter_text = _clean_cap(text, 80).to_lower()
	_apply_filter()


func _apply_filter() -> void:
	var total := _order.size()
	_filter_row.visible = total > 6
	var shown := 0
	for id: String in _order:
		var rec: Dictionary = _rows[id]
		var s: Dictionary = _servers_by_id[id]
		var matched: bool = _filter_text.is_empty() \
			or s.name.to_lower().contains(_filter_text) \
			or s.address.to_lower().contains(_filter_text) \
			or s.about.to_lower().contains(_filter_text)
		rec.card.visible = matched
		if matched:
			shown += 1

	if total == 0:
		_empty_card.visible = true
		_empty_title.text = "Сохранённых серверов пока нет"
		_empty_note.text = "Добавьте сервер в списке серверов (клавиша Tab или на терминале в Home), и здесь появится переключатель доступа для ИИ."
	elif shown == 0:
		_empty_card.visible = true
		_empty_title.text = "Ничего не нашлось"
		_empty_note.text = "По запросу «%s» нет подходящих серверов." % _filter_text
	else:
		_empty_card.visible = false

	_filter_count.text = ("%d из %d" % [shown, total]) if not _filter_text.is_empty() else ("%d" % total)


func _refresh_header() -> void:
	var allowed_n := 0
	var sess_n := 0
	var busy_any := false
	for s: Dictionary in _servers:
		if s.allowed:
			allowed_n += 1
		sess_n += s.sessions
		if s.busy:
			busy_any = true

	if _running:
		_status_lbl.text = "● Шлюз работает"
		_status_lbl.add_theme_color_override("font_color", DONE)
		_set_pill(_status_pill, OK_BG, DONE)
	else:
		_status_lbl.text = "○ Шлюз не запущен"
		_status_lbl.add_theme_color_override("font_color", AMBER)
		_set_pill(_status_pill, WARN_BG, AMBER)

	if _servers.is_empty():
		_counts_lbl.text = ""
	elif sess_n > 0:
		_counts_lbl.text = "Открыто серверов: %d из %d · Подключений ИИ: %d%s" % [allowed_n, _servers.size(), sess_n, " · работает" if busy_any else ""]
	elif allowed_n > 0:
		_counts_lbl.text = "Открыто серверов: %d из %d · ИИ не подключён" % [allowed_n, _servers.size()]
	else:
		_counts_lbl.text = "Все серверы закрыты (%d)" % _servers.size()


func _select_app(app_id: String) -> void:
	if not app_id in APPS:
		return
	_selected_app = app_id
	for id: String in APPS:
		(_app_tabs[id] as Button).set_pressed_no_signal(id == app_id)
	_copy_status.text = ""
	_refresh_connect_section()


func _refresh_connect_section() -> void:
	var has_conn := not _connector.is_empty()
	_no_conn_card.visible = not has_conn
	_copy_btn.disabled = not has_conn
	_command_btn.visible = has_conn and not command_for(_selected_app, _connector, _dir).is_empty()
	_command_btn.tooltip_text = command_for(_selected_app, _connector, _dir)
	_doc_lbl.text = "Формат сверен с официальной документацией: %s" % APP_DOCS[_selected_app]
	if not has_conn:
		_app_where.text = _where_hint(_selected_app, false)
		_code_edit.text = "# Коннектор не найден — скопировать настройку нельзя."
		return
	_app_where.text = _where_hint(_selected_app, true)
	_code_edit.text = config_for(_selected_app, _connector, _dir)


func _copy_config() -> void:
	_copy(config_for(_selected_app, _connector, _dir))


func _copy(text: String) -> void:
	if text.is_empty():
		return
	last_copied_text = text
	if DisplayServer.get_name() != "headless":
		DisplayServer.clipboard_set(text)
	_copy_status.text = "Скопировано ✓"
	_copied_until = Time.get_ticks_msec() + 2500


func _process(_dt: float) -> void:
	if _copied_until > 0 and Time.get_ticks_msec() >= _copied_until:
		_copied_until = 0
		if _copy_status != null:
			_copy_status.text = ""


func _leaving() -> void:
	# Если пользователь редактировал описание и нажал Esc — фиксируем набранный текст, если он изменился.
	for id: String in _order:
		if _rows.has(id) and (_rows[id].about_edit as LineEdit).has_focus():
			_commit_about(id)


## Возвращает готовый текст настройки для указанного приложения ("claude", "codex", "antigravity").
## Проверено по официальной документации 29.12.2026:
## - Claude Code: https://code.claude.com/docs/en/mcp (mcpServers -> type: "stdio", command, args)
## - Codex: https://developers.openai.com/codex/mcp/ ([mcp_servers.rootrunner] command, args в ~/.codex/config.toml)
## - Antigravity: https://antigravity.google/docs/mcp (mcpServers -> command, args в mcp_config.json)
static func config_for(app_id: String, connector_path: String, dir := "") -> String:
	var clean_path := connector_path
	if clean_path.is_empty():
		return ""
	var json_path := _escape_json(clean_path)
	var args := JSON.stringify([dir] if dir else [])
	match app_id:
		"claude":
			return "{\n  \"mcpServers\": {\n    \"rootrunner\": {\n      \"type\": \"stdio\",\n      \"command\": \"%s\",\n      \"args\": %s\n    }\n  }\n}" % [json_path, args]
		"codex":
			var toml_path := ("'%s'" % clean_path) if not clean_path.contains("'") else ('"%s"' % json_path)
			return "[mcp_servers.rootrunner]\ncommand = %s\nargs = %s\ntool_timeout_sec = 210" % [toml_path, args]
		"antigravity":
			return "{\n  \"mcpServers\": {\n    \"rootrunner\": {\n      \"command\": \"%s\",\n      \"args\": %s\n    }\n  }\n}" % [json_path, args]
	return ""


## Та же настройка одной командой. Пусто — приложение такой команды не даёт.
static func command_for(app_id: String, connector_path: String, dir := "") -> String:
	if connector_path.is_empty() or '"' in connector_path + dir:
		return ""
	var tail := "\"%s\"" % connector_path + (" \"%s\"" % dir if dir else "")
	match app_id:
		"claude":
			return "claude mcp add --transport stdio --scope user rootrunner -- " + tail
		"codex":
			return "codex mcp add rootrunner -- " + tail
	return ""


static func _where_hint(app_id: String, ready: bool) -> String:
	var command := "\nИли одной командой в терминале: её копирует вторая кнопка." if ready else ""
	match app_id:
		"claude":
			return "Добавьте в .mcp.json проекта или в блок mcpServers файла ~/.claude.json." + command
		"codex":
			return "Добавьте в ~/.codex/config.toml (или .codex/config.toml в папке проекта)." + command
		"antigravity":
			return "Панель агента → «…» → MCP Servers → Manage MCP Servers → View raw config (~/.gemini/config/mcp_config.json)."
	return ""


static func _permission_text(user: String, pending: bool) -> String:
	var verb := "Получит" if pending else "Получает"
	if user.to_lower() == "root":
		return "Внимание: учётная запись root — ИИ %s полный доступ ко всему на этом сервере без ограничений." % verb.to_lower()
	if not user.is_empty():
		return "ИИ сможет выполнять команды от имени «%s» в пределах прав этой учётной записи." % user
	return "ИИ сможет выполнять команды от имени учётной записи этого профиля (если это root — с полными правами)."


static func extract_user(address: String) -> String:
	var at := address.find("@")
	if at <= 0:
		return ""
	return _clean_cap(address.left(at), 64)


static func _clean_cap(value: Variant, max_len: int) -> String:
	var s := Kit.clean(value)
	return s.left(max_len).strip_edges() if s.length() > max_len else s


static func _escape_json(s: String) -> String:
	return s.replace("\\", "\\\\").replace('"', '\\"')


## Снимок состояния окна для проверок.
func state_snapshot() -> Dictionary:
	var row_info := {}
	for id: String in _order:
		var rec: Dictionary = _rows[id]
		row_info[id] = {
			"checked": (rec.check as CheckBox).button_pressed,
			"disabled": (rec.check as CheckBox).disabled,
			"pending": _pending.has(id),
			"error": _errors.get(id, ""),
			"about_text": (rec.about_edit as LineEdit).text,
			"about_focused": (rec.about_edit as LineEdit).has_focus(),
			"close_visible": (rec.close_btn as Button).visible,
			"note_visible": (rec.note_card as PanelContainer).visible,
			"note_text": (rec.note_lbl as Label).text,
			"badge": (rec.badge_lbl as Label).text,
			"visible": (rec.card as PanelContainer).visible,
		}
	return {
		"visible": visible,
		"running": _running,
		"connector": _connector,
		"selected_app": _selected_app,
		"copy_disabled": _copy_btn.disabled if _copy_btn else true,
		"code_text": _code_edit.text if _code_edit else "",
		"scroll_y": _list_scroll.scroll_vertical if _list_scroll else 0,
		"empty_visible": _empty_card.visible if _empty_card else false,
		"row_count": _rows.size(),
		"rows": row_info,
		"last_copied": last_copied_text,
	}


static func _card_box(bg: Color, border: Color, left_w: int, pad: float) -> PanelContainer:
	var p := PanelContainer.new()
	_set_card_style(p, bg, border, left_w, pad)
	return p


func _set_card_style_cached(p: PanelContainer, bg: Color, border: Color, left_w: int, pad: float, key: String) -> void:
	if not _card_styles.has(key):
		var sb := _box(bg, 6, pad)
		sb.border_width_left = left_w
		sb.border_width_top = 1
		sb.border_width_right = 1
		sb.border_width_bottom = 1
		sb.border_color = border
		_card_styles[key] = sb
	p.add_theme_stylebox_override("panel", _card_styles[key])


func _set_pill_cached(p: PanelContainer, bg: Color, border: Color, rec: Dictionary, key: String) -> void:
	if rec.pill_key == key:
		return
	rec.pill_key = key
	if not _pill_styles.has(key):
		var sb := _box(bg, 10, 4)
		sb.content_margin_left = 10
		sb.content_margin_right = 10
		sb.set_border_width_all(1)
		sb.border_color = border
		_pill_styles[key] = sb
	p.add_theme_stylebox_override("panel", _pill_styles[key])


static func _set_card_style(p: PanelContainer, bg: Color, border: Color, left_w: int, pad: float) -> void:
	var sb := _box(bg, 6, pad)
	sb.border_width_left = left_w
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.border_color = border
	p.add_theme_stylebox_override("panel", sb)


static func _pill_box(bg: Color, border: Color) -> PanelContainer:
	var p := PanelContainer.new()
	_set_pill(p, bg, border)
	return p


static func _set_pill(p: PanelContainer, bg: Color, border: Color) -> void:
	var sb := _box(bg, 10, 4)
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.set_border_width_all(1)
	sb.border_color = border
	p.add_theme_stylebox_override("panel", sb)


static func _ensure_check_icons() -> void:
	if _chk_on != null:
		return
	_chk_off = _make_check_icon(false, false)
	_chk_on = _make_check_icon(true, false)
	_chk_dis_off = _make_check_icon(false, true)
	_chk_dis_on = _make_check_icon(true, true)


static func _make_check_icon(checked: bool, disabled: bool) -> ImageTexture:
	var sz := 18
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	var fill := Color(0.24, 0.78, 0.56) if (checked and not disabled) else (Color(0.62, 0.44, 0.18) if (checked and disabled) else Color(0.05, 0.07, 0.10))
	var edge := Color(0.42, 0.94, 0.70) if (checked and not disabled) else (Color(0.95, 0.68, 0.30) if disabled else Color(0.56, 0.66, 0.76))
	for y in range(1, sz - 1):
		for x in range(1, sz - 1):
			var corner := (x == 1 or x == sz - 2) and (y == 1 or y == sz - 2)
			if corner:
				continue
			var border := x <= 2 or x >= sz - 3 or y <= 2 or y >= sz - 3
			img.set_pixel(x, y, edge if border else fill)
	if checked:
		var mark := Color(0.03, 0.05, 0.07)
		var pts := [
			Vector2i(4, 9), Vector2i(5, 10), Vector2i(6, 11), Vector2i(7, 12),
			Vector2i(8, 11), Vector2i(9, 10), Vector2i(10, 9), Vector2i(11, 8), Vector2i(12, 7), Vector2i(13, 6),
		]
		for p: Vector2i in pts:
			for dy in range(-1, 2):
				if p.y + dy >= 3 and p.y + dy < sz - 3:
					img.set_pixel(p.x, p.y + dy, mark)
	return ImageTexture.create_from_image(img)


static func _style_danger_btn(btn: Button) -> void:
	for st: String in ["normal", "hover", "pressed"]:
		var mul := 1.0 if st == "normal" else (1.28 if st == "hover" else 1.45)
		var sb := _box(Color(minf(0.18 * mul, 1.0), minf(0.08 * mul, 1.0), minf(0.08 * mul, 1.0), 1.0), 6, 6)
		sb.content_margin_left = 10
		sb.content_margin_right = 10
		sb.set_border_width_all(1)
		sb.border_color = DANGER_RED
		btn.add_theme_stylebox_override(st, sb)
	btn.add_theme_color_override("font_color", Color(1.0, 0.78, 0.74))
	btn.add_theme_color_override("font_hover_color", INK)
	btn.add_theme_color_override("font_focus_color", INK)
