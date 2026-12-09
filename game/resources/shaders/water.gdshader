// Fountain water: two copies of one ripple texture slide across each other, so
// the highlights from the lights above never repeat exactly.
// UV is in meters; `ripple_size` is how many meters one repeat covers.
shader_type spatial;

uniform vec3 tint : source_color = vec3(0.14, 0.7, 0.63);
uniform sampler2D ripples : hint_normal, repeat_enable, filter_linear_mipmap;
uniform float ripple_size = 1.5;
uniform float glow = 0.35;

void fragment() {
	vec2 at = UV / ripple_size;
	vec3 first = texture(ripples, at + TIME * vec2(0.021, 0.013)).rgb;
	vec3 second = texture(ripples, at * 1.37 - TIME * vec2(0.016, 0.024) + 0.41).rgb;
	ALBEDO = tint;
	ROUGHNESS = 0.08;
	NORMAL_MAP = (first + second) * 0.5;
	NORMAL_MAP_DEPTH = 1.2;
	EMISSION = tint * glow;
}
