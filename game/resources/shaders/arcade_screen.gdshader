// An arcade cabinet's screen, playing itself to nobody. Three thrift games in
// chunky pixels, played with pictures of things on display in the stalls
// (game/scripts/world/arcade_row.gd picks the game and the pictures).
shader_type spatial;
render_mode unshaded;

const vec2 PIXELS = vec2(108.0, 94.0);

uniform vec3 night : source_color = vec3(0.118, 0.133, 0.165);
uniform vec3 teal : source_color = vec3(0.0, 0.659, 0.588);
uniform vec3 coral : source_color = vec3(1.0, 0.294, 0.294);
uniform vec3 cream : source_color = vec3(0.957, 0.945, 0.871);
uniform vec3 blue : source_color = vec3(0.271, 0.482, 0.616);
uniform float brightness = 1.1;

// 0 catches falling things in a cart, 1 shows one find, 2 is a claw machine.
uniform int game = 0;
// The row's pictures, each standing on the bottom of its layer with a clear
// margin round it, and which of them this screen starts with.
const int PICTURES = 6;
uniform sampler2DArray pictures : source_color, filter_linear_mipmap, repeat_disable;
uniform int first = 0;
// For game 1: which picture, and how far it has turned towards us (0 is edge on).
uniform int find = 0;
uniform float turned = 1.0;

float random(vec2 cell) {
	return fract(sin(dot(cell, vec2(12.9898, 78.233))) * 43758.5453);
}

float box(vec2 at, vec2 center, vec2 half_size) {
	vec2 inside = step(abs(at - center), half_size);
	return inside.x * inside.y;
}

// Draws a picture over `under`: standing on `base`, `size` pixels along its
// longest side, with a light edge round it like a sticker.
// (The level is given: `at` moves in whole pixels, so the slope between two of
// them says nothing about how much of the picture one covers. The edge is
// where a blurrier level still has a little of the picture. Both keep this
// short: a browser prepares it in a fraction of the time it takes to look at
// every neighbour.)
vec3 item(vec3 under, int which, vec2 at, vec2 base, float size, float width) {
	const float CELL = 128.0;
	const float MARGIN = 4.0;
	float scale = (CELL - 2.0 * MARGIN) / size;
	vec2 spot = (at - base) * scale / vec2(max(width, 0.03), 1.0);
	vec2 uv = vec2(0.5 + spot.x / CELL, 1.0 - (spot.y + MARGIN) / CELL);
	if (min(uv.x, uv.y) < 0.0 || max(uv.x, uv.y) > 1.0) {
		return under;
	}
	float level = log2(scale);
	vec3 place = vec3(uv, float((first + which) % PICTURES));
	vec4 color = textureLod(pictures, place, level);
	if (color.a > 0.5) {
		return color.rgb;
	}
	return textureLod(pictures, place, level + 1.0).a > 0.12 ? cream : under;
}

// Where the n-th thing falls.
float lane(float n) {
	return floor(20.0 + 68.0 * random(vec2(n, 3.0)));
}

// Things rain down, and a shopping cart is always just in time.
vec3 drop(vec2 at, float time) {
	const float FLOOR = 8.0;
	float beat = time * 0.55;
	float last = floor(beat);
	// A shop wall in two blues, and a tiled floor.
	vec3 color = mix(night, blue, 0.34 + 0.08 * step(mod(at.x, 18.0), 8.5));
	color = mix(color, mix(night, teal, 0.35 + 0.2 * mod(floor(at.x / 9.0), 2.0)), step(at.y, FLOOR - 1.0));
	// One star for each catch, up to eight.
	for (float n = 0.0; n < 8.0; n += 1.0) {
		vec2 off = abs(at - vec2(8.0 + n * 7.0, 88.0));
		color = mix(color, n < mod(last, 9.0) ? cream : night, step(off.x + off.y, 2.0));
	}
	float cart = floor(mix(lane(last), lane(last + 1.0), smoothstep(0.1, 0.9, fract(beat))));
	for (float n = 1.0; n >= 0.0; n -= 1.0) {
		float thing = last + 1.0 + n;
		float fallen = 1.0 - (thing - beat) * 0.5;
		float y = floor(mix(96.0, FLOOR + 12.0, fallen * fallen));
		color = item(color, int(mod(thing, 4.0)), at, vec2(lane(thing), y), 26.0, 1.0);
	}
	// What it caught last rides along.
	color = item(color, int(mod(last, 4.0)), at, vec2(cart, FLOOR + 9.0), 26.0, 1.0);
	vec2 spot = at - vec2(cart, FLOOR);
	// A basket of wires, wider at the top; the push bar; the wheels.
	float half_width = 13.0 + floor((spot.y - 5.0) * 0.3);
	if (spot.y >= 5.0 && spot.y <= 18.0 && abs(spot.x) <= half_width) {
		float wire = max(step(mod(spot.x + 40.0, 4.0), 0.5), step(mod(spot.y - 5.0, 4.0), 0.5));
		wire = max(wire, step(half_width - 1.0, abs(spot.x)));
		color = mix(color, spot.y > 16.5 ? coral : cream, max(wire, step(16.5, spot.y)));
	}
	color = mix(color, coral, box(spot, vec2(-20.0, 20.0), vec2(3.0, 1.0)));
	color = mix(color, cream, step(abs(spot.x + 17.0 + (spot.y - 18.0) * 0.6), 0.8) * step(abs(spot.y - 17.5), 2.0));
	color = mix(color, cream, box(spot, vec2(0.0, 3.5), vec2(11.0, 0.5)));
	return mix(color, night * 0.5, max(step(length(spot - vec2(-9.0, 1.0)), 2.3), step(length(spot - vec2(9.0, 1.0)), 2.3)));
}

