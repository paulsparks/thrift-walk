extends Node
signal refreshed
signal preview_changed(message: String)
const FRAME := preload("res://scenes/objects/store/product_frame.tscn")
const ROTATION_STEP := PI / 12.0
# Placements are stored in their surface's local space: a node in the
# "display_surface" group with metadata/surface_id and metadata/surface_kind.
# These bounds mirror web/src/lib/market/validation.ts.
const TABLE_HALF_X := 1.8
const TABLE_HALF_Z := 0.7
const TABLE_TOP := 0.9
const WALL_HALF_X := 2.7
const WALL_HALF_Y := 1.1
const WALL_FRONT := 0.06
# How far the camera may be from the spot an item is placed on.
const TABLE_REACH := 2.0
# Picture boards hang above and behind the tables, so frames need more reach.
const WALL_REACH := 3.5
const AIM_REACH := 4.0
# How often the world is fetched from the backend. The game server asks every
# SERVER_POLL_MS and passes any change straight on to its players, so a client
# only asks for itself now and then, in case one of those messages went astray.
const SERVER_POLL_MS := 2000
const CLIENT_POLL_MS := 10000
var placements: Dictionary = {}
# Claimed stalls from the latest snapshot, keyed by stall id (see stall.gd).
# Each is {stallId, storeName, mine, storeId}; a stall that is not listed is
# free. storeId is only set on the player's own stall. On the dedicated server
# every entry also has the holder's userId.
var stalls: Dictionary = {}
var frames: Dictionary[String, ProductFrame] = {}
var revision := -1
var _world: Node
var _polling := false
var _next_poll := 0
var _textures: Dictionary[String, Texture2D] = {}
var _models: Dictionary[String, PackedScene] = {}
var _preview_material: StandardMaterial3D
var _preview_elapsed := 0.0
var _preview_message := ""
var _preview: MeshInstance3D
var _position := Vector3.ZERO
var _surface_id := ""
# World transform of the surface the preview was last placed on.
var _surface_xf := Transform3D.IDENTITY
var _yaw := 0.0
var _valid := false
var _preview_ready := false
var _item: Dictionary = {}
var _pending := false
var _request_id := ""
var _last_command: Dictionary = {}
var _failed_position := Vector3(INF, INF, INF)
var _scale_warned: Dictionary = {}


func _ready() -> void:
	InputMode.cancel_placement.connect(cancel)
	Server.placement_result.connect(_result)


func clear() -> void:
	cancel()
	for frame: ProductFrame in frames.values():
		if is_instance_valid(frame):
			frame.queue_free()
	frames.clear()
	placements.clear()
	stalls.clear()
	_textures.clear()
	_models.clear()
	revision = -1


func _process(_delta: float) -> void:
	var world := get_tree().current_scene
	if world != _world:
		clear()
		_world = world
	if Server.current_world() == null:
		return
	if not _polling and Time.get_ticks_msec() >= _next_poll:
		poll_world()


func _physics_process(delta: float) -> void:
	_preview_elapsed += delta
	if is_instance_valid(_preview) and not _pending and _preview_elapsed >= 1.0 / 30.0:
		_preview_elapsed = 0.0
		_update_preview()


func poll_world() -> void:
	if _polling:
		return
	_polling = true
	_next_poll = (
		Time.get_ticks_msec() + (SERVER_POLL_MS if Server.is_dedicated() else CLIENT_POLL_MS)
	)
	var epoch := Api.generation
	var world := get_tree().current_scene
	var result := await Api.request(
		"/api/market/server/world" if Server.is_dedicated() else "/api/market/world",
		"POST" if Server.is_dedicated() else "GET",
		{},
		Server.is_dedicated()
	)
	if (
		world == get_tree().current_scene
		and epoch == Api.generation
		and (result.status as int) == 200
	):
		if apply_snapshot(result.data as Dictionary) and Server.is_dedicated():
			Server.broadcast_snapshot(result.data as Dictionary)
	_polling = false


