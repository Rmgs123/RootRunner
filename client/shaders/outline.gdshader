shader_type spatial;
render_mode cull_front, unshaded, shadows_disabled;
// Контур по раздутой оболочке. Толщина ограничена, чтобы вблизи не превращаться в рамку.
uniform vec3 tint : source_color = vec3(0.10, 0.07, 0.10);
uniform float width = 0.0011;
// Внутренний слой закрыт верхним целиком, см. avatar_toon.gdshader.
uniform bool covered = false;
#include "res://shaders/cloth.gdshaderinc"
#include "res://shaders/vanish.gdshaderinc"
varying vec3 outside;

void vertex() {
	VERTEX = above_legs(VERTEX, COLOR);
	float dist = length((MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz);
	VERTEX += NORMAL * width * clamp(dist * 0.55, 0.35, 2.2);
	outside = MODELVIEW_NORMAL_MATRIX * NORMAL;
	// Оболочка отодвинута от камеры вдоль луча: силуэт на экране тот же, а подкладка, лежащая вплотную к рукаву, не протыкает его чёрным.
	vec3 seen = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	POSITION = PROJECTION_MATRIX * vec4(seen * (1.0 + 0.004 / max(length(seen), 0.05)), 1.0);
}

void fragment() {
	if (vanished(FRAGCOORD.xy)) {
		discard;
	}
	// Контур — дальняя сторона оболочки, она отвёрнута от взгляда. На сложенной ткани отдельные треугольники вывернуты
	// и смотрят на зрителя: без этой проверки на юбке появлялись бы чёрные пятна.
	// Подкладке и закрытому слою контур не нужен.
	if (dot(normalize(outside), VIEW) > 0.12 || (has_cloth && (COLOR.b > 0.5 || (covered && COLOR.a < 0.5)))) {
		discard;
	}
	// Край силуэта виден почти сбоку. Полностью отвёрнутая сторона видна, только если изнанка плаща проткнула лицо.
	if (dot(normalize(outside), VIEW) < -0.85) {
		discard;
	}
	// Складка выворачивает треугольник целиком: его плоскость расходится со сглаженной нормалью, а у настоящего края они почти совпадают.
	vec3 face = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
	if (dot(face * -sign(dot(face, VIEW)), normalize(outside)) < 0.35) {
		discard;
	}
	ALBEDO = tint * 0.35;
}
