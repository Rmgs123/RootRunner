shader_type spatial;
// Стены и потолок: окрашенные панели со швами, цоколь и цветная полоса на высоте руки.
#include "res://shaders/common.gdshaderinc"

uniform sampler2D grain_map : repeat_enable, filter_linear_mipmap_anisotropic;
uniform vec3 upper : source_color = vec3(0.42, 0.45, 0.48);
uniform vec3 lower : source_color = vec3(0.17, 0.19, 0.215);
uniform vec3 stripe : source_color = vec3(0.86, 0.42, 0.10);
uniform float split = 1.12;
uniform float stripe_height = 0.045;
uniform vec2 panel = vec2(1.2, 1.12);
uniform float base_rough = 0.72;
// Сила пятен: 1 — бетон и краска, 0 — ровная штукатурка.
uniform float mottle = 1.0;

varying vec3 world;
varying vec3 world_n;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_n = normalize(mat3(MODEL_MATRIX) * NORMAL);
}

void fragment() {
	vec3 n = abs(world_n);
	vec2 p = n.y > 0.6 ? world.xz : (n.x > n.z ? world.zy : world.xy);
	float cloud = texture(grain_map, p * 0.15).r;
	float grain = texture(grain_map, p * 1.6).g;
	cloud = mix(0.55, cloud, mottle);
	vec3 col = upper;
	if (n.y <= 0.6) {
		float w = max(fwidth(p.y), 1e-5);
		col = mix(lower, upper, smoothstep(split - w, split + w, p.y));
		float band = smoothstep(split - w, split + w, p.y) * (1.0 - smoothstep(split + stripe_height - w, split + stripe_height + w, p.y));
		col = mix(col, stripe, band);
		// Лёгкое загрязнение у пола.
		col *= mix(0.62, 1.0, smoothstep(0.0, 0.35, p.y + 0.12 * cloud));
	}
	col *= 0.82 + 0.28 * cloud + 0.06 * (grain - 0.5);
	vec2 q = (fract(p / panel) - 0.5) * panel;
	vec2 e = panel * 0.5 - abs(q);
	float seam = max(line_mask(e.x, 0.006), line_mask(e.y, 0.006));
	col = mix(col, col * 0.35, seam);
	ALBEDO = col;
	ROUGHNESS = clamp(base_rough + 0.18 * (cloud - 0.5), 0.05, 1.0);
	SPECULAR = 0.35;
}
