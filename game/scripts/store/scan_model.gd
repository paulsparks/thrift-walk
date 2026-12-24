class_name ScanModel
extends RefCounted
## Runtime scans contain only visual meshes; interaction belongs to the item.
const DISPLAY_SIZE := Vector3(0.6, 0.8, 0.6)
# A scan is one mesh on one node, described in about a kilobyte. Godot needs
# minutes for a file with tens of thousands of nodes, and never finishes one
# whose nodes hold each other in a circle, with the game standing still. So a
# file that is nothing like a scan is not given to it.
const MAX_NODES := 100
const MAX_DESCRIPTION := 64 * 1024
const GLB_MAGIC := 0x46546c67


static func from_glb(bytes: PackedByteArray) -> Node3D:
	if not _is_simple(bytes):
		return null
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	if document.append_from_buffer(bytes, "", state) != OK:
		return null
	var imported := document.generate_scene(state)
	if imported == null:
		return null
	var model := Node3D.new()
	_copy_meshes(imported, Transform3D.IDENTITY, model)
	imported.free()
	if model.get_child_count() == 0:
		model.free()
		return null
	var bounds := AABB()
	var first := true
	for mesh: MeshInstance3D in model.get_children():
		var box: AABB = mesh.transform * mesh.get_aabb()
		bounds = box if first else bounds.merge(box)
		first = false
	if not bounds.position.is_finite() or not bounds.size.is_finite():
		model.free()
		return null
	var largest := maxf(bounds.size.x, maxf(bounds.size.y, bounds.size.z))
	if largest <= 0.000001:
		model.free()
		return null
	var factor := minf(
		DISPLAY_SIZE.x / maxf(bounds.size.x, 0.000001),
		minf(
			DISPLAY_SIZE.y / maxf(bounds.size.y, 0.000001),
			DISPLAY_SIZE.z / maxf(bounds.size.z, 0.000001)
		)
	)
	# Center X/Z on the placement point and rest the base on the tabletop.
	var offset := -bounds.get_center() * factor
	offset.y += bounds.size.y * factor / 2.0
	var fit := Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * factor), offset)
	for mesh: MeshInstance3D in model.get_children():
		mesh.transform = fit * mesh.transform
	return model


## Whether Godot can read this file quickly: a GLB with a short description, at
## most MAX_NODES nodes, and no node inside itself or in two places. (That also
## keeps the nodes at most MAX_NODES deep, for _copy_meshes.)
static func _is_simple(bytes: PackedByteArray) -> bool:
	# The file's header (12 bytes), the length and kind of its first part (8),
	# and that part, the description, as JSON.
	if bytes.size() < 20 or bytes.decode_u32(0) != GLB_MAGIC:
		return false
	var length := bytes.decode_u32(12)
	if length > mini(MAX_DESCRIPTION, bytes.size() - 20):
		return false
	var parser := JSON.new()
	var text := bytes.slice(20, 20 + length).get_string_from_utf8()
	if parser.parse(text) != OK or not parser.data is Dictionary:
		return false
	var nodes: Variant = (parser.data as Dictionary).get("nodes", [])
	return nodes is Array and (nodes as Array).size() <= MAX_NODES and _is_tree(nodes as Array)


## Whether every one of a glTF file's nodes is in one place at most, and none
## is inside itself.
static func _is_tree(nodes: Array) -> bool:
	var parents: Dictionary[int, int] = {}
	for index in nodes.size():
		var node: Variant = nodes[index]
		var children: Variant = (
			(node as Dictionary).get("children", []) if node is Dictionary else null
		)
		if not children is Array:
			return false
		for child: Variant in children as Array:
			if not (child is float or child is int) or parents.has(child as int):
				return false
			parents[child as int] = index
	for index in nodes.size():
		var above := index
		for step in nodes.size():
			above = parents.get(above, -1)
		if above != -1:
			return false
	return true


## Whether a surface carries vertex colours. Asking for its format is enough;
## fetching the vertex data itself means reading it back from the graphics card.
static func _has_colors(mesh: Mesh, surface: int) -> bool:
	if mesh is ArrayMesh:
		return ((mesh as ArrayMesh).surface_get_format(surface) & Mesh.ARRAY_FORMAT_COLOR) != 0
	var arrays := mesh.surface_get_arrays(surface)
	return not arrays.is_empty() and arrays[Mesh.ARRAY_COLOR] != null


static func _copy_meshes(node: Node, parent_transform: Transform3D, target: Node3D) -> void:
	var transform := parent_transform
	if node is Node3D:
		transform = parent_transform * (node as Node3D).transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var source := node as MeshInstance3D
		var visual := MeshInstance3D.new()
		visual.mesh = source.mesh
		visual.transform = transform
		for surface in source.mesh.get_surface_count():
			# COLOR_0 multiplies the glTF base color, even without a material.
			# Godot may supply a default material that doesn't enable it.
			var material := source.get_active_material(surface)
			if material == null:
				material = StandardMaterial3D.new()
			if material is BaseMaterial3D and _has_colors(source.mesh, surface):
				var colored := material.duplicate() as BaseMaterial3D
				colored.vertex_color_use_as_albedo = true
				material = colored
			visual.set_surface_override_material(surface, material)
		target.add_child(visual)
		visual.owner = target
	for child in node.get_children():
		_copy_meshes(child, transform, target)
