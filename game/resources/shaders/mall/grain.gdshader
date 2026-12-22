// Plain painted surfaces: what their StandardMaterial3D does, but where the
// batcher merged several, each vertex has the roughness of its own material as
// its colour's alpha (see StaticBatcher). (Not on surface.gdshaderinc, whose
// textures are filtered in a better and slower way than these need.)
shader_type spatial;
// (What a StandardMaterial3D has; a shader's own default is Lambert.)
render_mode diffuse_burley, specular_schlick_ggx;

uniform vec3 tint : source_color = vec3(1.0);
uniform bool vertex_tint = false;
uniform sampler2D detail_albedo : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D detail_normal : hint_normal, filter_linear_mipmap, repeat_enable;
uniform float detail_scale = 1.0;
uniform float roughness = 1.0;

void vertex() {
	COLOR = vertex_tint ? COLOR : vec4(tint, roughness);
	UV *= detail_scale;
}

void fragment() {
	ALBEDO = COLOR.rgb * texture(detail_albedo, UV).rgb;
	ROUGHNESS = COLOR.a;
	NORMAL_MAP = texture(detail_normal, UV).rgb;
}
