shader_type spatial;
render_mode cull_back;
// Оборудование, мебель и нейтральный персонаж. Свойства поверхности лежат в вершинах:
// COLOR.rgb — цвет, COLOR.a — доля акцентного цвета экземпляра,
// UV2.x — рисунок (см. mesh_kit.gd), UV2.y — шероховатость, +2 для металла.
#include "res://shaders/common.gdshaderinc"

instance uniform vec3 accent : source_color = vec3(0.10, 0.42, 0.50);
instance uniform float power = 1.0;
instance uniform float fresh = 1.0;
// Сдвигает мигание одинаковых стоек.
instance uniform float shift = 0.0;

void fragment() {
	// На краю треугольника при MSAA интерполяция выходит за диапазон, а pow от минуса даёт NaN.
	vec3 base = pow(clamp(COLOR.rgb, vec3(0.0), vec3(1.0)), vec3(2.2));
	base = mix(base, accent, clamp(COLOR.a, 0.0, 1.0));
	float metal = step(1.5, UV2.y);
	float rough = UV2.y - metal * 2.0;
	int kind = int(UV2.x + 0.5);
	vec3 glow = vec3(0.0);
	float occl = 1.0;

	if (kind == 1) {
		float hole = perforation(UV, 0.0065, 0.37);
		base = mix(base, base * 0.04, hole);
		rough = mix(rough, 0.95, hole);
		metal *= 1.0 - hole;
	} else if (kind == 2 || kind == 3) {
		float c = (kind == 2 ? UV.x : UV.y) / 0.011;
		float w = max(fwidth(c), 1e-4);
		float t = abs(fract(c) - 0.5);
		float slot = 1.0 - smoothstep(0.27 - w * 0.5, 0.27 + w * 0.5, t);
		slot = mix(slot, 0.54, smoothstep(0.35, 0.95, w));
		base = mix(base, base * 0.05, slot);
		rough = mix(rough, 0.95, slot);
		metal *= 1.0 - slot;
	} else if (kind == 4) {
		glow = base * UV2.y * 4.0;
		rough = 0.4;
		metal = 0.0;
	} else if (kind == 5) {
		// Вентилятор: UV от -1 до 1. Лопасти вращаются только при питании.
		float r = length(UV);
		float w = max(fwidth(r), 1e-4);
		float hole = 1.0 - smoothstep(0.92 - w, 0.92 + w, r);
		float a = atan(UV.y, UV.x) + r * 1.1 - TIME * 9.0 * power;
		float blade = smoothstep(0.1, 0.35, sin(a * 7.0)) * step(0.3, r);
		vec3 inside = mix(vec3(0.004), vec3(0.035, 0.038, 0.042), blade);
		inside = mix(inside, vec3(0.05), 1.0 - smoothstep(0.28 - w, 0.28 + w, r));
		float ring = 0.0;
		for (int i = 1; i <= 4; i++) {
			ring = max(ring, 1.0 - smoothstep(0.018, 0.018 + w * 1.5, abs(r - float(i) * 0.215)));
		}
		vec2 d = abs(vec2(UV.x + UV.y, UV.x - UV.y)) * 0.7071;
		ring = max(ring, 1.0 - smoothstep(0.02, 0.02 + w * 1.5, min(d.x, d.y)));
		ring *= 1.0 - smoothstep(0.35, 0.9, w * 4.0) * 0.6;
		vec3 guard = vec3(0.20, 0.21, 0.225);
		base = mix(base, mix(inside, guard, ring), hole);
		metal = mix(metal, ring, hole);
		rough = mix(rough, mix(0.9, 0.35, ring), hole);
		occl = mix(1.0, 0.7, hole);
	}

	else if (kind == 6) {
		// Индикатор: UV.x — фаза, UV.y — частота (0 = ровно). Вдали мигание переходит в средний свет.
		float on = 1.0;
		if (UV.y > 0.0) {
			float tick = floor(TIME * UV.y * 8.0 + (UV.x + shift) * 64.0);
			on = step(0.45, hash21(vec2(tick, UV.x * 97.0 + shift * 13.0)));
			on = mix(on, 0.55, smoothstep(2.5, 6.0, -VERTEX.z));
		}
		glow = COLOR.rgb * 1.7 * on * power * fresh;
		base = vec3(0.012);
	} else if (kind == 7 || kind == 8) {
		// Гнёзда разъёмов и отверстия реек: UV в штуках.
		vec2 cell = abs(fract(UV) - 0.5);
		vec2 w = max(fwidth(UV), vec2(1e-4));
		vec2 size = kind == 7 ? vec2(0.37, 0.33) : vec2(0.16, 0.11);
		vec2 m = 1.0 - smoothstep(size - w * 0.5, size + w * 0.5, cell);
		float hole = mix(m.x * m.y, size.x * size.y * 4.0, smoothstep(0.4, 1.0, max(w.x, w.y)));
		base = mix(base, vec3(0.002), hole);
		rough = mix(rough, 0.95, hole);
		metal *= 1.0 - hole;
	}

	ALBEDO = base;
	ROUGHNESS = clamp(rough, 0.05, 1.0);
	// Полный металл без отражений чёрный, а на лёгком уровне отражений нет.
	METALLIC = metal * 0.45;
	SPECULAR = 0.45;
	EMISSION = glow;
	AO = occl;
}
