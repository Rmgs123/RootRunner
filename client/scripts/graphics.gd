extends RefCounted
## Уровни графики. Не знают о конкретной комнате: узлы группы сами берут нужные значения,
## а новый узел читает current при создании.

const GROUP := "graphics"
const ORDER := ["low", "medium", "high"]

## pixels — предел точек трёхмерной картинки, 0 — без предела. Full HD рисуется точка в точку на любом уровне.
## На более плотных экранах лёгкий уровень считает мельче и растягивает с сохранением резких краёв,
## подсказки и текст интерфейса всегда в полном разрешении.
## screens — доля точек по стороне у экранов в мире.
## near — расстояние, ближе которого стойка показывается с мелкими деталями.
const LEVELS := {
	"low": {"title": "лёгкая", "msaa": Viewport.MSAA_2X, "pixels": 2.1e6, "near": 4.2, "screens": 0.67, "ambient": 0.62,
		"reflections": false, "glow": false, "ssao": false, "bounce": false, "shadows": false},
	"medium": {"title": "средняя", "msaa": Viewport.MSAA_4X, "pixels": 0.0, "near": 5.5, "screens": 1.0, "ambient": 0.56,
		"reflections": true, "glow": true, "ssao": false, "bounce": false, "shadows": false},
	"high": {"title": "высокая", "msaa": Viewport.MSAA_4X, "pixels": 0.0, "near": 9.0, "screens": 1.0, "ambient": 0.36,
		"reflections": true, "glow": true, "ssao": true, "bounce": true, "shadows": true},
}

## Где хранится выбор пользователя.
static var path := "user://graphics.cfg"
static var level := "medium"
static var current: Dictionary = LEVELS.medium
## Доля точек по стороне, до которой пришлось уступить слабой видеокарте.
static var share := 1.0


## Аргумент запуска важнее сохранённого выбора, выбор важнее догадки по видеокарте.
static func first_level() -> String:
	var args := OS.get_cmdline_user_args()
	var at := args.find("--graphics")
	if at >= 0 and at + 1 < args.size() and args[at + 1] in ORDER:
		return args[at + 1]
	var file := ConfigFile.new()
	if file.load(path) == OK:
		var saved := str(file.get_value("graphics", "level", ""))
		if saved in ORDER:
			return saved
	return "medium" if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_DISCRETE_GPU else "low"


static func save() -> void:
	var file := ConfigFile.new()
	file.set_value("graphics", "level", level)
	file.save(path)


static func next_level() -> String:
	return ORDER[(ORDER.find(level) + 1) % ORDER.size()]


static func apply(value: String, viewport: Viewport, environment: Environment) -> void:
	level = value if value in ORDER else "medium"
	current = LEVELS[level]
	share = 1.0
	viewport.msaa_3d = current.msaa
	fit(viewport)
	environment.ambient_light_energy = current.ambient
	environment.glow_enabled = current.glow
	environment.ssao_enabled = current.ssao
	environment.sdfgi_enabled = current.bounce
	# Тень с одной выборкой: край чёткий, без зерна мягкого фильтра.
	RenderingServer.positional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_HARD)
	# Крупные ячейки: у широких светильников на мелких край тени идёт зубцами. Без теней карта не нужна.
	viewport.positional_shadow_atlas_size = 8192 if current.shadows else 0
	viewport.positional_shadow_atlas_quad_0 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
	viewport.positional_shadow_atlas_quad_1 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
	viewport.positional_shadow_atlas_quad_2 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_4
	viewport.positional_shadow_atlas_quad_3 = Viewport.SHADOW_ATLAS_QUADRANT_SUBDIV_16
	viewport.get_tree().call_group(GROUP, "apply_graphics", current)


## Повторяется при изменении размера окна.
static func fit(viewport: Viewport) -> void:
	var size := Vector2(DisplayServer.window_get_size())
	var limit: float = current.pixels
	var scale := share * (1.0 if limit <= 0.0 or size.x * size.y <= limit else sqrt(limit / (size.x * size.y)))
	viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if scale < 0.999 else Viewport.SCALING_3D_MODE_BILINEAR
	viewport.scaling_3d_scale = scale


## Видеокарта не успевает на лёгком уровне: один шаг мельче. false — дальше уступать нельзя.
static func yield_step(viewport: Viewport) -> bool:
	if level != "low" or share < 0.75:
		return false
	share -= 0.1
	fit(viewport)
	return true
