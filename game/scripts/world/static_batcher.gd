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
## the vertices instead.
##
## Call `batch(map_root)` once the map is in the tree. A node in the
## "batch_unit" group has every mesh below it merged into one mesh; any other
## mesh is regrouped by itself. Meshes under something the player can interact
## with are left alone, because ObjectHighlight swaps their materials. Scene
## files are not changed, so the editor still shows the original models.

const UNIT_GROUP := &"batch_unit"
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
	## Members differ in colour, so the colour is stored on the vertices.
	var tinted := false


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
	var units: Array[Unit] = []
	_gather(root, null, units)
	var families := _families(units)
	# Stalls and props are instanced many times over: identical units share
	# one merged mesh.
	var merged: Dictionary[String, ArrayMesh] = {}
	var arrays: Dictionary[String, Array] = {}
	var saved := 0
	for unit in units:
		saved += _batch_unit(unit, families, merged, arrays)
	return saved


static func _gather(node: Node, unit: Unit, units: Array[Unit]) -> void:
	if _interactive(node):
		return
	if node is Node3D and node.is_in_group(UNIT_GROUP):
		unit = Unit.new()
		unit.root = node as Node3D
		units.append(unit)
	if node is MeshInstance3D and _plain(node as MeshInstance3D):
		if unit == null:
			var alone := Unit.new()
			alone.root = node as Node3D
			alone.meshes.append(node as MeshInstance3D)
			units.append(alone)
		else:
			unit.meshes.append(node as MeshInstance3D)
	for child in node.get_children():
		_gather(child, unit, units)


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
				if family == null:
					family = Family.new()
					family.material = material
					if material is BaseMaterial3D:
						family.albedo = (material as BaseMaterial3D).albedo_color
					by_signature[signature] = family
				elif (material as BaseMaterial3D).albedo_color != family.albedo:
					family.tinted = true
				families[material] = family
	for family: Family in by_signature.values():
		if family.tinted:
			var shared := family.material.duplicate() as BaseMaterial3D
			shared.resource_name = "batched_" + family.material.resource_name
			shared.albedo_color = Color.WHITE
			shared.vertex_color_use_as_albedo = true
			shared.vertex_color_is_srgb = true
			family.material = shared
	return families


## What a material has in common with the rest of its family: everything but
## its colour. A material that cannot share (a shader, anything see-through,
## one that already reads vertex colours) gets a signature of its own.
static func _signature(material: Material) -> String:
	var base := material as BaseMaterial3D
	if (
		base == null
		or base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
		or base.vertex_color_use_as_albedo
	):
		return "only:%d" % material.get_instance_id()
	var parts := PackedStringArray([base.get_class()])
	for property: Dictionary in base.get_property_list():
		var name := str(property.name)
		if (
			((property.usage as int) & PROPERTY_USAGE_STORAGE) == 0
			or name in FAMILY_IGNORES
			or name.begins_with("metadata/")
		):
			continue
		var value: Variant = base.get(name)
		parts.append(
			"%s=%s" % [name, (value as Object).get_instance_id() if value is Object else value]
		)
	return "|".join(parts)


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
	families: Dictionary[Material, Family],
	merged: Dictionary[String, ArrayMesh],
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
				part.tint = (material as BaseMaterial3D).albedo_color
			parts.append(part)
	var groups := _groups(parts)
	if groups.size() >= parts.size():
		# Nothing to gain: every surface already has a material slot of its own.
		return 0
	var signature := "/".join(key)
	if not merged.has(signature):
		merged[signature] = _merge(groups, arrays)
	if alone:
		unit.meshes[0].mesh = merged[signature]
	else:
		var batch_instance := MeshInstance3D.new()
		batch_instance.name = "StaticBatch"
		batch_instance.mesh = merged[signature]
		unit.root.add_child(batch_instance)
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
				tint.fill(_vertex_color(part.tint))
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


## A material colour as a vertex colour. Vertex colours hold eight bits a
## channel and are cut down to that, not rounded, so land each channel safely
## inside its step. The five palette colours are exact in eight bits.
static func _vertex_color(color: Color) -> Color:
	return Color(
		(roundf(color.r * 255.0) + 0.25) / 255.0,
		(roundf(color.g * 255.0) + 0.25) / 255.0,
		(roundf(color.b * 255.0) + 0.25) / 255.0,
		1.0
	)
