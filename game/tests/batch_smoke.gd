extends Node3D
## No backend or GPU needed: checks that merging the scenery (StaticBatcher)
## draws the same triangles in the same colours with fewer draw calls, and
## leaves alone what must stay as it is.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
var _failed := false


func _ready() -> void:
	Market.set_process(false)
	_check_unit()
	_check_left_alone()
	_check_region()
	_check_glow()
	_check_mall()
	print("BATCH_SMOKE_PASS" if not _failed else "BATCH_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("BATCH_SMOKE_FAIL: " + description)


## Two boxes in one unit: materials that differ only in colour become one
## surface with the colour on the vertices, a rougher one stays separate.
func _check_unit() -> void:
	var red := Color(1.0, 0.294, 0.294)
	var teal := Color(0.0, 0.659, 0.588)
	var unit := Node3D.new()
	unit.add_to_group(StaticBatcher.UNIT_GROUP)
	add_child(unit)
	var first := _box(unit, Vector3(1, 0, 0), [_material(red, 0.5)])
	var second := _box(unit, Vector3(-2, 0, 3), [_material(teal, 0.5), _material(teal, 0.9)])
	second.rotation.y = PI / 2
	check(StaticBatcher.batch(unit) == 1, "a unit of three surfaces becomes two")
	var merged := unit.get_node_or_null("StaticBatch") as MeshInstance3D
	check(merged != null, "the unit gets one merged model")
	if merged == null:
		return
	check(not first.visible and not second.visible, "the original models are hidden")
	check(_triangles(merged.mesh) == 36, "every triangle is kept")
	var found: Dictionary[String, bool] = {}
	for surface in merged.mesh.get_surface_count():
		var material := merged.mesh.surface_get_material(surface) as StandardMaterial3D
		var arrays := merged.mesh.surface_get_arrays(surface)
		var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if material.roughness > 0.7:
			check(material.albedo_color.is_equal_approx(teal), "a lone material keeps its colour")
			check(not material.vertex_color_use_as_albedo, "and is not tinted")
			found["rough"] = true
			continue
		check(material.vertex_color_use_as_albedo, "a shared material takes its colour per vertex")
		check(material.albedo_color.is_equal_approx(Color.WHITE), "and has none of its own")
		var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
		check(colors.size() == points.size(), "every vertex has a colour")
		for index in points.size():
			# The first box sits at x = 1, the second around x = -2.
			var expected := red if points[index].x > 0.0 else teal
			check(_close(colors[index], expected), "vertex %d has its model's colour" % index)
			found["red" if points[index].x > 0.0 else "teal"] = true
	var bounds := merged.mesh.get_aabb()
	check(bounds.position.is_equal_approx(Vector3(-2.5, -0.5, -0.5)), "models keep their places")
	check(bounds.end.is_equal_approx(Vector3(1.5, 0.5, 3.5)), "and their sizes")
	check(found.size() == 3, "both colours and the separate material are all there")
	unit.queue_free()


## What the batcher must not take apart: a model the player can interact with
## (ObjectHighlight looks for it there), and a unit that is already batched.
func _check_left_alone() -> void:
	var root := Node3D.new()
	add_child(root)
	var body := StaticBody3D.new()
	body.add_child(InteractComponent.new())
	root.add_child(body)
	var grey := Color(0.5, 0.5, 0.5)
	var held := _box(body, Vector3.ZERO, [_material(grey, 0.5), _material(Color.WHITE, 0.5)])
	var free := _box(root, Vector3(3, 0, 0), [_material(grey, 0.5), _material(Color.WHITE, 0.5)])
	check(StaticBatcher.batch(root) == 2, "both models are merged")
	check(held.visible and held.mesh.get_surface_count() == 1, "an interactable one in place")
	check(not body.has_node("StaticBatch"), "and not with anything else")
	check(free.mesh.get_surface_count() == 1 and free.visible, "a lone model is merged in place")
	check(_triangles(free.mesh) == 24, "with all its triangles")
	check(StaticBatcher.batch(root) == 0, "batching twice changes nothing more")
	root.queue_free()


## The real map: the same triangles before and after, in far fewer draws.
func _check_mall() -> void:
	var plain := MALL.instantiate() as Node3D
	var before := _visible_surfaces(plain)
	plain.free()
	# In the tree MallLighting batches the scenery, as it does in the game.
	var mall := MALL.instantiate() as Node3D
	add_child(mall)
	var after := _visible_surfaces(mall)
	check(after.y == before.y, "the mall keeps every triangle (%d, was %d)" % [after.y, before.y])
	check(
		after.x * 2 < before.x,
		"the mall draws in under half the calls (%d, was %d)" % [after.x, before.x]
	)
	# The stalls are merged with each other, in as few models as their lights
	# allow, each in a dozen draws at most and lit by every light it should
	# be.
	var stalls := mall.get_node("Stalls/StaticBatch") as MeshInstance3D
	var limit: int = ProjectSettings.get_setting("rendering/limits/opengl/max_lights_per_object")
	var lights: Array[Light3D] = []
	for node: Node in mall.find_children("*", "Light3D", true, false):
		lights.append(node as Light3D)
	var merged := 0
	for model: Node in mall.get_node("Stalls").get_children():
		if not str(model.name).begins_with("StaticBatch"):
			continue
		merged += 1
		var mesh := (model as MeshInstance3D).mesh
		var box := (model as MeshInstance3D).global_transform * mesh.get_aabb()
		check(mesh.get_surface_count() <= 12, "%s: a dozen draws at most" % model.name)
		var reaching := StaticBatcher._lights_reaching(box, lights)
		check(reaching <= limit, "%s: %d lights reach it, of %d" % [model.name, reaching, limit])
	check(merged >= 1 and merged <= 3, "the ten stalls are %d models" % merged)
	for node: Node in get_tree().get_nodes_in_group("stall"):
		check(not node.has_node("StaticBatch"), "%s has no model of its own" % node.name)
	# Light panels and neon are drawn unlit.
	var unlit := 0
	for surface in stalls.mesh.get_surface_count() if stalls != null else 0:
		var material := stalls.mesh.surface_get_material(surface) as BaseMaterial3D
		if material.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
			unlit += 1
	check(unlit == 1, "the stalls' light panels and neon are unlit, in one draw: %d" % unlit)
	var shadow := mall.get_node("Stalls/StaticShadow") as MeshInstance3D
	check(_triangles(shadow.mesh) == _triangles(stalls.mesh), "and all of it casts a shadow")
	check(shadow.mesh.get_surface_count() == 1, "in one draw")
	mall.queue_free()


## Units in a region are merged with each other, into one model of the
## region's.
func _check_region() -> void:
	var region := Node3D.new()
	region.add_to_group(StaticBatcher.REGION_GROUP)
	add_child(region)
	var units: Array[Node3D] = []
	for index in 3:
		var unit := Node3D.new()
		unit.add_to_group(StaticBatcher.UNIT_GROUP)
		unit.position = Vector3(index * 4.0, 0, 0)
		region.add_child(unit)
		_box(unit, Vector3.ZERO, [_material(Color(0.5, 0.5, 0.5), 0.5)])
		_box(unit, Vector3(1, 0, 0), [_material(Color(0.2, 0.3, 0.4), 0.5)])
		units.append(unit)
	StaticBatcher.batch(region)
	var merged := region.get_node_or_null("StaticBatch") as MeshInstance3D
	check(merged != null, "a region gets one merged model")
	if merged != null:
		check(merged.mesh.get_surface_count() == 1, "six models in one draw")
		check(_triangles(merged.mesh) == 72, "with every triangle")
		check(merged.mesh.get_aabb().end.x > 8.4, "each in its own place")
	for unit in units:
		check(not unit.has_node("StaticBatch"), "and no unit has one of its own")
	region.queue_free()


## A material that only glows is drawn unlit, as bright as its glow, also when
## several are merged (a vertex alone cannot be brighter than white).
func _check_glow() -> void:
	var root := Node3D.new()
	add_child(root)
	var coral := _glow(Color(1.0, 0.294, 0.294), 1.8)
	var teal := _glow(Color(0.0, 0.857, 0.767), 1.0)
	var lit := _material(Color(0.5, 0.5, 0.5), 0.5)
	var first := _box(root, Vector3.ZERO, [coral, lit])
	var second := _box(root, Vector3(2, 0, 0), [_glow(Color(1.0, 0.294, 0.294), 1.8), teal])
	StaticBatcher.unlit_glow(root)
	var a := first.mesh.surface_get_material(0) as BaseMaterial3D
	var b := second.mesh.surface_get_material(0) as BaseMaterial3D
	var c := second.mesh.surface_get_material(1) as BaseMaterial3D
	check(a.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED, "a glow is drawn unlit")
	check(a.albedo_color.r > 1.0, "as bright as its glow")
	check(a == b, "the same glow from two models is one material")
	check(a != c, "and another glow another")
	check(first.mesh.surface_get_material(1) == lit, "a lit material is left as it is")
	StaticBatcher.batch(root)
	check(second.mesh.get_surface_count() == 1, "two glows are merged")
	var both := second.mesh.surface_get_material(0) as BaseMaterial3D
	var brightest := 0.0
	for tint: Color in second.mesh.surface_get_arrays(0)[Mesh.ARRAY_COLOR]:
		brightest = maxf(brightest, tint.r * both.albedo_color.r)
	check(absf(brightest - a.albedo_color.r) < 0.01, "and stay as bright: %f" % brightest)
	root.queue_free()


func _glow(colour: Color, energy: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = Color.BLACK
	material.emission_enabled = true
	material.emission = colour
	material.emission_energy_multiplier = energy
	return material


## How many surfaces (x) and triangles (y) of scenery are drawn below `root`.
## Works outside the tree, where is_visible_in_tree does not. Models that a
## script adds once the map is running (a slot machine's reels) are not
## scenery, and are not counted: only what the scene files hold, and what the
## batcher made of it.
func _visible_surfaces(root: Node3D) -> Vector2i:
	var count := Vector2i.ZERO
	for node: Node in root.find_children("*", "MeshInstance3D", true, false):
		var model := node as MeshInstance3D
		if model.mesh == null or not _shown(model, root):
			continue
		if model.owner == null and not str(model.name).begins_with("StaticBatch"):
			continue
		count += Vector2i(model.mesh.get_surface_count(), _triangles(model.mesh))
	return count


func _shown(node: Node3D, root: Node3D) -> bool:
	var at: Node = node
	while at != null and at != root.get_parent():
		if at is Node3D and not (at as Node3D).visible:
			return false
		at = at.get_parent()
	return true


func _triangles(mesh: Mesh) -> int:
	@warning_ignore("integer_division")
	return mesh.get_faces().size() / 3


func _material(colour: Color, roughness: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = colour
	material.roughness = roughness
	return material


## A unit box, one surface for each material.
func _box(parent: Node3D, at: Vector3, materials: Array[StandardMaterial3D]) -> MeshInstance3D:
	var arrays := BoxMesh.new().get_mesh_arrays()
	var mesh := ArrayMesh.new()
	for material in materials:
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_material(mesh.get_surface_count() - 1, material)
	var model := MeshInstance3D.new()
	model.mesh = mesh
	parent.add_child(model)
	model.position = at
	return model


## Vertex colours are stored in eight bits a channel.
func _close(colour: Color, expected: Color) -> bool:
	return (
		absf(colour.r - expected.r) < 0.004
		and absf(colour.g - expected.g) < 0.004
		and absf(colour.b - expected.b) < 0.004
	)
