// What the mall's finished surfaces have in common: everything the plain
// StandardMaterial3D they replace does (see MallFinish), and the two baked
// maps of the building seen from above.

uniform vec3 tint : source_color = vec3(1.0);
// The batcher keeps the colour on the vertices where it merged several.
uniform bool vertex_tint = false;
uniform sampler2D detail_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D detail_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float detail_scale = 1.0;
uniform float roughness = 1.0;

// Corner (x, z) and size of what the maps cover, in meters.
uniform vec4 map_rect;

varying vec3 world;

// The surface's own colour. (The Compatibility renderer mixes colours as they
// are shown, not in linear light, so a vertex colour is used as it is.)
vec3 surface_color(vec3 on_vertex) {
	return vertex_tint ? on_vertex : tint;
}

vec2 on_map(vec2 at) {
	return (at - map_rect.xy) / map_rect.zw;
}
