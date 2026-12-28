shader_type spatial;
render_mode unshaded;
// Изображение экрана без ряби вдали: точка усредняет всю площадь, которую накрывает.
// Чем дальше экран, тем больше выборок, поэтому буквы остаются резкими.
// Уменьшенная в восемь раз копия нужна, только когда экран занимает на картинке совсем мало места.

uniform sampler2D page : source_color, filter_linear, repeat_disable;
uniform sampler2D tiny : source_color, filter_linear, repeat_disable;
uniform float light = 1.15;

// count — выборок по стороне. Каждая берёт среднее двух соседних точек экрана.
vec3 area(sampler2D map, vec2 uv, vec2 dx, vec2 dy, int count) {
	vec3 sum = vec3(0.0);
	float part = 1.0 / float(count);
	for (int i = 0; i < count; i++) {
		for (int j = 0; j < count; j++) {
			sum += textureLod(map, uv + dx * ((float(i) + 0.5) * part - 0.5) + dy * ((float(j) + 0.5) * part - 0.5), 0.0).rgb;
		}
	}
	return sum * part * part;
}

void fragment() {
	vec2 size = vec2(textureSize(page, 0));
	vec2 dx = dFdx(UV);
	vec2 dy = dFdy(UV);
	float cover = max(length(dx * size), length(dy * size));
	vec3 color;
	if (cover < 1.0) {
		color = textureLod(page, UV, 0.0).rgb;
	} else {
		float far = smoothstep(13.0, 16.0, cover);
		color = far < 1.0 ? area(page, UV, dx, dy, clamp(int(ceil(cover * 0.5)) + 1, 2, 8)) : vec3(0.0);
		if (far > 0.0) {
			color = mix(color, area(tiny, UV, dx, dy, 4), far);
		}
	}
	// Включённый экран не бывает совсем чёрным.
	ALBEDO = color * light + vec3(0.009, 0.013, 0.018);
}
