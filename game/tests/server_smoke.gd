extends Node3D
## No backend needed: the dedicated server's bookkeeping, with a client on a
## real WebSocket where the client has to send something. The client side is a
## second copy of server.gd at the same node path, as in the game, and the
## backend is a small stand-in here that refuses every request but one: it
## answers GET /api/market/world with a world too big for one WebSocket message.
const SERVER_SCRIPT := preload("res://scripts/server/server.gd")
# Nothing listens here, so every request fails without an answer.
const AWAY := "http://127.0.0.1:1"
# WebSocketMultiplayerPeer drops any message bigger than this.
const SOCKET_LIMIT := 65535
const BIG_WORLD_ITEMS := 20
var _failed := false
var _backend: TCPServer
var _backend_url := ""
var _results: Array[Dictionary] = []
var _entered := false
var _despawned: Array[int] = []
var _world_requests := 0
# How long the stand-in backend takes to answer for the world, in seconds.
var _world_delay := 0.0
# The revision the stand-in gives the world, or 0 to count the fetches.
var _world_revision := 0
# How the stand-in answers a stall release, if not with 409.
var _release_status := ""
# How it answers a session check, likewise, and how many it was asked for.
var _validate_status := ""
var _session_checks := 0
# How many stall releases players asked it for.
var _releases := 0


## The client's copy of server.gd, which notes what it is told.
class RemoteServer:
	extends "res://scripts/server/server.gd"
	var despawned: Array[int] = []
	var snapshots_received := 0
	var revisions: Array[int] = []
	## Why it was disconnected: whether the session had ended, each time told.
	var session_failures: Array[bool] = []
	## The client's own mall, or null while it shares the server's.
	var mall: Node3D
	## Messages are lost, as when a browser's buffer is full.
	var deaf := false

	func current_world() -> Node:
		return mall if mall != null else super()

	func _player_states(ints: PackedInt32Array, floats: PackedFloat32Array) -> void:
		snapshots_received += 1
		if not deaf:
			super(ints, floats)

	func world_changed(revision: int) -> void:
		if not deaf:
			revisions.append(revision)
			super(revision)

	func _session_failed(expired: bool) -> void:
		session_failures.append(expired)

	func _spawn_player_local(peer_id: int, at: Vector3, shown_name: String) -> void:
		if not deaf:
			super(peer_id, at, shown_name)

	func _despawn_player_local(peer_id: int) -> void:
		if deaf:
			return
		despawned.append(peer_id)
		super(peer_id)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("SERVER_SMOKE_FAIL: " + description)


