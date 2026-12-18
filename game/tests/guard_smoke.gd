extends Node
## No backend needed: the dedicated server's transport (Server.listen) cuts off
## a connection that sends far more than a player would, and leaves a player
## alone. Clients connect over a real WebSocket on loopback. The raw ones send
## packets the engine acts on before any script sees them. The path packets
## below carry a wrong checksum, so the engine prints an error for each one.
const PacketGuard := preload("res://scripts/server/packet_guard.gd")
const SERVER_SCRIPT := preload("res://scripts/server/server.gd")
# SceneMultiplayer packet kinds (NETWORK_COMMAND_*).
const SIMPLIFY_PATH := 1
const RAW := 3
var _failed := false
var _url := ""
var _joined: Array[int] = []
var _left: Array[int] = []


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("GUARD_SMOKE_FAIL: " + description)


func _ready() -> void:
	await get_tree().process_frame
	var port := int(OS.get_environment("GUARD_TEST_PORT"))
	if port == 0:
		port = 18297
	_url = "ws://127.0.0.1:%d" % port
	multiplayer.peer_connected.connect(func(id: int) -> void: _joined.append(id))
	multiplayer.peer_disconnected.connect(func(id: int) -> void: _left.append(id))
	check(Server.listen(port, "127.0.0.1") == OK, "the server listens")
	var guard := multiplayer.multiplayer_peer as PacketGuard
	check(guard != null, "through the packet guard")
	if guard != null:
		await _check_player(guard)
		await _check_unadmitted_paths()
		await _check_admitted_paths(guard)
		await _check_admitted_flood(guard)
	Server._identities.clear()
	multiplayer.multiplayer_peer = null
	print("GUARD_SMOKE_PASS" if not _failed else "GUARD_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


## A real client, admitted, sending input every frame and a backlog of
## requests all at once, stays connected and is heard.
func _check_player(guard: PacketGuard) -> void:
	var client_root := Node.new()
	client_root.name = "Client"
	get_tree().root.add_child(client_root)
	var client_api := SceneMultiplayer.new()
	get_tree().set_multiplayer(client_api, client_root.get_path())
	var remote := SERVER_SCRIPT.new()
	remote.name = "Server"
	client_root.add_child(remote)
	client_api.connected_to_server.disconnect(remote._on_connected)
	var client := WebSocketMultiplayerPeer.new()
	check(client.create_client(_url) == OK, "the client starts")
	client_api.multiplayer_peer = client
	await _until(func() -> bool: return client_api.get_unique_id() in _joined, 3000)
	var id := client.get_unique_id()
	check(id in _joined, "the client connects")
	# Unadmitted, it may still send its ticket and the path it goes with.
	remote._client_ready.rpc_id(1)
	await _frames(10)
	check(id not in _left, "a client that has not been admitted yet may say a few things")
	guard.admit(id)
	for frame in 180:
		remote._client_ready.rpc_id(1)
		await get_tree().process_frame
	for request in 1000:
		remote._client_ready.rpc_id(1)
	await _frames(30)
	check(id not in _left, "a player sending every frame and a backlog stays connected")
	check(guard.cut_off == 0, "and is not cut off")
	client.close()
	get_tree().set_multiplayer(null, client_root.get_path())
	client_root.queue_free()
	await _until(func() -> bool: return id in _left, 3000)


## Before admission a connection may send only a few packets. Path packets
## sent then are not remembered (the engine would keep one per number).
func _check_unadmitted_paths() -> void:
	var raw := await _raw_client()
	var id: int = _joined.back()
	var packets: Array[PackedByteArray] = []
	for number in 100:
		packets.append(_path_packet(number))
	await _send(raw, packets)
	await _until(func() -> bool: return id in _left, 3000)
	check(id in _left, "an unadmitted connection sending 100 path packets is cut off")
	await _until(func() -> bool: return _closed(raw), 3000)
	check(_closed(raw), "and its socket is closed")


## An admitted connection may name a few hundred node paths, and not more.
func _check_admitted_paths(guard: PacketGuard) -> void:
	var raw := await _raw_client()
	var id: int = _joined.back()
	guard.admit(id)
	# The server's own bookkeeping hears of it, as for any disconnect.
	Server._identities[id] = {"userId": "flooder", "ready": false}
	var packets: Array[PackedByteArray] = []
	for number in PacketGuard.MAX_PATHS + 50:
		packets.append(_path_packet(number))
	await _send(raw, packets)
	await _until(func() -> bool: return id in _left, 3000)
	check(id in _left, "an admitted connection naming too many paths is cut off")
	check(not Server._identities.has(id), "and the server forgets the player")
	await _until(func() -> bool: return _closed(raw), 3000)
	check(_closed(raw), "and its socket is closed")


## An admitted connection sending packets far faster than a player is cut off.
func _check_admitted_flood(guard: PacketGuard) -> void:
	var raw := await _raw_client()
	var id: int = _joined.back()
	guard.admit(id)
	var packets: Array[PackedByteArray] = []
	for number in int(PacketGuard.BURST) * 3:
		packets.append(PackedByteArray([RAW, 0]))
	await _send(raw, packets)
	await _until(func() -> bool: return id in _left, 3000)
	check(id in _left, "an admitted connection flooding the server is cut off")


func _raw_client() -> WebSocketPeer:
	var raw := WebSocketPeer.new()
	raw.outbound_buffer_size = 1 << 20
	check(raw.connect_to_url(_url) == OK, "a raw client starts")
	var before := _joined.size()
	await _until(
		func() -> bool:
			raw.poll()
			return _joined.size() > before and raw.get_ready_state() == WebSocketPeer.STATE_OPEN,
		3000
	)
	check(_joined.size() > before, "the raw client connects")
	return raw


## SceneMultiplayer's packet naming a node path: kind, a checksum of the
## node's methods (wrong here), the sender's number for the path, the path.
func _path_packet(number: int) -> PackedByteArray:
	var packet := PackedByteArray([SIMPLIFY_PATH])
	packet.append_array("0".repeat(32).to_ascii_buffer())
	packet.append(0)
	var id := PackedByteArray()
	id.resize(4)
	id.encode_u32(0, number)
	packet.append_array(id)
	packet.append_array("/root/Server".to_ascii_buffer())
	packet.append(0)
	return packet


func _send(raw: WebSocketPeer, packets: Array[PackedByteArray]) -> void:
	for index in packets.size():
		if _closed(raw):
			return
		raw.put_packet(packets[index])
		if index % 200 == 199:
			raw.poll()
			await get_tree().process_frame
	raw.poll()


func _closed(raw: WebSocketPeer) -> bool:
	raw.poll()
	return raw.get_ready_state() in [WebSocketPeer.STATE_CLOSING, WebSocketPeer.STATE_CLOSED]


func _frames(count: int) -> void:
	for frame in count:
		await get_tree().process_frame


func _until(done: Callable, ms: int) -> void:
	var end := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < end:
		if done.call():
			return
		await get_tree().process_frame
