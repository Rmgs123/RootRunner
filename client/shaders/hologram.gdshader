shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, unshaded, shadows_disabled;
// Голограмма предпросмотра перед установкой: полупрозрачный силуэт с контуром Френеля
// и бегущей строчной развёрткой. Читается и в тёмной, и в светлой комнате за счёт
// контрастной насыщенной основы (blend_mix) и яркого контура.
// allowed: 1.0 — можно поставить (спокойный голубой), 0.0 — нельзя (красный + диагональная штриховка).
// frame_mode: 0.0 — объём предмета, 1.0 — рамка занятого места и перечёркивание.

instance uniform float allowed = 1.0;
instance uniform float frame_mode = 0.0;

varying vec3 local_pos;
varying vec3 world_pos;

void vertex() {
	local_pos = VERTEX;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 ok_core = vec3(0.015, 0.16, 0.30);
	vec3 ok_rim = vec3(0.10, 0.72, 0.98);
	vec3 bad_core = vec3(0.38, 0.025, 0.035);
	vec3 bad_rim = vec3(1.00, 0.20, 0.16);

	bool is_ok = allowed > 0.5;
	vec3 core = is_ok ? ok_core : bad_core;
	vec3 rim_tone = is_ok ? ok_rim : bad_rim;

	if (frame_mode > 0.5) {
		float pulse = 0.5 + 0.5 * sin(TIME * (is_ok ? 2.6 : 5.2));
		float dash_coord = (local_pos.x + local_pos.z + local_pos.y) * 5.2 - TIME * (is_ok ? 1.1 : 2.2);
		float stripe = smoothstep(0.35, 0.65, abs(fract(dash_coord) - 0.5) * 2.0);
		float glow = is_ok ? (0.58 + 0.22 * pulse + 0.16 * stripe) : (0.64 + 0.18 * pulse + 0.18 * stripe);
		ALBEDO = mix(core * 1.05, rim_tone * 1.12, clamp(glow, 0.0, 1.0));
		ALPHA = is_ok ? 0.90 : 0.94;
	} else {
		float ndv = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
		float rim = pow(1.0 - ndv, 1.85);

		// Бегущая строчная развёртка + мягкая светящаяся полоса сканирования по высоте.
		float fine = 0.5 + 0.5 * sin(world_pos.y * 85.0 - TIME * 4.2);
		float phase = fract(world_pos.y * 0.45 - TIME * 0.36);
		float sweep = smoothstep(0.0, 0.07, phase) * (1.0 - smoothstep(0.07, 0.24, phase));
		float scan = mix(0.10, 1.0, fine) * 0.36 + sweep * 0.78;

		if (is_ok) {
			float edge = clamp(rim * 0.92 + scan * 0.44, 0.0, 1.0);
			ALBEDO = mix(core, rim_tone * 1.12, edge);
			ALPHA = clamp(0.24 + rim * 0.46 + sweep * 0.16 + fine * 0.05, 0.20, 0.84);
		} else {
			// Запрещённая голограмма отличается не только цветом: диагональные полосы по корпусу.
			float d = fract((local_pos.x + local_pos.y + local_pos.z) * 3.8 - TIME * 0.85);
			float diag = smoothstep(0.42, 0.58, abs(d - 0.5) * 2.0);
			float edge = clamp(rim * 0.88 + scan * 0.24 + diag * 0.44, 0.0, 1.0);
			ALBEDO = mix(core, rim_tone * 1.12, edge);
			ALPHA = clamp(0.28 + rim * 0.44 + diag * 0.16 + sweep * 0.10, 0.24, 0.86);
		}
	}
}
