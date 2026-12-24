extends Node3D
## No real backend needed: a small stand-in here serves pictures and models, to
## check how the mall downloads item media (Market.texture, Market.model_scene
## and ProductFrame). Uses port 18295, or MEDIA_TEST_PORT.
const FRAME := preload("res://scenes/objects/store/product_frame.tscn")
const QUEUED_FRAMES := 8
var _failed := false
var _backend: TCPServer
# Requests the stand-in is answering right now, and the most at once.
var _open := 0
var _most_open := 0
# Requests seen, by path, and the query of the last one for each path.
var _requests: Dictionary = {}
var _queries: Dictionary = {}
# The world the stand-in serves, and whose view of it. Like the backend, it
# answers with the revision alone to someone who has that world already.
var _world_revision := 5
var _world_viewer := "ann"
var _worlds_sent := 0
# Clears the client's world while the stand-in is answering, once.
var _clear_meanwhile := false
# The stand-in keeps the "held" model to itself while this is true.
var _hold_model := true
# The same for the "shared" model.
var _hold_shared := true
var _small_picture: PackedByteArray
var _big_picture: PackedByteArray
var _model: PackedByteArray


func _ready() -> void:
	Market.set_process(false)
	await get_tree().process_frame
	_make_fixtures()
	var base_url := Api.base_url
	var port := int(OS.get_environment("MEDIA_TEST_PORT"))
	if port == 0:
		port = 18295
	_backend = TCPServer.new()
	check(_backend.listen(port, "127.0.0.1") == OK, "the stand-in backend starts")
	Api.base_url = "http://127.0.0.1:%d" % port
	_serve()
	await _check_big_picture()
	await _check_queue()
	await _check_retry()
	await _check_freed_frame()
	await _check_give_up()
	await _check_shared()
	await _check_decode_turns()
	await _check_unchanged_world()
	_check_read_log()
	Market.clear()
	_backend.stop()
	_backend = null
	Api.base_url = base_url
	await get_tree().process_frame
	print("MEDIA_SMOKE_PASS" if not _failed else "MEDIA_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("MEDIA_SMOKE_FAIL: " + description)


func _make_fixtures() -> void:
	var small := Image.create(64, 48, false, Image.FORMAT_RGB8)
	small.fill(Color(0.8, 0.4, 0.2))
	_small_picture = small.save_webp_to_buffer()
	# A phone photo's size.
	var big := Image.create(4032, 3024, false, Image.FORMAT_RGB8)
	big.fill(Color(0.2, 0.4, 0.8))
	_big_picture = big.save_webp_to_buffer(true, 0.5)
	var source := Node3D.new()
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	source.add_child(mesh)
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	check(document.append_from_scene(source, state) == OK, "model fixture")
	_model = document.generate_buffer(state)
	source.free()


## A full-size photo is drawn from a texture no bigger than a frame needs.
func _check_big_picture() -> void:
	var texture := await Market.texture("big")
	check(texture != null, "a big picture loads")
	if texture == null:
		return
	check(
		texture.get_width() == Market.MAX_TEXTURE_SIZE and texture.get_height() == 768,
		"it is shrunk to %d pixels, keeping its shape" % Market.MAX_TEXTURE_SIZE
	)
	check(texture.get_image().has_mipmaps(), "with mipmaps for viewing from afar")
	check(str(_queries["/api/media/big"]) == "frame=1", "the copy made for frames is asked for")
	await Market.texture("slow-list", true)
	check(str(_queries["/api/media/slow-list"]) == "thumb=1", "and the small one for lists")
	var thumbnail := Market.picture_texture(_small_picture)
	check(thumbnail != null and thumbnail.get_width() == 64, "a small picture keeps its size")
	# A scan's preview: the item in the middle of a big clear picture.
	var preview := Image.create(800, 800, false, Image.FORMAT_RGBA8)
	preview.fill_rect(Rect2i(200, 100, 300, 600), Color(0.3, 0.2, 0.1))
	var cut := Market.picture_texture(preview.save_png_to_buffer(), true, true)
	check(cut != null and cut.get_size() == Vector2(60, 120), "a small one is cut to the item")
	# A thumbnail that is one pixel tall once hung the game: it cannot be halved
	# any further, so the shrinking loop never ended.
	var thin := Image.create(256, 256, false, Image.FORMAT_RGBA8)
	for x in 256:
		thin.set_pixel(x, 0, Color(0.9, 0.2, 0.2))
	var began := Time.get_ticks_msec()
	var line := Market.picture_texture(thin.save_png_to_buffer(), true, true)
	check(Time.get_ticks_msec() - began < 2000, "a one-pixel-tall thumbnail does not hang")
	check(
		line != null and line.get_width() <= Market.SMALL_TEXTURE_SIZE,
		"and becomes a small texture"
	)


## Pictures download a few at a time, and every one arrives.
func _check_queue() -> void:
	_most_open = 0
	var frames: Array[ProductFrame] = []
	for index in QUEUED_FRAMES:
		frames.append(_frame({"id": "queued-%d" % index, "imageAssetId": "slow-%d" % index}))
	await _until_ms(func() -> bool: return frames.all(_has_picture), 15000)
	check(frames.all(_has_picture), "every queued picture arrives")
	check(_most_open > 1, "pictures download side by side")
	check(_most_open <= Market.MAX_DOWNLOADS, "but no more than MAX_DOWNLOADS at once")
	for frame in frames:
		frame.free()


## A picture that fails to download is tried again.
func _check_retry() -> void:
	var frame := _frame({"id": "flaky", "imageAssetId": "flaky"})
	await _until_ms(func() -> bool: return _has_picture(frame), 10000)
	check(_has_picture(frame), "a picture that failed once arrives later")
	check((_requests.get("/api/media/flaky", 0) as int) == 2, "after one more try")
	frame.free()


## A frame removed while its model downloads leaves nothing behind.
func _check_freed_frame() -> void:
	var before := Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)
	var frame := _frame({"id": "held", "imageAssetId": null, "scanJobId": "held"})
	await _until_ms(func() -> bool: return _requests.has("/api/media/models/held"), 5000)
	frame.free()
	_hold_model = false
	await _until_ms(func() -> bool: return Market._models.has("held"), 5000)
	check(Market._models.has("held"), "the model arrives after its frame is gone")
	await get_tree().process_frame
	await get_tree().process_frame
	check(
		Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT) == before,
		"and is not left lying around"
	)


