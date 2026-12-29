shader_type spatial;
render_mode cull_disabled;
// Листва: цвет в вершинах, UV.y — насколько лист качается. Нормаль направлена от середины кроны, поэтому крона читается объёмом.

// Дерево у портала загорается, когда путь проверен: часть листьев светится сама, остальные слегка.
instance uniform float lit = 0.0;

void vertex() {
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float t = TIME * 0.8 + w.x * 0.7 + w.z * 0.9;
	VERTEX += vec3(sin(t), 0.35 * sin(t * 1.7 + 1.0), cos(t * 0.8)) * 0.02 * UV.y;
}

void fragment() {
	vec3 base = pow(clamp(COLOR.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
	ALBEDO = base;
	// Обратная сторона листа освещается так же, как лицевая.
	NORMAL = FRONT_FACING ? NORMAL : -NORMAL;
	BACKLIGHT = base * 0.6;
	ROUGHNESS = 0.8;
	SPECULAR = 0.2;
	float spark = step(0.90, fract(dot(COLOR.rgb, vec3(91.7, 57.3, 33.1))));
	EMISSION = lit * (base * 0.35 + vec3(0.02, 0.62, 0.72) * spark * (0.9 + 0.5 * sin(TIME * 1.3 + COLOR.g * 60.0)));
}