func _ready() -> void:
	Market.set_process(false)
	var base_url := Api.base_url
	Api.base_url = AWAY
	await get_tree().process_frame
	# The server looks for players in the running scene, by its name.
	var world := Node3D.new()
	world.name = "RetroMall"
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	_start_backend()
	var host := WebSocketMultiplayerPeer.new()
	var port := int(OS.get_environment("SERVER_TEST_PORT"))
	if port == 0:
		port = 18093
	check(host.create_server(port, "127.0.0.1") == OK, "loopback WebSocket server starts")
	multiplayer.multiplayer_peer = host
	# A viewport, so that the client's mall has a physics space of its own.
	var client_root := SubViewport.new()
	client_root.own_world_3d = true
	client_root.name = "Client"
	get_tree().root.add_child(client_root)
	var client_api := SceneMultiplayer.new()
	get_tree().set_multiplayer(client_api, client_root.get_path())
	var remote := RemoteServer.new()
	remote.name = "Server"
	client_root.add_child(remote)
	# The test admits the client itself, without a ticket.
	client_api.connected_to_server.disconnect(remote._on_connected)
	remote.placement_result.connect(func(result: Dictionary) -> void: _results.append(result))
	remote.entered_world.connect(func() -> void: _entered = true)
	var client := WebSocketMultiplayerPeer.new()
	check(client.create_client("ws://127.0.0.1:%d" % port) == OK, "loopback client starts")
	client_api.multiplayer_peer = client
	await _until(
		func() -> bool:
			return client.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		120
	)
	if client.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
		var id := client.get_unique_id()
		await _check_late_session_check(id, remote)
		await _check_command_cache(id, remote)
		await _check_world_changes(remote)
		await _check_hidden_tab(id, remote, client_root)
		# Last: it ends with the client disconnected.
		await _check_session_end(id, remote)
	else:
		check(false, "the client connects")
	await _check_slow_release()
	await _check_stall_grace()
	Server._identities.clear()
	Server._players.clear()
	client.close()
	host.close()
	multiplayer.multiplayer_peer = null
	get_tree().set_multiplayer(null, client_root.get_path())
	_backend.stop()
	_backend = null
	Api.base_url = base_url
	print("SERVER_SMOKE_PASS" if not _failed else "SERVER_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


## Coming and going is decided by the connection: a session check that is
## running late (the last good answer is over SESSION_WINDOW_MS old) does not
## leave a player on the loading screen or a body standing in the mall.
func _check_late_session_check(id: int, remote: RemoteServer) -> void:
	var late := Time.get_ticks_msec() - Server.SESSION_WINDOW_MS
	Server._identities[id] = {
		"sessionId": "s",
		"userId": "user-a",
		"name": "A",
		"checked": late,
		"heard": late,
		"ready": false
	}
	check(not Server.admitted(id), "the fixture's session check is late")
	remote._client_ready.rpc_id(1)
	await _until(func() -> bool: return _entered, 120)
	check(Server._players.has(id), "a player whose session check is late still enters")
	check(_entered, "and is told so")
	# Someone else leaves meanwhile: this player is still told to remove them.
	var other := id + 1
	Server._identities[other] = {"sessionId": "t", "userId": "user-b", "ready": true}
	Server._peer_disconnected(other)
	await _until(func() -> bool: return other in remote.despawned, 120)
	check(other in remote.despawned, "a player who leaves is removed for the others")


## A checked command is kept for the client's retry only while its outcome is
## unknown. Once the backend has said no, sending it again checks it again.
func _check_command_cache(id: int, remote: RemoteServer) -> void:
	var command := {
		"op": "remove", "requestId": "r1", "itemId": "i", "placementId": "p", "revision": 1
	}
	# A command needs a confirmed player with a body in the mall.
	Server._identities[id].checked = Time.get_ticks_msec()
	if not Server._players.has(id):
		Server._spawn_player_local(id, Vector3.ZERO, "A")
	Api.base_url = _backend_url
	remote._command.rpc_id(1, command)
	await _until(func() -> bool: return not _results.is_empty(), 300)
	check(_results.size() == 1 and (_results[0].status as int) == 409, "the backend says no")
	check(not Server._validated_commands.has(id), "and a resend will be checked again")
	_results.clear()
	Api.base_url = AWAY
	remote._command.rpc_id(1, command)
	await _until(func() -> bool: return not _results.is_empty(), 300)
	check(_results.size() == 1 and (_results[0].status as int) == 0, "the backend is away")
	check(Server._validated_commands.has(id), "so the command is kept for the retry")
	_results.clear()


## Only the world's revision goes over the socket; each player fetches the world
## itself. A mall bigger than one WebSocket message still reaches them, and a
## change announced while a fetch is under way is fetched too.
func _check_world_changes(remote: RemoteServer) -> void:
	check(var_to_bytes(_big_world(1)).size() > SOCKET_LIMIT, "the fixture is over 64 KiB")
	Market.clear()
	remote._world_ready = true
	Api.base_url = _backend_url
	_world_requests = 0
	_world_delay = 1.5
	# A fetch that will be answered with revision 1, and while it is under way
	# the server announces revision 2.
	Market.poll_world()
	Server.broadcast_world_changed(2)
	await _until_ms(func() -> bool: return Market.revision == 2, 8000)
	check(Market.revision == 2, "a change announced during a fetch is fetched")
	check(Market.placements.size() == BIG_WORLD_ITEMS, "every item in a big world arrives")
	check(Market.frames.size() == BIG_WORLD_ITEMS, "and is shown")
	check(_world_requests == 2, "with one more fetch")
	# A revision the player already has is not fetched again.
	_world_delay = 0.0
	Server.broadcast_world_changed(2)
	await _until_ms(func() -> bool: return _world_requests > 2, 1500)
	check(_world_requests == 2, "a revision already shown is not fetched")
	Server.broadcast_world_changed(3)
	await _until_ms(func() -> bool: return Market.revision == 3, 3000)
	check(Market.revision == 3 and _world_requests == 3, "a newer one is")
	# The backend's database is restored from a backup: its count goes back.
	_world_revision = 1
	Server.broadcast_world_changed(1)
	await _until_ms(func() -> bool: return Market.revision == 1, 3000)
	check(Market.revision == 1 and _world_requests == 4, "a lower revision is fetched too")
	_world_revision = 0
	remote._world_ready = false
	Market.clear()
	Api.base_url = AWAY


## A browser tab in the background neither sends nor reads. The server stops
## sending it snapshots, which would fill its buffer, and when it is back tells
## it who is in the mall: messages about that may have been lost. A player who
## only stands still is not taken for one.
func _check_hidden_tab(id: int, remote: RemoteServer, client_root: SubViewport) -> void:
	var leaver := id + 1
	var joiner := id + 2
	Server._despawn_player_local(id)
	var mall := Node3D.new()
	mall.name = "RetroMall"
	client_root.add_child(mall)
	_add_floor(mall)
	_add_floor(get_tree().current_scene)
	await _ticks(2)
	remote.mall = mall
	remote._world_ready = true
	Market.revision = 5
	# An array, so that the function below can add to it.
	var told: Array[int] = []
	var note := func(peer: int) -> void: told.append(peer)
	Server.player_entered.connect(note)
	Server._identities[id] = {
		"sessionId": "s",
		"userId": "user-a",
		"name": "A",
		"checked": Time.get_ticks_msec(),
		"heard": Time.get_ticks_msec(),
		"ready": false
	}
	Server._spawn_player_local(leaver, Vector3(3, 1, 0), "Leaver")
	remote._client_ready.rpc_id(1)
	await _until(func() -> bool: return _shows(mall, id) and _shows(mall, leaver), 120)
	check(_shows(mall, id) and _shows(mall, leaver), "the client shows itself and the other player")
	# Long enough to land and settle, and then to be taken for quiet twice over.
	await _ticks(90)
	remote.snapshots_received = 0
	remote.revisions.clear()
	await _ticks(2 * Server.QUIET_TICKS + 30)
	check(remote.snapshots_received > 0, "a player standing still is sent snapshots")
	check(told == [id], "and is not told everything again")

	client_root.process_mode = Node.PROCESS_MODE_DISABLED
	remote.deaf = true
	await _ticks(Server.QUIET_TICKS + 15)
	remote.snapshots_received = 0
	Server._peer_disconnected(leaver)
	Server._spawn_player_local(joiner, Vector3(-3, 1, 0), "Joiner")
	Server._spawn_player.rpc_id(id, joiner, Vector3(-3, 1, 0), "Joiner")
	await _ticks(90)
	check(remote.snapshots_received == 0, "a hidden tab is sent no snapshots")
	check(_shows(mall, leaver) and not _shows(mall, joiner), "and it missed who came and went")

	var body := mall.get_node_or_null("Player_%d" % id)
	remote.deaf = false
	client_root.process_mode = Node.PROCESS_MODE_INHERIT
	await _until(func() -> bool: return _shows(mall, joiner) and not _shows(mall, leaver), 120)
	check(not _shows(mall, leaver), "back again, it no longer shows a player who left")
	check(_shows(mall, joiner), "and shows one who came")
	check(
		body != null and mall.get_node_or_null("Player_%d" % id) == body,
		"its own player is left as it was"
	)
	check(told == [id, id], "the tables and the tokens are told that it is back")
	check(remote.revisions == [5], "and it hears the world's revision")
	await _ticks(Server.QUIET_TICKS + 30)
	check(remote.snapshots_received > 0, "snapshots go out to it again")
	check(told == [id, id], "and it is told everything only once")
	Server.player_entered.disconnect(note)
	remote._world_ready = false
	Market.clear()


## A player whose session has ended is told so before the connection closes,
## and until it does can do nothing more.
func _check_session_end(id: int, remote: RemoteServer) -> void:
	var gone: Array[int] = []
	var note := func(peer: int) -> void: gone.append(peer)
	multiplayer.peer_disconnected.connect(note)
	Server._identities[id].checked = Time.get_ticks_msec()
	Server._identities[id].heard = Time.get_ticks_msec()
	check(Server.in_world(id), "the player is in the mall")
	check(not Server._make_room("user-a"), "and holds their account's place")
	Api.base_url = _backend_url
	_validate_status = "401 Unauthorized"
	Server._revalidate()
	await _until_ms(
		func() -> bool: return Server._leaving(id) or not Server._identities.has(id), 3000
	)
	check(Server._open(id), "the connection stays open for the message")
	if not Server._open(id):
		await _ticks(30)
		check(remote.session_failures == [true], "or the player is told nothing")
		multiplayer.peer_disconnected.disconnect(note)
		return
	check(not Server.in_world(id), "but bets, claims and chat are refused")
	remote._command.rpc_id(1, {"op": "release", "requestId": "r2", "stallId": "stall-1"})
	Server._identities[id].ready = false
	remote._client_ready.rpc_id(1)
	Server._revalidate()
	await _until_ms(func() -> bool: return not remote.session_failures.is_empty(), 300)
	check(remote.session_failures == [true], "the player is told that the session ended")
	await _ticks(5)
	check(Server._identities.has(id), "all of this happens before the connection closes")
	check(not (Server._identities[id].ready as bool), "they can not enter the mall")
	await _until_ms(func() -> bool: return not gone.is_empty(), 3000)
	check(gone == [id], "then the connection closes")
	check(not Server._identities.has(id), "and the server forgets the player")
	check(_session_checks == 1, "the session was checked once")
	check(_releases == 0, "and no command reached the backend")
	await _until_ms(func() -> bool: return gone.size() > 1, 700)
	check(gone == [id], "nobody is disconnected twice")
	multiplayer.peer_disconnected.disconnect(note)
	_validate_status = ""
	Api.base_url = AWAY


func _shows(mall: Node3D, id: int) -> bool:
	return mall.has_node("Player_%d" % id)


func _add_floor(world: Node) -> void:
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	var body := StaticBody3D.new()
	body.add_child(shape)
	world.add_child(body)


func _ticks(count: int) -> void:
	for tick in count:
		await get_tree().physics_frame


## The world as the backend gives it to a player: BIG_WORLD_ITEMS items with
## details of the longest length allowed.
func _big_world(revision: int) -> Dictionary:
	var placements: Array[Dictionary] = []
	for index in BIG_WORLD_ITEMS:
		(
			placements
			. append(
				{
					"id": "placement-%d" % index,
					"itemId": "item-%d" % index,
					"name": "Item %d" % index,
					"details": "x".repeat(5000),
					"storeName": "Store",
					"externalUrl": null,
					"surfaceId": "stall-1-wall-back",
					"x": 0.0,
					"y": 0.0,
					"z": 0.06,
					"yaw": 0.0,
					"imageAssetId": null,
					"scanJobId": null,
				}
			)
		)
	return {"revision": str(revision), "placements": placements, "stalls": []}


func _until_ms(done: Callable, ms: int) -> void:
	var end := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < end:
		if done.call():
			return
		await get_tree().process_frame


## Time the backend is away does not count towards a stall's grace period:
## nobody can join while it is away.
func _check_stall_grace() -> void:
	Market.stalls = {"stall-1": {"stallId": "stall-1", "userId": "user-gone"}}
	Server._stall_deadlines["user-gone"] = Time.get_ticks_msec() - 1
	Server._reconcile_stalls()
	check(Server._releasing.has("user-gone"), "an absent holder's stall is released")
	await _until(
		func() -> bool: return not Server._releasing.has("user-gone") and not Server._probing, 900
	)
	check(Server._backend_away, "the backend could not take it")
	check(Server._stall_deadlines.has("user-gone"), "so the claim stays")
	Server._reconcile_stalls()
	check(not Server._releasing.has("user-gone"), "no release is tried while it is away")
	check(Server._probing, "the server asks whether it is back")
	await _until(func() -> bool: return not Server._probing, 900)
	check(Server._backend_away, "it is not")
	Api.base_url = _backend_url
	Server._reconcile_stalls()
	await _until(func() -> bool: return not Server._probing, 300)
	check(not Server._backend_away, "an answer, even a no, means it is back")
	var left := (Server._stall_deadlines.get("user-gone", 0) as int) - Time.get_ticks_msec()
	check(
		left > Server.stall_grace_ms() - 5000,
		"and an absent holder gets the whole grace period again"
	)
	Api.base_url = AWAY
	Market.stalls.clear()
	Server._stall_deadlines.clear()


## One release the backend does not answer in time is not an outage while the
## backend still answers: the others' grace periods run on, and the release is
## tried again soon.
func _check_slow_release() -> void:
	Api.base_url = _backend_url
	_release_status = "503 Service Unavailable"
	var now := Time.get_ticks_msec()
	Market.stalls = {
		"stall-1": {"stallId": "stall-1", "userId": "user-slow"},
		"stall-2": {"stallId": "stall-2", "userId": "user-waiting"},
	}
	Server._stall_deadlines["user-slow"] = now - 1
	Server._stall_deadlines["user-waiting"] = now + 60000
	Server._reconcile_stalls()
	check(Server._releasing.has("user-slow"), "the absent holder's stall is released")
	await _until(
		func() -> bool: return not Server._releasing.has("user-slow") and not Server._probing, 900
	)
	check(not Server._backend_away, "a release with no answer alone is not an outage")
	check(
		(Server._stall_deadlines.get("user-waiting", 0) as int) == now + 60000,
		"another holder's grace period runs on"
	)
	var retry := (Server._stall_deadlines.get("user-slow", 0) as int) - Time.get_ticks_msec()
	check(retry > 0 and retry <= 10000, "the release is tried again soon")
	_release_status = ""
	Api.base_url = AWAY
	Market.stalls.clear()
	Server._stall_deadlines.clear()


func _until(done: Callable, frames: int) -> void:
	for frame in frames:
		if done.call():
			return
		await get_tree().process_frame


## A backend that answers every request with 409, except a player's world fetch.
func _start_backend() -> void:
	_backend = TCPServer.new()
	var port := int(OS.get_environment("SERVER_TEST_BACKEND_PORT"))
	if port == 0:
		port = 18094
	check(_backend.listen(port, "127.0.0.1") == OK, "the stand-in backend starts")
	_backend_url = "http://127.0.0.1:%d" % port
	_serve()


func _serve() -> void:
	while _backend != null:
		if _backend.is_connection_available():
			_refuse(_backend.take_connection())
		await get_tree().process_frame


func _refuse(connection: StreamPeerTCP) -> void:
	var received := ""
	for frame in 300:
		connection.poll()
		var available := connection.get_available_bytes()
		if available > 0:
			received += connection.get_utf8_string(available)
		var head := received.find("\r\n\r\n")
		if head >= 0:
			var length := 0
			for line in received.left(head).split("\r\n"):
				if line.to_lower().begins_with("content-length:"):
					length = line.substr(15).strip_edges().to_int()
			if received.length() - head - 4 >= length:
				break
		await get_tree().process_frame
	var body := '{"code":"REFUSED","message":"No."}'
	var status := "409 Conflict"
	if (
		received.begins_with("POST /api/market/server/release-absent ")
		and not _release_status.is_empty()
	):
		status = _release_status
	elif (
		received.begins_with("POST /api/market/server/validate ")
		and not _validate_status.is_empty()
	):
		_session_checks += 1
		status = _validate_status
	elif received.begins_with("POST /api/market/server/release "):
		_releases += 1
	elif received.begins_with("GET /api/market/world "):
		_world_requests += 1
		var revision := _world_revision if _world_revision > 0 else _world_requests
		if _world_delay > 0.0:
			await get_tree().create_timer(_world_delay).timeout
		body = JSON.stringify(_big_world(revision))
		status = "200 OK"
	var response := "HTTP/1.1 %s\r\nContent-Type: application/json\r\n" % status
	response += "Content-Length: %d\r\nConnection: close\r\n\r\n%s" % [body.length(), body]
	connection.put_data(response.to_utf8_buffer())
	for frame in 30:
		await get_tree().process_frame
	connection.disconnect_from_host()
