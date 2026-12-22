// Polished floor tiles, with the building mirrored in them. The tiled floors
// are the lobby and the concourse: two plain boxes under one ceiling, so where
// a reflected line of sight ends can be worked out. If that is on the ceiling,
// the baked picture of it says what is there; the walls are a few bands of
// colour. That gives steady reflections for one texture read. Furniture and
// players are not in them.
shader_type spatial;
#include "surface.gdshaderinc"

uniform sampler2D detail_roughness : hint_roughness_r, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D floor_occlusion : filter_linear_mipmap, repeat_disable;
uniform sampler2D ceiling_glow : source_color, filter_linear_mipmap, repeat_disable;
uniform float ceiling_height = 6.5;
// The lobby's and the concourse's walls, and the opening between them, as
// tools/mall/layout.py has them: half widths (x), then z.
uniform float lobby_half = 11.1;
uniform float concourse_half = 4.5;
uniform float lobby_front = 10.0;
uniform float lobby_back = -8.0;
uniform float concourse_end = -42.2;
uniform float opening_height = 4.7;
// What the walls look like in the floor.
uniform vec3 cream : source_color = vec3(0.957, 0.945, 0.871);
uniform vec3 blue : source_color = vec3(0.271, 0.482, 0.616);
uniform vec3 charcoal : source_color = vec3(0.118, 0.133, 0.165);
uniform vec3 teal : source_color = vec3(0.0, 0.659, 0.588);
uniform vec3 coral : source_color = vec3(1.0, 0.294, 0.294);
// How much the floor mirrors seen from straight above and at a low angle.
uniform float mirror_above = 0.36;
uniform float mirror_low = 0.6;
// How far the unevenness of the glaze bends a reflection.
uniform float ripple = 0.035;
// How fast a reflection blurs with distance: meters a meter.
uniform float blur = 0.02;

// 1 between two heights, with soft edges.
float band(float height, float low, float high, float soft) {
	return smoothstep(low - soft, low + soft, height) * (1.0 - smoothstep(high - soft, high + soft, height));
}

// How far along `way` the nearest wall is, and whether it is a shopfront.
float to_wall(vec3 from, vec3 way, out bool shops) {
	vec2 pace = max(abs(way.xz), vec2(0.0001));
	bool lobby = from.z > lobby_back;
	float ahead = way.z > 0.0 ? lobby_front - from.z : from.z - (lobby ? lobby_back : concourse_end);
	float straight = ahead / pace.y;
	if (lobby && way.z < 0.0) {
		vec3 there = from + way * straight;
		if (abs(there.x) < concourse_half && there.y < opening_height) {
			// Through the opening and on down the concourse.
			lobby = false;
			straight = (from.z - concourse_end) / pace.y;
		}
	}
	float aside = ((lobby ? lobby_half : concourse_half) - sign(way.x) * from.x) / pace.x;
	shops = !lobby && aside < straight;
	return min(straight, aside);
}

vec3 wall_color(float height, float soft, bool shops) {
	vec3 color = mix(blue * 0.45, cream * 0.6, smoothstep(1.2 - soft, 1.2 + soft, height));
	if (shops) {
		color = mix(color, charcoal * 0.6, band(height, 3.5, 4.7, soft));
		color += teal * band(height, 3.46, 3.56, soft) + coral * band(height, 4.64, 4.7, soft);
	}
	return color;
}

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	COLOR.rgb = surface_color(COLOR.rgb);
	UV *= detail_scale;
}

void fragment() {
	vec3 bump = texture(detail_normal, UV).rgb;
	float rough = texture(detail_roughness, UV).r * roughness;
	float open = texture(floor_occlusion, on_map(world.xz)).r;

	vec3 sight = normalize(world - CAMERA_POSITION_WORLD);
	vec2 lean = (bump.xy * 2.0 - 1.0) * ripple;
	vec3 bounce = reflect(sight, normalize(vec3(lean.x, 1.0, lean.y)));
	float travel = (ceiling_height - world.y) / max(bounce.y, 0.02);
	vec2 there = world.xz + bounce.xz * travel;
	// How much ceiling one pixel covers, leaving out the bumps: they differ so
	// much from pixel to pixel that they would blur everything away.
	vec2 level = world.xz + sight.xz * (ceiling_height - world.y) / max(-sight.y, 0.02);
	float spread = max(max(length(dFdx(level)), length(dFdy(level))) * 0.6, travel * blur);
	float texels = float(textureSize(ceiling_glow, 0).x) / map_rect.z;
	vec4 above = textureLod(ceiling_glow, on_map(there), log2(max(spread * texels, 1.0)));
	bool shops;
	float wall = to_wall(world, bounce, shops);
	vec3 mirrored = above.rgb;
	if (wall < travel) {
		mirrored = wall_color(world.y + bounce.y * wall, 0.03 + wall * blur, shops);
	}

	// The grout is matt, and furniture hides the ceiling close to its feet.
	float shine = mix(mirror_above, mirror_low, pow(1.0 - clamp(-sight.y, 0.0, 1.0), 3.0));
	shine *= (1.0 - smoothstep(0.35, 0.8, rough)) * open * open;

	ALBEDO = COLOR.rgb * texture(detail_albedo, UV).rgb * open * (1.0 - 0.45 * shine);
	EMISSION = mirrored * shine;
	ROUGHNESS = rough;
	NORMAL_MAP = bump;
}
