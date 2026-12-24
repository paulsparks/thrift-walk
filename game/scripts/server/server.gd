extends Node
signal connection_error(message: String)
signal entered_world
## Server only: this player's client has loaded the mall and their body is in it,
## or it is back after a time in which it may have missed messages (_catch_up).
## Whoever keeps something a player has to know tells them now.
signal player_entered(id: int)
signal placement_result(result: Dictionary)
const PORT := 8080
const PLAYER_SCENE := preload("res://scenes/objects/player/player.tscn")
const PacketGuard := preload("res://scripts/server/packet_guard.gd")
const Snapshots := preload("res://scripts/server/snapshots.gd")
const PLAYER_NODE_PREFIX := "Player_"
const WORLD_SCENE := "res://scenes/maps/retro_mall.tscn"
# Must match WORLD_ID in web/src/lib/market/validation.ts.
const WORLD_ID := "retro_mall"
# A spawn point is taken while any player stands within this distance of it.
const SPAWN_CLEARANCE := 0.8
# A player must stand this close to a stall's sign to claim the stall.
const CLAIM_REACH := 5.0
# A stall is kept this long after its holder disconnects, so a dropped
# connection or a page reload does not empty it.
const STALL_GRACE_MS := 120000
# A player stays admitted this long after their session was last confirmed.
const SESSION_WINDOW_MS := 30000
# How soon a session check is repeated when the backend could not be reached.
const SESSION_RETRY_MS := 5000
# Players send their input every frame. A connection that has sent nothing for
# this long is taken for dead when its account joins again: a phone that lost
# its signal leaves its socket open here for minutes.
const SILENT_MS := 10000
# A client that has sent nothing for this many physics ticks is not reading
# either: a browser tab in the background runs no frames. The browser goes on
# receiving into a buffer of 64 KiB, and once that is full every message is
# lost, reliable ones too. Even a player standing still sends ten times in this
# long (PlayerController.IDLE_SEND_TICKS). Counted in ticks, not in time, so
# that a server that hangs for a moment does not take everyone for quiet.
const QUIET_TICKS := 60
# How long a player who is told why they are disconnected stays connected, so
# that the message reaches them.
const FAREWELL_SECONDS := 0.5


class PlayerSpawn:
	var peer_id: int
	var position: Vector3
	var display_name: String


var account_id := ""
var _players: Dictionary[int, PlayerController] = {}
var _pending_spawns: Array[PlayerSpawn] = []
var _identities: Dictionary = {}
var _connected_at: Dictionary = {}
var _admitting: Dictionary = {}
var _commands: Dictionary = {}
var _validated_commands: Dictionary = {}
var _ticket := ""
var _validating: Dictionary = {}
var _next_check := 0
var _attempt := 0
var _world_ready := false
# Dedicated server only: user id -> the time (ticks, ms) their stall is released
# unless they have reconnected by then.
var _stall_deadlines: Dictionary = {}
var _releasing: Dictionary = {}
var _next_stall_check := 0
# Dedicated server only: the backend stopped answering and has not been heard
# from since. Nobody can join while it is away, so no stall's grace runs out.
var _backend_away := false
var _probing := false
# Dedicated server only: where the players are, on its way to the clients.
var _snapshots := Snapshots.new()
# Initialized at construction so it is valid before any autoload's _ready.
var _dedicated := OS.has_feature("dedicated_server") or "--server" in OS.get_cmdline_user_args()


func _ready() -> void:
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_failed)
	multiplayer.server_disconnected.connect(_failed)
	multiplayer.peer_connected.connect(_peer_connected)
	multiplayer.peer_disconnected.connect(_peer_disconnected)
	# Api emits this before returning the 426 result, so bumping _attempt here
	# makes each pending connection step stop at its attempt check.
	Api.client_outdated.connect(func(_message: String) -> void: disconnect_game())
	# After the players: they hand over their states during the physics tick,
	# and _physics_process sends them on.
	process_physics_priority = 100
	if _dedicated:
		_start_server.call_deferred()


func is_dedicated() -> bool:
	return _dedicated


## The current scene if it is the market world, otherwise null.
func current_world() -> Node:
	var scene := get_tree().current_scene
	return scene if scene != null and scene.name == "RetroMall" else null


