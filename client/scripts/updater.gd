extends Node
## Узнаёт о новом выпуске и скачивает его установщик. Без согласия человека ничего не скачивает и не запускает.
## О выпуске говорит файл сумм: в нём и номер версии, и сумма установщика. Адрес у файла постоянный, учётная запись не нужна.

signal changed

const SITE := "https://github.com/Rmgs123/RootRunner/releases"
## Только для проверки обновления на своём сервере.
const SITE_VARIABLE := "ROOTRUNNER_RELEASES"
const SUMS := "SHA256SUMS.txt"
const SUMS_LIMIT := 64 * 1024
const FILE_LIMIT := 1024 * 1024 * 1024
## Сколько ждать следующих байт установщика, мс.
const SILENCE := 60000
const PIECE := 8 * 1024 * 1024

## "" — ещё не проверяли, checking, none, found, loading, proving, ready, failed.
var state := ""
## Почему не вышло. Непусто только в failed.
var problem := ""
## Версия этой программы и новая.
var current := ""
var version := ""
## Копия поставлена установщиком. Распакованную из архива он не заменяет.
var installed := FileAccess.file_exists(OS.get_executable_path().get_base_dir().path_join("uninstall.exe"))
var done := 0
var total := 0

var _site := SITE
var _dir := ""
var _file := ""
var _sum := ""
var _http: HTTPRequest
var _moved := 0
var _proof: HashingContext
var _source: FileAccess


func setup(release: String, dir: String) -> void:
	current = release
	_dir = dir
	var other := OS.get_environment(SITE_VARIABLE)
	if other:
		_site = other.trim_suffix("/")
	set_process(false)


func page() -> String:
	return _site + ("/tag/v" + version if version else "/latest")


func busy() -> bool:
	return state in ["checking", "loading", "proving"]


## Известен ли выпуск новее этого, что бы с ним сейчас ни происходило.
func offered() -> bool:
	return version != ""


## Что записано в файле сумм: {version, file, sum}. file пуст, если установщика в выпуске нет. Пустой ответ — файл не тот.
static func read_sums(text: String) -> Dictionary:
	var row := RegEx.create_from_string("^([0-9a-f]{64}) [ *](RootRunner-(\\d{1,5}\\.\\d{1,5}\\.\\d{1,5})-windows-x86_64(\\.zip|-setup\\.exe))$")
	var out := {}
	for line: String in text.split("\n"):
		var found := row.search(line.strip_edges())
		if found == null:
			continue
		if out and out.version != found.get_string(3):
			return {}
		if out.is_empty():
			out = {"version": found.get_string(3), "file": "", "sum": ""}
		if found.get_string(4) == "-setup.exe":
			out.file = found.get_string(2)
			out.sum = found.get_string(1)
	return out


## Новее ли выпуск other. Пробные и неизвестные номера не предлагаются.
static func newer(other: String, than: String) -> bool:
	var a := other.split(".")
	var b := than.get_slice("-", 0).get_slice("+", 0).split(".")
	if a.size() != 3 or b.size() != 3 or not Array(a + b).all(func(part: String) -> bool: return part.is_valid_int()):
		return false
	for i in 3:
		if a[i].to_int() != b[i].to_int():
			return a[i].to_int() > b[i].to_int()
	return "-" in than


func check() -> void:
	if busy() or state == "ready":
		return
	_tidy()
	_request(SUMS_LIMIT, 20.0)
	_http.request_completed.connect(_read)
	if _http.request("%s/latest/download/%s" % [_site, SUMS]) != OK:
		_fail("Не удалось начать проверку.")
		return
	_turn("checking")


