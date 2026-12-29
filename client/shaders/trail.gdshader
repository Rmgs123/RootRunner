shader_type spatial;
render_mode unshaded, shadows_disabled;
// Свет, который бежит по линии: путь в полу и на карте, жилы дерева, фонарики, деления кольца.
// Место на линии — UV.y в метрах или COLOR.a в долях, материал выбирает одно из двух. COLOR.rgb — цвет в покое.
uniform float along = 1.0;
uniform float span = 0.0;
uniform float idle = 0.30;

// До reach путь подтверждён и горит. Участок до next проверяют или он не пройден.
instance uniform float reach = 0.0;
instance uniform float next = 0.0;
// 0 ждёт, 1 проверяем — бегущие волны, 2 отказ — редкие штрихи.
instance uniform int mode = 0;
// Каскад: по горящей линии идут частые тёплые импульсы. У прямого входа свет ровный.
instance uniform float relay = 0.0;
instance uniform vec3 tone = vec3(0.03, 0.95, 1.15);

void fragment() {
	float s = UV.y * along + COLOR.a * span;
	float w = max(fwidth(s), 0.01);
	vec3 rest = pow(clamp(COLOR.rgb, vec3(0.0), vec3(1.0)), vec3(2.2)) * idle;
	float ahead = smoothstep(reach - w, reach + w, s) * (1.0 - smoothstep(next - w, next + w, s));
	vec3 col = rest;
	if (mode == 1) {
		col += tone * ahead * (0.10 + 0.75 * pow(fract(s * 1.4 - TIME * 1.5), 5.0));
	} else if (mode == 2) {
		col = mix(col, vec3(1.5, 0.28, 0.06) * step(0.5, fract(s * 7.0)), ahead);
	}
	float packet = pow(fract(s * 1.1 - TIME * 0.9), 8.0);
	vec3 lit = mix(tone * (1.0 + 0.12 * sin(TIME * 2.0)), tone * 0.75 + vec3(1.9, 0.85, 0.20) * packet, relay);
	col = mix(col, lit, 1.0 - smoothstep(reach - w, reach + w, s));
	ALBEDO = col;
}
