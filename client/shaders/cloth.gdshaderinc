// Последняя поправка одежды вокруг ног. Кости ткани уже разведены в skirt.gd, но между ними вершины идут по прямой
// и местами заходят в бедро. Здесь такая вершина выходит на поверхность ноги, слои одежды сохраняют порядок.
// Цвет вершины: r — насколько её ведёт ткань, g — запас до ноги в покое d, записан как d / (d + 3 см): дальний слой всегда получает больше.
// b — подкладка: слой, обращённый внутрь. Он держится ближе к ноге, чем верх, и снаружи не виден.
// a — 0 у внутреннего слоя, например подъюбника: он остаётся под верхним, даже если нога его задела.
uniform vec4 leg_from[4];
uniform vec4 leg_to[4];
uniform vec4 leg_size[4];
uniform bool has_cloth = false;

float leg_radius(vec4 size, float u) {
	float at = clamp(u * 4.0 - 0.5, 0.0, 3.0);
	int k = int(at);
	return mix(size[k], size[min(k + 1, 3)], at - float(k));
}

vec3 above_legs(vec3 p, vec4 mark) {
	if (!has_cloth || mark.r < 0.02) {
		return p;
	}
	for (int k = 0; k < 4; k++) {
		vec3 axis = leg_to[k].xyz - leg_from[k].xyz;
		float u = clamp(dot(p - leg_from[k].xyz, axis) / dot(axis, axis), 0.0, 1.0);
		vec3 off = p - (leg_from[k].xyz + axis * u);
		float d = length(off);
		float need = leg_radius(leg_size[k], u) * 1.05 + 0.003 + 0.030 * mark.g + 0.005 * (1.0 - mark.b);
		if (d < need && d > 0.001) {
			p += off / d * min(need - d, mix(0.004, 1.0, mark.a)) * mark.r * leg_from[k].w;
		}
	}
	return p;
}
