extends Node
signal refreshed
signal preview_changed(message: String)
# A media download finished, so one that is waiting may start.
signal download_finished
# A picture or model download ended, so anyone waiting for the same one may
# look in the cache (see _take_turn).
signal media_settled
# How a media download went (see _download).
enum Fetch { OK, TEMPORARY, PERMANENT, CANCELLED }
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
# SERVER_POLL_MS and tells its players the new revision whenever it changes
# (Server.world_changed); each player then fetches the world over HTTP. A
# client also asks now and then on its own, in case one of those messages went
# astray, and sooner after a fetch that failed: it may have been for a change.
const SERVER_POLL_MS := 2000
const CLIENT_POLL_MS := 60000
const CLIENT_RETRY_MS := 10000
# Every player hears of a change at the same moment. Each waits a random time
# up to this long before fetching, so they do not all reach the backend at once.
const CHANGE_SPREAD_MS := 800
# Longest side of a picture on a frame. A frame is about half a meter wide, so
# this is plenty; a phone photo at full size would take tens of MB per frame.
# The backend keeps a copy of each picture at this size (FRAME_PIXELS in
# web/src/lib/market/media.ts); older pictures without one are shrunk here.
const MAX_TEXTURE_SIZE := 1024
# The same for a small picture (the arcade screens in the lobby).
const SMALL_TEXTURE_SIZE := 120
# Media downloads running at once. The rest wait their turn, and a download's
# time limit only starts when it does. Thumbnails do not wait.
const MAX_DOWNLOADS := 4
# The most a download takes in per frame. The engine's own limit (64 KiB) would
# hold a model back for ten frames after all of it has arrived.
const DOWNLOAD_CHUNK := 1024 * 1024
# Pictures and models are decoded on the main thread. Once this much of a frame
# has gone into it, the next one waits for the next frame.
const DECODE_US := 4000
# Time limits for the first try. Each try after a failure gets one more of
# these, so a big file on a slow line can still arrive.
const IMAGE_TIMEOUT := 30.0
const MODEL_TIMEOUT := 30.0
# After this many failed downloads of the same picture or model, the mall's
# frames stop asking for it (see gave_up). One that can never work (refused,
# missing, too big, or not a picture or model the game can read) counts as all
# of them at once.
const MAX_ATTEMPTS := 4
var placements: Dictionary = {}
# Claimed stalls from the latest snapshot, keyed by stall id (see stall.gd).
# Each is {stallId, storeName, mine, storeId}; a stall that is not listed is
# free. storeId is only set on the player's own stall. On the dedicated server
# every entry also has the holder's userId.
var stalls: Dictionary = {}
var frames: Dictionary[String, ProductFrame] = {}
var revision := -1
# Whose view of the world this is: the account the last snapshot was made for,
# or "" (the dedicated server's names nobody).
var _viewer := ""
var _world: Node
var _polling := false
# Something asked for the world while a fetch was under way, and that fetch may
# have been answered before the change: fetch once more when it ends.
var _poll_again := false
# The newest revision the game server has announced that this client has not
# fetched yet, or -1.
var _wanted_revision := -1
var _change_pending := false
var _next_poll := 0
# Dedicated server: why the last read of the world failed, or "" if it worked.
var _read_problem := ""
var _downloads := 0
# The last frame in which media was decoded, and how long that took so far.
var _decode_frame := -1
var _decode_us := 0
var _textures: Dictionary[String, Texture2D] = {}
var _models: Dictionary[String, PackedScene] = {}
# Failed downloads by media key (see _media_key): how many in a row, or
# MAX_ATTEMPTS once one can never work.
var _failures: Dictionary[String, int] = {}
# Media being downloaded now, by key. Anyone else asking for it waits for that
# download instead of starting their own.
var _loading: Dictionary[String, bool] = {}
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
	_failures.clear()
	revision = -1
	_viewer = ""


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
		_poll_again = true
		return
	_polling = true
	_next_poll = (
		Time.get_ticks_msec() + (SERVER_POLL_MS if Server.is_dedicated() else CLIENT_RETRY_MS)
	)
	var epoch := Api.generation
	var world := get_tree().current_scene
	# If the world is still at the revision named here, the backend answers with
	# that alone. A player's view also names their account, as it is only theirs.
	var asked := revision
	var path := "/api/market/world"
	var body: Dictionary = {}
	if Server.is_dedicated():
		path = "/api/market/server/world"
		if asked >= 0:
			body = {"revision": str(asked)}
	elif asked >= 0 and not _viewer.is_empty():
		path += "?revision=%d&viewer=%s" % [asked, _viewer.uri_encode()]
	var result := await Api.request(
		path, "POST" if Server.is_dedicated() else "GET", body, Server.is_dedicated()
	)
	if Server.is_dedicated():
		_log_read(result)
	if (
		world == get_tree().current_scene
		and epoch == Api.generation
		and (result.status as int) == 200
	):
		if not Server.is_dedicated():
			_next_poll = Time.get_ticks_msec() + CLIENT_POLL_MS
		# These fetches never overlap, so this is the newest world there is.
		if apply_snapshot(result.data as Dictionary, true) and Server.is_dedicated():
			Server.broadcast_world_changed(revision)
		elif asked != revision and not _is_snapshot(result.data as Dictionary):
			# "Still at that revision", but that world has been cleared since.
			_poll_again = true
	_polling = false
	# Fetch once more if a change may have been missed. The flags are cleared
	# first, so a backend that is down is not asked again and again.
	var again := _poll_again or (_wanted_revision >= 0 and _wanted_revision != revision)
	_poll_again = false
	_wanted_revision = -1
	if again:
		poll_world()