## A model or picture that can never arrive is asked for once; one that keeps
## failing is asked for MAX_ATTEMPTS times. After that the frames stop asking.
func _check_give_up() -> void:
	for id: String in ["broken", "missing"]:
		check(await Market.model_scene(id) == null, "the %s model does not load" % id)
		check(Market.gave_up(id, true), "the %s model is given up at once" % id)
		var frame := _frame({"id": "frame-" + id, "scanJobId": id})
		await get_tree().process_frame
		check(_shows_unavailable(frame), "a frame says the %s model is unavailable" % id)
		frame.free()
		check(
			(_requests.get("/api/media/models/" + id, 0) as int) == 1,
			"and the %s model is downloaded only once" % id
		)
	for attempt in Market.MAX_ATTEMPTS:
		check(not Market.gave_up("down", true), "a failing model is tried again")
		await Market.model_scene("down")
	check(Market.gave_up("down", true), "until it has failed MAX_ATTEMPTS times")
	check(
		(_requests.get("/api/media/models/down", 0) as int) == Market.MAX_ATTEMPTS,
		"one download each time"
	)
	# A frame waits RETRY_FIRST_S at most a quarter longer before trying again.
	var frame := _frame({"id": "frame-missing-picture", "imageAssetId": "missing-picture"})
	await _until_ms(func() -> bool: return _requests.has("/api/media/missing-picture"), 5000)
	await get_tree().create_timer(ProductFrame.RETRY_FIRST_S * 1.25 + 1.0).timeout
	check(
		(_requests.get("/api/media/missing-picture", 0) as int) == 1,
		"a frame does not ask again for a picture that is not there"
	)
	frame.free()


