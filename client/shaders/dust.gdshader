shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
// Пыль в луче лампы и сам луч. Пылинка — квадратик, который всегда повёрнут к камере и медленно плывёт по кругу.
// INSTANCE_CUSTOM: xyz — случайные числа, w — размер. Луч — тот же материал с beam = 1.

uniform vec3 tint : source_color = vec3(1.0, 0.86, 0.66);
// Вершина конуса света, его раствор и сила.
uniform vec3 lamp = vec3(0.0, 2.2, 0.0);
uniform float slope = 0.62;
uniform float power = 1.0;
uniform float beam = 0.0;

varying float seen;
varying vec3 place;

void vertex() {
	if (beam > 0.5) {
		place = VERTEX;
		seen = 1.0;
	} else {
		vec3 r = INSTANCE_CUSTOM.xyz;
		vec3 p = MODEL_MATRIX[3].xyz;
		float t = TIME * (0.05 + 0.06 * r.x);
		vec3 drift = vec3(sin(t * 6.3 + r.x * 40.0) * 0.16, sin(t * 3.1 + r.y * 50.0) * 0.22, cos(t * 5.2 + r.z * 60.0) * 0.16);
		vec3 centre = p + drift;
		float dist = length(centre - CAMERA_POSITION_WORLD);
		vec3 side = INV_VIEW_MATRIX[0].xyz * VERTEX.x + INV_VIEW_MATRIX[1].xyz * VERTEX.y;
		// Вдали пылинка не бывает мельче точки, иначе она мигала бы.
		float size = max(INSTANCE_CUSTOM.w, dist * 0.0011);
		float faint = INSTANCE_CUSTOM.w / size;
		vec3 local = centre - NODE_POSITION_WORLD;
		float down = lamp.y - local.y;
		float edge = length(local.xz - lamp.xz) / max(down * slope, 0.05);
		float lit = smoothstep(1.15, 0.5, edge) * step(0.0, down);
		float twinkle = 0.55 + 0.45 * sin(TIME * (0.7 + r.y) + r.z * 30.0);
		seen = (0.05 + lit) * twinkle * faint * faint * smoothstep(0.25, 0.7, dist) * smoothstep(9.0, 5.0, dist);
		VERTEX = (inverse(MODEL_MATRIX) * vec4(centre + side * size, 1.0)).xyz;
	}
}

void fragment() {
	float a;
	if (beam > 0.5) {
		float down = clamp((lamp.y - place.y) / (lamp.y * 2.0), 0.0, 1.0);
		float facing = abs(dot(normalize(NORMAL), VIEW));
		float dist = length(VERTEX);
		a = 0.030 * facing * facing * pow(1.0 - down, 1.4) * smoothstep(9.0, 5.0, dist) * smoothstep(0.2, 1.2, dist);
	} else {
		vec2 d = UV * 2.0 - 1.0;
		a = seen * 0.55 * clamp(1.0 - dot(d, d), 0.0, 1.0);
	}
	ALBEDO = tint * a * power;
}
