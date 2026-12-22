class_name StaticBatcher
extends RefCounted
## Draws scenery that never moves with far fewer draw calls.
##
## The renderer issues one draw call for every material of every model, and
## again for every shadow-casting light that reaches it. A stall is seven
## models with forty-odd material slots between them, yet most of those
## materials are one surface in different palette colours. `batch` merges the
## models of each unit into a single mesh, and gives every set of materials
## that differ only in colour one shared material, with the colour stored on
## the vertices instead. Shadows need no materials at all: each merged model
## casts its shadow through a second one that is a single surface.
##
## Call `batch(map_root)` once the map is in the tree. A node in the
## "batch_unit" group has every mesh below it merged into one mesh; any other
## mesh is regrouped by itself, and so are meshes under something the player
## can interact with, which ObjectHighlight has to find there. Scene files are
## not changed, so the editor still shows the original models.

const UNIT_GROUP := &"batch_unit"
const REGION_GROUP := &"batch_region"
# Material properties that members of one family may differ in.
const FAMILY_IGNORES: Array[String] = [
	"albedo_color",
	"resource_name",
	"resource_path",
	"resource_local_to_scene",
	"resource_scene_unique_id",
	"script"
]
# Vertex data this can carry over. A surface with anything else (bones, custom
# channels) is left as it is.
const KNOWN_ARRAYS := (
	Mesh.ARRAY_FORMAT_VERTEX
	| Mesh.ARRAY_FORMAT_NORMAL
	| Mesh.ARRAY_FORMAT_TANGENT
	| Mesh.ARRAY_FORMAT_COLOR
	| Mesh.ARRAY_FORMAT_TEX_UV
	| Mesh.ARRAY_FORMAT_TEX_UV2
	| Mesh.ARRAY_FORMAT_INDEX
)
const ALL_ARRAYS := (1 << Mesh.ARRAY_MAX) - 1
# Light added to a glowing material drawn unlit (see `unlit_glow`), in linear
# units: what the mall's lights gave it, on average, as a highlight.
const GLOW_SHEEN := 0.08


## Meshes that end up drawn as one: a "batch_unit" node and everything below
## it, or a single mesh on its own (then `root` is that mesh).
class Unit:
	var root: Node3D
	var meshes: Array[MeshInstance3D] = []


## Materials that are identical apart from their colour, and what stands in
## for all of them.
class Family:
	var material: Material
	var albedo := Color.WHITE
	var roughness := 1.0
	## Members differ in colour, so the colour is stored on the vertices.
	var tinted := false
	## The brightest channel of any member, at least 1. A vertex colour cannot
	## be brighter than white, so glows are stored divided by this.
	var brightest := 1.0


## One surface of one model, on its way into a merged mesh.
class Part:
	var mesh: ArrayMesh
	var surface: int
	var family: Family
	var tint := Color.WHITE
	## From the model's own space to the unit root's.
	var xform := Transform3D.IDENTITY


## Batches every unmoving mesh below `root`. Returns how many draw calls (one
## per material slot) were saved, for tests and logging.
static func batch(root: Node3D) -> int:
	unlit_glow(root)
	var units: Array[Unit] = []
	_gather(root, null, units)
	units = _split_regions(units)
	var families := _families(units)
	# Stalls and props are instanced many times over: identical units share
	# one merged mesh.
	var merged: Dictionary[String, ArrayMesh] = {}
	var casters: Dictionary[String, ArrayMesh] = {}
	var arrays: Dictionary[String, Array] = {}
	var saved := 0
	# (A model that does not fit in its unit is added to the end.)
	while not units.is_empty():
		saved += _batch_unit(units.pop_front() as Unit, units, families, merged, casters, arrays)
	return saved


