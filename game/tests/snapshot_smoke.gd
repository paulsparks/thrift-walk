extends Node3D
## No backend needed: checks the packed snapshots that carry where players are
## from the server to the clients (Server.sync_player to Server._player_states).
const PLAYER := preload("res://scenes/objects/player/player.tscn")
const WALKER := 7
const IDLER := 9
# Connected and watching, with no body of their own in this tick.
const WATCHER := 11
var _failed := false


func _ready() -> void:
	Market.set_process(false)
	await get_tree().process_frame
	# The server looks for players in the running scene, by its name.
	var world := Node3D.new()
	world.name = "RetroMall"
	get_tree().root.add_child(world)
	get_tree().current_scene = world
	var walker := _player(world, WALKER)
	var idler := _player(world, IDLER)
	# Every sixtieth tick sends everyone, which would hide what is tested here.
	while Engine.get_physics_frames() % Server.STATE_REFRESH_TICKS == 0:
		await get_tree().physics_frame
	Server._world_ready = true
	Server._tick_states.clear()
	Server._sent_states.clear()
	Server._send_all_states = true
	_check_first_tick(walker, idler)
	_check_changes(walker, idler)
	_check_bad_snapshots(walker)
	Server._despawn_player_local(IDLER)
	check(not Server._sent_states.has(IDLER), "a player who left is forgotten")
	Server._despawn_player_local(WALKER)
	Server._world_ready = false
	print("SNAPSHOT_SMOKE_PASS" if not _failed else "SNAPSHOT_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("SNAPSHOT_SMOKE_FAIL: " + description)


## Everyone is new to everyone: both go out, and arrive as they were sent.
func _check_first_tick(walker: PlayerController, idler: PlayerController) -> void:
	Server.sync_player(
		WALKER, Vector3(1, 2, 3), Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, 41
	)
	Server.sync_player(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, 5)
	var shared := Server._shared_states()
	check(shared.ints.size() == 2 * Server.STATE_INTS, "two players, three whole numbers each")
	check(shared.floats.size() == 2 * Server.STATE_FLOATS, "and eight decimals each")
	check(
		Server._states_for(WALKER, shared) == shared, "a player who moved gets what everyone gets"
	)
	Server._player_states(shared.ints, shared.floats)
	check(walker._server_position == Vector3(1, 2, 3), "position arrives")
	check(walker._server_velocity == Vector3(0.5, 0, -0.25), "velocity arrives")
	check(walker._server_yaw == 0.75 and walker._server_pitch == -0.5, "the view arrives")
	check(walker._server_on_floor and not walker._server_crouched, "standing on the floor arrives")
	check(walker._last_received_input_sequence == 41, "the input count arrives")
	check(idler._server_position == Vector3(-4, 1.25, 8), "the second player is not the first")
	check(not idler._server_on_floor and idler._server_crouched, "crouching in the air arrives")
	check(idler._server_yaw == -1.5 and idler._last_received_input_sequence == 5, "with the rest")
	Server._tick_states.clear()


## After that only what changed is sent, except to the player it belongs to.
func _check_changes(walker: PlayerController, idler: PlayerController) -> void:
	Server.sync_player(
		WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, 42
	)
	Server.sync_player(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, 6)
	var shared := Server._shared_states()
	check(
		shared.ints == PackedInt32Array([WALKER, 42, Server.STATE_ON_FLOOR]),
		"only the mover is sent"
	)
	check(Server._states_for(WATCHER, shared) == shared, "to someone watching")
	var own := Server._states_for(IDLER, shared)
	check(
		own.ints.size() == 2 * Server.STATE_INTS, "a player standing still also hears of themself"
	)
	check(own.ints[3] == IDLER and own.ints[4] == 6, "with the input the server has got to")
	check(shared.ints.size() == Server.STATE_INTS, "which nobody else is sent")
	Server._player_states(own.ints, own.floats)
	check(walker._server_position == Vector3(1, 2, 3.5), "the move arrives")
	check(idler._last_received_input_sequence == 6, "and so does the standing player's input count")
	Server._tick_states.clear()

	# Nobody does anything: nothing for a watcher, their own state for the rest.
	Server.sync_player(
		WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, 43
	)
	Server.sync_player(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, 7)
	shared = Server._shared_states()
	check(shared.ints.is_empty() and shared.floats.is_empty(), "a still mall sends nothing around")
	check(
		Server._states_for(WALKER, shared).ints == PackedInt32Array([WALKER, 43, 1]),
		"but each their own"
	)
	Server._tick_states.clear()

	# Standing up moves nothing, and still has to be seen. So does turning.
	Server.sync_player(
		WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.5, -0.5, true, false, 44
	)
	Server.sync_player(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, false, 8)
	shared = Server._shared_states()
	check(
		shared.ints.size() == 2 * Server.STATE_INTS, "a turn and a change of stance are both sent"
	)
	Server._player_states(shared.ints, shared.floats)
	check(walker._server_yaw == 0.5 and not idler._server_crouched, "and both arrive")
	Server._tick_states.clear()

	# Someone has just walked in: they need everyone, moving or not.
	Server.sync_player(
		WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.5, -0.5, true, false, 45
	)
	Server.sync_player(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, false, 9)
	Server._send_all_states = true
	shared = Server._shared_states()
	check(shared.ints.size() == 2 * Server.STATE_INTS, "a newcomer is sent everyone")
	check(not Server._send_all_states, "once")
	Server._tick_states.clear()


## A snapshot that is cut short or names someone unknown changes nothing.
func _check_bad_snapshots(walker: PlayerController) -> void:
	var floats := PackedFloat32Array([9, 9, 9, 0, 0, 0, 0, 0])
	Server._player_states(PackedInt32Array([WALKER, 50]), floats)
	Server._player_states(PackedInt32Array([WALKER, 50, 0]), floats.slice(0, 7))
	Server._player_states(PackedInt32Array([WALKER, 50, 0, IDLER, 51, 0]), floats)
	check(walker._server_position == Vector3(1, 2, 3.5), "a malformed snapshot is ignored")
	Server._player_states(PackedInt32Array([1234, 50, 0]), floats)
	check(walker._last_received_input_sequence == 44, "and so is one for a player who is not here")


func _player(world: Node3D, id: int) -> PlayerController:
	var player := PLAYER.instantiate() as PlayerController
	player.name = "%s%d" % [Server.PLAYER_NODE_PREFIX, id]
	world.add_child(player)
	player.set_physics_process(false)
	player.set_process(false)
	return player