func _read(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_drop()
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_fail(_why(result, code))
		return
	var about := read_sums(body.get_string_from_utf8())
	if about.is_empty():
		_fail("GitHub ответил непонятно. Попробуйте позже.")
		return
	if not newer(about.version, current):
		version = ""
		_turn("none")
		return
	version = about.version
	_file = about.file
	_sum = about.sum
	_turn("found")


## Установщика может не быть в выпуске, а эта копия может быть распакована из архива. Тогда остаётся страница выпуска.
func can_install() -> bool:
	return installed and _file != ""


func download() -> void:
	if not offered() or not can_install() or busy() or state == "ready":
		return
	_tidy()
	if DirAccess.make_dir_recursive_absolute(_dir) != OK:
		_fail("Не удалось создать папку для загрузки: %s" % _dir)
		return
	_request(FILE_LIMIT, 0.0)
	_http.download_file = _part()
	_http.request_completed.connect(_loaded)
	if _http.request("%s/download/v%s/%s" % [_site, version, _file]) != OK:
		_fail("Не удалось начать загрузку.")
		return
	done = 0
	total = 0
	_moved = Time.get_ticks_msec()
	_turn("loading")
	set_process(true)


func cancel() -> void:
	if state in ["loading", "proving"]:
		_drop()
		_tidy()
		_turn("found")


func _loaded(result: int, code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
	_drop()
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		_tidy()
		_fail(_why(result, code))
		return
	_source = FileAccess.open(_part(), FileAccess.READ)
	if _source == null:
		_fail("Скачанный файл не открывается. Его мог задержать антивирус.")
		return
	_proof = HashingContext.new()
	_proof.start(HashingContext.HASH_SHA256)
	_turn("proving")
	set_process(true)


func _process(_dt: float) -> void:
	if state == "loading":
		var now := _http.get_downloaded_bytes()
		if now != done:
			done = now
			total = maxi(_http.get_body_size(), 0)
			_moved = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - _moved > SILENCE:
			_drop()
			_tidy()
			_fail("Загрузка остановилась. Проверьте связь и повторите.")
	elif state == "proving":
		_proof.update(_source.get_buffer(PIECE))
		if _source.get_position() >= _source.get_length():
			_prove()


func _prove() -> void:
	var sum := _proof.finish().hex_encode()
	_source.close()
	_source = null
	_proof = null
	set_process(false)
	if sum != _sum:
		_tidy()
		_fail("Сумма файла не совпала с записанной в выпуске. Файл удалён, ничего не установлено.")
	elif DirAccess.rename_absolute(_part(), _setup()) != OK:
		_tidy()
		_fail("Скачанный файл занят другой программой. Повторите.")
	else:
		_turn("ready")


## Запускает установщик. Он ждёт, пока программа закроется, заменяет файлы и открывает её снова.
func launch() -> bool:
	if state != "ready":
		return false
	var home := OS.get_executable_path().get_base_dir().replace("/", "\\")
	if OS.create_process(_setup(), ["/UPDATE", "/DIR", home]) > 0:
		return true
	_tidy()
	_fail("Установщик не запустился. Его мог остановить антивирус.")
	return false


func _part() -> String:
	return _dir.path_join("setup.part")


func _setup() -> String:
	return _dir.path_join(_file)


## Прошлые загрузки. Папку создаёт только эта программа, другого в ней нет.
func _tidy() -> void:
	var folder := DirAccess.open(_dir)
	if folder == null:
		return
	for name in folder.get_files():
		if name == "setup.part" or name.begins_with("RootRunner-") and name.ends_with("-setup.exe"):
			folder.remove(name)


func _request(limit: int, seconds: float) -> void:
	_drop()
	_http = HTTPRequest.new()
	_http.use_threads = true
	_http.body_size_limit = limit
	_http.timeout = seconds
	add_child(_http)


func _drop() -> void:
	set_process(false)
	if _http:
		_http.cancel_request()
		_http.queue_free()
		_http = null
	_source = null
	_proof = null


func _turn(to: String) -> void:
	state = to
	problem = ""
	changed.emit()


func _fail(why: String) -> void:
	set_process(false)
	state = "failed"
	problem = why
	changed.emit()


static func _why(result: int, code: int) -> String:
	match result:
		HTTPRequest.RESULT_SUCCESS:
			return "GitHub ответил ошибкой %d. Попробуйте позже." % code
		HTTPRequest.RESULT_DOWNLOAD_FILE_CANT_OPEN, HTTPRequest.RESULT_DOWNLOAD_FILE_WRITE_ERROR:
			return "Файл не записался. Проверьте место на диске с профилем Windows."
		HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR:
			return "Не удалось установить защищённое соединение с GitHub."
	return "Нет связи с GitHub. Проверьте интернет и повторите."
