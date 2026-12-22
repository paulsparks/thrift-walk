extends SceneTree
## Bakes the two maps that MallFinish lays over the mall, by tracing rays
## through the map's own models. Run from the repository root, after anything
## in the mall has moved or changed shape:
##
##     godot --headless --path game --script "$PWD/tools/mall/bake_light.gd"
##     godot --headless --path game --import
##
## Both maps show the whole building from above, over MallFinish.MAP:
##   floor_occlusion.png  how much of the light from above each spot on the
##                        floor gets: darker by walls and under furniture.
##   ceiling_glow.png     the ceiling as the floor sees it, light panels and
##                        neon included. Alpha is 1 under the tall ceiling of
##                        the lobby and concourse, 0 everywhere else.

const OUT := "res://resources/textures/mall/"
const FLOOR_SCALE := 10  # pixels a meter
const CEILING_SCALE := 16
const RAYS := 64
const REACH := 1.6  # meters: anything further away casts no shade
const FLOOR_Y := 0.02
# Above the furniture and the casino's hanging boards, below every ceiling.
const LOOK_FROM := 4.4
const TALL := 5.5

var _solid := TriangleMesh.new()
var _colors := PackedColorArray()  # one for each triangle
var _rays := PackedVector3Array()
var _rows: Array[PackedFloat32Array] = []


func _initialize() -> void:
	var map := (load("res://scenes/maps/retro_mall.tscn") as PackedScene).instantiate() as Node3D
	var faces := PackedVector3Array()
	_collect(map, Transform3D.IDENTITY, faces)
	map.free()
	_solid.create_from_faces(faces)
	for index in RAYS:
		# Evenly spread, and denser straight up, where more light comes from.
		var out := sqrt((index + 0.5) / RAYS)
		var turn := index * 2.399963
		_rays.append(Vector3(out * cos(turn), sqrt(1.0 - out * out), out * sin(turn)))
	_bake_floor()
	_bake_ceiling()
	quit()


func _collect(node: Node, at: Transform3D, faces: PackedVector3Array) -> void:
	if node is Node3D:
		at = at * (node as Node3D).transform
	var model := node as MeshInstance3D
	if model != null and model.mesh is ArrayMesh:
		for surface in model.mesh.get_surface_count():
			var material := model.mesh.surface_get_material(surface) as BaseMaterial3D
			var color := _seen(material)
			var arrays := model.mesh.surface_get_arrays(surface)
			var points := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
			var order := arrays[Mesh.ARRAY_INDEX] as PackedInt32Array
			for corner in order.size():
				faces.append(at * points[order[corner]])
				if corner % 3 == 0:
					_colors.append(color)
	for child in node.get_children():
		_collect(child, at, faces)


## Roughly how bright a surface up there looks from below, in linear light.
func _seen(material: BaseMaterial3D) -> Color:
	if material == null:
		return Color.BLACK
	if material.emission_enabled:
		return material.emission.srgb_to_linear() * material.emission_energy_multiplier
	return material.albedo_color.srgb_to_linear() * 0.35


func _bake_floor() -> void:
	var size := Vector2i(MallFinish.MAP.size * FLOOR_SCALE)
	_run(_floor_row.bind(size.x), size.y)
	var image := Image.create_empty(size.x, size.y, false, Image.FORMAT_L8)
	for y in size.y:
		for x in size.x:
			# Averaged with its neighbours, which hides the grain of the rays.
			var sum := 0.0
			for dy in range(-1, 2):
				for dx in range(-1, 2):
					var row := _rows[clampi(y + dy, 0, size.y - 1)]
					sum += row[clampi(x + dx, 0, size.x - 1)]
			var open := sum / 9.0
			image.set_pixel(x, y, Color(open, open, open))
	image.save_png(OUT + "floor_occlusion.png")
	print("floor_occlusion.png ", size)


func _floor_row(y: int, width: int) -> void:
	var row := PackedFloat32Array()
	row.resize(width)
	for x in width:
		var at := MallFinish.MAP.position + Vector2(x + 0.5, y + 0.5) / FLOOR_SCALE
		var from := Vector3(at.x, FLOOR_Y, at.y)
		var turn := Basis(Vector3.UP, fposmod(x * 0.755 + y * 0.57, 1.0) * TAU)
		var shade := 0.0
		for ray in _rays:
			var hit := _solid.intersect_segment(from, from + turn * ray * REACH)
			if not hit.is_empty():
				shade += 1.0 - from.distance_to(hit.position as Vector3) / REACH
		row[x] = 1.0 - shade / RAYS
	_rows[y] = row


func _bake_ceiling() -> void:
	var size := Vector2i(MallFinish.MAP.size * CEILING_SCALE)
	_run(_ceiling_row.bind(size.x), size.y)
	var image := Image.create_empty(size.x, size.y, false, Image.FORMAT_RGBA8)
	for y in size.y:
		for x in size.x:
			var row := _rows[y]
			var color := Color(row[x * 4], row[x * 4 + 1], row[x * 4 + 2]).clamp()
			color = color.linear_to_srgb()
			color.a = row[x * 4 + 3]
			image.set_pixel(x, y, color)
	image.save_png(OUT + "ceiling_glow.png")
	print("ceiling_glow.png ", size)


func _ceiling_row(y: int, width: int) -> void:
	var row := PackedFloat32Array()
	row.resize(width * 4)
	for x in width:
		for sample in 4:
			@warning_ignore("integer_division")
			var inside := Vector2(0.25 + 0.5 * (sample % 2), 0.25 + 0.5 * (sample / 2))
			var at := MallFinish.MAP.position + (Vector2(x, y) + inside) / CEILING_SCALE
			var from := Vector3(at.x, LOOK_FROM, at.y)
			var hit := _solid.intersect_ray(from, Vector3.UP)
			if hit.is_empty():
				continue
			var color := _colors[hit.face_index as int]
			row[x * 4] += color.r / 4.0
			row[x * 4 + 1] += color.g / 4.0
			row[x * 4 + 2] += color.b / 4.0
			if (hit.position as Vector3).y > TALL:
				row[x * 4 + 3] += 0.25
	_rows[y] = row


func _run(work: Callable, rows: int) -> void:
	_rows.clear()
	_rows.resize(rows)
	var task := WorkerThreadPool.add_group_task(work, rows)
	WorkerThreadPool.wait_for_group_task_completion(task)