## Splits each region into stretches that the renderer can light in full.
## It lights each model with no more than `max_lights_per_object` lights, so
## a model merged from a whole region (every stall, say) would lose some of
## those it stands in. The region's models are taken in order along its
## length, and each stretch takes as many as it can before more lights than
## that reach it.
static func _split_regions(units: Array[Unit]) -> Array[Unit]:
	var split: Array[Unit] = []
	for unit in units:
		if not unit.root.is_in_group(REGION_GROUP) or unit.meshes.is_empty():
			split.append(unit)
			continue
		var limit: int = ProjectSettings.get_setting(
			"rendering/limits/opengl/max_lights_per_object", 8
		)
		var lights: Array[Light3D] = []
		for node: Node in unit.root.get_tree().root.find_children("*", "Light3D", true, false):
			if (node as Light3D).is_visible_in_tree() and not node is DirectionalLight3D:
				lights.append(node as Light3D)
		var whole := _box(unit.meshes[0])
		for instance in unit.meshes:
			whole = whole.merge(_box(instance))
		var axis := whole.get_longest_axis_index()
		var meshes := unit.meshes.duplicate()
		meshes.sort_custom(
			func(a: MeshInstance3D, b: MeshInstance3D) -> bool:
				return _box(a).get_center()[axis] < _box(b).get_center()[axis]
		)
		var stretch: Unit = null
		var box := AABB()
		for instance: MeshInstance3D in meshes:
			var grown := box.merge(_box(instance)) if stretch != null else _box(instance)
			if stretch == null or _lights_reaching(grown, lights) > limit:
				stretch = Unit.new()
				stretch.root = unit.root
				split.append(stretch)
				grown = _box(instance)
			stretch.meshes.append(instance)
			box = grown
	return split


## A model's bounds in the world.
static func _box(instance: MeshInstance3D) -> AABB:
	return instance.global_transform * instance.get_aabb()


static func _lights_reaching(box: AABB, lights: Array[Light3D]) -> int:
	var count := 0
	for light in lights:
		var reach := 0.0
		if light is OmniLight3D:
			reach = (light as OmniLight3D).omni_range
		elif light is SpotLight3D:
			reach = (light as SpotLight3D).spot_range
		else:
			continue
		var nearest := light.global_position.clamp(box.position, box.end)
		if nearest.distance_to(light.global_position) < reach:
			count += 1
	return count


## Draws the materials below `root` that only glow unlit, in the colour
## their glow gives: neon tubes, light panels, screens. They are black, so a
## light hardly changes how one looks, yet on HIGH every shadow-casting light
## that reaches one draws it again. (All that is lost is a faint highlight.)
## The models' own materials are swapped, so every copy of a model gets the
## unlit one, interactive or not.
static func unlit_glow(root: Node) -> void:
	var unlit: Dictionary[Material, Material] = {}
	# One unlit material for each glow, whichever model it comes from, so
	# that they can still be merged.
	var by_glow: Dictionary[String, Material] = {}
	for node: Node in root.find_children("*", "MeshInstance3D", true, false):
		var mesh := (node as MeshInstance3D).mesh as ArrayMesh
		if mesh == null:
			continue
		for surface in mesh.get_surface_count():
			var material := mesh.surface_get_material(surface)
			if material == null:
				continue
			if not unlit.has(material):
				unlit[material] = _unlit(material)
				if unlit[material] != material:
					var key := _glow_key(unlit[material] as BaseMaterial3D)
					unlit[material] = by_glow.get_or_add(key, unlit[material])
			if unlit[material] != material:
				mesh.surface_set_material(surface, unlit[material])


## What tells unlit glow materials apart: their colour, and the settings an
## unlit copy keeps that change how it is drawn. Two with the same key look
## the same and can be one material. Without `colour`, what tells apart the ones
## that can be merged.
static func _glow_key(material: BaseMaterial3D, colour := true) -> String:
	return (
		"%s|%d|%d|%d|%d|%s|%s|%d"
		% [
			material.albedo_color if colour else Color.WHITE,
			material.cull_mode,
			material.depth_draw_mode,
			material.render_priority,
			material.billboard_mode,
			material.no_depth_test,
			material.vertex_color_use_as_albedo,
			material.depth_test,
		]
	)


