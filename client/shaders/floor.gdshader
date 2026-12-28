shader_type spatial;
// Фальшпол: плитка 600 мм, швы, перфорированный ряд в холодном коридоре.
#include "res://shaders/common.gdshaderinc"

uniform sampler2D grain_map : repeat_enable, filter_linear_mipmap_anisotropic;
uniform float tile = 0.6;
uniform vec3 tint : source_color = vec3(0.23, 0.245, 0.265);
// Полуширина ряда с перфорацией вокруг x = 0 и границы по z.
uniform vec3 vented = vec3(0.6, -3.0, 3.0);

varying vec3 world;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world.xz;
	vec2 cell = floor(p / tile);
	vec2 local = (fract(p / tile) - 0.5) * tile;
	float rnd = hash21(cell + 3.7);
	float speck = texture(grain_map, p * 1.9).g;
	float worn = texture(grain_map, p * 0.17).r;

	vec3 col = tint * (0.86 + 0.2 * rnd) * (0.86 + 0.28 * speck);
	float rough = 0.36 + 0.16 * worn + 0.06 * rnd;

	bool vent_row = abs(p.x) < vented.x && p.y > vented.y && p.y < vented.z && mod(cell.y, 2.0) < 0.5;
	if (vent_row) {
		vec2 q = local;
		float inner = step(max(abs(q.x), abs(q.y)), tile * 0.5 - 0.05);
		float bars = step(0.012, abs(abs(q.x) - 0.085)) * step(0.012, abs(q.y));
		vec2 s = vec2(q.x / 0.05, q.y / 0.016);
		s.x += 0.5 * mod(floor(s.y), 2.0);
		vec2 f = abs(fract(s) - 0.5);
		float w = max(fwidth(s.y), 1e-4);
		float slot = (1.0 - smoothstep(0.24 - w * 0.5, 0.24 + w * 0.5, f.y)) * (1.0 - smoothstep(0.36, 0.40, f.x));
		slot = mix(slot, 0.36, smoothstep(0.4, 1.0, w)) * inner * bars;
		col = mix(tint * 1.25, vec3(0.004, 0.006, 0.008), slot);
		rough = mix(0.42, 0.95, slot);
		METALLIC = 0.35 * (1.0 - slot);
	}

	vec2 edge = tile * 0.5 - abs(local);
	float seam = max(line_mask(edge.x, 0.005), line_mask(edge.y, 0.005));
	float rim = max(line_mask(edge.x - 0.007, 0.006), line_mask(edge.y - 0.007, 0.006));
	col = mix(col, col * 1.5, rim * 0.5);
	col = mix(col, vec3(0.006), seam);
	rough = mix(rough, 0.9, seam);

	ALBEDO = col;
	ROUGHNESS = rough;
	SPECULAR = 0.5;
}