func _start_server() -> void:
	if OS.get_environment("GAME_SERVER_SECRET").length() < 32:
		push_error(
			"Set GAME_SERVER_SECRET (at least 32 characters) on both backend and game server."
		)
		get_tree().quit(1)
		return
	get_tree().change_scene_to_file(WORLD_SCENE)
	await get_tree().process_frame
	var port := OS.get_environment("GAME_PORT")
	if listen(int(port) if not port.is_empty() else PORT) != OK:
		get_tree().quit(1)
		return
	_world_ready = true


## Dedicated server: starts taking connections on `port`. Every packet passes
## PacketGuard first, which cuts off a connection that sends what a player's
## client would not (see packet_guard.gd).
func listen(port: int, address := "*") -> Error:
	var guard := PacketGuard.new(self)
	var error := guard.transport.create_server(port, address)
	if error != OK:
		return error
	# Players only ever talk to the server. Left on, the engine would tell every
	# connection about every other one, admitted or not, and pass packets
	# between them.
	(multiplayer as SceneMultiplayer).server_relay = false
	multiplayer.multiplayer_peer = guard
	return OK


func connect_game() -> void:
	disconnect_game()
	var attempt := _attempt
	InputMode.set_mode(InputMode.Mode.CONNECTING)
	var result := await Api.request("/api/market/ticket", "POST")
	if attempt != _attempt:
		return
	if (result.status as int) != 200:
		connection_error.emit(Api.message(result))
		return
	_ticket = str(result.data.ticket)
	var url := OS.get_environment("THRIFT_GAME_URL")
	if url.is_empty():
		url = "ws://localhost:8080"
		if OS.has_feature("web"):
			url = str(
				(
					JavaScriptBridge
					. eval(
						"window.THRIFT_GAME_URL || ((location.protocol==='https:'?'wss://':'ws://')+location.host+'/game-socket')"
					)
				)
			)
	if (
		not url.begins_with("wss://")
		and not url.begins_with("ws://localhost:")
		and not url.begins_with("ws://127.0.0.1:")
	):
		connection_error.emit("A secure WSS connection is required.")
		return
	var peer := WebSocketMultiplayerPeer.new()
	if peer.create_client(url) != OK:
		_failed()
		return
	multiplayer.multiplayer_peer = peer
	await get_tree().create_timer(20).timeout
	# Once admitted, loading the mall can hold the browser for longer than this
	# (see _admission_accepted), and the world request has its own time limit.
	if attempt == _attempt and not _world_ready and account_id.is_empty():
		_failed()


func disconnect_game() -> void:
	_attempt += 1
	account_id = ""
	_world_ready = false
	_ticket = ""
	_pending_spawns.clear()
	if multiplayer.has_multiplayer_peer():
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = null


func _failed() -> void:
	disconnect_game()
	connection_error.emit("Could not connect to the market. Retry or return to login.")


func _on_connected() -> void:
	_admit.rpc_id(1, _ticket)
	_ticket = ""


func _peer_connected(id: int) -> void:
	if multiplayer.is_server():
		_connected_at[id] = Time.get_ticks_msec()


func _peer_disconnected(id: int) -> void:
	if not multiplayer.is_server():
		return
	_identities.erase(id)
	_connected_at.erase(id)
	_admitting.erase(id)
	_commands.erase(id)
	_validated_commands.erase(id)
	_despawn_player_local(id)
	# By connection, not admitted(): a session check running late must not leave
	# this player's body standing in everyone else's mall.
	for other: int in _identities:
		if _open(other):
			_despawn_player.rpc_id(other, id)


func admitted(id: int) -> bool:
	if (
		not _identities.has(id)
		or Time.get_ticks_msec() - (_identities[id].checked as int) >= SESSION_WINDOW_MS
	):
		return false
	return _open(id)


## Whether this peer's socket is connected and open.
func _open(id: int) -> bool:
	var peer := multiplayer.multiplayer_peer
	var guard := peer as PacketGuard
	var transport := guard.transport if guard != null else peer as WebSocketMultiplayerPeer
	if transport == null or not id in multiplayer.get_peers():
		return false
	var socket := transport.get_peer(id)
	return socket != null and socket.get_ready_state() == WebSocketPeer.STATE_OPEN


