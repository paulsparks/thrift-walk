extends Node3D
## Physics, replay and real WebSocket RPC regression test; no backend required.
const PLAYER := preload("res://scenes/objects/player/player.tscn")
var _failed := false


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("CROUCH_SMOKE_FAIL: " + description)


func settle() -> void:
	for tick in 3:
		await get_tree().physics_frame


func obstacle(at: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	body.add_child(collision)
	add_child(body)
	body.position = at
	return body


func player_at(at: Vector3, parent: Node = self) -> PlayerController:
	var player := PLAYER.instantiate() as PlayerController
	parent.add_child(player)
	player.position = at
	player.set_physics_process(false)
	player.set_process(false)
	return player


func _ready() -> void:
	obstacle(Vector3(0, -1.3, 0), Vector3(30, 0.2, 30))
	var player := player_at(Vector3.ZERO)
	var other := player_at(Vector3(4, 0, 0))
	var frame := PlayerInputFrame.new()
	await settle()
	player._simulate_input(1.0 / 60, frame)
	frame.crouch = true
	frame.sprint = true
	frame.move = Vector2(0, -1)
	player._simulate_input(1.0 / 60, frame)
	check(player._movement.crouched, "crouch predicted immediately")
	check(
		is_equal_approx(Vector2(player.velocity.x, player.velocity.z).length(), 2.5),
		"crouch overrides sprint"
	)
	check(
		not (other.get_node("UpperCollision") as CollisionShape3D).disabled,
		"another player's collider remains standing"
	)
	frame.move = Vector2.ZERO
	player.velocity = Vector3.ZERO
	player._update_head_bob(1.0 / 60)
	check(is_equal_approx(player.camera.position.y, 0.2), "lowered eye height")
	check(is_equal_approx(player.playermodel.position.y, -1.19), "model feet stay on the floor")
	check(player.playermodel.crouch_weight > 0.0, "the body starts to crouch with the stance")
	var ceiling_a := obstacle(Vector3(0.15, 0.6, 0), Vector3(0.3, 0.2, 1))
	var ceiling_b := obstacle(Vector3(-0.15, 0.6, 0), Vector3(0.3, 0.2, 1))
	await settle()
	frame.crouch = false
	player._simulate_input(1.0 / 60, frame)
	check(player._movement.crouched, "release cannot stand into ceiling")
	ceiling_a.queue_free()
	await settle()
	player._simulate_input(1.0 / 60, frame)
	check(player._movement.crouched, "remaining overlapping ceiling still blocks standing")
	# A snapshot rewind must restore the collider before replaying release input.
	frame.sequence = 2
	frame.delta = 1.0 / 60
	player._pending_inputs.assign([frame])
	player._sync_state(player.position, Vector3.ZERO, 0, 0, true, 1, true)
	player._reconcile_prediction(1.0 / 60)
	check(player._movement.crouched, "replay preserves forced crouch under ceiling")
	ceiling_b.queue_free()
	await settle()
	player._simulate_input(1.0 / 60, frame)
	check(not player._movement.crouched, "stands automatically once headroom clears")
	player._sync_state(player.position, Vector3.ZERO, 0, 0, true, 2, true)
	player._pending_inputs.clear()
	player._reconcile_prediction(1.0 / 60)
	check(player._movement.crouched, "authoritative crouch corrects local prediction")
	player._sync_state(player.position, Vector3.ZERO, 0, 0, true, 3, false)
	player._apply_remote_server_state(1.0 / 60)
	check(not player._movement.crouched, "remote standing snapshot restores collision")
	other.queue_free()
	await network_check(player)
	print("CROUCH_SMOKE_" + ("FAIL" if _failed else "PASS"))
	get_tree().quit(1 if _failed else 0)


func network_check(host_player: PlayerController) -> void:
	# The normal server admission predicate is exercised against a real socket.
	var host := WebSocketMultiplayerPeer.new()
	var port := int(OS.get_environment("CROUCH_TEST_PORT"))
	if port == 0:
		port = 18089
	var result := host.create_server(port, "127.0.0.1")
	check(result == OK, "create loopback WebSocket server")
	if result != OK:
		return
	multiplayer.multiplayer_peer = host
	(multiplayer as SceneMultiplayer).root_path = get_path()
	host_player.name = "NetworkPlayer"
	var client_root := Node3D.new()
	client_root.name = "Client"
	add_child(client_root)
	var client_api := SceneMultiplayer.new()
	get_tree().set_multiplayer(client_api, client_root.get_path())
	var client := WebSocketMultiplayerPeer.new()
	check(client.create_client("ws://127.0.0.1:%d" % port) == OK, "connect loopback client")
	client_api.multiplayer_peer = client
	var client_player := player_at(Vector3(10, 0, 0), client_root)
	client_player.name = "NetworkPlayer"
	for tick in 120:
		await get_tree().physics_frame
		if client.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
			break
	check(
		client.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"WebSocket connected"
	)
	if client.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		client.close()
		host.close()
		return
	var id := client.get_unique_id()
	host_player.controlling_peer_id = id
	client_player.controlling_peer_id = id
	Server._identities[id] = {
		"checked": Time.get_ticks_msec(), "ready": false, "userId": "user-a", "sessionId": "s"
	}
	check(Server.admitted(id), "fixture satisfies server admission")
	client_player._submit_input.rpc_id(1, 10, Vector2.ZERO, false, true, 0.0, 0.0, true)
	await settle()
	check(
		(Server._identities[id] as Dictionary).has("heard"),
		"the server notes when a player's input arrives"
	)
	host_player._simulate_server(1.0 / 60)
	check(host_player._movement.crouched, "crouch intent reaches authoritative simulation")
	host_player._sync_state.rpc_id(id, host_player.position, Vector3.ZERO, 0.0, 0.0, true, 10, true)
	await settle()
	client_player._apply_remote_server_state(1.0 / 60)
	client_player._update_head_bob(1.0 / 60)
	check(
		client_player._movement.crouched and client_player.camera.position.y < 0.3,
		"authoritative stance round-trips over WebSocket"
	)
	# Old packets must not undo newer intent.
	client_player._submit_input.rpc_id(1, 9, Vector2.ZERO, false, false, 0.0, 0.0, false)
	await settle()
	check(host_player._wants_crouch, "stale input cannot release crouch")
	# A peer cannot send input for a player assigned to someone else.
	host_player.controlling_peer_id = id + 1
	client_player._submit_input.rpc_id(1, 11, Vector2.ZERO, false, false, 0.0, 0.0, false)
	await settle()
	check(host_player._wants_crouch, "non-owner input rejected")
	host_player.controlling_peer_id = id
	host_player._last_input_ms = Time.get_ticks_msec() - 1000
	host_player._simulate_server(1.0 / 60)
	check(
		not host_player._wants_crouch and not host_player._movement.crouched,
		"stale connection releases intent safely"
	)
	await session_checks(id, client)
	Server._identities.clear()
	client.close()
	host.close()
	multiplayer.multiplayer_peer = null
	get_tree().set_multiplayer(null, client_root.get_path())


## What the server does with a player when the backend is away, and when the
## same account joins a second time.
func session_checks(id: int, client: WebSocketMultiplayerPeer) -> void:
	for status: int in [0, 408, 429, 500, 502, 503]:
		check(Api.is_outage(status), "%d is the backend being away" % status)
	for status: int in [200, 401, 403, 404, 409, 426]:
		check(not Api.is_outage(status), "%d is an answer" % status)
	var base_url := Api.base_url
	# Nothing listens here, so every request fails without an answer.
	Api.base_url = "http://127.0.0.1:1"
	Server._next_check = Time.get_ticks_msec() + 60000
	await Server._validate_peer(id)
	check(Server.admitted(id), "a backend outage does not drop a freshly confirmed player")
	check(
		Server._next_check <= Time.get_ticks_msec() + Server.SESSION_RETRY_MS,
		"and the session is asked about again soon"
	)
	# Another tab on the same account is turned away while this one is live.
	Server.heard(id)
	check(not Server._make_room("user-a"), "a live connection keeps its account's place")
	check(Server._make_room("user-b"), "another account is not in the way")
	check(Server.admitted(id), "and the live connection is left alone")
	# A connection that has gone quiet gives way: its player is rejoining.
	Server._identities[id].heard = Time.get_ticks_msec() - Server.SILENT_MS
	check(Server._make_room("user-a"), "a silent connection gives way to its account")
	check(not Server._identities.has(id), "and is forgotten")
	for tick in 120:
		await get_tree().physics_frame
		if client.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
			break
	check(
		client.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED,
		"and is disconnected"
	)
	check(not id in multiplayer.get_peers(), "and is gone from the server's peers")
	# An outage only excuses a session for as long as it was recently confirmed,
	# and an answer of "no" is never excused.
	var now := Time.get_ticks_msec()
	Server._identities[id] = {"checked": now - Server.SESSION_WINDOW_MS + 1000}
	check(Server._rides_out(id, 502, now), "an outage is ridden out inside the window")
	check(not Server._rides_out(id, 401, now), "an ended session is not")
	check(not Server._rides_out(id, 403, now), "nor a refused one")
	check(not Server._rides_out(id, 502, now + 1000), "nor an outage past the window")
	Server._identities.erase(id)
	Api.base_url = base_url