## An unlit copy of a material that only glows, or the material itself.
static func _unlit(material: Material) -> Material:
	var glowing := material as StandardMaterial3D
	if (
		glowing == null
		or glowing.shading_mode != BaseMaterial3D.SHADING_MODE_PER_PIXEL
		or not glowing.emission_enabled
		or maxf(maxf(glowing.albedo_color.r, glowing.albedo_color.g), glowing.albedo_color.b) > 0.01
		or glowing.albedo_texture != null
		or glowing.emission_texture != null
		or glowing.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		or glowing.normal_enabled
		or glowing.next_pass != null
	):
		return material
	var copy := glowing.duplicate() as StandardMaterial3D
	copy.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	# The colours are sRGB and the glow is worked out in linear light. The
	# lights used to add a faint whitish sheen to the tubes as well, which
	# made them look hot: GLOW_SHEEN puts back about as much as they gave.
	var glow := glowing.emission.srgb_to_linear()
	var energy := glowing.emission_energy_multiplier
	copy.albedo_color = (
		Color(
			glow.r * energy + GLOW_SHEEN, glow.g * energy + GLOW_SHEEN, glow.b * energy + GLOW_SHEEN
		)
		. linear_to_srgb()
	)
	copy.albedo_color.a = glowing.albedo_color.a
	return copy


static func _gather(node: Node, unit: Unit, units: Array[Unit]) -> void:
	if _interactive(node):
		for model: Node in node.find_children("*", "MeshInstance3D", true, false):
			if _plain(model as MeshInstance3D):
				units.append(_alone(model as MeshInstance3D))
		return
	# A unit inside a region is part of the region's.
	var region := unit != null and unit.root.is_in_group(REGION_GROUP)
	if node is Node3D and (node.is_in_group(REGION_GROUP) or node.is_in_group(UNIT_GROUP)):
		if not region:
			unit = Unit.new()
			unit.root = node as Node3D
			units.append(unit)
	if node is MeshInstance3D and _plain(node as MeshInstance3D):
		if unit == null:
			units.append(_alone(node as MeshInstance3D))
		else:
			unit.meshes.append(node as MeshInstance3D)
	for child in node.get_children():
		_gather(child, unit, units)


## A unit of one mesh by itself.
static func _alone(instance: MeshInstance3D) -> Unit:
	var unit := Unit.new()
	unit.root = instance
	unit.meshes.append(instance)
	return unit


## Whether the player can look at and use this node (see InteractComponent).
static func _interactive(node: Node) -> bool:
	if not node is CollisionObject3D:
		return false
	for child in node.get_children():
		if child is InteractComponent:
			return true
	return false


## Whether a mesh is drawn the default way, so that a merged mesh with default
## settings looks the same.
static func _plain(instance: MeshInstance3D) -> bool:
	var mesh := instance.mesh as ArrayMesh
	if mesh == null or mesh.get_surface_count() == 0 or mesh.get_blend_shape_count() > 0:
		return false
	if (
		not instance.is_visible_in_tree()
		or instance.material_override != null
		or instance.material_overlay != null
		or instance.skin != null
		or instance.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		or instance.layers != 1
		or instance.transparency != 0.0
		or instance.visibility_range_begin != 0.0
		or instance.visibility_range_end != 0.0
		or instance.gi_mode != GeometryInstance3D.GI_MODE_STATIC
	):
		return false
	for surface in mesh.get_surface_count():
		if (
			instance.get_surface_override_material(surface) != null
			or mesh.surface_get_material(surface) == null
			or mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES
			or (mesh.surface_get_format(surface) & ALL_ARRAYS & ~KNOWN_ARRAYS) != 0
		):
			return false
	return true


## Sorts every material in use into its family.
static func _families(units: Array[Unit]) -> Dictionary[Material, Family]:
	var families: Dictionary[Material, Family] = {}
	var by_signature: Dictionary[String, Family] = {}
	for unit in units:
		for instance in unit.meshes:
			for surface in instance.mesh.get_surface_count():
				var material := instance.mesh.surface_get_material(surface)
				if families.has(material):
					continue
				var signature := _signature(material)
				var family: Family = by_signature.get(signature)
				var base := material as BaseMaterial3D
				if family == null:
					family = Family.new()
					family.material = material
					if base != null:
						family.albedo = base.albedo_color
						family.roughness = base.roughness
					by_signature[signature] = family
				elif base.albedo_color != family.albedo or base.roughness != family.roughness:
					family.tinted = true
				if base != null:
					var color := base.albedo_color
					var most := maxf(maxf(color.r, color.g), color.b)
					family.brightest = maxf(family.brightest, most)
				families[material] = family
	for family: Family in by_signature.values():
		if family.tinted:
			var shared := family.material.duplicate() as BaseMaterial3D
			shared.resource_name = "batched_" + family.material.resource_name
			shared.albedo_color = Color(family.brightest, family.brightest, family.brightest)
			shared.vertex_color_use_as_albedo = true
			shared.vertex_color_is_srgb = true
			family.material = shared
	return families


