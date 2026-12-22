shader_type spatial;
// The player character. Its colours come from an 8x1 palette (one texel per
// colour, picked by UV), the shirt texel is swapped for `shirt_color`, and the
// normal is rebuilt per face so the low-poly model keeps its facets even
// though its vertices are shared (which keeps the file small).
render_mode cull_back;

uniform sampler2D palette : source_color, filter_nearest, repeat_disable;
uniform vec3 shirt_color : source_color = vec3(0.957, 0.945, 0.871);

const float PALETTE_SIZE = 8.0;
const float SHIRT_TEXEL = 1.0;

void fragment() {
	float texel = floor(UV.x * PALETTE_SIZE);
	ALBEDO = texel == SHIRT_TEXEL ? shirt_color : texture(palette, UV).rgb;
	vec3 face = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
	// Whatever the derivative convention, a visible face points at the camera.
	NORMAL = dot(face, VERTEX) > 0.0 ? -face : face;
	ROUGHNESS = 0.85;
}