## Dedicated server: says in its log when it can no longer read the world, and
## when it can again. It asks every SERVER_POLL_MS, so only a change is logged.
func _log_read(result: Dictionary) -> void:
	var problem := ""
	if (result.status as int) != 200:
		problem = str(result.get("reason", "HTTP %d, %s" % [result.status, Api.message(result)]))
	elif not (result.data as Dictionary).has("revision"):
		problem = "the answer makes no sense"
	if problem == _read_problem:
		return
	_read_problem = problem
	if problem.is_empty():
		print("Market: the items and stalls can be read again.")
	else:
		push_error(
			(
				(
					"Market: can't read the items and stalls from the web app: %s. Until this works, "
					+ "players see changes late, and absent players may keep their stalls."
				)
				% problem
			)
		)


## The game server says the world is now at revision `next`. Fetches it, unless
## this client has it already, after a short random wait (CHANGE_SPREAD_MS).
## A revision below this client's is fetched too: the backend's count went back
## (a database restored from a backup, say), and the world with it.
func world_changed(next: int) -> void:
	if next == revision:
		return
	# The game server announces in order, so the last announcement is the newest.
	_wanted_revision = next
	if _change_pending:
		return
	_change_pending = true
	var epoch := Api.generation
	var world := Server.current_world()
	await get_tree().create_timer(randf() * CHANGE_SPREAD_MS / 1000.0).timeout
	_change_pending = false
	var target := _wanted_revision if _wanted_revision >= 0 else next
	if epoch != Api.generation or world == null or world != Server.current_world():
		return
	if target == revision:
		return
	if _polling:
		# The fetch under way fetches again when it ends if it falls short.
		_wanted_revision = target
	else:
		poll_world()


## Whether the backend's answer holds the world, not just its revision.
static func _is_snapshot(data: Dictionary) -> bool:
	return data.has("placements")


## Returns true when the snapshot was newer than the current revision and was
## applied. With `latest`, the caller knows no newer snapshot has been applied
## (poll_world's fetches never overlap), so one with a lower revision is applied
## too: the backend's count went back, after a restore from a backup, say. Left
## out, the mall would ignore every change until the count passed the old one.
func apply_snapshot(data: Dictionary, latest: bool = false) -> bool:
	var world := Server.current_world()
	if world == null:
		return false
	if _world != world:
		clear()
		_world = world
	var next := str(data.get("revision", -1)).to_int()
	if next < 0 or next == revision or (next < revision and not latest):
		return false
	if not _is_snapshot(data):
		return false
	revision = next
	_viewer = str(data.get("accountId", ""))
	var seen: Dictionary = {}
	for entry: Dictionary in data.get("placements", []):
		var id := str(entry.id)
		seen[id] = ChatFilter.tidy_entry(entry)
		if not frames.has(id) or not is_instance_valid(frames[id]):
			var frame := FRAME.instantiate() as ProductFrame
			frame.name = "Frame_" + id
			world.add_child(frame)
			frames[id] = frame
		# Most changes are to one item, and the rest of the world comes along.
		if frames[id].data != entry:
			frames[id].update_data(entry)
	for id: String in frames.keys():
		if not seen.has(id):
			if is_instance_valid(frames[id]):
				frames[id].queue_free()
			frames.erase(id)
	placements = seen
	var claimed: Dictionary = {}
	for claim: Dictionary in data.get("stalls", []):
		claimed[str(claim.stallId)] = ChatFilter.tidy_entry(claim)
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
		var own := ChatFilter.tidy_entry(claim.duplicate())
		own["mine"] = true
		stalls[str(own.stallId)] = own
	refreshed.emit()


