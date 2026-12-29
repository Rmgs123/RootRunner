shader_type spatial;
render_mode cull_disabled;
// Лепестки диафрагмы. При раскрытии они закручиваются и уходят внутрь кольца, там их не видно.
instance uniform float spread = 0.0;
// Сколько света в щелях: 0 тлеет, 1 — путь проверен.
instance uniform float charge = 0.0;
uniform float travel = 1.46;
uniform float limit = 1.80;

void vertex() {
	float a = atan(VERTEX.y, VERTEX.x) + spread * 1.15;
	float r = min(length(VERTEX.xy) + spread * travel, limit);
	VERTEX.xy = vec2(cos(a), sin(a)) * r;
}

void fragment() {
	vec3 base = pow(clamp(COLOR.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
	float metal = step(1.5, UV2.y);
	float glow = step(3.5, UV2.x);
	ALBEDO = base;
	NORMAL = FRONT_FACING ? NORMAL : -NORMAL;
	ROUGHNESS = clamp(mix(UV2.y - metal * 2.0, 0.4, glow), 0.05, 1.0);
	METALLIC = metal * 0.45;
	SPECULAR = 0.45;
	EMISSION = base * glow * mix(0.6, 4.5, charge);
}
