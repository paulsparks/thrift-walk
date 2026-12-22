extends Node3D
## No backend or GPU needed: checks that the roulette wheel's model shows each
## number's colour in its pocket, seen from above: the layout's coral for red,
## charcoal for black and teal for zero.
##
## This reads the model as it is imported. In the map StaticBatcher regroups
## its materials, and the colours are on the vertices instead.
const WHEEL := preload("res://resources/models/mall/roulette_wheel.glb")
const TABLE := preload("res://scenes/objects/casino/roulette_table.tscn")
const PAINT: Dictionary[String, String] = {"green": "teal", "red": "coral", "black": "charcoal"}

var _failed := false


func _ready() -> void:
	var wheel := WHEEL.instantiate() as Node3D
	add_child(wheel)
	# Where the ball lies in a pocket.
	var table := TABLE.instantiate() as RouletteTable
	var radius := table.ball_pocket
	table.free()
	for pocket in Roulette.NUMBERS:
		var number := Roulette.POCKETS[pocket]
		var angle := TAU * pocket / Roulette.NUMBERS
		var seen := _seen_from_above(wheel, Vector2.from_angle(angle) * radius)
		check(
			seen == PAINT[Roulette.color_name(number)],
			"the pocket of %s is %s" % [Roulette.describe(number), seen]
		)
	print("WHEEL_SMOKE_PASS" if not _failed else "WHEEL_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("WHEEL_SMOKE_FAIL: " + description)


## The name of the material of the highest face that looks up over `point`
## (x, z) of a model.
func _seen_from_above(model: Node3D, point: Vector2) -> String:
	var found := ""
	var top := -INF
	for node: Node in model.find_children("*", "MeshInstance3D", true, false):
		var instance := node as MeshInstance3D
		var place := model.global_transform.affine_inverse() * instance.global_transform
		for surface in instance.mesh.get_surface_count():
			var arrays := instance.mesh.surface_get_arrays(surface)
			var points := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
			var normals := arrays[Mesh.ARRAY_NORMAL] as PackedVector3Array
			var corners := arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
			for start in range(0, corners.size(), 3):
				var a := place * points[corners[start]]
				if a.y <= top or (place.basis * normals[corners[start]]).y < 0.9:
					continue
				var b := place * points[corners[start + 1]]
				var c := place * points[corners[start + 2]]
				if Geometry2D.point_is_inside_triangle(
					point, Vector2(a.x, a.z), Vector2(b.x, b.z), Vector2(c.x, c.z)
				):
					top = a.y
					found = instance.get_active_material(surface).resource_name
	return found