## An item's picture: its photo, or the preview of its model with `scan`. A
## `small` one is cut to what is in the picture and is SMALL_TEXTURE_SIZE at
## most; it waits its turn like a full-size one.
func texture(
	id: String, thumbnail: bool = false, scan: bool = false, small: bool = false
) -> Texture2D:
	thumbnail = thumbnail or small
	var key := id + (":scan" if scan else "") + (":thumb" if thumbnail else "")
	key += ":small" if small else ""
	if _textures.has(key):
		return _textures[key]
	if id.is_empty():
		return null
	if not await _take_turn(key):
		return _textures.get(key)
	var url := Api.base_url + "/api/media/"
	url += (
		"models/" + id.uri_encode() + "?preview=1"
		if scan
		else id.uri_encode() + ("?thumb=1" if thumbnail else "?frame=1")
	)
	var fetched := await _download(
		url, _timeout(IMAGE_TIMEOUT, key), 10 * 1024 * 1024, small or not thumbnail
	)
	var outcome: Fetch = fetched.outcome
	var loaded: Texture2D = null
	if outcome == Fetch.OK:
		var from := Time.get_ticks_usec()
		loaded = picture_texture(fetched.body as PackedByteArray, scan, small)
		_decoded_since(from)
		if loaded == null:
			outcome = Fetch.PERMANENT
		else:
			# Bound the cache; world nodes keep their own texture references.
			if _textures.size() >= 64:
				_textures.clear()
			_textures[key] = loaded
	_settle(key, outcome)
	return loaded


## Whether the mall's frames have stopped asking for this scan's model, or this
## full-size picture: its downloads failed MAX_ATTEMPTS times in a row, or it
## can never work. Forgotten when the world is cleared.
func gave_up(id: String, is_model: bool) -> bool:
	return (_failures.get(_model_key(id) if is_model else id, 0) as int) >= MAX_ATTEMPTS


## A downloaded picture (WebP, or PNG if `png`) as a texture at most
## MAX_TEXTURE_SIZE on its longest side, with mipmaps for viewing from afar.
## A `small` one loses its empty margins first, and is SMALL_TEXTURE_SIZE at
## most. Null if it does not decode.
static func picture_texture(
	body: PackedByteArray, png: bool = false, small: bool = false
) -> Texture2D:
	var image := Image.new()
	var error := image.load_png_from_buffer(body) if png else image.load_webp_from_buffer(body)
	if error != OK or image.is_empty():
		return null
	var limit := SMALL_TEXTURE_SIZE if small else MAX_TEXTURE_SIZE
	if small:
		var used := image.get_used_rect()
		if used.has_area() and used.size != image.get_size():
			image = image.get_region(used)
		# Clear pixels are black: keep that out of the edges when shrinking.
		if image.detect_alpha() != Image.ALPHA_NONE:
			image.fix_alpha_edges()
	if maxi(image.get_width(), image.get_height()) > limit:
		# Halve first: one big resampling step would skip most of the pixels.
		# (A picture one pixel wide or high can't be halved, and stays as it is.)
		while (
			maxi(image.get_width(), image.get_height()) >= limit * 2
			and mini(image.get_width(), image.get_height()) > 1
		):
			image.shrink_x2()
		var factor := float(limit) / maxi(image.get_width(), image.get_height())
		# Down to two thirds or less, bilinear is the closer one, and much faster.
		image.resize(
			maxi(1, roundi(image.get_width() * factor)),
			maxi(1, roundi(image.get_height() * factor)),
			Image.INTERPOLATE_BILINEAR if factor < 0.7 else Image.INTERPOLATE_CUBIC
		)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)


