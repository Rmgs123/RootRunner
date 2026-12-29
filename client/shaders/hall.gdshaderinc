// Вид в комнату за порталом: луч пересекается с коробкой комнаты, геометрии и второй сцены нет.
// Общий для порталов серверов и главного портала Home.

float inside(float d, float w) {
	return 1.0 - smoothstep(-w, w, d);
}

float rect(vec2 p, vec2 c, vec2 h, float w) {
	vec2 d = abs(p - c) - h;
	return inside(max(d.x, d.y), w);
}

// Линии с шагом 1 толщиной t. Когда они мельче точки, остаётся их средняя яркость.
float lines(float x, float t, float w) {
	float d = abs(fract(x - 0.5) - 0.5);
	return mix(1.0 - smoothstep(t, t + w, d), t * 2.0, smoothstep(0.25, 0.7, w));
}

// Вид в комнату size (полуширина, высота, глубина) за плоскостью проёма. px — размер точки экрана на плоскости проёма.
vec3 view(vec3 p, vec3 d, vec3 size, float px, bool home) {
	vec3 far = vec3(d.x > 0.0 ? size.x : -size.x, d.y > 0.0 ? size.y : 0.0, -size.z);
	vec3 t3 = (far - p) / (d + vec3(equal(d, vec3(0.0))) * 1e-5);
	float t = min(t3.x, min(t3.y, t3.z));
	vec3 q = p + d * t;
	float w = px * (1.0 + t);
	float corner = min(min(size.x - abs(q.x), min(q.y, size.y - q.y)), min(q.z + size.z, 3.0));
	vec3 col;
	if (t == t3.z) {
		if (home) {
			col = vec3(0.40, 0.33, 0.25);
			col = mix(col, vec3(0.05, 0.085, 0.10), inside(q.y - 0.98, w));
			col = mix(col, vec3(0.62, 0.22, 0.04), rect(q.xy, vec2(0.0, 1.0), vec2(9.0, 0.02), w));
			col = mix(col, vec3(0.10, 0.15, 0.17), rect(q.xy, vec2(1.35, 0.42), vec2(0.95, 0.42), w));
			col = mix(col, vec3(0.03, 0.05, 0.12), rect(q.xy, vec2(-1.5, 1.95), vec2(0.8, 0.45), w));
			col = mix(col, vec3(1.7, 1.05, 0.5), rect(q.xy, vec2(2.7, 1.5), vec2(0.17, 0.14), w));
			col += vec3(0.30, 0.17, 0.07) * exp(-length(q.xy - vec2(2.7, 1.5)) * 1.4);
		} else {
			// Большой экран на дальней стене с условными строками, без данных.
			col = vec3(0.25, 0.245, 0.235);
			col = mix(col, vec3(0.010, 0.012, 0.016), rect(q.xy, vec2(0.0, 2.55), vec2(3.9, 2.05), w));
			col = mix(col, vec3(0.012, 0.055, 0.085), rect(q.xy, vec2(0.0, 2.65), vec2(3.75, 1.75), w));
			for (int k = 0; k < 3; k++) {
				float y = 3.75 - float(k) * 1.0;
				float len = 0.75 + 0.18 * float(k);
				col = mix(col, vec3(0.03, 0.10, 0.14), rect(q.xy, vec2(0.35, y), vec2(1.1, 0.075), w));
				col = mix(col, vec3(0.10, 0.85, 0.98), rect(q.xy, vec2(-0.75 + len, y), vec2(len, 0.075), w));
				col = mix(col, vec3(0.70, 0.80, 0.86), rect(q.xy, vec2(-2.5, y), vec2(0.85 - float(k) * 0.2, 0.12), w));
				col = mix(col, vec3(0.16, 0.62, 0.36), rect(q.xy, vec2(2.6, y), vec2(0.65, 0.07), w));
			}
		}
	} else if (t == t3.x) {
		vec2 s = vec2(q.z, q.y);
		if (home) {
			col = mix(vec3(0.36, 0.30, 0.23), vec3(0.05, 0.085, 0.10), inside(q.y - 0.98, w));
			col = mix(col, vec3(0.62, 0.22, 0.04), rect(vec2(0.0, q.y), vec2(0.0, 1.0), vec2(1.0, 0.02), w));
		} else {
			vec2 cell = vec2((fract(q.z / 4.6) - 0.5) * 4.6, q.y);
			col = mix(vec3(0.20, 0.195, 0.185), vec3(0.27, 0.265, 0.255), smoothstep(0.0, size.y, q.y));
			col = mix(col, vec3(0.62, 0.80, 1.05), rect(cell, vec2(0.0, 3.55), vec2(1.45, 0.62), w));
			col = mix(col, vec3(0.018, 0.020, 0.024), rect(cell, vec2(0.0, 1.08), vec2(0.60, 1.08), w));
			col = mix(col, vec3(0.24, 0.135, 0.055), rect(cell, vec2(0.0, 1.03), vec2(0.50, 1.03), w));
			col = mix(col, vec3(0.9, 0.75, 0.55), rect(cell, vec2(0.22, 1.25), vec2(0.09, 0.45), w));
		}
	} else if (d.y < 0.0) {
		float slope = w / max(abs(normalize(d).y), 0.02);
		if (home) {
			col = vec3(0.24, 0.125, 0.055) * (1.0 - 0.4 * lines(q.x / 0.16, 0.012, w / 0.16));
			col = mix(col, vec3(0.13, 0.17, 0.17), rect(q.xz, vec2(0.4, -2.6), vec2(1.2, 1.3), slope));
		} else {
			float grid = max(lines(q.x / 2.0, 0.005, w / 2.0), lines(q.z / 2.0, 0.005, slope / 2.0));
			col = vec3(0.155, 0.145, 0.13) * (1.0 - 0.30 * grid);
			// Гладкий камень: на полу мягко видны потолочные панели и большой экран.
			vec3 up = q + vec3(d.x, -d.y, d.z) / max(-d.y, 1e-3) * size.y;
			vec2 lamp = vec2(up.x, (fract(up.z / 5.0) - 0.5) * 5.0);
			col += vec3(0.30, 0.29, 0.27) * (1.0 - smoothstep(-0.6, 0.6, max(abs(lamp.x) - 1.5, abs(lamp.y) - 1.2)));
			col += vec3(0.015, 0.085, 0.12) * exp(-(q.z + size.z) * 0.42) * (1.0 - smoothstep(3.0, 4.6, abs(q.x)));
		}
	} else {
		float slope = w / max(abs(normalize(d).y), 0.02);
		if (home) {
			col = vec3(0.34, 0.30, 0.25);
			col = mix(col, vec3(2.0, 1.7, 1.3), rect(q.xz, vec2(0.0, -2.4), vec2(0.95, 0.06), slope));
		} else {
			vec2 cell = vec2(q.x, (fract(q.z / 5.0) - 0.5) * 5.0);
			col = vec3(0.10, 0.102, 0.105);
			col = mix(col, vec3(1.35, 1.30, 1.22), rect(cell, vec2(0.0), vec2(1.5, 1.2), slope));
		}
	}
	return col * mix(0.72, 1.0, smoothstep(0.0, 1.1, corner));
}