## Notes that this player just sent something.
func heard(id: int) -> void:
	if not _identities.has(id):
		return
	var was_quiet := _quiet(id)
	_identities[id].heard = Time.get_ticks_msec()
	_identities[id].heard_tick = Engine.get_physics_frames()
	if was_quiet and (_identities[id].ready as bool) and _players.has(id) and _open(id):
		_catch_up(id)


## Whether this player's client has stopped sending, and so reading. One that
## has not begun yet is not quiet.
func _quiet(id: int) -> bool:
	var tick := Engine.get_physics_frames()
	var last: int = (_identities[id] as Dictionary).get("heard_tick", tick)
	return tick - last > QUIET_TICKS


## Server only: this player's client reads again after a while in which it did
## not, and any message sent meanwhile may be lost. Tells it how things stand.
## (What was said in the chat is not repeated: the server does not keep it.)
func _catch_up(id: int) -> void:
	_players_here.rpc_id(id, PackedInt32Array(_players.keys()))
	_send_players(id)
	if Market.revision >= 0:
		world_changed.rpc_id(id, Market.revision)
	player_entered.emit(id)


## Sends this player everyone in the mall, and where they are.
func _send_players(id: int) -> void:
	# The next snapshot carries those who are standing still as well.
	_snapshots.refresh()
	for peer_id in _players:
		_spawn_player.rpc_id(
			id, peer_id, _players[peer_id].global_position, _players[peer_id].display_name
		)


## Makes sure no other connection is playing as this account. A live one stays,
## and the answer is false. One that has gone quiet is dropped: its player is
## most likely the one joining now, after losing the connection.
func _make_room(user_id: String) -> bool:
	for other: int in _identities.keys():
		if str((_identities[other] as Dictionary).get("userId", "")) != user_id:
			continue
		var silent := (
			Time.get_ticks_msec() - ((_identities[other] as Dictionary).get("heard", 0) as int)
		)
		if _open(other) and silent < SILENT_MS and not _leaving(other):
			return false
		if multiplayer.has_multiplayer_peer() and other in multiplayer.get_peers():
			(multiplayer as SceneMultiplayer).disconnect_peer(other)
			# Forced as well: a dead connection never answers a closing handshake,
			# and would otherwise linger in the transport.
			multiplayer.multiplayer_peer.disconnect_peer(other, true)
		# Neither call is sure to announce the disconnect. Tidying up twice is harmless.
		_peer_disconnected(other)
	return true


## Server only: notes where a player is after this physics tick. The states of
## all players go out together at the end of the tick (see _send_states).
func sync_player(
	id: int,
	position: Vector3,
	velocity: Vector3,
	yaw: float,
	pitch: float,
	on_floor: bool,
	crouched: bool,
	sequence: int
) -> void:
	_snapshots.note(id, position, velocity, yaw, pitch, on_floor, crouched, sequence)


func _physics_process(_delta: float) -> void:
	if _snapshots.is_empty():
		return
	if multiplayer.has_multiplayer_peer() and multiplayer.is_server():
		_send_states()
	_snapshots.finish()


## Sends each client this tick's player states, as far as it needs them. One
## that is not reading gets none: they would fill its buffer, and the messages
## that must not be lost with them.
func _send_states() -> void:
	_snapshots.start(Engine.get_physics_frames())
	for peer in ready_peers():
		if _quiet(peer):
			continue
		var player: PlayerController = _players.get(peer)
		var has_input := player != null and player._move_input != Vector2.ZERO
		var states := _snapshots.for_client(peer, has_input)
		if not states.ints.is_empty():
			_player_states.rpc_id(peer, states.ints, states.floats)


## Whether this peer is an admitted player with a body in the mall.
func in_world(id: int) -> bool:
	return admitted(id) and (_identities[id].ready as bool) and _players.has(id)


