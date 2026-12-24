extends MultiplayerPeerExtension
## The game server's transport: a WebSocketMultiplayerPeer with a check in
## front of it that cuts off any connection sending what a real client does
## not. The engine acts on some packets before any script sees them. One kind
## makes it remember a node path under a number the sender picks, so a stream
## of them grows the server's memory until the connection closes. A malformed
## packet prints an error, so a stream of those fills the log.
##
## Before a connection is admitted, anybody can be at the other end. It may
## send the two packets a real client sends then (see Opening) and nothing
## else. What is not one of them never reaches the engine, and cutting the
## connection off is not logged: that would fill the log as well.

## The function a client gives its ticket to, on the server's own node, and
## how long a ticket is.
const TICKET_CALL := &"_admit"
const TICKET_LENGTH := 64
## After admission a connection may send RATE packets a second on average, and
## BURST at once. A client sends one input packet per physics tick (60 a
## second) and a few requests. BURST covers the backlog a stalled network
## delivers all at once.
const RATE := 240.0
const BURST := 2400.0
## Node paths a connection may name. A client names each node it calls once,
## and it calls a few dozen.
const MAX_PATHS := 256
## SceneMultiplayer's packet kinds for naming a node path and for answering
## that it is known (NETWORK_COMMAND_SIMPLIFY_PATH, _CONFIRM_PATH), and the
## bits of the first byte that hold the kind.
const SIMPLIFY_PATH := 1
const CONFIRM_PATH := 2
const COMMAND_MASK := 7


## What a real client sends before it is admitted, as the engine writes it
## (scene_cache_interface.cpp and scene_rpc_interface.cpp): the node path of
## the server, then a call of TICKET_CALL. guard_smoke compares this with what
## the engine really sends: run it after a Godot upgrade.
class Opening:
	# Both packets end with the node's path. A number of the client's own
	# choice comes before it in the first, and the ticket in the second.
	var _path := PackedByteArray()
	var _naming := PackedByteArray([SIMPLIFY_PATH])
	# A call (kind 0), with its node number in 32 bits.
	var _calling := PackedByteArray([2 << 4])

	func _init(server: Node) -> void:
		_path = String(server.name).to_utf8_buffer()
		_path.append(0)
		# The functions clients can call are numbered in alphabetical order.
		var calls: Array[String] = []
		for method: StringName in (server.get_script() as Script).get_rpc_config():
			calls.append(String(method))
		calls.sort()
		_naming.append_array("".join(calls).md5_text().to_ascii_buffer())
		_naming.append(0)
		# In place of a number the server knows the node by: where in the
		# packet its path is. Then the function, and its one argument.
		_calling.resize(15)
		_calling.encode_u32(1, (1 << 31) | (_calling.size() + TICKET_LENGTH))
		_calling.encode_u8(5, calls.find(String(TICKET_CALL)))
		_calling.encode_u8(6, 1)
		_calling.encode_u32(7, TYPE_STRING)
		_calling.encode_u32(11, TICKET_LENGTH)

	func names_server(packet: PackedByteArray) -> bool:
		return _fits(packet, _naming, 4)

	func has_ticket(packet: PackedByteArray) -> bool:
		if not _fits(packet, _calling, TICKET_LENGTH):
			return false
		for byte in packet.slice(_calling.size(), _calling.size() + TICKET_LENGTH):
			# Plain letters and digits: the engine complains of broken text.
			if byte <= 32 or byte >= 127:
				return false
		return true

	## Whether a packet is `start`, then `between` bytes, then the path.
	func _fits(packet: PackedByteArray, start: PackedByteArray, between: int) -> bool:
		return (
			packet.size() == start.size() + between + _path.size()
			and packet.slice(0, start.size()) == start
			and packet.slice(start.size() + between) == _path
		)


## What one connection may still send.
class Budget:
	var opening: Opening
	var admitted := false
	var packets := 0
	## Node paths named to it that it has not answered yet.
	var asked := 0
	var paths := 0
	var tokens := BURST
	var at := Time.get_ticks_msec()

	func _init(expected: Opening) -> void:
		opening = expected

	## Takes one packet from the budget. False when the connection is over it.
	func take(packet: PackedByteArray) -> bool:
		packets += 1
		if not admitted:
			return _opens(packet)
		if not packet.is_empty() and (packet[0] & COMMAND_MASK) == SIMPLIFY_PATH:
			paths += 1
			if paths > MAX_PATHS:
				return false
		var now := Time.get_ticks_msec()
		tokens = minf(BURST, tokens + (now - at) * RATE / 1000.0)
		at = now
		tokens -= 1.0
		return tokens >= 0.0

	func _opens(packet: PackedByteArray) -> bool:
		if packets == 1:
			return opening.names_server(packet)
		if packets == 2:
			return opening.has_ticket(packet)
		# A client that is turned away is told why, and its engine answers
		# that it knows the node which tells it.
		asked -= 1
		return asked >= 0 and packet.size() == 6 and packet[0] == CONFIRM_PATH and packet[1] == 1


