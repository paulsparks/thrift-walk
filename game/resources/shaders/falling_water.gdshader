// A thin sheet of water falling from the lip of a round basin: streaks that
// stretch and speed up on the way down, thinner lower down. Put it on an
// open cylinder as tall as the fall; UV.y runs from the lip to the water.
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

uniform vec3 tint : source_color = vec3(0.14, 0.7, 0.63);
uniform vec3 foam : source_color = vec3(0.957, 0.945, 0.871);
// Radius at the lip and where the water lands.
uniform float lip = 1.42;
uniform float landing = 1.56;
uniform float speed = 0.75;
// Streaks around the whole sheet.
uniform float streaks = 90.0;

float random(float cell) {
	return fract(sin(cell * 91.345) * 47453.5453);
}

// One layer of streaks: each has its own place, width and pace.
float layer(float around, float down, float count, float pace) {
	float cell = floor(around * count);
	float seed = random(cell + count);
	float across = abs(fract(around * count) - 0.5) * 2.0;
	float run = fract(down * (0.55 + 0.5 * seed) - TIME * pace * (0.8 + 0.5 * seed) + seed * 7.0);
	float drop = smoothstep(0.0, 0.25, run) * smoothstep(1.0, 0.45, run);
	return drop * smoothstep(1.0, 0.2, across);
}

void vertex() {
	UV.y *= 2.0; // A CylinderMesh keeps half of v for its ends.
	// Water leaves the lip sideways and curves down.
	float radius = mix(lip, landing, sqrt(clamp(UV.y, 0.0, 1.0)));
	VERTEX.xz = normalize(VERTEX.xz) * radius;
}

void fragment() {
	// It covers more ground each moment as it falls, so streaks stretch.
	float down = sqrt(UV.y + 0.04);
	float water = layer(UV.x, down, streaks, speed);
	water = max(water, layer(UV.x + 0.013, down, floor(streaks * 0.61), speed * 0.8) * 0.8);
	float splash = smoothstep(0.86, 1.0, UV.y) * 0.5;
	float rim = smoothstep(0.06, 0.0, UV.y) * 0.6;
	ALBEDO = mix(tint, foam, clamp(water * 0.75 + splash, 0.0, 1.0));
	ALPHA = clamp(0.1 + water * 0.55 + splash + rim, 0.0, 0.85);
}
