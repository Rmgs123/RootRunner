shader_type spatial;
render_mode unshaded, blend_mul, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;
// Мягкое затемнение пола. COLOR.r — сила в вершине.

void fragment() {
	float a = COLOR.r;
	ALBEDO = vec3(1.0 - a * a * 1.6);
}
