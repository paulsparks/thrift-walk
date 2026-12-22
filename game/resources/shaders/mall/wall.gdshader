// Walls and wainscots, darker towards the floor and the ceiling. The casino's
// walls also glow round the neon on them: the two tubes that run along every
// wall, the card suits above the slot machines and the sign at the back.
shader_type spatial;
#include "surface.gdshaderinc"

// Ceiling heights: lobby and concourse, stalls, casino.
uniform vec3 ceilings = vec3(6.5, 4.6, 5.0);
// Where the concourse and the casino start (z), and the concourse ends (x).
uniform vec3 rooms = vec3(-8.1, 10.1, 4.6);
uniform float depth = 0.45;
uniform float reach = 0.7;

uniform vec3 teal : source_color = vec3(0.0, 0.659, 0.588);
uniform vec3 coral : source_color = vec3(1.0, 0.294, 0.294);
// All as tools/mall/layout.py has them. Heights of the teal and coral tubes.
uniform vec2 tubes = vec2(4.03, 4.22);
// The suits: the first one's z, the distance to the next, and their height.
uniform vec3 suits = vec3(13.0, 2.0, 3.0);
// The sign: its middle (x, y) and half its size.
uniform vec4 sign_box = vec4(0.0, 2.85, 3.1, 0.8);
uniform vec2 casino_walls = vec2(8.4, 23.4);
uniform float neon = 0.5;

float room_height() {
	if (world.z > rooms.y) {
		return ceilings.z;
	}
	return world.z < rooms.x && abs(world.x) > rooms.z ? ceilings.y : ceilings.x;
}

vec3 neon_glow() {
	vec2 away = abs(vec2(world.y) - tubes);
	vec3 glow = teal * exp(-away.x * 2.6) + coral * exp(-away.y * 3.2) * 0.8;
	if (abs(world.x) > casino_walls.x - 0.1) {
		float index = clamp(round((world.z - suits.x) / suits.y), 0.0, 3.0);
		float off = length(vec2(world.z - suits.x - index * suits.y, world.y - suits.z));
		glow += (mod(index, 2.0) < 0.5 ? coral : teal) * exp(-max(off - 0.25, 0.0) * 2.4) * 0.9;
	} else if (world.z > casino_walls.y - 0.1) {
		float off = length(max(abs(world.xy - sign_box.xy) - sign_box.zw, 0.0));
		glow += mix(coral, teal, 0.25) * exp(-off * 2.2) * 0.8;
	}
	return glow * neon;
}

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	COLOR.rgb = surface_color(COLOR.rgb);
	UV *= detail_scale;
}

void fragment() {
	float low = clamp(world.y / reach, 0.0, 1.0);
	float high = clamp((room_height() - world.y) / reach, 0.0, 1.0);
	float shade = pow(1.0 - low, 2.0) + pow(1.0 - high, 2.0);
	vec3 color = COLOR.rgb * texture(detail_albedo, UV).rgb;
	ALBEDO = color * (1.0 - depth * min(shade, 1.0));
	if (world.z > rooms.y) {
		EMISSION = neon_glow() * (0.35 + color);
	}
	ROUGHNESS = roughness;
	NORMAL_MAP = texture(detail_normal, UV).rgb;
}
