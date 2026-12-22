extends Node3D
## No backend or GPU needed: checks what Sightlines leaves out of the picture
## against the mall's own walls. Whatever a straight line from the camera
## reaches has to be drawn.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const FRAME := preload("res://scenes/objects/store/product_frame.tscn")
## Where a camera can be: lobby, concourse, close along the shopfronts on both
## sides, casino.
const ROOMS: Array[AABB] = [
	AABB(Vector3(-9.5, 1.0, -7.8), Vector3(19.0, 1.4, 17.4)),
	AABB(Vector3(-4.0, 1.0, -42.0), Vector3(8.0, 1.4, 33.5)),
	AABB(Vector3(-4.3, 1.0, -42.0), Vector3(0.7, 1.4, 33.5)),
	AABB(Vector3(3.6, 1.0, -42.0), Vector3(0.7, 1.4, 33.5)),
	AABB(Vector3(-8.0, 1.0, 10.6), Vector3(16.0, 1.4, 12.0)),
]
const EYES_PER_ROOM := 120
const EYES_PER_STALL := 8
var _failed := false
var _stalls: Array[Stall] = []
var _items: Array[ProductFrame] = []
var _reached := 0
var _left_out := 0


func _ready() -> void:
	await get_tree().process_frame
	var mall := MALL.instantiate() as Node3D
	add_child(mall)
	for node: Node in mall.find_children("*", "Stall", true, false):
		_stalls.append(node as Stall)
	_put_up_items()
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check_against_walls(mall)
	await _check_left_out(mall)
	await _check_warmup(mall)
	mall.free()
	print("SIGHT_SMOKE_PASS" if not _failed else "SIGHT_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("SIGHT_SMOKE_FAIL: " + description)


func _put_up_items() -> void:
	for surface: Node in get_tree().get_nodes_in_group("display_surface"):
		var table := str(surface.get_meta("surface_kind")) == "table"
		for x: float in [-1.5, 0.0, 1.5] if table else [-2.7, 0.0, 2.7]:
			var item := FRAME.instantiate() as ProductFrame
			add_child(item)
			var data := {
				"id": "item-%d" % _items.size(),
				"name": "Item",
				"surfaceId": str(surface.get_meta("surface_id")),
				"x": x,
				"y": 0.9 if table else 0.0,
				"z": 0.0 if table else 0.06,
				"yaw": 0.0,
				"imageAssetId": "none",
				"scanJobId": null,
			}
			item.update_data(data)
			_items.append(item)
	check(_items.size() > 20, "items on display to look at")


func _check_against_walls(mall: Node3D) -> void:
	var random := RandomNumberGenerator.new()
	random.seed = 7
	var eyes: Array[Vector3] = []
	for room in ROOMS:
		for turn in EYES_PER_ROOM:
			eyes.append(room.position + room.size * _somewhere(random))
	for stall in _stalls:
		for turn in EYES_PER_STALL:
			var spot := Vector3(-3.0, 1.0, -6.2) + Vector3(6.0, 1.4, 6.0) * _somewhere(random)
			eyes.append(stall.global_transform * spot)
	var props := mall.get_node("Casino").find_children("*", "GeometryInstance3D", true, false)
	for eye in eyes:
		for item in _items:
			_look_at_item(eye, item)
		for prop: Node in props:
			_look_at_prop(eye, prop as GeometryInstance3D)
	print("reached %d, left out %d" % [_reached, _left_out])
	check(_reached > 1000, "some of it can be seen")
	check(_left_out > 1000, "some of it is left out")


func _somewhere(random: RandomNumberGenerator) -> Vector3:
	return Vector3(random.randf(), random.randf(), random.randf())


func _look_at_item(eye: Vector3, item: ProductFrame) -> void:
	var stall := _stall_of(item)
	if Sightlines.shows(eye, item.global_position, stall.global_transform):
		return
	_left_out += 1
	for side: float in [-0.4, 0.0, 0.4]:
		var spot := item.to_global(Vector3(side, 0.0, 0.05))
		if _reaches(eye, spot, item):
			_reached += 1
			check(false, "%s in stall %d seen from %s" % [item.name, stall.number, eye])


func _look_at_prop(eye: Vector3, prop: GeometryInstance3D) -> void:
	var box := prop.global_transform * prop.get_aabb()
	if Sightlines.shows_casino(eye, box):
		_reached += 1
		return
	_left_out += 1
	for corner in 8:
		var spot := box.get_endpoint(corner)
		var hit := _first_hit(eye, spot)
		# Into the casino is far enough: other things may stand in front.
		if hit.is_empty() or (hit["position"] as Vector3).z > Sightlines.CASINO_Z + 0.4:
			check(false, "%s in the casino seen from %s" % [prop.name, eye])
			return


func _reaches(eye: Vector3, spot: Vector3, item: ProductFrame) -> bool:
	var hit := _first_hit(eye, spot)
	return hit.is_empty() or hit["collider"] == item


func _first_hit(eye: Vector3, spot: Vector3) -> Dictionary:
	var ray := PhysicsRayQueryParameters3D.create(eye, spot)
	ray.hit_from_inside = true
	return get_world_3d().direct_space_state.intersect_ray(ray)


func _stall_of(item: ProductFrame) -> Stall:
	for stall in _stalls:
		if item.is_in_group(Sightlines.ITEMS + str(stall.number)):
			return stall
	check(false, "%s belongs to a stall" % item.name)
	return _stalls[0]


## The scene does as the rules say, wherever the camera goes.
func _check_left_out(mall: Node3D) -> void:
	var camera := Camera3D.new()
	add_child(camera)
	camera.make_current()
	for eye: Vector3 in [Vector3(0, 2.2, 8), Vector3(0, 2.2, -20), Vector3(0, 2.2, 20)]:
		camera.global_position = eye
		for tick in 40:
			await get_tree().process_frame
		var hidden := 0
		for item in _items:
			var stall := _stall_of(item).global_transform
			var wanted := Sightlines.shows(eye, item.global_position, stall)
			check(item.seen == wanted, "%s as the rule says" % item.name)
			var part := item.get_node("Picture") as GeometryInstance3D
			check((part.layers == 1) == item.seen, "%s drawn only if seen" % item.name)
			hidden += 0 if item.seen else 1
		check(hidden > 0, "something left out from %s" % eye)
		for prop: Node in mall.get_node("Casino").find_children(
			"*", "GeometryInstance3D", true, false
		):
			var thing := prop as GeometryInstance3D
			var box := thing.global_transform * thing.get_aabb()
			var wanted := Sightlines.shows_casino(eye, box)
			check((thing.layers != 0) == wanted, "%s drawn only if seen" % thing.name)
	camera.free()


## Without a screen there is nothing to prepare, and nothing may stay behind.
func _check_warmup(mall: Node3D) -> void:
	var before := mall.get_child_count()
	await MallWarmup.run(mall)
	check(not MallWarmup.running, "the warm-up ends")
	check(mall.get_child_count() == before, "the warm-up leaves nothing behind")