## How a player appears to others in chat: their name, and a stable code for
## their account that does not reveal it (used by clients to mute someone).
func speaker(id: int) -> Dictionary:
	var identity: Dictionary = _identities.get(id, {})
	var account := str(identity.get("userId", ""))
	return {
		"name": str(identity.get("name", "Visitor")),
		"chatId": (account + ":" + OS.get_environment("GAME_SERVER_SECRET")).sha256_text().left(16)
	}


## Server only: the web session this player was admitted with, which the
## backend takes as proof of who is acting. "" if they are not connected.
func session_of(id: int) -> String:
	return str((_identities.get(id, {}) as Dictionary).get("sessionId", ""))


## Server only: this player's account, or "" if they are not connected.
func user_of(id: int) -> String:
	return str((_identities.get(id, {}) as Dictionary).get("userId", ""))


## Server only: the connection this account is playing on, or 0 if it has none.
func peer_of(user_id: String) -> int:
	for id: int in _identities:
		if user_of(id) == user_id:
			return id
	return 0


## Admitted peers which have loaded the world and announced readiness.
func ready_peers() -> Array[int]:
	var peers: Array[int] = []
	for id: int in _identities:
		if admitted(id) and (_identities[id].ready as bool):
			peers.append(id)
	return peers


## Where the players are: INTS entries of `ints` and FLOATS of `floats` for
## each player in the snapshot (see snapshots.gd for the layout).
@rpc("authority", "unreliable_ordered")
func _player_states(ints: PackedInt32Array, floats: PackedFloat32Array) -> void:
	# Snapshots may race reliable spawn/despawn messages. The autoload always
	# exists, so an early/late snapshot can safely be discarded without node RPC errors.
	if not _world_ready:
		return
	var world := current_world()
	@warning_ignore("integer_division")
	var count := ints.size() / Snapshots.INTS
	if (
		world == null
		or ints.size() != count * Snapshots.INTS
		or floats.size() != count * Snapshots.FLOATS
	):
		return
	for index in count:
		var at := index * Snapshots.INTS
		var player := (
			world.get_node_or_null(NodePath("%s%s" % [PLAYER_NODE_PREFIX, ints[at]]))
			as PlayerController
		)
		if player == null:
			continue
		var from := index * Snapshots.FLOATS
		player._sync_state(
			Vector3(floats[from], floats[from + 1], floats[from + 2]),
			Vector3(floats[from + 3], floats[from + 4], floats[from + 5]),
			floats[from + 6],
			floats[from + 7],
			(ints[at + 2] & Snapshots.ON_FLOOR) != 0,
			ints[at + 1],
			(ints[at + 2] & Snapshots.CROUCHED) != 0
		)


@rpc("any_peer", "reliable")
func _admit(ticket: String) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if _admitting.has(id) or _identities.has(id) or not _connected_at.has(id):
		return
	if ticket.length() != PacketGuard.TICKET_LENGTH:
		multiplayer.multiplayer_peer.disconnect_peer(id)
		return
	_admitting[id] = true
	var connected: int = _connected_at[id]
	var result := await Api.request(
		"/api/market/server/redeem", "POST", {"ticket": ticket, "worldId": WORLD_ID}, true
	)
	if not _connected_at.has(id) or (_connected_at[id] as int) != connected:
		return
	if (result.status as int) != 200:
		multiplayer.multiplayer_peer.disconnect_peer(id)
		return
	var user_id := str(result.data.userId)
	# No await between checking and recording identity: simultaneous redemptions
	# are serialized here, including peers which have not announced readiness yet.
	if not _make_room(user_id):
		_admission_rejected.rpc_id(
			id,
			"You are already in the market in another tab or window. Close it before joining here."
		)
		_disconnect_soon(id)
		return
	_identities[id] = {
		"sessionId": result.data.sessionId,
		"userId": user_id,
		"name":
		(
			str((result.data as Dictionary).get("name", "Visitor"))
			. replace("\n", " ")
			. replace("\r", " ")
			. left(80)
		),
		"checked": Time.get_ticks_msec(),
		"heard": Time.get_ticks_msec(),
		"ready": false
	}
	if multiplayer.multiplayer_peer is PacketGuard:
		(multiplayer.multiplayer_peer as PacketGuard).admit(id)
	_admission_accepted.rpc_id(id, user_id)