## What a material has in common with the rest of its family: everything but
## its colour (and its roughness, if its finish can read that from the vertices
## too). A material that cannot share (a shader, anything see-through, one that
## already reads vertex colours) gets a signature of its own.
static func _signature(material: Material) -> String:
	var base := material as BaseMaterial3D
	if (
		base == null
		or base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		or base.vertex_color_use_as_albedo
	):
		return "only:%d" % material.get_instance_id()
	if base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		return "glow:" + _glow_key(base, false)
	var rough := _rough_on_vertices(base)
	var parts := PackedStringArray([base.get_class()])
	for property: Dictionary in base.get_property_list():
		var name := str(property.name)
		if (
			((property.usage as int) & PROPERTY_USAGE_STORAGE) == 0
			or name in FAMILY_IGNORES
			or name.begins_with("metadata/")
			or (rough and name == "roughness")
		):
			continue
		var value: Variant = base.get(name)
		parts.append(
			"%s=%s" % [name, (value as Object).get_instance_id() if value is Object else value]
		)
	return "|".join(parts)


## Whether a material gets a finish that takes the roughness from the vertices.
static func _rough_on_vertices(material: BaseMaterial3D) -> bool:
	var texture := material.albedo_texture
	return texture != null and texture.resource_path == MallFinish.GRAIN


## Whether a material looks the same once its model's position and rotation
## are baked into the vertices. Shaders and effects that work in the model's
## own space would not.
static func _movable(material: Material) -> bool:
	var base := material as BaseMaterial3D
	return (
		base != null
		and base.billboard_mode == BaseMaterial3D.BILLBOARD_DISABLED
		and not base.uv1_triplanar
		and not base.uv2_triplanar
		and base.grow_amount == 0.0
		and not base.use_point_size
	)


## Whether a transform only moves and turns: no scaling, no mirroring.
static func _rigid(basis: Basis) -> bool:
	return (
		absf(basis.x.length() - 1.0) < 0.001
		and absf(basis.y.length() - 1.0) < 0.001
		and absf(basis.z.length() - 1.0) < 0.001
		and absf(basis.x.dot(basis.y)) < 0.001
		and absf(basis.x.dot(basis.z)) < 0.001
		and absf(basis.y.dot(basis.z)) < 0.001
		and basis.determinant() > 0.0
	)