## A finished scan's model, ready to instantiate, or null if it is unavailable.
## A scene rather than a node: whoever asked may be gone by the time the
## download ends, and a node that nobody takes is never freed.
func model_scene(id: String) -> PackedScene:
	if _models.has(id):
		return _models[id]
	if id.is_empty():
		return null
	var key := _model_key(id)
	if not await _take_turn(key):
		return _models.get(id)
	var fetched := await _download(
		Api.base_url + "/api/media/models/" + id.uri_encode(),
		_timeout(MODEL_TIMEOUT, key),
		32 * 1024 * 1024
	)
	var outcome: Fetch = fetched.outcome
	var packed: PackedScene = null
	if outcome == Fetch.OK:
		var from := Time.get_ticks_usec()
		packed = _pack_model(fetched.body as PackedByteArray)
		_decoded_since(from)
		if packed == null:
			outcome = Fetch.PERMANENT
		else:
			if _models.size() >= 16:
				_models.clear()
			_models[id] = packed
	_settle(key, outcome)
	return packed


static func _pack_model(body: PackedByteArray) -> PackedScene:
	var loaded := ScanModel.from_glb(body)
	if loaded == null:
		return null
	var packed := PackedScene.new()
	var error := packed.pack(loaded)
	loaded.free()
	return packed if error == OK else null


static func _model_key(id: String) -> String:
	return "model:" + id


## Whether this caller should download `key` itself. If someone else is already
## downloading it, waits for them and says no: what they got, if anything, is
## in the cache by then.
func _take_turn(key: String) -> bool:
	if not _loading.has(key):
		_loading[key] = true
		return true
	while _loading.has(key):
		await media_settled
	return false


## Notes how a download of `key` went, and lets anyone waiting for it go on.
func _settle(key: String, outcome: Fetch) -> void:
	_loading.erase(key)
	match outcome:
		Fetch.OK:
			_failures.erase(key)
		Fetch.TEMPORARY:
			_failures[key] = (_failures.get(key, 0) as int) + 1
		Fetch.PERMANENT:
			_failures[key] = MAX_ATTEMPTS
	media_settled.emit()


## The time limit for the next download of `key`: one more `base` for each
## time it has failed, as a big file on a slow line needs longer.
func _timeout(base: float, key: String) -> float:
	return base * (1 + mini(_failures.get(key, 0) as int, MAX_ATTEMPTS - 1))


## A new copy of a scan's model, or null. Only for callers that are never freed
## while they wait (see model_scene).
func model(id: String) -> Node3D:
	var packed := await model_scene(id)
	return packed.instantiate() as Node3D if packed != null else null


## GETs an authenticated media URL: {outcome: Fetch, body}. The body is empty
## unless the outcome is OK. CANCELLED if the session generation changed while
## the request was in flight. A `queued` download waits while MAX_DOWNLOADS
## others are running.
func _download(url: String, timeout: float, limit: int, queued: bool = true) -> Dictionary:
	var epoch := Api.generation
	var empty := PackedByteArray()
	if queued:
		while _downloads >= MAX_DOWNLOADS:
			await download_finished
			if epoch != Api.generation:
				return {"outcome": Fetch.CANCELLED, "body": empty}
		_downloads += 1
	var http := HTTPRequest.new()
	http.timeout = timeout
	http.body_size_limit = limit
	http.download_chunk_size = DOWNLOAD_CHUNK
	add_child(http)
	http.max_redirects = 0
	var result: Array = [HTTPRequest.RESULT_CANT_CONNECT, 0, [], PackedByteArray()]
	if http.request(url, Api.cookie_headers()) == OK:
		result = await http.request_completed
	http.queue_free()
	if queued:
		_downloads -= 1
		# Deferred, so a waiting download never starts inside this one's call.
		download_finished.emit.call_deferred()
	if (result[0] as int) == HTTPRequest.RESULT_SUCCESS:
		await _decode_turn()
	if epoch != Api.generation:
		return {"outcome": Fetch.CANCELLED, "body": empty}
	var outcome := _outcome(result[0] as int, result[1] as int)
	return {"outcome": outcome, "body": result[3] if outcome == Fetch.OK else empty}


