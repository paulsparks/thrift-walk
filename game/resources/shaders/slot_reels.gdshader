// A slot machine's three reels behind one pane of glass. `strips` is the three
// reels side by side, `count` symbols tall (Slots.strips() builds it), and
// `stops` says which symbol each reel has on the line: a whole number when it
// is still, anything in between while it turns.
shader_type spatial;
render_mode unshaded;

uniform sampler2D strips : source_color, filter_linear_mipmap, repeat_enable;
uniform vec3 stops = vec3(0.0);
uniform float count = 20.0;
// How many symbols fit up the window.
uniform float rows = 2.2;

// How far to the side the glass is seen from.
varying float aside;

void vertex() {
	vec3 eye = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz - VERTEX;
	aside = eye.x / max(eye.z, 0.2);
}

void fragment() {
	float reel = min(floor(UV.x * 3.0), 2.0);
	// Kept off the very edge of each reel, where the next one would bleed in.
	float across = clamp(fract(UV.x * 3.0), 0.02, 0.98);
	float up = (stops[int(reel)] + 0.5 + (UV.y - 0.5) * rows) / count;
	// Detail level from the smooth coordinates: the jump between reels would
	// otherwise draw a seam.
	vec2 smooth_uv = vec2(UV.x, UV.y * rows / count);
	vec3 paper = textureGrad(strips, vec2((reel + across) / 3.0, up), dFdx(smooth_uv), dFdy(smooth_uv)).rgb;
	// Darker towards the top and bottom, as a drum curves away.
	float bend = 1.0 - 0.6 * pow(abs(UV.y - 0.5) * 2.0, 2.5);
	// Lit from behind, with two bands of shine that slide over the glass as you
	// walk past.
	float across_glass = UV.x + UV.y * 0.35 - 0.35 + aside * 0.45;
	float shine = smoothstep(0.0, 0.05, across_glass - 0.1) * (1.0 - smoothstep(0.0, 0.05, across_glass - 0.3));
	shine += 0.6 * smoothstep(0.0, 0.03, across_glass - 0.38) * (1.0 - smoothstep(0.0, 0.03, across_glass - 0.44));
	ALBEDO = paper * bend * 1.08 + 0.13 * shine;
}
