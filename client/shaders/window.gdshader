shader_type spatial;
render_mode unshaded, shadows_disabled;
// Ночной город за окном. Дома стоят далеко, поэтому вид смещается при ходьбе, а геометрии нет.
#include "res://shaders/common.gdshaderinc"

varying vec3 local;
varying vec3 eye;

void vertex() {
	local = VERTEX;
	eye = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
}

// Ряд домов на расстоянии far. Возвращает цвет и закрытость.
vec4 skyline(vec2 slope, float far, float width, float top, float seed) {
	vec2 p = eye.xy + slope * far;
	float cell = floor(p.x / width);
	float height = top * (0.35 + 0.65 * hash21(vec2(cell, seed)));
	float w = max(fwidth(p.y), 1e-3);
	float body = 1.0 - smoothstep(height - w, height + w, p.y);
	vec2 q = vec2(mod(p.x, width) / 1.9, p.y / 2.6);
	vec2 id = floor(q) + vec2(cell * 17.0, seed);
	vec2 f = abs(fract(q) - 0.5);
	vec2 s = max(fwidth(vec2(p.x / 1.9, p.y / 2.6)), vec2(1e-3));
	float pane = (1.0 - smoothstep(0.27 - s.x, 0.27 + s.x, f.x)) * (1.0 - smoothstep(0.24 - s.y, 0.24 + s.y, f.y));
	pane = mix(pane, 0.26, smoothstep(0.35, 0.9, max(s.x, s.y)));
	// У крыши целый этаж остаётся тёмным, иначе край дома обрезает окна.
	float on = step(0.72, hash21(id)) * step((floor(q.y) + 1.4) * 2.6, height);
	vec3 lamp = mix(vec3(1.0, 0.62, 0.28), vec3(0.75, 0.86, 1.0), step(0.75, hash21(id + 5.3)));
	return vec4(mix(vec3(0.010, 0.014, 0.024) * (1.0 + far * 0.02), lamp * 0.55, pane * on), body);
}

void fragment() {
	vec3 dir = local - eye;
	vec2 slope = dir.xy / max(-dir.z, 0.05);
	vec3 sky = mix(vec3(0.075, 0.055, 0.085), vec3(0.012, 0.020, 0.050), smoothstep(-0.05, 0.75, slope.y));
	vec4 back = skyline(slope, 150.0, 23.0, 42.0, 4.0);
	vec4 near = skyline(slope, 68.0, 15.0, 13.0, 1.0);
	ALBEDO = mix(mix(sky, back.rgb, back.a), near.rgb, near.a);
}
