// A strip of light bulbs that chase each other, as round a theatre's sign.
// UV is in meters: x along the strip, y across it. Unlit, so a strip costs one
// draw however many lamps are near.
shader_type spatial;
render_mode unshaded;

uniform vec3 lit : source_color = vec3(0.957, 0.945, 0.871);
uniform vec3 halo : source_color = vec3(1.0, 0.294, 0.294);
uniform vec3 strip : source_color = vec3(0.118, 0.133, 0.165);
uniform float width = 0.04;
uniform float spacing = 0.058;
// Bulbs a second that the lights move on, and how many share one light.
uniform float speed = 4.0;
uniform float group = 4.0;

varying float place;

void vertex() {
	// Strips in different places are not in step.
	place = floor(MODEL_MATRIX[3].z * 1.7);
}

void fragment() {
	float along = UV.x / spacing;
	float bulb = floor(along);
	vec2 off = vec2((along - bulb - 0.5) * spacing, UV.y - width * 0.5) / width;
	float away = length(off);
	float turn = fract((bulb + place - TIME * speed) / group);
	float bright = 0.22 + 0.78 * smoothstep(0.45, 0.9, turn);
	float size = max(fwidth(away), 0.001);
	float glass = 1.0 - smoothstep(0.34 - size, 0.34 + size, away);
	vec3 color = strip + halo * bright * 0.55 * (1.0 - smoothstep(0.2, 0.75, away));
	color = mix(color, mix(halo * 0.6, lit * 1.35, bright), glass);
	// From far away the bulbs run together.
	float blur = smoothstep(0.35, 0.9, fwidth(along));
	ALBEDO = mix(color, mix(strip, lit, 0.35) + halo * 0.12, blur);
}
