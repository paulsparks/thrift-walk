extends RefCounted
## Server only. Who the casino's machines and tables talk to. Loaded where
## it is used (`preload`), as CasinoPeers.
##
## Answers, results and changes at the tables go to every player who is
## `present`: connected, signed in, and in the mall. Not only to those
## Server.in_world() is true for: that is false for a moment each time a
## player's session is checked again. A result sent then would be lost (the
## chat line saying what a round came to, or the answer to a bet with what
## the player has on it), and a player sitting at the poker table would be
## stood up and folded.
##
## Requests are still heard only from players Server.in_world() is true for
## (`hears`).

const CHECKING := "Just a moment, then try that again."


## Whether connection `id` can be sent what concerns it (see above).
static func present(id: int) -> bool:
	if id <= 0 or Server.user_of(id).is_empty():
		return false
	var api := Server.multiplayer
	if not api.has_multiplayer_peer() or id not in api.get_peers():
		return false
	var world := Server.current_world()
	return world != null and world.has_node(NodePath("%s%s" % [Server.PLAYER_NODE_PREFIX, id]))


## Everyone `present`: who is told how the tables stand.
static func audience() -> Array[int]:
	var peers: Array[int] = []
	var api := Server.multiplayer
	if not api.has_multiplayer_peer():
		return peers
	for id in api.get_peers():
		if present(id):
			peers.append(id)
	return peers


## Whether a request from connection `id` is heard: its player is in the
## mall with a session checked lately (Server.in_world). One who is present
## but whose session is being checked again is answered at once with a
## refusal (`refused` is called with it) rather than left waiting for an
## answer that never comes.
static func hears(id: int, refused: Callable) -> bool:
	if Server.in_world(id):
		return true
	if present(id):
		refused.call({"ok": false, "message": CHECKING})
	return false
