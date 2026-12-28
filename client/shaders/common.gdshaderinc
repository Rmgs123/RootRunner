// Общие функции рисунка. Всё в метрах, чтобы масштаб фактуры не зависел от меша.

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

// Маска линии шириной width вокруг d = 0 со сглаживанием по экрану.
float line_mask(float d, float width) {
	float w = max(fwidth(d), 1e-5);
	float fade = clamp(width / w, 0.0, 1.0);
	return (1.0 - smoothstep(width * 0.5 - w * 0.5, width * 0.5 + w * 0.5, abs(d))) * mix(fade, 1.0, fade);
}

// Перфорация: соты с круглыми отверстиями. Вдали переходит в среднюю плотность.
float perforation(vec2 p, float pitch, float radius) {
	vec2 q = p / pitch;
	const vec2 s = vec2(1.0, 1.7320508);
	vec4 c = floor(vec4(q, q - vec2(0.5, 1.0)) / s.xyxy) + 0.5;
	vec4 h = vec4(q - c.xy * s, q - (c.zw + 0.5) * s);
	float d = min(length(h.xy), length(h.zw));
	float w = max(length(fwidth(q)), 1e-4);
	float hole = 1.0 - smoothstep(radius - w * 0.5, radius + w * 0.5, d);
	float mean_cover = 3.14159 * radius * radius / 0.866;
	return mix(hole, mean_cover, smoothstep(0.35, 0.95, w));
}