static func _batch_unit(
	unit: Unit,
	units: Array[Unit],
	families: Dictionary[Material, Family],
	merged: Dictionary[String, ArrayMesh],
	casters: Dictionary[String, ArrayMesh],
	arrays: Dictionary[String, Array]
) -> int:
	var alone := unit.meshes.size() == 1 and unit.root == unit.meshes[0]
	var parts: Array[Part] = []
	var used: Array[MeshInstance3D] = []
	var key := PackedStringArray()
	var inverse := unit.root.global_transform.affine_inverse()
	for instance in unit.meshes:
		var mesh := instance.mesh as ArrayMesh
		var xform := Transform3D.IDENTITY if alone else inverse * instance.global_transform
		var still := xform.is_equal_approx(Transform3D.IDENTITY)
		var fits := still or _rigid(xform.basis)
		for surface in mesh.get_surface_count():
			fits = fits and (still or _movable(mesh.surface_get_material(surface)))
		if not fits:
			units.append(_alone(instance))
			continue
		used.append(instance)
		key.append(
			(
				"%d@%s%s"
				% [
					mesh.get_instance_id(),
					xform.origin.snappedf(0.001),
					xform.basis.get_euler().snappedf(0.001)
				]
			)
		)
		for surface in mesh.get_surface_count():
			var material := mesh.surface_get_material(surface)
			var part := Part.new()
			part.mesh = mesh
			part.surface = surface
			part.family = families[material]
			part.xform = xform
			if part.family.tinted:
				part.tint = _vertex_color(material as BaseMaterial3D, part.family)
			parts.append(part)
	var groups := _groups(parts)
	if groups.size() >= parts.size():
		# Nothing to gain: every surface already has a material slot of its own.
		return 0
	var signature := "/".join(key)
	if not merged.has(signature):
		merged[signature] = _merge(groups, arrays)
		if not alone:
			casters[signature] = _merge_casters(parts, arrays)
	if alone:
		unit.meshes[0].mesh = merged[signature]
	else:
		var batch_instance := MeshInstance3D.new()
		batch_instance.name = "StaticBatch"
		batch_instance.mesh = merged[signature]
		# (A region split in stretches has StaticBatch2 and so on as well.)
		batch_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		unit.root.add_child(batch_instance, true)
		var caster := MeshInstance3D.new()
		caster.name = "StaticShadow"
		caster.mesh = casters[signature]
		caster.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		unit.root.add_child(caster, true)
		for instance in used:
			instance.visible = false
	return parts.size() - groups.size()


## Sorts surfaces into the ones that can be drawn together: same family, same
## kinds of vertex data.
static func _groups(parts: Array[Part]) -> Array[Array]:
	var groups: Array[Array] = []
	var index: Dictionary[String, int] = {}
	for part in parts:
		var format := part.mesh.surface_get_format(part.surface) & KNOWN_ARRAYS
		if part.family.tinted:
			format |= Mesh.ARRAY_FORMAT_COLOR
		# Indices are added to a surface that has none.
		format |= Mesh.ARRAY_FORMAT_INDEX
		var key := "%d:%d" % [part.family.get_instance_id(), format]
		if not index.has(key):
			index[key] = groups.size()
			groups.append([])
		groups[index[key]].append(part)
	return groups


static func _merge(groups: Array[Array], cache: Dictionary[String, Array]) -> ArrayMesh:
	var result := ArrayMesh.new()
	for group in groups:
		var first := group[0] as Part
		var format := first.mesh.surface_get_format(first.surface)
		var vertices := PackedVector3Array()
		var normals := PackedVector3Array()
		var tangents := PackedFloat32Array()
		var colors := PackedColorArray()
		var uvs := PackedVector2Array()
		var uv2s := PackedVector2Array()
		var indices := PackedInt32Array()
		for part: Part in group:
			var source := _arrays(part.mesh, part.surface, cache)
			var offset := vertices.size()
			var moved := not part.xform.is_equal_approx(Transform3D.IDENTITY)
			var turn := Transform3D(part.xform.basis, Vector3.ZERO)
			var points := source[Mesh.ARRAY_VERTEX] as PackedVector3Array
			vertices.append_array(part.xform * points if moved else points)
			if format & Mesh.ARRAY_FORMAT_NORMAL:
				var facing := source[Mesh.ARRAY_NORMAL] as PackedVector3Array
				normals.append_array(turn * facing if moved else facing)
			if format & Mesh.ARRAY_FORMAT_TANGENT:
				var along := source[Mesh.ARRAY_TANGENT] as PackedFloat32Array
				tangents.append_array(_turn_tangents(along, part.xform.basis) if moved else along)
			if part.family.tinted:
				var tint := PackedColorArray()
				tint.resize(points.size())
				tint.fill(part.tint)
				colors.append_array(tint)
			elif format & Mesh.ARRAY_FORMAT_COLOR:
				colors.append_array(source[Mesh.ARRAY_COLOR] as PackedColorArray)
			if format & Mesh.ARRAY_FORMAT_TEX_UV:
				uvs.append_array(source[Mesh.ARRAY_TEX_UV] as PackedVector2Array)
			if format & Mesh.ARRAY_FORMAT_TEX_UV2:
				uv2s.append_array(source[Mesh.ARRAY_TEX_UV2] as PackedVector2Array)
			if source[Mesh.ARRAY_INDEX] == null:
				for vertex in points.size():
					indices.append(offset + vertex)
			else:
				for vertex: int in source[Mesh.ARRAY_INDEX] as PackedInt32Array:
					indices.append(offset + vertex)
		var surface: Array = []
		surface.resize(Mesh.ARRAY_MAX)
		surface[Mesh.ARRAY_VERTEX] = vertices
		surface[Mesh.ARRAY_INDEX] = indices
		if not normals.is_empty():
			surface[Mesh.ARRAY_NORMAL] = normals
		if not tangents.is_empty():
			surface[Mesh.ARRAY_TANGENT] = tangents
		if not colors.is_empty():
			surface[Mesh.ARRAY_COLOR] = colors
		if not uvs.is_empty():
			surface[Mesh.ARRAY_TEX_UV] = uvs
		if not uv2s.is_empty():
			surface[Mesh.ARRAY_TEX_UV2] = uv2s
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surface)
		var slot := result.get_surface_count() - 1
		result.surface_set_material(slot, first.family.material)
		result.surface_set_name(slot, first.family.material.resource_name)
	return result