## Frames showing the same model share one download.
func _check_shared() -> void:
	var first := _frame({"id": "shared-1", "scanJobId": "shared"})
	var second := _frame({"id": "shared-2", "scanJobId": "shared"})
	await _until_ms(func() -> bool: return _requests.has("/api/media/models/shared"), 5000)
	for frame in 10:
		await get_tree().process_frame
	_hold_shared = false
	var both := func() -> bool: return _shows_model(first) and _shows_model(second)
	await _until_ms(both, 5000)
	check(both.call() as bool, "both frames show the model")
	check((_requests.get("/api/media/models/shared", 0) as int) == 1, "from a single download")
	first.free()
	second.free()


## Media that arrives together is decoded over several frames, unless there is
## little to it.
func _check_decode_turns() -> void:
	await get_tree().process_frame
	var frame := Engine.get_process_frames()
	Market._decoded_since(Time.get_ticks_usec())
	await Market._decode_turn()
	check(Engine.get_process_frames() == frame, "two small pictures are decoded in one frame")
	Market._decoded_since(Time.get_ticks_usec() - Market.DECODE_US)
	await Market._decode_turn()
	check(Engine.get_process_frames() > frame, "after a big one, the next waits for a new frame")


## The world is only sent again if it has changed, or was another player's view.
func _check_unchanged_world() -> void:
	var scene := get_tree().current_scene
	var world := Node3D.new()
	world.name = "RetroMall"
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	const PATH := "/api/market/world"
	Market.clear()
	await Market.poll_world()
	check(str(_queries[PATH]) == "" and _worlds_sent == 1, "the first world is fetched whole")
	check(Market.revision == 5 and Market.placements.size() == 1, "and applied")
	check(str(Market.my_stall().get("stallId", "")) == "stall-1", "with the player's own stall")
	await Market.poll_world()
	check(
		str(_queries[PATH]) == "revision=5&viewer=ann", "after that the player says what they have"
	)
	check(_worlds_sent == 1, "and is not sent it again")
	check(Market.revision == 5 and Market.placements.size() == 1, "the world stays as it was")
	check(Market.frames.size() == 1 and not Market.my_stall().is_empty(), "frames and stall too")
	_world_revision = 6
	await Market.poll_world()
	check(Market.revision == 6 and _worlds_sent == 2, "a changed world is sent")
	_world_viewer = "bob"
	await Market.poll_world()
	check(_worlds_sent == 3, "so is one made for another account")
	_world_viewer = "ann"
	# The world is cleared while the backend says it has not changed.
	Market.clear()
	await Market.poll_world()
	_clear_meanwhile = true
	await Market.poll_world()
	await _until_ms(func() -> bool: return Market.revision == 6, 5000)
	check(Market.revision == 6 and Market.placements.size() == 1, "a cleared world is fetched")
	check(_worlds_sent == 5, "whole, and once")
	Market.clear()
	get_tree().current_scene = scene
	world.free()


## The dedicated server says in its log when it can no longer read the items
## and stalls, and only when that changes. (The ERROR line it prints here is
## the message under test, not a failed check.)
func _check_read_log() -> void:
	Market.set("_read_problem", "")
	var oversized := {"status": 0, "data": {}, "reason": "the answer is bigger than 8.0 MiB"}
	Market._log_read(oversized)
	check(not str(Market.get("_read_problem")).is_empty(), "a failed world read is noted")
	var noted := str(Market.get("_read_problem"))
	Market._log_read(oversized)
	check(str(Market.get("_read_problem")) == noted, "the same failure is not noted again")
	Market._log_read({"status": 200, "data": {"revision": "7", "placements": []}})
	check(str(Market.get("_read_problem")).is_empty(), "a read that works again clears the note")


