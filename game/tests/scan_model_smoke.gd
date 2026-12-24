extends Node3D
## No backend or GPU needed: exercise GLB decoding and the normal item trigger.
const TABLE := "stall-1-table-back"
const WALL := "stall-1-wall-back"
var _failed := false


func _ready() -> void:
	# Include translated, nested meshes to catch incorrect world/local bounds.
	var source := Node3D.new()
	var nested := Node3D.new()
	nested.position = Vector3(20, -4, 12)
	source.add_child(nested)
	var mesh := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(2, 6, 3)
	var arrays := box.get_mesh_arrays()
	var colors := PackedColorArray()
	colors.resize((arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size())
	colors.fill(Color(0.2, 0.6, 0.3))
	arrays[Mesh.ARRAY_COLOR] = colors
	var colored_mesh := ArrayMesh.new()
	colored_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.mesh = colored_mesh
	mesh.rotation.y = 0.4
	nested.add_child(mesh)
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	check(document.append_from_scene(source, state) == OK, "export fixture")
	var model := ScanModel.from_glb(document.generate_buffer(state))
	source.free()
	check(model != null, "decode GLB")
	if model == null:
		get_tree().quit(1)
		return
	var bounds := AABB()
	var first := true
	for child: MeshInstance3D in model.get_children():
		var material := child.get_active_material(0) as BaseMaterial3D
		check(
			material != null and material.vertex_color_use_as_albedo,
			"material-less GLB preserves vertex colors"
		)
		var current: AABB = child.transform * child.get_aabb()
		bounds = current if first else bounds.merge(current)
		first = false
	check(
		bounds.size.x <= 0.601 and bounds.size.y <= 0.801 and bounds.size.z <= 0.601,
		"model fits placement bounds"
	)
	check(
		absf(bounds.get_center().x) < 0.001 and absf(bounds.get_center().z) < 0.001,
		"model centered on item"
	)
	check(absf(bounds.position.y) < 0.001, "model base rests on tabletop")
	_check_hostile_models()
	# A scan's front is its +Z (see worker/pipeline.py, front_turn): loading
	# scales and moves it but must not turn it.
	for child: MeshInstance3D in model.get_children():
		check(
			child.transform.basis.orthonormalized().is_equal_approx(Basis(Vector3.UP, 0.4)),
			"loading keeps the model's front"
		)
	var packed := PackedScene.new()
	check(packed.pack(model) == OK, "cache model")
	model.free()
	Market._models["fixture"] = packed
	var frame := (
		preload("res://scenes/objects/store/product_frame.tscn").instantiate() as ProductFrame
	)
	add_child(frame)
	var entry := {
		"id": "test-placement",
		"itemId": "test-item",
		"name": "Scanned chair",
		"details": "A scan",
		"storeName": "Test store",
		"externalUrl": null,
		"x": 0.0,
		"y": 0.9,
		"z": 0.0,
		"surfaceId": TABLE,
		"imageAssetId": null,
		"scanJobId": "fixture",
	}
	frame.update_data(entry)
	check(not frame.backing.visible and not frame.picture.visible, "no frame for scans")
	check(is_instance_valid(frame._model), "model attached")
	check(frame.interaction.tooltip == "Scanned chair", "normal item tooltip")
	check(
		frame.has_signal("triggered") and frame.is_connected("triggered", frame._inspect),
		"normal inspect trigger"
	)
	check(
		is_equal_approx((frame.collider.shape as BoxShape3D).size.z, 0.6),
		"model interaction volume"
	)
	Market.placements[entry.id] = entry
	frame.emit_signal("triggered")
	check(str(AppUI._details.get("itemId")) == "test-item", "trigger opens item details")
	Market.begin({"id": "test-item", "scanJobId": "fixture"})
	check(
		Market._preview.mesh == null and Market._preview.get_child_count() == 1,
		"model preview has no frame"
	)
	var wheel := InputEventMouseButton.new()
	wheel.pressed = true
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	Market._unhandled_input(wheel)
	check(
		is_equal_approx(Market._preview.rotation.y, PI / 12.0), "scroll rotates placement preview"
	)
	entry.yaw = Market._yaw
	frame.update_data(entry)
	check(is_equal_approx(frame.rotation.y, PI / 12.0), "saved snapshot restores model rotation")
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	Market._unhandled_input(wheel)
	check(is_zero_approx(Market._yaw), "reverse scroll reverses rotation")
	Market.cancel()
	entry.scanJobId = null
	entry.yaw = 0.0
	frame.update_data(entry)
	check(frame.backing.visible and frame.picture.visible, "switch back to image frame")
	check(frame._model == null, "old model removed")
	check(
		is_equal_approx((frame.collider.shape as BoxShape3D).size.z, 0.06),
		"image interaction volume restored"
	)
	# Exercise a real stall's tabletop, bounds, reach, occlusion and overlap.
	Market.set_process(false)
	Market.placements.clear()
	var stall := preload("res://scenes/objects/store/stall.tscn").instantiate() as Stall
	add_child(stall)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var table := stall.get_node("Tables/Back") as Node3D
	var board := stall.get_node("Boards/Back") as Node3D
	# Placement positions are local to the surface node; eyes are world positions.
	var tabletop := Vector3(0, 0.9, 0)
	var eye := Market.surface_transform(table) * Vector3(0, 2.2, 1.0)
	check(
		Market.validate_position(tabletop, eye, null, true, TABLE).is_empty(),
		"table accepts model position"
	)
	check(
		not Market.validate_position(Vector3(1.6, 0.9, 0), eye, null, true, TABLE).is_empty(),
		"table rejects overhang"
	)
	check(
		not Market.validate_position(tabletop, eye, null, true, WALL).is_empty(),
		"wall rejects table coordinates"
	)
	check(
		not (
			Market
			. validate_position(Vector3(1.5, 0.9, 0), eye, null, true, TABLE, PI / 4.0)
			. is_empty()
		),
		"rotation cannot overhang table edge"
	)
	Market.placements["occupied"] = {"surfaceId": TABLE, "x": 0.0, "y": 0.9, "z": 0.0}
	check(
		Market.validate_position(tabletop, eye, null, true, TABLE) == "That space is occupied",
		"table checks X/Z overlap"
	)
	# Standing at the table, the picture wall behind it is still in reach.
	var wall_eye := Market.surface_transform(board) * Vector3(0, -0.55, 1.8)
	check(
		Market.validate_position(Vector3(0, -0.3, 0.06), wall_eye, null, true, WALL).is_empty(),
		"table does not block wall slots"
	)
	# Moving and rotating the stall in the scene must not break placement.
	Market.placements.clear()
	stall.global_transform = Transform3D(Basis(Vector3.UP, PI / 2.0), Vector3(12, 0, -3))
	await get_tree().physics_frame
	await get_tree().physics_frame
	var moved_eye := Market.surface_transform(table) * Vector3(0, 2.2, 1.0)
	check(
		Market.validate_position(tabletop, moved_eye, null, true, TABLE).is_empty(),
		"moved table accepts model position"
	)
	check(
		not Market.validate_position(tabletop, eye, null, true, TABLE).is_empty(),
		"moved table rejects reach from its old spot"
	)
	frame.update_data(entry)
	# The back table sits 5.55 m into the stall, which now faces +X.
	check(
		frame.global_position.is_equal_approx(Vector3(6.45, 0.9, -3)),
		"saved placement follows moved table"
	)
	# Unturned, a model shows its front (+Z) the way its table faces (into the
	# stall: stall_smoke), and the ghost agrees with the placed model.
	check(
		frame.global_basis.z.is_equal_approx(Market.surface_transform(table).basis.z),
		"unturned model faces the way its table does"
	)
	Market.begin({"id": "test-item", "scanJobId": "fixture"})
	await get_tree().process_frame
	Market._surface_xf = Market.surface_transform(table)
	Market._position = tabletop
	Market.rotate_preview(1.0)
	Market.rotate_preview(-1.0)
	check(
		Market._preview.global_transform.is_equal_approx(frame.global_transform),
		"placement ghost faces the way the placed model will"
	)
	# The hint on show is what the next one is compared with: after a refusal,
	# aiming at a good spot again has to bring back "Click to place".
	var hints: Array[String] = []
	var listen := func(message: String) -> void: hints.append(message)
	Market.preview_changed.connect(listen)
	Market._preview_message = "Click to place · Scroll to rotate"
	Market._pending = true
	Market._request_id = "refused"
	Market._result(
		{"requestId": "refused", "status": 409, "data": {"message": "That space is occupied"}}
	)
	check(hints == ["That space is occupied"], "a refused placement says why")
	check(
		Market._preview_message == "That space is occupied",
		"and the next hint is compared with that, not with the one before"
	)
	Market.preview_changed.disconnect(listen)
	Market.cancel()
	frame.queue_free()
	await get_tree().process_frame
	print("SCAN_MODEL_SMOKE_PASS" if not _failed else "SCAN_MODEL_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


## A model file that is nothing like a scan (far too many nodes, nodes in a
## ring, or a lie about its size) is refused before Godot reads it, so it
## cannot stall the game, and the item falls back to "Model unavailable".
func _check_hostile_models() -> void:
	var started := Time.get_ticks_msec()
	check(ScanModel.from_glb(_node_chain_glb(5000)) == null, "a deep-node model is refused")
	check(Time.get_ticks_msec() - started < 1000, "and refused quickly, not read node by node")
	var ring := _glb({"asset": {"version": "2.0"}, "nodes": [{"children": [1]}, {"children": [0]}]})
	check(ScanModel.from_glb(ring) == null, "a model whose nodes form a ring is refused")
	var shared := _glb(
		{"asset": {"version": "2.0"}, "nodes": [{"children": [2]}, {"children": [2]}, {}]}
	)
	check(ScanModel.from_glb(shared) == null, "a model with one node in two places is refused")
	var lying := _node_chain_glb(1)
	lying.encode_u32(12, 1 << 30)
	check(ScanModel.from_glb(lying) == null, "a model that lies about its size is refused")


## A GLB file whose description is `json`, with an optional binary chunk.
func _glb(json: Dictionary, bin := PackedByteArray()) -> PackedByteArray:
	var text := JSON.stringify(json).to_utf8_buffer()
	while text.size() % 4 != 0:
		text.push_back(0x20)
	while bin.size() % 4 != 0:
		bin.push_back(0)
	var body := PackedByteArray()
	body.resize(8)
	body.encode_u32(0, text.size())
	body.encode_u32(4, 0x4e4f534a)  # "JSON"
	body.append_array(text)
	if not bin.is_empty():
		var head := PackedByteArray()
		head.resize(8)
		head.encode_u32(0, bin.size())
		head.encode_u32(4, 0x004e4942)  # "BIN\0"
		body.append_array(head)
		body.append_array(bin)
	var out := PackedByteArray()
	out.resize(12)
	out.encode_u32(0, 0x46546c67)  # "glTF"
	out.encode_u32(4, 2)
	out.append_array(body)
	out.encode_u32(8, out.size())
	return out


## A GLB that is a straight chain of `count` empty nodes.
func _node_chain_glb(count: int) -> PackedByteArray:
	var nodes: Array = []
	for index in count - 1:
		nodes.append({"children": [index + 1]})
	nodes.append({})
	return _glb(
		{"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": nodes}
	)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error(description)