## Returns true when the snapshot was newer than the current revision and was applied.
func apply_snapshot(data: Dictionary) -> bool:
	var world := Server.current_world()
	if world == null:
		return false
	if _world != world:
		clear()
		_world = world
	var next := str(data.get("revision", -1)).to_int()
	if next <= revision:
		return false
	revision = next
	var seen: Dictionary = {}
	for entry: Dictionary in data.get("placements", []):
		var id := str(entry.id)
		seen[id] = entry
		if not frames.has(id) or not is_instance_valid(frames[id]):
			var frame := FRAME.instantiate() as ProductFrame
			frame.name = "Frame_" + id
			world.add_child(frame)
			frames[id] = frame
		frames[id].update_data(entry)
	for id: String in frames.keys():
		if not seen.has(id):
			if is_instance_valid(frames[id]):
				frames[id].queue_free()
			frames.erase(id)
	placements = seen
	var claimed: Dictionary = {}
	for claim: Dictionary in data.get("stalls", []):
		claimed[str(claim.stallId)] = claim
	stalls = claimed
	refreshed.emit()
	return true


## The stall this player holds, or {} if they have not claimed one.
func my_stall() -> Dictionary:
	for claim: Dictionary in stalls.values():
		if claim.get("mine", false):
			return claim
	return {}


## Shows the result of this player's own claim or release straight away. The
## next snapshot (which has a newer revision) replaces it with the real state.
func set_my_stall(claim: Dictionary) -> void:
	var previous := str(my_stall().get("stallId", ""))
	if not previous.is_empty():
		stalls.erase(previous)
	if not claim.is_empty():
		var own := claim.duplicate()
		own["mine"] = true
		stalls[str(own.stallId)] = own
	refreshed.emit()


func texture(id: String, thumbnail: bool = false, scan: bool = false) -> Texture2D:
	var key := id + (":scan" if scan else "") + (":thumb" if thumbnail else "")
	if _textures.has(key):
		return _textures[key]
	if id.is_empty():
		return null
	var url := Api.base_url + "/api/media/"
	url += (
		"models/" + id.uri_encode() + "?preview=1"
		if scan
		else id.uri_encode() + ("?thumb=1" if thumbnail else "")
	)
	var body := await _download(url, 10, 10 * 1024 * 1024)
	if body.is_empty():
		return null
	var image := Image.new()
	var error := image.load_png_from_buffer(body) if scan else image.load_webp_from_buffer(body)
	if error != OK:
		return null
	var loaded := ImageTexture.create_from_image(image)
	# Bound the cache; world nodes keep their own texture references.
	if _textures.size() >= 128:
		_textures.clear()
	_textures[key] = loaded
	return loaded


func model(id: String) -> Node3D:
	if _models.has(id):
		return _models[id].instantiate() as Node3D
	if id.is_empty():
		return null
	var body := await _download(
		Api.base_url + "/api/media/models/" + id.uri_encode(), 30, 32 * 1024 * 1024
	)
	if body.is_empty():
		return null
	var loaded := ScanModel.from_glb(body)
	if loaded == null:
		return null
	var packed := PackedScene.new()
	if packed.pack(loaded) == OK:
		if _models.size() >= 16:
			_models.clear()
		_models[id] = packed
	return loaded


## GETs an authenticated media URL. Empty on any failure or if the session
## generation changed while the request was in flight.
func _download(url: String, timeout: float, limit: int) -> PackedByteArray:
	var epoch := Api.generation
	var http := HTTPRequest.new()
	http.timeout = timeout
	http.body_size_limit = limit
	add_child(http)
	http.max_redirects = 0
	if http.request(url, Api.cookie_headers()) != OK:
		http.queue_free()
		return PackedByteArray()
	var result: Array = await http.request_completed
	http.queue_free()
	if (
		epoch != Api.generation
		or (result[0] as int) != HTTPRequest.RESULT_SUCCESS
		or (result[1] as int) != 200
	):
		return PackedByteArray()
	return result[3] as PackedByteArray


func find_surface(surface_id: String) -> Node3D:
	for node: Node in get_tree().get_nodes_in_group("display_surface"):
		if node is Node3D and str(node.get_meta("surface_id", "")) == surface_id:
			return node as Node3D
	return null


func surface_kind(surface: Node) -> String:
	return str(surface.get_meta("surface_kind", "")) if surface else ""


## World transform of a surface's local space (scale removed, so local units are meters).
## Placement bounds are fixed sizes (TABLE_* / WALL_*), so a scaled surface would
## look bigger or smaller than the area items can actually use.
func surface_transform(surface: Node3D) -> Transform3D:
	var xf := surface.global_transform
	if not xf.basis.get_scale().is_equal_approx(Vector3.ONE):
		var id := str(surface.get_meta("surface_id", surface.name))
		if not _scale_warned.has(id):
			_scale_warned[id] = true
			push_warning(
				(
					(
						"Display surface '%s' is scaled; placement ignores scale. Move or rotate "
						+ "display surfaces, but change their size in market.gd and validation.ts."
					)
					% id
				)
			)
	return xf.orthonormalized()


