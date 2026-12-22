class_name MallFinish
extends RefCounted
## The last coat on the mall's floors, walls and ceilings: soft shade where
## things meet, light spilling over the ceiling around its panels, and the
## ceiling mirrored in the polished tiles.
##
## None of it is worked out while playing. The shade and the picture of the
## ceiling are two small textures of the building seen from above, baked by
## tools/mall/bake_light.gd, so all of this costs a texture read or two and
## runs on LOW graphics quality as well. Bake them again when something in the
## mall moves.
##
## The scene and the models keep their plain materials, which are what the
## editor shows. `apply` swaps in the shaders once StaticBatcher has merged
## the scenery, because it only merges plain materials.

## The part of the world the baked maps cover: x and z, in meters.
const MAP := Rect2(-11.2, -42.4, 22.4, 66.0)

const TEXTURES := "res://resources/textures/mall/"
## The plain painted surfaces' texture. Their finish only takes the roughness
## from the vertices as well, so that StaticBatcher can merge them all.
const GRAIN := TEXTURES + "grain_albedo.png"
const OCCLUSION := preload("res://resources/textures/mall/floor_occlusion.png")
const GLOW := preload("res://resources/textures/mall/ceiling_glow.png")
## The fountain's water mirrors the ceiling too.
const WATER := preload("res://resources/materials/mall/water.tres")
const WALL := preload("res://resources/shaders/mall/wall.gdshader")
## The casino's carpet is a pattern of its own with the plain carpet's pile.
const CASINO_CARPET := preload("res://resources/shaders/mall/casino_carpet.gdshader")
const PILE := preload("res://resources/textures/mall/carpet_albedo.png")
const PILE_NORMAL := preload("res://resources/textures/mall/carpet_normal.png")
## Which shader finishes each kind of surface, told by its detail texture.
const SHADERS: Dictionary[String, Shader] = {
	TEXTURES + "tile_albedo.png": preload("res://resources/shaders/mall/tile.gdshader"),
	TEXTURES + "carpet_albedo.png": preload("res://resources/shaders/mall/carpet.gdshader"),
	TEXTURES + "casino_carpet.png": CASINO_CARPET,
	TEXTURES + "plaster_albedo.png": WALL,
	TEXTURES + "panel_albedo.png": WALL,
	GRAIN: preload("res://resources/shaders/mall/grain.gdshader"),
	TEXTURES + "ceiling_albedo.png": preload("res://resources/shaders/mall/ceiling.gdshader"),
}


## Finishes every visible surface below `root` that has a shader for it.
## Returns how many, for tests.
static func apply(root: Node3D) -> int:
	var finished: Dictionary[Material, ShaderMaterial] = {}
	var count := 0
	_give_maps(WATER)
	for node: Node in root.find_children("*", "MeshInstance3D", true, false):
		var model := node as MeshInstance3D
		if model.mesh == null or not model.is_visible_in_tree():
			continue
		for surface in model.mesh.get_surface_count():
			var plain := model.get_active_material(surface) as StandardMaterial3D
			if plain == null or plain.albedo_texture == null:
				continue
			var shader: Shader = SHADERS.get(plain.albedo_texture.resource_path)
			if shader == null:
				continue
			if not finished.has(plain):
				finished[plain] = _finish(plain, shader)
			model.set_surface_override_material(surface, finished[plain])
			count += 1
	return count


static func _finish(plain: StandardMaterial3D, shader: Shader) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.resource_name = "finished_" + plain.resource_name
	material.shader = shader
	material.set_shader_parameter("tint", plain.albedo_color)
	material.set_shader_parameter("vertex_tint", plain.vertex_color_use_as_albedo)
	material.set_shader_parameter("detail_albedo", plain.albedo_texture)
	material.set_shader_parameter("detail_normal", plain.normal_texture)
	material.set_shader_parameter("detail_scale", plain.uv1_scale.x)
	material.set_shader_parameter("roughness", plain.roughness)
	if plain.roughness_texture != null:
		material.set_shader_parameter("detail_roughness", plain.roughness_texture)
	material.set_shader_parameter("floor_occlusion", OCCLUSION)
	if shader == CASINO_CARPET:
		material.set_shader_parameter("pile_albedo", PILE)
		material.set_shader_parameter("pile_normal", PILE_NORMAL)
	_give_maps(material)
	return material


static func _give_maps(finish: Material) -> void:
	# (The exported server has placeholders in place of the materials.)
	var material := finish as ShaderMaterial
	if material == null:
		return
	var corner := MAP.position
	material.set_shader_parameter("map_rect", Vector4(corner.x, corner.y, MAP.size.x, MAP.size.y))
	material.set_shader_parameter("ceiling_glow", GLOW)