## Waits for a frame with time left to decode something (DECODE_US), so that
## downloads that end together don't hold up one frame between them.
func _decode_turn() -> void:
	while _decode_frame == Engine.get_process_frames() and _decode_us >= DECODE_US:
		await get_tree().process_frame


## Notes that something was decoded, starting at `from` (microseconds).
func _decoded_since(from: int) -> void:
	if _decode_frame != Engine.get_process_frames():
		_decode_frame = Engine.get_process_frames()
		_decode_us = 0
	_decode_us += Time.get_ticks_usec() - from


## Whether a download that ended with this HTTPRequest result and HTTP status
## worked, may work if tried again, or never will. A time limit or a dropped
## connection is worth another try; a refusal, a missing file or one over the
## size limit is not. 401 and 408 and 429 say to come back later.
static func _outcome(result: int, status: int) -> Fetch:
	var outcome := Fetch.TEMPORARY
	if result == HTTPRequest.RESULT_BODY_SIZE_LIMIT_EXCEEDED:
		outcome = Fetch.PERMANENT
	elif result != HTTPRequest.RESULT_SUCCESS:
		outcome = Fetch.TEMPORARY
	elif status == 200:
		outcome = Fetch.OK
	elif status >= 400 and status < 500 and status not in [401, 408, 429]:
		outcome = Fetch.PERMANENT
	return outcome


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
		_say("Loading model…")
		_preview_model(str(item.scanJobId), _preview)


func _preview_model(id: String, target: MeshInstance3D) -> void:
	var loaded := await model(id)
	if not is_instance_valid(target) or target != _preview:
		if loaded != null:
			loaded.free()
		return
	if loaded == null:
		_say("Model unavailable. %s to return to inventory" % _back_control())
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
	var half := _footprint_half(yaw)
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
		var separation := half + _footprint_half(other_yaw) + 0.01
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
func _footprint_half(yaw: float) -> float:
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
			_say(missing)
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
		_say(message)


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


## Shows `message` under the placement preview. Every hint goes through here:
## _update_preview only speaks when its hint differs from the last one shown.
func _say(message: String) -> void:
	_preview_message = message
	preview_changed.emit(message)


## What the player uses to leave placement: a key, or a touch button.
func _back_control() -> String:
	return "Cancel" if InputMode.touch else "Esc"


## Whether the item being placed can be turned (models can, pictures cannot).
func preview_rotates() -> bool:
	return InputMode.mode == InputMode.Mode.PLACING and _wanted_kind() == "table"


## Turns the model being placed by one step, counterclockwise seen from above
## for a positive `direction` (its front swings to the right of a player
## facing it). Unturned, a model's front (+Z) faces the way its table does.
## Returns false if there is nothing to turn.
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
	_say("Saving…")
	_retry_pending(_request_id)


func _retry_pending(id: String) -> void:
	await get_tree().create_timer(15).timeout
	if _pending and id == _request_id:
		_say("Connection interrupted. Reconciling… %s to return to inventory" % _back_control())
		poll_world()
		Server.submit_placement(_last_command)
		_retry_pending(id)


func _result(result: Dictionary) -> void:
	if not is_instance_valid(_preview) or not _pending or result.get("requestId") != _request_id:
		return
	if (result.status as int) == 0 or (result.status as int) >= 500:
		# The commit may have succeeded. Keep the exact command pending; its
		# existing retry timer reconciles and reuses the same idempotency key.
		_say("Connection interrupted. Reconciling… %s to return to inventory" % _back_control())
		poll_world()
		return
	_pending = false
	if (result.status as int) == 200:
		cancel()
		poll_world()
		InputMode.set_mode(InputMode.Mode.PLAYING)
	else:
		_say(Api.message(result))
		# Preserve the error until the user deliberately chooses a new position.
		_valid = false
		_failed_position = _position
		if str((result.data as Dictionary).get("code", "")) == "ALREADY_PLACED":
			cancel()
			InputMode.set_mode(InputMode.Mode.STORE)
			InputMode.store_requested.emit()
