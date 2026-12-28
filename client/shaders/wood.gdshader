shader_type spatial;
// Дощатый пол: доски вдоль Z со сдвигом рядов, волокно из общей текстуры.
#include "res://shaders/common.gdshaderinc"

uniform sampler2D grain_map : repeat_enable, filter_linear_mipmap_anisotropic;
uniform vec3 light : source_color = vec3(0.50, 0.41, 0.32);
uniform vec3 dark : source_color = vec3(0.36, 0.28, 0.21);
uniform vec2 plank = vec2(0.17, 1.5);

varying vec3 world;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world.xz;
	float row = floor(p.x / plank.x);
	float along = p.y / plank.y + hash21(vec2(row, 3.1));
	float rnd = hash21(vec2(row, floor(along)) + 0.7);
	float fibre = texture(grain_map, vec2(p.x * 1.6 + rnd * 3.0, p.y * 0.16 + rnd)).r;
	vec3 col = mix(dark, light, clamp(0.25 + 0.5 * rnd + 0.7 * (fibre - 0.5), 0.0, 1.0));
	vec2 local = vec2(fract(p.x / plank.x), fract(along)) * plank;
	vec2 edge = min(local, plank - local);
	float seam = max(line_mask(edge.x, 0.004), line_mask(edge.y, 0.004));
	ALBEDO = mix(col, col * 0.25, seam);
	ROUGHNESS = 0.42 + 0.2 * fibre;
	SPECULAR = 0.4;
}