@rpc("authority", "reliable")
func _admission_rejected(message: String) -> void:
	disconnect_game()
	connection_error.emit(message)


@rpc("authority", "reliable")
func _admission_accepted(user_id: String) -> void:
	if not Api.accept_account(user_id):
		return
	account_id = user_id
	var attempt := _attempt
	get_tree().change_scene_to_file(WORLD_SCENE)
	await get_tree().process_frame
	# Merging the scenery holds the first frame up, and a request sent before it
	# would lose that much of its time, so ask after it. The far longer wait, for
	# the graphics card to prepare the mall (MallWarmup), comes after the answer.
	await get_tree().process_frame
	if attempt != _attempt:
		return
	var result := await Api.request("/api/market/world")
	if attempt != _attempt:
		return
	if (result.status as int) != 200:
		_failed()
		return
	Market.apply_snapshot(result.data as Dictionary)
	await MallWarmup.run(current_world())
	if attempt != _attempt:
		return
	_world_ready = true
	_client_ready.rpc_id(1)


@rpc("any_peer", "reliable")
func _client_ready() -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	# Not admitted(): a session check that is running late would leave this
	# player on the loading screen. One that fails disconnects them anyway.
	if not _identities.has(id) or not _open(id) or (_identities[id].ready as bool):
		return
	if _leaving(id):
		return
	heard(id)
	_identities[id].ready = true
	_send_players(id)
	var spawn := _choose_spawn()
	_spawn_player_local(id, spawn, str(_identities[id].name))
	# Everyone in the mall, the newcomer included, by connection as in
	# _peer_disconnected.
	for other: int in _identities:
		if (_identities[other].ready as bool) and _open(other):
			_spawn_player.rpc_id(other, id, spawn, str(_identities[id].name))
	_entered.rpc_id(id)
	player_entered.emit(id)


## Picks a Marker3D in the "spawn_point" group (placed in the map scene) that no
## player is standing on. When every point is taken, players share them in turn.
func _choose_spawn() -> Vector3:
	var points: Array[Vector3] = []
	for node: Node in get_tree().get_nodes_in_group("spawn_point"):
		if node is Node3D:
			points.append((node as Node3D).global_position)
	if points.is_empty():
		push_warning("No spawn_point markers in the current scene; spawning at the origin.")
		return Vector3(0, 1, 0)
	for point in points:
		var free := true
		# Untyped: a freed node in _players would error on a typed loop variable.
		for player: Variant in _players.values():
			if (
				is_instance_valid(player)
				and (player as Node3D).global_position.distance_to(point) < SPAWN_CLEARANCE
			):
				free = false
				break
		if free:
			return point
	return points[_players.size() % points.size()]


@rpc("authority", "reliable")
func _entered() -> void:
	InputMode.set_mode(InputMode.Mode.PLAYING)
	entered_world.emit()
	# The server only started passing on world changes a moment ago. Look once
	# more, in case one happened since the world was fetched.
	Market.poll_world()


## Disconnects this peer once the message just sent to it has had time to
## arrive: a client that finds its socket closed drops what it has not read.
func _disconnect_soon(id: int) -> void:
	var connected: int = _connected_at.get(id, 0)
	await get_tree().create_timer(FAREWELL_SECONDS).timeout
	# It may have left by itself meanwhile.
	if (_connected_at.get(id, 0) as int) == connected and _open(id):
		multiplayer.multiplayer_peer.disconnect_peer(id)


func _process(_delta: float) -> void:
	_flush_pending_spawns()
	if not is_dedicated() or not multiplayer.has_multiplayer_peer():
		return
	for id: int in _connected_at.keys():
		if not _identities.has(id) and Time.get_ticks_msec() - (_connected_at[id] as int) > 15000:
			multiplayer.multiplayer_peer.disconnect_peer(id)
	if Time.get_ticks_msec() >= _next_check:
		_revalidate()
	if Time.get_ticks_msec() >= _next_stall_check:
		_reconcile_stalls()


