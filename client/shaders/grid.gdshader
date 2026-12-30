shader_type spatial;
render_mode blend_add, unshaded, cull_back, depth_draw_never, shadows_disabled;
// Разметка пола в режиме расстановки: клетка полметра, ярче у предмета в руках.
uniform vec3 focus = vec3(0.0);
varying vec3 at;

void vertex() {
	at = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 c = at.xz * 2.0;
	vec2 w = max(fwidth(c), vec2(1e-4));
	vec2 near = abs(fract(c - 0.5) - 0.5) / w;
	float line = 1.0 - clamp(min(near.x, near.y), 0.0, 1.0);
	line *= 1.0 - smoothstep(0.25, 0.8, max(w.x, w.y));
	ALBEDO = vec3(0.30, 0.82, 1.0);
	ALPHA = line * mix(0.10, 0.55, exp(-dot(at.xz - focus.xz, at.xz - focus.xz) * 0.35));
}
