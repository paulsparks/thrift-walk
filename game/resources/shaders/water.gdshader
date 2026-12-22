// Fountain water: two copies of one ripple texture slide across each other, so
// the highlights from the lights above never repeat exactly. Rings run out
// from where the falls land, the tiles on the bottom show through, and the
// skylight is mirrored in it (see MallFinish, which hands over the picture of
// the ceiling).
// UV is in meters from the middle of the fountain; `ripple_size` is how many
// meters one repeat of the ripples covers.
shader_type spatial;

uniform vec3 tint : source_color = vec3(0.14, 0.7, 0.63);
uniform vec3 foam : source_color = vec3(0.957, 0.945, 0.871);
uniform sampler2D ripples : hint_normal, repeat_enable, filter_linear_mipmap;
uniform float ripple_size = 1.5;
uniform float glow = 0.35;
// How far from the middle each of the two falls lands.
uniform vec2 landings = vec2(1.56, 0.5);

uniform vec4 map_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform sampler2D ceiling_glow : source_color, hint_default_black, filter_linear_mipmap, repeat_disable;
uniform float ceiling_height = 6.5;

varying vec3 world;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 at = UV / ripple_size;
	vec2 first = texture(ripples, at + TIME * vec2(0.021, 0.013)).rg * 2.0 - 1.0;
	vec2 second = texture(ripples, at * 1.37 - TIME * vec2(0.016, 0.024) + 0.41).rg * 2.0 - 1.0;
	vec2 lean = first + second;

	float from_middle = length(UV);
	vec2 outwards = UV / max(from_middle, 0.001);
	vec2 away = abs(vec2(from_middle) - landings);
	vec2 near = exp(-away * 3.5);
	vec2 rings = sin(away * 34.0 - TIME * 7.0) * near;
	lean += outwards * (rings.x + rings.y) * 0.35;

	// The bottom of the basin, bent by the surface and crossed by light.
	vec3 sight = normalize(world - CAMERA_POSITION_WORLD);
	vec2 below = UV + sight.xz / max(-sight.y, 0.3) * 0.25 + lean * 0.05;
	vec2 cell = abs(fract(below / 0.3) - 0.5);
	float grout = smoothstep(0.44, 0.48, max(cell.x, cell.y));
	float web = 1.0 - smoothstep(0.0, 0.32, abs(first.x + second.y));
	vec3 basin = tint * (0.62 - 0.22 * grout + 0.3 * web * web);

	float churn = 0.5 + 0.5 * sin(atan(UV.y, UV.x) * 23.0 + lean.x * 9.0 + TIME * 3.0);
	vec2 froth = smoothstep(vec2(0.16), vec2(0.02), away + churn * 0.07);
	float white = max(froth.x, froth.y);

	vec3 bounce = reflect(sight, normalize(vec3(lean.x * 0.16, 1.0, lean.y * 0.16)));
	vec2 there = world.xz + bounce.xz * (ceiling_height - world.y) / max(bounce.y, 0.1);
	vec3 mirrored = textureLod(ceiling_glow, (there - map_rect.xy) / map_rect.zw, 1.5).rgb;
	float shine = 0.06 + 0.6 * pow(1.0 - clamp(-sight.y, 0.0, 1.0), 3.0);

	ALBEDO = mix(basin, foam, white * 0.8);
	ROUGHNESS = mix(0.08, 0.6, white);
	NORMAL_MAP = vec3(lean * 0.25 + 0.5, 1.0);
	NORMAL_MAP_DEPTH = 1.2;
	EMISSION = basin * glow + mirrored * shine * (1.0 - white);
}