func _flush_pending_spawns() -> void:
	# Spawns received before the mall was the current scene are queued by
	# _spawn_player_local; replay them once the world exists.
	if _pending_spawns.is_empty():
		return
	if current_world() == null:
		return
	var spawns := _pending_spawns
	var empty: Array[PlayerSpawn] = []
	_pending_spawns = empty
	for spawn in spawns:
		_spawn_player_local(spawn.peer_id, spawn.position, spawn.display_name)


func _revalidate() -> void:
	_next_check = Time.get_ticks_msec() + 15000
	for id: int in _identities.keys():
		if not _validating.has(id) and not _leaving(id):
			_validate_peer(id)


func _validate_peer(id: int) -> void:
	_validating[id] = true
	var sid: String = _identities[id].sessionId
	var result := await Api.request("/api/market/server/validate", "POST", {"sessionId": sid}, true)
	_validating.erase(id)
	if not _identities.has(id) or str(_identities[id].sessionId) != sid:
		return
	var status := result.status as int
	var now := Time.get_ticks_msec()
	if status == 200:
		_identities[id].checked = now
	elif _rides_out(id, status, now):
		_next_check = mini(_next_check, now + SESSION_RETRY_MS)
	else:
		if Api.is_outage(status):
			_backend_away = true
		# From here on admitted() is false, so nothing they still ask for is done.
		_identities[id].checked = -SESSION_WINDOW_MS
		_identities[id].leaving = true
		_session_failed.rpc_id(id, status == 401)
		_disconnect_soon(id)


## Whether this player's session check failed and they are being disconnected.
func _leaving(id: int) -> bool:
	return (_identities.get(id, {}) as Dictionary).get("leaving", false)


## Whether a player whose session check failed this way stays for now. The
## backend not answering (a restart, a deploy) says nothing about the session,
## so it is asked again soon. That only lasts while the last good answer is
## recent: admitted() already stops trusting the player once it is not.
func _rides_out(id: int, status: int, now: int) -> bool:
	return Api.is_outage(status) and now - (_identities[id].checked as int) < SESSION_WINDOW_MS


@rpc("authority", "reliable")
func _session_failed(expired: bool) -> void:
	if expired:
		Api.session_ended.emit()
	else:
		connection_error.emit("Session validation is unavailable. Retry to reconnect.")


func submit_placement(command: Dictionary) -> void:
	_command.rpc_id(1, command)


@rpc("any_peer", "reliable")
func _command(command: Dictionary) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not admitted(id) or not _players.has(id) or _commands.has(id):
		return
	var op := str(command.get("op", ""))
	if op not in ["place", "remove", "claim", "release"]:
		return
	_commands[id] = true
	var sid: String = _identities[id].sessionId
	var payload := {"sessionId": sid, "requestId": command.get("requestId")}
	var previous: Dictionary = _validated_commands.get(id, {})
	if previous.get("command") == command:
		payload = previous.payload as Dictionary
	else:
		var problem := _fill_payload(id, command, payload)
		if not problem.is_empty():
			_reject_command(id, command.get("requestId"), problem)
			return
	_validated_commands[id] = {
		"command": command.duplicate(true), "payload": payload.duplicate(true)
	}
	var result := await Api.request("/api/market/server/" + op, "POST", payload, true)
	result["requestId"] = command.get("requestId")
	if _identities.has(id) and str(_identities[id].sessionId) == sid:
		_command_result.rpc_id(id, result)
		# Kept only while the outcome is unknown, for the client's retry. Once the
		# backend has answered, a resend is checked against the world again.
		if not Api.is_outage(result.status as int):
			_validated_commands.erase(id)
	_commands.erase(id)
	if (result.status as int) == 200:
		Market.poll_world()


## Checks a player's command against the world and adds what the backend needs
## to `payload`. Returns why the command is refused, or "" if it may go ahead.
func _fill_payload(id: int, command: Dictionary, payload: Dictionary) -> String:
	match str(command.get("op", "")):
		"claim":
			var stall := find_stall(str(command.get("stallId", "")))
			if stall == null or not _within_claim_reach(stall, _players[id]):
				return "Walk up to the stall's sign to claim it."
			payload.merge({"stallId": stall.stall_id, "storeId": command.get("storeId")})
		"place":
			return _fill_placement(id, command, payload)
		"remove":
			payload.merge(
				{
					"itemId": command.get("itemId"),
					"placementId": command.get("placementId"),
					"revision": command.get("revision")
				}
			)
	return ""