## The stand-in's answer to GET /api/market/world.
func _world_answer(query: String) -> Dictionary:
	if query == "revision=%d&viewer=%s" % [_world_revision, _world_viewer]:
		return {"revision": str(_world_revision), "accountId": _world_viewer}
	_worlds_sent += 1
	var item := {
		"id": "placed",
		"itemId": "item",
		"name": "Item",
		"surfaceId": "nowhere",
		"x": 0,
		"y": 0,
		"z": 0
	}
	return {
		"revision": str(_world_revision),
		"placements": [item],
		"stalls": [{"stallId": "stall-1", "storeName": "Finds", "mine": true, "storeId": "s"}],
		"accountId": _world_viewer,
	}


func _shows_unavailable(frame: ProductFrame) -> bool:
	return frame.get("_model") is Label3D


func _shows_model(frame: ProductFrame) -> bool:
	var shown: Variant = frame.get("_model")
	return shown is Node3D and not shown is Label3D


func _frame(fields: Dictionary) -> ProductFrame:
	var frame := FRAME.instantiate() as ProductFrame
	add_child(frame)
	var entry := {
		"id": "",
		"itemId": "item",
		"name": "Item",
		"surfaceId": "nowhere",
		"x": 0.0,
		"y": 0.0,
		"z": 0.0,
		"imageAssetId": null,
		"scanJobId": null,
	}
	entry.merge(fields, true)
	frame.update_data(entry)
	return frame


func _has_picture(frame: ProductFrame) -> bool:
	var material := frame.picture.material_override as StandardMaterial3D
	return material != null and material.albedo_texture != null


func _until_ms(done: Callable, ms: int) -> void:
	var end := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < end:
		if done.call():
			return
		await get_tree().process_frame


func _serve() -> void:
	while _backend != null:
		if _backend.is_connection_available():
			_answer(_backend.take_connection())
		await get_tree().process_frame


func _answer(connection: StreamPeerTCP) -> void:
	var received := ""
	for frame in 300:
		connection.poll()
		var available := connection.get_available_bytes()
		if available > 0:
			received += connection.get_utf8_string(available)
		if received.contains("\r\n\r\n"):
			break
		await get_tree().process_frame
	var target := received.get_slice(" ", 1)
	var path := target.get_slice("?", 0)
	_queries[path] = target.get_slice("?", 1) if target.contains("?") else ""
	_requests[path] = (_requests.get(path, 0) as int) + 1
	_open += 1
	_most_open = maxi(_most_open, _open)
	var status := "200 OK"
	var body := PackedByteArray()
	match path:
		"/api/media/big":
			body = _big_picture
		"/api/media/flaky":
			if (_requests[path] as int) == 1:
				status = "500 Internal Server Error"
			else:
				body = _small_picture
		"/api/media/models/held":
			while _hold_model and _backend != null:
				await get_tree().process_frame
			body = _model
		"/api/media/models/shared":
			while _hold_shared and _backend != null:
				await get_tree().process_frame
			body = _model
		"/api/media/models/broken":
			body = "not a model".to_utf8_buffer()
		"/api/market/world":
			body = JSON.stringify(_world_answer(_queries[path] as String)).to_utf8_buffer()
			if _clear_meanwhile:
				_clear_meanwhile = false
				Market.clear()
		"/api/media/models/down":
			status = "503 Service Unavailable"
		_:
			if path.begins_with("/api/media/slow-"):
				await get_tree().create_timer(0.4).timeout
				body = _small_picture
			else:
				status = "404 Not Found"
	_open -= 1
	var head := "HTTP/1.1 %s\r\nContent-Type: application/octet-stream\r\n" % status
	head += "Content-Length: %d\r\nConnection: close\r\n\r\n" % body.size()
	connection.put_data(head.to_utf8_buffer() + body)
	for frame in 30:
		await get_tree().process_frame
	connection.disconnect_from_host()