var transport := WebSocketMultiplayerPeer.new()
## Connections cut off so far, for the log and for tests.
var cut_off := 0
var _opening: Opening
var _budgets: Dictionary[int, Budget] = {}
var _target := 0
var _staged := false
var _packet := PackedByteArray()
var _packet_peer := 0
var _packet_channel := 0
var _packet_mode := TRANSFER_MODE_RELIABLE


## `server` is the node clients give their ticket to.
func _init(server: Node) -> void:
	_opening = Opening.new(server)
	transport.peer_connected.connect(_connected)
	transport.peer_disconnected.connect(_disconnected)


## Lets connection `id` send at a player's rate from now on.
func admit(id: int) -> void:
	if _budgets.has(id):
		_budgets[id].admitted = true


func _connected(id: int) -> void:
	_budgets[id] = Budget.new(_opening)
	peer_connected.emit(id)


func _disconnected(id: int) -> void:
	# A connection cut off here was already announced as gone.
	if _budgets.erase(id):
		peer_disconnected.emit(id)


## Takes the transport's next packet that passes the check, so the engine
## never sees one from a connection over its budget.
func _stage() -> void:
	while not _staged and transport.get_available_packet_count() > 0:
		var peer := transport.get_packet_peer()
		var channel := transport.get_packet_channel()
		var mode := transport.get_packet_mode()
		var packet := transport.get_packet()
		var budget: Budget = _budgets.get(peer)
		if budget == null:
			continue
		if not budget.take(packet):
			_cut_off(peer)
			continue
		_staged = true
		_packet = packet
		_packet_peer = peer
		_packet_channel = channel
		_packet_mode = mode


func _cut_off(id: int) -> void:
	cut_off += 1
	if _budgets[id].admitted:
		push_warning("Cut off connection %d: it sent more than a player would." % id)
	_budgets.erase(id)
	# Forced: the connection is not waited on to close. The transport says
	# nothing of a forced disconnect, so it is announced here.
	transport.disconnect_peer(id, true)
	peer_disconnected.emit(id)


func _get_available_packet_count() -> int:
	_stage()
	return transport.get_available_packet_count() + (1 if _staged else 0)


func _get_packet_script() -> PackedByteArray:
	_stage()
	_staged = false
	var packet := _packet
	_packet = PackedByteArray()
	return packet


func _get_packet_peer() -> int:
	_stage()
	return _packet_peer


func _get_packet_channel() -> int:
	_stage()
	return _packet_channel


func _get_packet_mode() -> MultiplayerPeer.TransferMode:
	_stage()
	return _packet_mode


func _put_packet_script(buffer: PackedByteArray) -> Error:
	if _budgets.has(_target) and (buffer[0] & COMMAND_MASK) == SIMPLIFY_PATH:
		_budgets[_target].asked += 1
	return transport.put_packet(buffer)


func _get_max_packet_size() -> int:
	return transport.outbound_buffer_size


func _set_transfer_channel(channel: int) -> void:
	transport.transfer_channel = channel


func _get_transfer_channel() -> int:
	return transport.transfer_channel


func _set_transfer_mode(mode: MultiplayerPeer.TransferMode) -> void:
	transport.transfer_mode = mode


func _get_transfer_mode() -> MultiplayerPeer.TransferMode:
	return transport.transfer_mode


func _set_target_peer(peer: int) -> void:
	_target = peer
	transport.set_target_peer(peer)


func _is_server() -> bool:
	return transport.get_unique_id() == 1


func _poll() -> void:
	transport.poll()


func _close() -> void:
	transport.close()
	_budgets.clear()
	_staged = false


func _disconnect_peer(id: int, force: bool) -> void:
	transport.disconnect_peer(id, force)
	if force:
		# As with the bare transport, a forced disconnect is not announced.
		_budgets.erase(id)


func _get_unique_id() -> int:
	return transport.get_unique_id()


func _set_refuse_new_connections(enable: bool) -> void:
	transport.refuse_new_connections = enable


func _is_refusing_new_connections() -> bool:
	return transport.refuse_new_connections


func _is_server_relay_supported() -> bool:
	return transport.is_server_relay_supported()


func _get_connection_status() -> MultiplayerPeer.ConnectionStatus:
	return transport.get_connection_status()
