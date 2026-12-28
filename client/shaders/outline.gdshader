shader_type spatial;
render_mode cull_front, unshaded, shadows_disabled;
// Контур по раздутой оболочке. Толщина ограничена, чтобы вблизи не превращаться в рамку.
uniform vec3 tint : source_color = vec3(0.10, 0.07, 0.10);
uniform float width = 0.0011;
#include "res://shaders/cloth.gdshaderinc"
varying vec3 outside;

void vertex() {
	VERTEX = above_legs(VERTEX, COLOR);
	float dist = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	VERTEX += NORMAL * width * clamp(dist * 0.55, 0.35, 2.2);
	outside = MODELVIEW_NORMAL_MATRIX * NORMAL;
}

void fragment() {
	// Контур — дальняя сторона оболочки, она отвёрнута от взгляда. На сложенной ткани отдельные треугольники вывернуты
	// и смотрят на зрителя: без этой проверки на юбке появлялись бы чёрные пятна.
	// Подкладке контур не нужен.
	if (dot(normalize(outside), VIEW) > 0.12 || (has_cloth && COLOR.b > 0.5)) {
		discard;
	}
	ALBEDO = tint * 0.35;
}
