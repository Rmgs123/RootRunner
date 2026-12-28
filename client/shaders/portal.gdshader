shader_type spatial;
render_mode unshaded, shadows_disabled;
// Проём портала, деления по раме и значок. COLOR.r: 0 — проём, 0.5 — деления (UV.x — доля пути снизу вверх), 1 — значок.
// За проёмом виден зал: луч пересекается с коробкой комнаты, геометрии и второй сцены нет.
// Состояние читается и без цвета. 0 проверен недавно — зал виден ясно. 1 данные устарели — застывший вид под штриховкой.
// 2 не проверяли — тёмный пустой коридор. 3 путь домой. 4 подключаемся — волны и бегущие деления. 5 отказ — перечёркнут. 6 подключено — чистый проход.
instance uniform int state = 2;
instance uniform float chosen = 0.0;
instance uniform float progress = 0.0;
// 1 — отдельный квадрат со значком, UV от 0 до 1.
instance uniform float lone = 0.0;

uniform vec2 opening = vec2(0.454, 2.044);
uniform float cut = 0.24;

const vec3 TONES[7] = vec3[](vec3(0.03, 0.50, 0.62), vec3(0.80, 0.36, 0.05), vec3(0.26, 0.34, 0.56), vec3(0.85, 0.50, 0.22),
		vec3(0.03, 0.56, 0.68), vec3(0.86, 0.20, 0.07), vec3(0.08, 0.60, 0.33));

varying vec3 local;
varying vec3 eye;

void vertex() {
	local = VERTEX;
	eye = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
}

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

void fragment() {
	int kind = clamp(state, 0, 6);
	vec3 tone = TONES[kind];
	vec2 mark = lone > 0.5 ? vec2(UV.x, 1.0 - UV.y) * 2.0 - 1.0 : UV;
	vec3 col;
	if (lone > 0.5 || COLOR.r > 0.75) {
		float w = max(fwidth(mark.x) + fwidth(mark.y), 1e-4);
		float r = length(mark);
		float mask = inside(r - 0.84, w);
		if (kind == 1) {
			float band = abs(fract((mark.x + mark.y) * 1.1) - 0.5);
			mask *= max(smoothstep(0.22 - w, 0.22 + w, band), smoothstep(0.66 - w, 0.66, r));
		} else if (kind == 2) {
			float box = max(abs(mark.x), abs(mark.y));
			mask = inside(box - 0.86, w) * smoothstep(0.58 - w, 0.58, box);
		} else if (kind == 3) {
			discard;
		} else if (kind == 4) {
			float a = fract(atan(mark.y, mark.x) / TAU + TIME * 0.8);
			mask *= smoothstep(0.56 - w, 0.56 + w, r) * mix(0.25, 1.0, step(0.45, a));
		} else if (kind == 5) {
			vec2 x = abs(vec2(mark.x + mark.y, mark.x - mark.y)) * 0.7071;
			mask = inside(min(x.x, x.y) - 0.17, w) * inside(r - 0.95, w);
		} else if (kind == 6) {
			mask *= max(inside(r - 0.38, w), smoothstep(0.66 - w, 0.66 + w, r));
		}
		col = mix(vec3(0.006, 0.007, 0.009), tone * 1.7 + 0.05, mask);
	} else if (COLOR.r > 0.25) {
		// Деления: 14 на сторону. При подключении заполняются снизу вверх.
		float x = UV.x * 14.0;
		float w = max(fwidth(x), 1e-4);
		// Деления видны при подключении и отказе. В покое свет сплошной.
		float bar = kind == 4 || kind == 5 ? 1.0 - lines(x, 0.07, w) : 1.0;
		float id = floor(x) / 14.0;
		float lit = 0.40 + 0.60 * chosen;
		if (kind == 4) {
			lit = id < progress ? 1.0 : 0.10 + 0.5 * exp(-10.0 * abs(fract(TIME * 0.7) - id));
		} else if (kind == 5) {
			lit = mod(floor(x), 2.0) < 0.5 ? 0.95 : 0.06;
		} else if (kind == 2) {
			lit *= 0.55;
		} else if (kind == 6) {
			lit = 0.85 + 0.15 * chosen;
		}
		col = mix(vec3(0.004), tone * 1.9 * lit + vec3(0.55, 0.50, 0.42) * chosen * (kind < 4 ? 1.0 : 0.3), bar);
	} else {
		vec2 p = local.xy;
		// Расстояние до края проёма со срезанными верхними углами.
		vec2 gap = vec2(opening.x - abs(p.x), min(p.y, opening.y - p.y));
		float edge = min(min(gap.x, gap.y), (opening.x + opening.y - cut - abs(p.x) - p.y) * 0.7071);
		float px = max(length(fwidth(p)), 1e-5);
		vec3 d = local - eye;
		float rim = exp(-edge * 24.0) + 0.16 * exp(-edge * 6.0);
		if (kind == 2) {
			// Пустой коридор: рамки уходят в темноту.
			vec3 size = vec3(opening.x, opening.y, 60.0);
			vec3 far = vec3(d.x > 0.0 ? size.x : -size.x, d.y > 0.0 ? size.y : 0.0, -size.z);
			vec3 t3 = (far - local) / (d + vec3(equal(d, vec3(0.0))) * 1e-5);
			float t = min(t3.x, min(t3.y, t3.z));
			float z = -(local.z + d.z * t);
			float w = px * (1.0 + t) * max(abs(d.z) / max(length(d.xy), 1e-3), 1.0);
			float fade = exp(-z * 0.42);
			col = tone * (0.045 + 0.42 * lines(z / 0.62, 0.035, w / 0.62)) * fade;
		} else {
			bool home = kind == 3;
			col = view(local, d, home ? vec3(3.4, 3.1, 5.5) : vec3(5.2, 4.7, 15.0), px, home);
			if (kind == 1) {
				float hatch = lines((p.x + p.y) / 0.115, 0.17, px * 1.42 / 0.115);
				col = vec3(1.0, 0.62, 0.30) * dot(col, vec3(0.30, 0.55, 0.15)) * mix(1.15, 0.50, hatch);
			} else if (kind == 4) {
				float ring = 0.5 + 0.5 * sin(edge * 30.0 + TIME * 5.0);
				col = col * mix(0.30, 0.95, progress) + tone * (0.06 + 0.30 * ring * ring) * mix(1.0, 0.35, progress);
			} else if (kind == 5) {
				vec2 x = abs(vec2(p.x * 2.1 + (p.y - 1.02), p.x * 2.1 - (p.y - 1.02))) / 2.33;
				col = col * 0.10 + tone * (0.05 + 0.75 * inside(min(x.x, x.y) - 0.022, px));
			}
		}
		col += tone * rim * (kind == 6 || kind == 3 ? 0.5 : 0.8) * (0.8 + 0.4 * chosen);
	}
	ALBEDO = col;
}
