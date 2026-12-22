// Carpet, darker by the walls and under the furniture.
shader_type spatial;
#include "surface.gdshaderinc"

uniform sampler2D floor_occlusion : filter_linear_mipmap, repeat_disable;

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	COLOR.rgb = surface_color(COLOR.rgb);
	UV *= detail_scale;
}

void fragment() {
	// The cloth of the gaming tables is carpet too, but not on the floor.
	float open = world.y < 0.1 ? texture(floor_occlusion, on_map(world.xz)).r : 1.0;
	ALBEDO = COLOR.rgb * texture(detail_albedo, UV).rgb * open;
	ROUGHNESS = roughness;
	NORMAL_MAP = texture(detail_normal, UV).rgb;
}
