// Растворение по точкам, 1 — не видно совсем. Полупрозрачная модель показала бы контур и волосы сквозь лицо.
instance uniform float gone = 0.0;

bool vanished(vec2 at) {
	return gone > 0.0 && fract(52.9829189 * fract(dot(floor(at), vec2(0.06711056, 0.00583715)))) < gone;
}