func surface_stall(surface: Node) -> String:
	return str(surface.get_meta("stall_id", "")) if surface else ""


## The closest surface of this kind in the player's own stall, or null if they
## have no stall.
func _nearest_own_surface(kind: String, from: Vector3) -> Node3D:
	var own := str(my_stall().get("stallId", ""))
	if own.is_empty():
		return null
	var nearest: Node3D = null
	for node: Node in get_tree().get_nodes_in_group("display_surface"):
		if not node is Node3D or surface_kind(node) != kind or surface_stall(node) != own:
			continue
		var surface := node as Node3D
		if (
			nearest == null
			or (
				surface.global_position.distance_squared_to(from)
				< nearest.global_position.distance_squared_to(from)
			)
		):
			nearest = surface
	return nearest


func _wanted_kind() -> String:
	return "table" if _item.get("scanJobId") != null else "wall"


## The surface the camera is aimed at if it is the right kind, otherwise the
## last surface used, otherwise the nearest one in the player's own stall.
func _aimed_surface(origin: Vector3, ray: Vector3, player: PlayerController) -> Node3D:
	var kind := _wanted_kind()
	var world := get_tree().current_scene as Node3D
	if world:
		var query := PhysicsRayQueryParameters3D.create(origin, origin + ray * AIM_REACH, 1)
		if player:
			query.exclude = [player.get_rid()]
		var collider := (
			world.get_world_3d().direct_space_state.intersect_ray(query).get("collider") as Node
		)
		if collider and collider.is_in_group("display_surface") and surface_kind(collider) == kind:
			return collider as Node3D
	var current := find_surface(_surface_id)
	if surface_kind(current) == kind:
		return current
	return _nearest_own_surface(kind, origin)


func begin(item: Dictionary) -> void:
	cancel()
	_item = item.duplicate(true)
	var camera := get_viewport().get_camera_3d()
	var first := _nearest_own_surface(
		_wanted_kind(), camera.global_position if camera else Vector3.ZERO
	)
	_surface_id = str(first.get_meta("surface_id")) if first else ""
	_preview = MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = ProductFrame.FRAME_SIZE
	_preview.mesh = mesh
	_preview.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_preview_material = StandardMaterial3D.new()
	_preview_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_preview_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_preview.material_override = _preview_material
	_preview_message = ""
	_preview_ready = item.get("scanJobId") == null
	get_tree().current_scene.add_child(_preview)
	InputMode.set_mode(InputMode.Mode.PLACING)
	if item.get("scanJobId") != null:
		_preview.mesh = null
		preview_changed.emit("Loading model…")
		_preview_model(str(item.scanJobId), _preview)


func _preview_model(id: String, target: MeshInstance3D) -> void:
	var loaded := await model(id)
	if not is_instance_valid(target) or target != _preview:
		if loaded != null:
			loaded.free()
		return
	if loaded == null:
		preview_changed.emit("Model unavailable. %s to return to inventory" % _back_control())
		return
	for mesh: MeshInstance3D in loaded.get_children():
		mesh.material_override = _preview_material
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	target.add_child(loaded)
	_preview_ready = true


func cancel() -> void:
	if is_instance_valid(_preview):
		_preview.queue_free()
	_preview = null
	_valid = false
	_yaw = 0.0
	_position = Vector3.ZERO
	_surface_xf = Transform3D.IDENTITY
	_preview_ready = false
	_item.clear()
	_failed_position = Vector3(INF, INF, INF)
	_pending = false
	_request_id = ""
	_last_command.clear()