func _fill_placement(id: int, command: Dictionary, payload: Dictionary) -> String:
	for key: String in ["x", "y", "z"]:
		if typeof(command.get(key)) not in [TYPE_FLOAT, TYPE_INT]:
			return "Invalid frame transform"
	if typeof(command.get("yaw", 0.0)) not in [TYPE_FLOAT, TYPE_INT]:
		return "Invalid frame transform"
	var position := Vector3(
		command.get("x", NAN) as float,
		command.get("y", NAN) as float,
		command.get("z", NAN) as float
	)
	var reason := Market.validate_position(
		position,
		_players[id].camera.global_position,
		_players[id],
		false,
		str(command.get("surfaceId", "")),
		command.get("yaw", 0.0) as float
	)
	if not reason.is_empty():
		return reason
	payload.merge(
		{
			"itemId": command.get("itemId"),
			"worldId": WORLD_ID,
			"surfaceId": str(command.get("surfaceId", "")),
			"x": position.x,
			"y": position.y,
			"z": position.z,
			"yaw": command.get("yaw", 0.0) as float
		}
	)
	return ""


func _reject_command(id: int, request_id: Variant, message: String) -> void:
	_command_result.rpc_id(
		id, {"requestId": request_id, "status": 422, "data": {"message": message}}
	)
	_commands.erase(id)


@rpc("authority", "reliable")
func _command_result(result: Dictionary) -> void:
	if not result.get("requestId") is String:
		connection_error.emit(
			"Game server is out of date. Rebuild and restart the dedicated server, then reconnect."
		)
		return
	if (result.get("status", 0) as int) == 401:
		Api.session_ended.emit()
		return
	placement_result.emit(result)


## The world has changed: it is now at `revision`. Only the number comes this
## way, and the player fetches the world itself (Market.world_changed), as it
## views it (GET /api/market/world). A WebSocket drops any message over 64 KiB,
## and a mall with a dozen long item descriptions is bigger than that.
@rpc("authority", "reliable")
func world_changed(revision: int) -> void:
	if _world_ready:
		Market.world_changed(revision)


## Tells every player in the mall the world's new revision. By connection, as in
## _client_ready: a session check running late must not leave anyone behind.
func broadcast_world_changed(revision: int) -> void:
	for id: int in _identities:
		if (_identities[id].ready as bool) and _open(id):
			world_changed.rpc_id(id, revision)


func find_stall(stall_id: String) -> Stall:
	for node: Node in get_tree().get_nodes_in_group("stall"):
		if node is Stall and (node as Stall).stall_id == stall_id:
			return node as Stall
	return null


func _within_claim_reach(stall: Stall, player: PlayerController) -> bool:
	var offset := stall.sign_body.global_position - player.global_position
	return Vector2(offset.x, offset.z).length() <= CLAIM_REACH


## A stall is released when its holder has been gone from the mall for
## STALL_GRACE_MS. This runs from the world snapshot rather than from the
## disconnect itself, so it also covers a server restart (nobody is connected
## afterwards) and a release request that failed and has to be retried. Time
## the backend is away does not count (see _await_backend).
func _reconcile_stalls() -> void:
	var now := Time.get_ticks_msec()
	_next_stall_check = now + 1000
	if current_world() == null:
		return
	if _backend_away:
		_next_stall_check = now + SESSION_RETRY_MS
		_await_backend()
		return
	var present: Dictionary = {}
	for id: int in _identities:
		present[str((_identities[id] as Dictionary).get("userId", ""))] = true
	var holders: Dictionary = {}
	for claim: Dictionary in Market.stalls.values():
		var user_id := str(claim.get("userId", ""))
		if user_id.is_empty():
			continue
		holders[user_id] = true
		if present.has(user_id):
			_stall_deadlines.erase(user_id)
		elif not _stall_deadlines.has(user_id):
			_stall_deadlines[user_id] = now + stall_grace_ms()
		elif now >= (_stall_deadlines[user_id] as int) and not _releasing.has(user_id):
			_release_absent(user_id)
	for user_id: String in _stall_deadlines.keys():
		if not holders.has(user_id):
			_stall_deadlines.erase(user_id)


