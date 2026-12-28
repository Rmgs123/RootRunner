extends SpotLight3D
## Светильник любой комнаты. Один дешёвый источник вниз, тень только на высоком уровне.
## Вдали гаснет, поэтому лампы дальних комнат не занимают видеокарту.

const Graphics := preload("res://scripts/graphics.gd")

## Раствор без тени и с тенью. Чем шире конус, тем грубее карта теней в его середине.
var cone := 82.0
var cone_shadow := 76.0

var _casts := false


func setup(pos: Vector3, color: Color, energy: float, casts: bool, zone: int) -> void:
	position = pos
	rotation.x = -PI * 0.5
	light_color = color
	light_energy = energy
	light_specular = 0.35
	spot_range = 6.0
	spot_attenuation = 0.9
	spot_angle = cone
	spot_angle_attenuation = 0.75
	light_cull_mask = zone
	shadow_bias = 0.04
	shadow_normal_bias = 1.2
	distance_fade_enabled = true
	distance_fade_begin = 12.0
	distance_fade_length = 4.0
	distance_fade_shadow = 8.0
	_casts = casts
	add_to_group(Graphics.GROUP)
	apply_graphics(Graphics.current)


func apply_graphics(settings: Dictionary) -> void:
	shadow_enabled = _casts and settings.shadows
	if _casts:
		spot_angle = cone_shadow if shadow_enabled else cone
