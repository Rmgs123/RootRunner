shader_type canvas_item;
// Уменьшение в восемь раз: среднее по квадрату 8 × 8 точек исходного изображения.

void fragment() {
	vec3 sum = vec3(0.0);
	for (int i = 0; i < 4; i++) {
		for (int j = 0; j < 4; j++) {
			sum += textureLod(TEXTURE, UV + (vec2(float(i), float(j)) * 2.0 - 3.0) * TEXTURE_PIXEL_SIZE, 0.0).rgb;
		}
	}
	COLOR = vec4(sum / 16.0, 1.0);
}
