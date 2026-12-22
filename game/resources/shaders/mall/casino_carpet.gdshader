// The casino's patterned carpet: a woven pattern with the plain carpet's pile
// over it, darker by the walls and under the tables, and lit in pools by the
// lamps and the neon above (the baked picture of the ceiling, very blurred).
shader_type spatial;
#include "surface.gdshaderinc"

uniform sampler2D floor_occlusion : filter_linear_mipmap, repeat_disable;
uniform sampler2D ceiling_glow : source_color, filter_linear_mipmap, repeat_disable;
uniform sampler2D pile_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D pile_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
// Repeats of the pile in one repeat of the pattern.
uniform float pile_repeats = 3.0;
uniform float pools = 0.9;
uniform vec3 neon : source_color = vec3(0.0, 0.659, 0.588);
// The room's inner walls: half its width (x), then where it starts and ends (z).
uniform vec3 room = vec3(8.4, 10.2, 23.4);

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	COLOR.rgb = surface_color(COLOR.rgb);
	UV *= detail_scale;
}

void fragment() {
	vec2 at = on_map(world.xz);
	float open = texture(floor_occlusion, at).r;
	vec3 color = COLOR.rgb * texture(detail_albedo, UV).rgb * texture(pile_albedo, UV * pile_repeats).rgb;
	// Four reads a little apart, so the blur's own pixels do not show.
	vec2 off = vec2(0.5) / map_rect.zw;
	vec3 lamps = textureLod(ceiling_glow, at + off, 4.0).rgb;
	lamps += textureLod(ceiling_glow, at - off, 4.0).rgb;
	lamps += textureLod(ceiling_glow, at + off * vec2(1.0, -1.0), 4.0).rgb;
	lamps += textureLod(ceiling_glow, at + off * vec2(-1.0, 1.0), 4.0).rgb;
	// The tubes along the walls tint the floor beside them.
	float wall = min(room.x - abs(world.x), min(world.z - room.y, room.z - world.z));
	vec3 tubes = neon * exp(-max(wall, 0.0) * 1.1) * 0.5;
	ALBEDO = color * open;
	EMISSION = (color + 0.03) * (lamps * 0.25 * pools + tubes) * open;
	ROUGHNESS = 1.0;
	NORMAL_MAP = texture(pile_normal, UV * pile_repeats).rgb;
}
