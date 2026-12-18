extends MultiplayerPeerExtension
## The game server's transport: a WebSocketMultiplayerPeer with a check in
## front of it that cuts off any connection sending far more than a real
## client does. The engine acts on some packets before any script sees them.
## One kind makes it remember a node path under a number the sender picks, so
## a stream of them grows the server's memory until the connection closes. A
## malformed packet prints an error, so a stream of those fills the log.

## Packets a connection may send before it is admitted. A real client sends
## two: the node path of the server, then its ticket.
const UNADMITTED_PACKETS := 16
## After admission a connection may send RATE packets a second on average, and
## BURST at once. A client sends one input packet per physics tick (60 a
## second) and a few requests. BURST covers the backlog a stalled network
## delivers all at once.
const RATE := 240.0
const BURST := 2400.0
## Node paths a connection may name. A client names each node it calls once,
## and it calls a few dozen.
const MAX_PATHS := 256
## SceneMultiplayer's packet kind for naming a node path
## (NETWORK_COMMAND_SIMPLIFY_PATH) and the bits of the first byte that hold it.
const SIMPLIFY_PATH := 1
const COMMAND_MASK := 7


## What one connection may still send.
class Budget:
	var admitted := false
	var packets := 0
	var paths := 0
	var tokens := BURST
	var at := Time.get_ticks_msec()

	## Takes one packet from the budget. False when the connection is over it.
	func take(packet: PackedByteArray) -> bool:
		packets += 1
		if not packet.is_empty() and (packet[0] & COMMAND_MASK) == SIMPLIFY_PATH:
			paths += 1
			if paths > MAX_PATHS:
				return false
		if not admitted:
			return packets <= UNADMITTED_PACKETS
		var now := Time.get_ticks_msec()
		tokens = minf(BURST, tokens + (now - at) * RATE / 1000.0)
		at = now
		tokens -= 1.0
		return tokens >= 0.0


var transport := WebSocketMultiplayerPeer.new()
## Connections cut off so far, for the log and for tests.
var cut_off := 0
var _budgets: Dictionary[int, Budget] = {}
var _staged := false
var _packet := PackedByteArray()
var _packet_peer := 0
var _packet_channel := 0
var _packet_mode := TRANSFER_MODE_RELIABLE


func _init() -> void:
	transport.peer_connected.connect(_connected)
	transport.peer_disconnected.connect(_disconnected)


## Lets connection `id` send at a player's rate from now on.
func admit(id: int) -> void:
	if _budgets.has(id):
		_budgets[id].admitted = true


func _connected(id: int) -> void:
	_budgets[id] = Budget.new()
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
	_budgets.erase(id)
	push_warning("Cut off connection %d: it sent more than a player would." % id)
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
