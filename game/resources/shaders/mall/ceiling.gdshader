// Ceiling tiles, with light spilling over them from the panels and the neon
// near by: the baked picture of the ceiling, read very blurred. The casino's
// has small twinkling stars in it as well.
shader_type spatial;
#include "surface.gdshaderinc"

uniform sampler2D ceiling_glow : source_color, filter_linear_mipmap, repeat_disable;
uniform float spill = 1.8;
uniform vec3 star : source_color = vec3(0.957, 0.945, 0.871);
// The casino starts here (z).
uniform float casino_start = 10.1;

float random(vec2 cell) {
	return fract(sin(dot(cell, vec2(12.9898, 78.233))) * 43758.5453);
}

float stars() {
	const float CELL = 0.26;
	vec2 cell = floor(world.xz / CELL);
	float seed = random(cell);
	vec2 place = (cell + 0.2 + 0.6 * vec2(random(cell + 7.0), random(cell + 13.0))) * CELL;
	// Never smaller than a pixel, but fainter instead, so none flickers.
	float pixel = max(length(dFdx(world.xz)), length(dFdy(world.xz)));
	float size = 0.004 + 0.007 * seed * seed;
	float drawn = max(size, pixel * 0.8);
	float point = 1.0 - smoothstep(drawn * 0.5, drawn, length(world.xz - place));
	float twinkle = 0.65 + 0.35 * sin(TIME * (0.6 + seed * 1.8) + seed * 40.0);
	return point * twinkle * min(size / drawn * 1.6, 1.0) * step(0.35, seed);
}

void vertex() {
	world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	COLOR.rgb = surface_color(COLOR.rgb);
	UV *= detail_scale;
}

void fragment() {
	vec3 detail = texture(detail_albedo, UV).rgb;
	vec2 at = on_map(world.xz);
	vec2 step_out = vec2(0.45) / map_rect.zw;
	// Four reads, half a texel apart, so the blur's own pixels do not show.
	vec3 light = textureLod(ceiling_glow, at + step_out, 4.0).rgb;
	light += textureLod(ceiling_glow, at - step_out, 4.0).rgb;
	light += textureLod(ceiling_glow, at + step_out * vec2(1.0, -1.0), 4.0).rgb;
	light += textureLod(ceiling_glow, at + step_out * vec2(-1.0, 1.0), 4.0).rgb;
	ALBEDO = COLOR.rgb * detail;
	EMISSION = light * 0.25 * spill * detail * COLOR.rgb;
	if (world.z > casino_start) {
		ALBEDO *= 0.6;
		EMISSION += star * stars();
	}
	ROUGHNESS = roughness;
	NORMAL_MAP = texture(detail_normal, UV).rgb;
}
