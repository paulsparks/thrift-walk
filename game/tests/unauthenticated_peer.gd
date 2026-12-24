extends Node
## Against a running game server (THRIFT_GAME_URL): somebody who has not been
## admitted can do nothing there, and is not kept.


func _ready() -> void:
	await get_tree().process_frame
	multiplayer.connected_to_server.disconnect(Server._on_connected)
	# Ready and placement RPCs without admission: the connection is closed.
	var peer := await _connect()
	Server._client_ready.rpc_id(1)
	Server._command.rpc_id(
		1, {"op": "place", "userId": "forged-user", "itemId": "forged-item", "x": 0.0, "y": 2.3}
	)
	await get_tree().create_timer(1).timeout
	assert(get_tree().current_scene.find_children("Player_*", "", false, false).is_empty())
	assert(peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED)
	# A ticket that nobody was given.
	peer = await _connect()
	await get_tree().create_timer(1).timeout
	# The server does not tell a connection about anyone else who is connected.
	assert(multiplayer.get_peers() == PackedInt32Array([1]))
	Server._admit.rpc_id(1, "0".repeat(64))
	await get_tree().create_timer(2).timeout
	assert(peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED)
	print("UNAUTHENTICATED_PEER_PASS")
	get_tree().quit()


func _connect() -> WebSocketMultiplayerPeer:
	var peer := WebSocketMultiplayerPeer.new()
	var url := OS.get_environment("THRIFT_GAME_URL")
	assert(peer.create_client(url) == OK)
	multiplayer.multiplayer_peer = peer
	await multiplayer.connected_to_server
	return peer