// A claw goes along, down, up with a prize, and back to the chute.
vec3 claw(vec2 at, float time) {
	const float FLOOR = 14.0;
	const float CHUTE = 14.0;
	const float RAIL = 84.0;
	float go = time * 0.13;
	float turn = floor(go);
	float part = fract(go);
	float prize = floor(random(vec2(turn, 7.0)) * 4.0);
	float target = 38.0 + prize * 20.0;
	float along = smoothstep(0.02, 0.2, part) - smoothstep(0.58, 0.78, part);
	float down = smoothstep(0.24, 0.38, part) - smoothstep(0.44, 0.58, part);
	vec2 hook = floor(vec2(mix(CHUTE, target, along), mix(76.0, FLOOR + 20.0, down)));
	bool holds = part > 0.41 && part < 0.8;

	vec3 color = mix(night, blue, 0.25 + 0.25 * at.y / PIXELS.y);
	// Lights that blink in turn along the top.
	color = mix(color, night * 0.6, step(RAIL + 3.0, at.y));
	float bulb = floor(at.x / 9.0);
	vec2 in_bulb = vec2(mod(at.x, 9.0) - 4.0, at.y - 90.0);
	color = mix(color, mod(bulb + floor(time * 3.0), 3.0) < 0.5 ? cream : coral * 0.7, step(length(in_bulb), 1.6));
	color = mix(color, cream, step(abs(at.y - RAIL), 1.0));
	// The prizes, on a teal bed. The one that was won pops up again later.
	for (float n = 0.0; n < 4.0; n += 1.0) {
		if (n == prize && part > 0.41) {
			continue;
		}
		color = item(color, int(n), at, vec2(38.0 + n * 20.0, FLOOR - 1.0), 22.0, 1.0);
	}
	color = mix(color, mix(night, teal, 0.75), step(at.y, FLOOR - 2.0) * step(27.0, at.x));
	// The prize on the hook, and falling down the chute.
	float fall = smoothstep(0.8, 0.88, part);
	if (part > 0.41 && part < 0.88) {
		vec2 hangs = holds ? hook - vec2(0.0, 21.0) : vec2(CHUTE, mix(55.0, -26.0, fall * fall));
		color = item(color, int(prize), at, floor(hangs), 22.0, 1.0);
	}
	// The chute.
	float chute = step(at.x, 26.0) * step(at.y, 22.0);
	color = mix(color, coral, chute);
	color = mix(color, night * 0.5, box(at, vec2(13.0, 11.0), vec2(8.0, 6.0)));
	// The claw: cable, head and two bent fingers.
	color = mix(color, cream * 0.7, step(abs(at.x - hook.x), 0.5) * step(hook.y, at.y) * step(at.y, RAIL));
	color = mix(color, coral, box(at, vec2(hook.x, RAIL), vec2(5.0, 2.0)));
	color = mix(color, cream, box(at, hook + vec2(0.0, 3.0), vec2(4.0, 1.5)));
	vec2 finger = vec2(abs(at.x - hook.x), hook.y - at.y);
	float open = holds ? 7.0 : 10.0;
	float reach = finger.y < 4.0 ? 4.0 + finger.y / 4.0 * (open - 4.0) : open - (finger.y - 4.0) * 0.6;
	return mix(color, cream, step(abs(finger.x - floor(reach)), 1.0) * step(-2.0, finger.y) * step(finger.y, 9.0));
}

// One thing at a time, in front of turning rays. Its name is printed below by
// the script.
vec3 finds(vec2 at, float time) {
	const float PLATE = 24.0;
	vec2 off = at - vec2(54.0, 56.0);
	float ray = step(fract(atan(off.y, off.x) / TAU * 12.0 + time * 0.12), 0.5);
	vec3 color = mix(night, teal, 0.3 + 0.3 * ray);
	color = mix(color, teal, 0.6 * step(length(off), 27.0 + sin(time * 2.0) * 1.5));
	// Sparkles.
	for (float n = 0.0; n < 5.0; n += 1.0) {
		float age = time * 0.7 + n * 0.37;
		vec2 spot = floor(vec2(8.0, 32.0) + vec2(92.0, 56.0) * vec2(random(vec2(floor(age), n)), random(vec2(n, floor(age) + 9.0))));
		vec2 arm = abs(at - spot);
		float glint = 3.5 * sin(fract(age) * PI);
		color = mix(color, cream, step(min(arm.x, arm.y), 0.5) * step(max(arm.x, arm.y), glint));
	}
	color = item(color, find, at, vec2(54.0, PLATE + 6.0), 56.0, turned);
	color = mix(color, night, step(at.y, PLATE));
	return mix(color, coral, step(abs(at.y - PLATE), 0.5));
}

void fragment() {
	vec2 screen = vec2(UV.x, 1.0 - UV.y);
	vec2 at = floor(screen * PIXELS);
	vec3 color = game == 0 ? drop(at, TIME) : (game == 1 ? finds(at, TIME) : claw(at, TIME));
	// The tube: lines between the rows, darker towards the corners.
	float row = abs(fract(screen.y * PIXELS.y) - 0.5) * 2.0;
	// (Too fine to draw from a distance, where they would shimmer.)
	float seen = clamp(1.0 - fwidth(screen.y * PIXELS.y) * 1.5, 0.0, 1.0);
	vec2 edge = abs(screen - 0.5) * 2.0;
	color *= 1.0 - 0.3 * row * row * seen;
	color *= 1.0 - 0.4 * pow(max(edge.x, edge.y), 6.0);
	ALBEDO = color * brightness;
}
