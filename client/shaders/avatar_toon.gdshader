shader_type spatial;
render_mode cull_back, specular_disabled, shadows_disabled;
// Двухтоновая раскраска для персонажей с плоскими нарисованными текстурами.
uniform sampler2D base_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 shade_tint : source_color = vec3(0.72, 0.66, 0.80);
uniform float edge = 0.02;
uniform float softness = 0.10;
uniform float cutoff = 0.0;
uniform float unlit_mix = 0.0;
// Показывать изнанку всей ткани. Нужно широким штанинам: в согнутом колене их складка вывернута.
uniform bool inside = false;
// Внутренний слой закрыт верхним целиком: его изнанка не видна никогда, даже в складке сидя.
uniform bool covered = false;
#include "res://shaders/cloth.gdshaderinc"
#include "res://shaders/vanish.gdshaderinc"
varying vec3 outside;

void vertex() {
	VERTEX = above_legs(VERTEX, COLOR);
	outside = MODELVIEW_NORMAL_MATRIX * NORMAL;
}

void fragment() {
	if (vanished(FRAGCOORD.xy)) {
		discard;
	}
	// Свет считается по гладкой нормали, обращённой к зрителю: вывернутый складкой треугольник не темнеет.
	vec3 smooth_normal = normalize(outside);
	NORMAL = dot(smooth_normal, VIEW) < 0.0 && !FRONT_FACING ? -smooth_normal : smooth_normal;
	vec4 t = texture(base_map, UV);
	ALBEDO = t.rgb;
	ROUGHNESS = 1.0;
	if (cutoff > 0.0) {
		ALPHA_SCISSOR_THRESHOLD = cutoff;
		ALPHA = t.a;
	}
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float lit = smoothstep(edge - softness, edge + softness, ndl);
	lit = mix(lit, 1.0, unlit_mix);
	vec3 tone = mix(shade_tint * 0.55, vec3(1.0), lit);
	DIFFUSE_LIGHT += tone * LIGHT_COLOR * ATTENUATION / PI * 0.8;
	// Под несколькими лампами сумма выше белого стирает рисунок и заставляет ткань светиться.
	DIFFUSE_LIGHT = min(DIFFUSE_LIGHT, vec3(0.95));
}