## STALL_GRACE_MS, unless STALL_GRACE_SECONDS overrides it (used by tests).
func stall_grace_ms() -> int:
	var override := OS.get_environment("STALL_GRACE_SECONDS")
	return int(override.to_float() * 1000.0) if override.is_valid_float() else STALL_GRACE_MS


func _release_absent(user_id: String) -> void:
	_releasing[user_id] = true
	var result := await Api.request(
		"/api/market/server/release-absent", "POST", {"playerId": user_id}, true
	)
	_releasing.erase(user_id)
	if (result.status as int) == 200:
		_stall_deadlines.erase(user_id)
		Market.poll_world()
	else:
		# Leave the claim in place and try again shortly.
		_stall_deadlines[user_id] = Time.get_ticks_msec() + 10000
		# One release with no answer may just be slow. The backend only counts
		# as away if it does not answer the probe either (see _await_backend).
		if Api.is_outage(result.status as int) and not _backend_away:
			_await_backend()


## Asks the backend for the world, to see whether it is there: now and then
## while it is away, and after a release it did not answer. With no answer it
## counts as away. Once it answers again, every absent holder gets the whole
## grace period again, counted from now: they could not join while it was away.
func _await_backend() -> void:
	if _probing:
		return
	_probing = true
	var result := await Api.request("/api/market/server/world", "POST", {}, true)
	_probing = false
	if Api.is_outage(result.status as int):
		_backend_away = true
	elif _backend_away:
		_backend_back()


func _backend_back() -> void:
	_backend_away = false
	var deadline := Time.get_ticks_msec() + stall_grace_ms()
	for user_id: String in _stall_deadlines:
		_stall_deadlines[user_id] = deadline


@rpc("authority", "reliable")
func _spawn_player(peer_id: int, spawn_position: Vector3, display_name: String) -> void:
	_spawn_player_local(peer_id, spawn_position, display_name)


func _spawn_player_local(peer_id: int, spawn_position: Vector3, display_name: String) -> void:
	var world := current_world()
	if world == null:
		var pending_spawn := PlayerSpawn.new()
		pending_spawn.peer_id = peer_id
		pending_spawn.position = spawn_position
		pending_spawn.display_name = display_name
		_pending_spawns.append(pending_spawn)
		return

	var node_name := "%s%s" % [PLAYER_NODE_PREFIX, peer_id]
	if world.has_node(NodePath(node_name)):
		return
	var player := PLAYER_SCENE.instantiate() as PlayerController
	player.name = node_name
	player.display_name = display_name
	world.add_child(player)
	player.global_position = spawn_position
	player.set_controlling_peer(peer_id)
	if multiplayer.is_server():
		_players[peer_id] = player
	if _dedicated:
		# Every frame, a player looks for what it could use and shows it. The
		# server has nobody to show it to.
		player.set_process(false)
		player.ui.process_mode = Node.PROCESS_MODE_DISABLED


## Everyone who is in the mall now. Whoever else this client still shows left
## without it hearing of that (see _catch_up).
@rpc("authority", "reliable")
func _players_here(ids: PackedInt32Array) -> void:
	var world := current_world()
	if world == null:
		return
	for node: Node in world.get_children():
		var player := node as PlayerController
		if player != null and not ids.has(player.controlling_peer_id):
			_despawn_player_local(player.controlling_peer_id)


@rpc("authority", "reliable")
func _despawn_player(peer_id: int) -> void:
	_despawn_player_local(peer_id)


func _despawn_player_local(peer_id: int) -> void:
	_players.erase(peer_id)
	_snapshots.forget(peer_id)
	var remaining_spawns: Array[PlayerSpawn] = []
	for pending_spawn in _pending_spawns:
		if pending_spawn.peer_id != peer_id:
			remaining_spawns.append(pending_spawn)
	_pending_spawns = remaining_spawns
	var world := current_world()
	if world == null:
		return
	var player := world.get_node_or_null(NodePath("%s%s" % [PLAYER_NODE_PREFIX, peer_id]))
	if player != null:
		player.queue_free()