# Geometry validation deliberately reports each distinct failure to the player.
# gdlint: disable=max-returns
func validate_position(
	pos: Vector3,
	origin: Vector3,
	player: PlayerController = null,
	check_overlap: bool = true,
	surface_id: String = "",
	yaw: float = 0.0
) -> String:
	# pos and yaw are in the surface's local space; origin is in world space.
	var surface := find_surface(surface_id)
	var kind := surface_kind(surface)
	var table := kind == "table"
	if not table and kind != "wall":
		return "Choose a display surface"
	if not pos.is_finite():
		return "Invalid item position"
	if not is_finite(yaw) or absf(yaw) > PI + 0.00001 or (not table and yaw != 0.0):
		return "Invalid item rotation"
	var half := footprint_half(yaw)
	if table:
		if (
			absf(pos.x) > TABLE_HALF_X - half
			or absf(pos.z) > TABLE_HALF_Z - half + 0.00001
			or absf(pos.y - TABLE_TOP) > 0.001
		):
			return "Keep the model on the table"
	elif (
		absf(pos.x) > WALL_HALF_X + 0.00001
		or absf(pos.y) > WALL_HALF_Y + 0.00001
		or absf(pos.z - WALL_FRONT) > 0.001
	):
		return "Keep the frame inside the display wall"
	var second := pos.z if table else pos.y
	if (
		absf(pos.x * 10 - roundf(pos.x * 10)) > 0.001
		or absf(second * 10 - roundf(second * 10)) > 0.001
	):
		return "Choose a display surface"
	var xf := surface_transform(surface)
	var world_pos := xf * pos
	if origin.distance_to(world_pos) > (TABLE_REACH if table else WALL_REACH):
		return "Move closer to the table" if table else "Move closer to the display wall"
	var local_origin := xf.affine_inverse() * origin
	if (table and local_origin.y <= pos.y) or (not table and local_origin.z <= pos.z):
		return "Aim at the tabletop" if table else "Use the front of the display wall"
	var world := get_tree().current_scene as Node3D
	if world == null:
		return "World unavailable"
	var inward := xf.basis * (Vector3(0, 0.06, 0) if table else Vector3(0, 0, 0.15))
	var query := PhysicsRayQueryParameters3D.create(origin, world_pos - inward, 1)
	if player:
		query.exclude = [player.get_rid()]
	var hit := world.get_world_3d().direct_space_state.intersect_ray(query)
	var collider := hit.get("collider") as Node
	if (
		collider == null
		or not collider.is_in_group("display_surface")
		or str(collider.get_meta("surface_id", "")) != surface_id
	):
		return "Aim at a table" if table else "Choose a display wall"
	for entry: Dictionary in placements.values():
		var delta_second := (
			absf((entry.z as float) - pos.z) if table else absf((entry.y as float) - pos.y)
		)
		var other_yaw := entry.get("yaw", 0.0) as float
		var separation := half + footprint_half(other_yaw) + 0.01
		if (
			check_overlap
			and str(entry.get("surfaceId", "")) == surface_id
			and absf((entry.x as float) - pos.x) < (separation if table else 0.61)
			and delta_second < (separation if table else 0.81)
		):
			return "That space is occupied"
	return ""


## Why the item being placed may not go on this surface, or "" if it may. The
## backend enforces the same rules; this only saves the player a round trip.
func _stall_problem(surface: Node3D) -> String:
	var own := my_stall()
	if own.is_empty():
		return "Claim a stall before placing items"
	if surface_stall(surface) != str(own.stallId):
		return "Place items in your own stall"
	if str(_item.get("storeId", "")) != str(own.get("storeId", "")):
		return "Your stall is showing a different store"
	return ""


## Half the axis-aligned width of a 0.6 m square footprint rotated by yaw.
func footprint_half(yaw: float) -> float:
	return 0.3 * (absf(cos(yaw)) + absf(sin(yaw)))


func _update_preview() -> void:
	if not _preview_ready:
		return
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	var origin := camera.global_position
	var ray := -camera.global_basis.z
	var player := camera.get_parent() as PlayerController
	var table := _wanted_kind() == "table"
	var surface := _aimed_surface(origin, ray, player)
	if surface == null:
		_valid = false
		var missing := "Aim at a table" if table else "Choose a display wall"
		if missing != _preview_message:
			_preview_message = missing
			preview_changed.emit(missing)
		return
	var surface_id := str(surface.get_meta("surface_id"))
	# Intersect the aim ray with the surface plane in the surface's local space.
	var xf := surface_transform(surface)
	var inverse := xf.affine_inverse()
	var local_origin := inverse * origin
	var local_ray := inverse.basis * ray
	var distance := -1.0
	if table and absf(local_ray.y) > 0.001:
		distance = (TABLE_TOP - local_origin.y) / local_ray.y
	elif not table and absf(local_ray.z) > 0.001:
		distance = (WALL_FRONT - local_origin.z) / local_ray.z
	var pos := local_origin + local_ray * maxf(distance, 0.0)
	pos = (
		Vector3(snappedf(pos.x, 0.1), TABLE_TOP, snappedf(pos.z, 0.1))
		if table
		else Vector3(snappedf(pos.x, 0.1), snappedf(pos.y, 0.1), WALL_FRONT)
	)
	if pos == _failed_position and surface_id == _surface_id:
		return
	_failed_position = Vector3(INF, INF, INF)
	_surface_id = surface_id
	var reason := _stall_problem(surface)
	if reason.is_empty():
		reason = (
			validate_position(pos, origin, player, true, _surface_id, _yaw)
			if distance > 0
			else ("Aim at a table" if table else "Choose a display wall")
		)
	_valid = reason.is_empty()
	_position = pos
	_surface_xf = xf
	_preview.global_transform = xf * Transform3D(Basis(Vector3.UP, _yaw), pos)
	var color := Color(0.0, 0.659, 0.588, 0.55) if _valid else Color(1.0, 0.294, 0.294, 0.55)
	if _preview_material.albedo_color != color:
		_preview_material.albedo_color = color
	var message := "Click to aim"
	if InputMode.touch:
		message = ("Tap Place · Turn to rotate" if table else "Tap Place") if _valid else reason
	elif InputMode.pointer_captured():
		message = (
			("Click to place · Scroll to rotate" if table else "Click to place")
			if _valid
			else reason
		)
	if message != _preview_message:
		_preview_message = message
		preview_changed.emit(message)


