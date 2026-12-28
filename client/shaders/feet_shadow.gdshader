shader_type spatial;
render_mode unshaded, blend_mul, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
// Пятно под персонажем для уровней без карт теней. Стопы: xz — место в метрах, z — высота подъёма.
uniform vec3 left_foot;
uniform vec3 right_foot;

varying vec2 place;

void vertex() {
	place = VERTEX.xz;
}

float spot(vec2 d, float radius) {
	float t = clamp(1.0 - dot(d, d) / (radius * radius), 0.0, 1.0);
	return t * t;
}

void fragment() {
	vec2 middle = (left_foot.xy + right_foot.xy) * 0.5;
	float dark = 0.34 * spot(place - middle, 0.46);
	dark += 0.42 * spot(place - left_foot.xy, 0.17) * clamp(1.0 - left_foot.z / 0.16, 0.0, 1.0);
	dark += 0.42 * spot(place - right_foot.xy, 0.17) * clamp(1.0 - right_foot.z / 0.16, 0.0, 1.0);
	ALBEDO = vec3(1.0 - min(dark, 0.8));
}