## The shape of all `parts` for the lights to draw: one surface, or two if some
## of it (the palms' leaves) has no back.
static func _merge_casters(parts: Array[Part], cache: Dictionary[String, Array]) -> ArrayMesh:
	var result := ArrayMesh.new()
	for cull: int in [BaseMaterial3D.CULL_BACK, BaseMaterial3D.CULL_DISABLED]:
		var vertices := PackedVector3Array()
		var indices := PackedInt32Array()
		for part in parts:
			if (part.family.material as BaseMaterial3D).cull_mode != cull:
				continue
			var source := _arrays(part.mesh, part.surface, cache)
			var offset := vertices.size()
			vertices.append_array(part.xform * (source[Mesh.ARRAY_VERTEX] as PackedVector3Array))
			if source[Mesh.ARRAY_INDEX] == null:
				for vertex in range(offset, vertices.size()):
					indices.append(vertex)
			else:
				for vertex: int in source[Mesh.ARRAY_INDEX] as PackedInt32Array:
					indices.append(offset + vertex)
		if vertices.is_empty():
			continue
		var surface: Array = []
		surface.resize(Mesh.ARRAY_MAX)
		surface[Mesh.ARRAY_VERTEX] = vertices
		surface[Mesh.ARRAY_INDEX] = indices
		result.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surface)
		var material := StandardMaterial3D.new()
		material.resource_name = "shadow"
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		material.cull_mode = cull as BaseMaterial3D.CullMode
		result.surface_set_material(result.get_surface_count() - 1, material)
	return result


## A surface's vertex data. Reading it back from the renderer is slow, and the
## same model turns up in many places, so each surface is read once.
static func _arrays(mesh: ArrayMesh, surface: int, cache: Dictionary[String, Array]) -> Array:
	var key := "%d:%d" % [mesh.get_instance_id(), surface]
	if not cache.has(key):
		cache[key] = mesh.surface_get_arrays(surface)
	return cache[key]


## Tangents are stored as x, y, z and a sign; only the direction turns.
static func _turn_tangents(tangents: PackedFloat32Array, basis: Basis) -> PackedFloat32Array:
	var turned := tangents.duplicate()
	for start in range(0, turned.size(), 4):
		var along := basis * Vector3(turned[start], turned[start + 1], turned[start + 2])
		turned[start] = along.x
		turned[start + 1] = along.y
		turned[start + 2] = along.z
	return turned


## A material's colour as a vertex colour, with its roughness for an alpha if
## its finish reads that. Vertex colours hold eight bits a channel and are cut
## down to that, not rounded, so land each channel safely inside its step. The
## five palette colours are exact in eight bits.
static func _vertex_color(material: BaseMaterial3D, family: Family) -> Color:
	var color := material.albedo_color / family.brightest
	color.a = material.roughness if _rough_on_vertices(material) else 1.0
	for channel in 4:
		var value: float = color[channel]
		color[channel] = minf((roundf(value * 255.0) + 0.25) / 255.0, 1.0)
	return color
