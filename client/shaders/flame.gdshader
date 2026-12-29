shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, shadows_disabled, depth_draw_never;
// Языки огня в очаге. UV.y растёт вверх, UV2.x сдвигает рисунок соседних плоскостей.

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = smoothstep(0.0, 1.0, fract(p));
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

void fragment() {
	vec2 p = vec2(UV.x * 2.0 - 1.0, UV.y);
	float n = noise(vec2(p.x * 2.6 + UV2.x * 9.0, p.y * 2.4 - TIME * 1.5)) * 0.65 + noise(vec2(p.x * 6.0 - UV2.x * 5.0, p.y * 5.0 - TIME * 2.6)) * 0.35;
	float edge = 1.0 - abs(p.x) * (1.05 + p.y * 1.3);
	float heat = clamp(edge * 1.25 - p.y * 1.05 + (n - 0.5) * 1.1, 0.0, 1.0) * smoothstep(0.0, 0.10, p.y) * smoothstep(1.0, 0.7, p.y);
	ALBEDO = vec3(1.9, 0.62, 0.10) * smoothstep(0.12, 0.55, heat) + vec3(0.6, 0.55, 0.25) * smoothstep(0.55, 0.95, heat);
}