func _unhandled_input(event: InputEvent) -> void:
	if InputMode.mode != InputMode.Mode.PLACING or not event is InputEventMouseButton:
		return
	var mouse := event as InputEventMouseButton
	if not mouse.pressed:
		return
	if mouse.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		if rotate_preview(1.0 if mouse.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0):
			get_viewport().set_input_as_handled()
	elif mouse.button_index == MOUSE_BUTTON_LEFT:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and not InputMode.touch:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			get_viewport().set_input_as_handled()
			return
		confirm_placement()


## What the player uses to leave placement: a key, or a touch button.
func _back_control() -> String:
	return "Cancel" if InputMode.touch else "Esc"


## Whether the item being placed can be turned (models can, pictures cannot).
func preview_rotates() -> bool:
	return InputMode.mode == InputMode.Mode.PLACING and _wanted_kind() == "table"


## Turns the model being placed by one step, clockwise for a positive
## `direction`. Returns false if there is nothing to turn.
func rotate_preview(direction: float) -> bool:
	if not preview_rotates() or not _preview_ready or _pending:
		return false
	_yaw = wrapf(_yaw + signf(direction) * ROTATION_STEP, -PI, PI)
	_preview.global_transform = _surface_xf * Transform3D(Basis(Vector3.UP, _yaw), _position)
	_failed_position = Vector3(INF, INF, INF)
	_update_preview()
	return true


## Puts the item where the preview shows it, if that spot is allowed.
func confirm_placement() -> void:
	if InputMode.mode != InputMode.Mode.PLACING or _pending:
		return
	if not _valid or _surface_id.is_empty():
		return
	_pending = true
	_request_id = Api.request_id()
	_last_command = {
		"op": "place",
		"requestId": _request_id,
		"itemId": _item.id,
		"x": _position.x,
		"y": _position.y,
		"z": _position.z,
		"surfaceId": _surface_id,
		"yaw": _yaw
	}
	Server.submit_placement(_last_command)
	preview_changed.emit("Saving…")
	_retry_pending(_request_id)


func _retry_pending(id: String) -> void:
	await get_tree().create_timer(15).timeout
	if _pending and id == _request_id:
		preview_changed.emit(
			"Connection interrupted. Reconciling… %s to return to inventory" % _back_control()
		)
		poll_world()
		Server.submit_placement(_last_command)
		_retry_pending(id)


func _result(result: Dictionary) -> void:
	if not is_instance_valid(_preview) or not _pending or result.get("requestId") != _request_id:
		return
	if (result.status as int) == 0 or (result.status as int) >= 500:
		# The commit may have succeeded. Keep the exact command pending; its
		# existing retry timer reconciles and reuses the same idempotency key.
		preview_changed.emit(
			"Connection interrupted. Reconciling… %s to return to inventory" % _back_control()
		)
		poll_world()
		return
	_pending = false
	if (result.status as int) == 200:
		cancel()
		poll_world()
		InputMode.set_mode(InputMode.Mode.PLAYING)
	else:
		preview_changed.emit(Api.message(result))
		# Preserve the error until the user deliberately chooses a new position.
		_valid = false
		_failed_position = _position
		if str((result.data as Dictionary).get("code", "")) == "ALREADY_PLACED":
			cancel()
			InputMode.set_mode(InputMode.Mode.STORE)
			InputMode.store_requested.emit()
