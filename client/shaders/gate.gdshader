shader_type spatial;
render_mode unshaded, shadows_disabled;
// Проём главного портала: зал сервера за кольцом. Прямой вход — чистый проход с ровной кромкой.
// Каскад — по кольцу на каждый промежуточный узел, они стоят друг за другом, и по ним идут импульсы.
#include "res://shaders/hall.gdshaderinc"

const float MIDDLE = 1.35;
const float HOLE = 1.55;
const vec3 COOL = vec3(0.03, 0.62, 0.76);
const vec3 GOLD = vec3(1.25, 0.58, 0.14);

instance uniform float spread = 0.0;
instance uniform int hops = 0;

varying vec3 local;
varying vec3 eye;

void vertex() {
	local = VERTEX;
	eye = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
}

void fragment() {
	vec3 d = local - eye;
	vec2 p = local.xy - vec2(0.0, MIDDLE);
	float edge = HOLE - length(p);
	float px = max(length(fwidth(local.xy)), 1e-5);
	vec3 col = view(local, d, vec3(5.2, 4.7, 15.0), px, false);
	for (int k = hops; k >= 1; k--) {
		// Кольцо узла: пересечение луча с плоскостью на своей глубине.
		float deep = float(k) * 1.7;
		float t = -deep / min(d.z, -1e-4);
		vec2 q = local.xy + d.xy * t - vec2(0.0, MIDDLE);
		float w = px * (1.0 + t);
		float r = length(q);
		float body = inside(abs(r - 1.42) - 0.11, w);
		float line = inside(abs(r - 1.36) - 0.022, w);
		float turn = fract(atan(q.y, q.x) / TAU - TIME * 0.35 + float(k) * 0.33);
		float seen = step(0.0, q.y + MIDDLE);
		col = mix(col, vec3(0.018, 0.022, 0.028), body * seen);
		col = mix(col, GOLD * (0.55 + 1.6 * pow(turn, 6.0)), line * seen);
		col += GOLD * 0.10 * exp(-abs(r - 1.36) * 7.0) * seen;
	}
	float ripple = hops == 0 ? 0.0 : pow(0.5 + 0.5 * sin(edge * 22.0 + TIME * 3.0), 4.0) * exp(-edge * 3.0) * 0.5;
	col += COOL * (exp(-edge * 14.0) + 0.22 * exp(-edge * 3.0) + ripple);
	// Пока лепестки расходятся, проём полон света.
	col = mix(COOL * 2.2 + vec3(0.25), col, smoothstep(0.35, 1.0, spread));
	ALBEDO = col;
}
