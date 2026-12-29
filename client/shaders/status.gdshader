shader_type spatial;
render_mode unshaded, shadows_disabled;
// Полоса и значок состояния одной поверхностью. Различаются цветом и рисунком:
// работает — сплошная полоса и круг, остановлена — короткие метки и квадрат,
// нет данных — штрих и пустая рамка, устарело — тусклая косая штриховка.
instance uniform int state = 2;
instance uniform float stale = 0.0;
// Полоса: UV.y вдоль неё в метрах. Значок: COLOR.r = 1, UV от −1 до 1.

const vec3 RUNNING = vec3(0.02, 0.62, 0.28);
const vec3 STOPPED = vec3(1.00, 0.36, 0.03);
const vec3 UNKNOWN = vec3(0.42, 0.52, 0.72);

float band(float v, float duty) {
	float w = max(fwidth(v), 1e-4);
	float d = abs(fract(v) - 0.5);
	return mix(1.0 - smoothstep(duty * 0.5 - w, duty * 0.5 + w, d), duty, smoothstep(0.35, 0.9, w));
}

void fragment() {
	float y = UV.y;
	float w = max(fwidth(UV.x) + fwidth(UV.y), 1e-4);
	float box = max(abs(UV.x), abs(UV.y));
	vec3 tone = UNKNOWN;
	float mask = band(y / 0.075, 0.42);
	float icon = (1.0 - smoothstep(0.92 - w, 0.92, box)) * smoothstep(0.60 - w, 0.60, box);
	float energy = 0.6;
	if (state == 0) {
		tone = RUNNING;
		mask = 1.0;
		icon = 1.0 - smoothstep(0.92 - w, 0.92, length(UV));
		energy = 0.85;
	} else if (state == 1) {
		tone = STOPPED;
		mask = band(y / 0.42, 0.12);
		icon = 1.0 - smoothstep(0.82 - w, 0.82, box);
		energy = 1.1;
	} else if (state == 3) {
		tone = vec3(1.0, 0.045, 0.025);
		mask = band(y / 0.17, 0.80);
		icon = 1.0 - smoothstep(0.33 - w, 0.33, abs(abs(UV.x) - abs(y)));
		energy = 1.2;
	} else if (state >= 4) {
		tone = state == 4 ? vec3(1.0, 0.61, 0.04) : vec3(0.12, 0.68, 0.92);
		mask = band(y / 0.22, state == 6 ? 0.25 : 0.60);
		icon = 1.0 - smoothstep(1.0 - w, 1.0, abs(UV.x) + abs(y));
		energy = 1.0;
	}
	if (stale > 0.5) {
		tone = mix(tone, vec3(0.5), 0.75);
		mask = band((y + UV.x * 0.03) / 0.03, 0.5) * 0.7;
		energy = 0.55;
	}
	if (COLOR.r > 0.5) {
		mask = icon;
		energy *= 1.5;
	}
	ALBEDO = mix(vec3(0.004), tone * energy, mask);
}
