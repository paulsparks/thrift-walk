extends Node3D
## No backend needed: checks the packed snapshots that carry where players are
## from the server to the clients (Snapshots to Server._player_states).
const PLAYER := preload("res://scenes/objects/player/player.tscn")
const Snapshots := preload("res://scripts/server/snapshots.gd")
const WALKER := 7
const IDLER := 9
# Connected and watching, with no body of their own in this tick.
const WATCHER := 11
# Network delays, in ticks each way, and how far from the server's movement the
# client's own may be with them, in meters.
const DELAYS: Array[int] = [1, 2, 4, 8]
const JUMP_ERROR := 0.002
const JUMP_TICKS := 110
var _failed := false
var _snapshots := Server._snapshots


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
	Server._world_ready = true
	_check_first_tick(walker, idler)
	_check_changes(walker, idler)
	_check_bad_snapshots(walker)
	_check_leaving()
	_check_distance()
	_check_resting()
	_check_sending(walker)
	_check_drift()
	Server._world_ready = false
	await _check_jumps(world)
	print("SNAPSHOT_SMOKE_PASS" if not _failed else "SNAPSHOT_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("SNAPSHOT_SMOKE_FAIL: " + description)


## A player in the air sends every frame, or the replay of a jump runs ahead.
func _check_sending(player: PlayerController) -> void:
	var frame := PlayerInputFrame.new()
	frame.sequence = 1
	player._sent_input = PlayerInputFrame.new()
	player.velocity = Vector3(0, 3, 0)
	check(player._worth_sending(frame), "every frame of a jump is sent")
	player.velocity = Vector3.ZERO
	check(not player.is_on_floor() and player._worth_sending(frame), "at its highest point too")


## Everyone is new to everyone: both go out, and arrive as they were sent.
func _check_first_tick(walker: PlayerController, idler: PlayerController) -> void:
	_snapshots.note(WALKER, Vector3(1, 2, 3), Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, 41)
	_snapshots.note(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, 5)
	_snapshots.start(1)
	var sent := _sent_to(WATCHER)
	check(sent.ints.size() == 2 * Snapshots.INTS, "two players, three whole numbers each")
	check(sent.floats.size() == 2 * Snapshots.FLOATS, "and eight decimals each")
	check(_sent_to(WALKER) == sent, "a player who moved gets what everyone gets")
	Server._player_states(sent.ints, sent.floats)
	check(walker._server_position == Vector3(1, 2, 3), "position arrives")
	check(walker._server_velocity == Vector3(0.5, 0, -0.25), "velocity arrives")
	check(walker._server_yaw == 0.75 and walker._server_pitch == -0.5, "the view arrives")
	check(walker._server_on_floor and not walker._server_crouched, "standing on the floor arrives")
	check(walker._last_received_input_sequence == 41, "the input count arrives")
	check(idler._server_position == Vector3(-4, 1.25, 8), "the second player is not the first")
	check(not idler._server_on_floor and idler._server_crouched, "crouching in the air arrives")
	check(idler._server_yaw == -1.5 and idler._last_received_input_sequence == 5, "with the rest")
	_snapshots.finish()


## After that only what changed is sent, except to the player it belongs to.
func _check_changes(walker: PlayerController, idler: PlayerController) -> void:
	_snapshots.note(WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, 42)
	_snapshots.note(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, 6)
	_snapshots.start(2)
	check(
		_sent_to(WATCHER).ints == PackedInt32Array([WALKER, 42, Snapshots.ON_FLOOR]),
		"only the mover is sent to someone watching"
	)
	var own := _sent_to(IDLER)
	check(own.ints.size() == 2 * Snapshots.INTS, "a player standing still also hears of themself")
	check(own.ints[3] == IDLER and own.ints[4] == 6, "with the input the server has got to")
	check(_sent_to(WATCHER).ints.size() == Snapshots.INTS, "which nobody else is sent")
	Server._player_states(own.ints, own.floats)
	check(walker._server_position == Vector3(1, 2, 3.5), "the move arrives")
	check(idler._last_received_input_sequence == 6, "and so does the standing player's input count")
	_snapshots.finish()

	# Nobody does anything: nothing for a watcher, their own state for the rest.
	_note_both(Vector3(1, 2, 3.5), 43)
	_snapshots.start(4)
	check(_sent_to(WATCHER).ints.is_empty(), "a still mall sends nothing around")
	check(_sent_to(WALKER).ints == PackedInt32Array([WALKER, 43, 1]), "but each their own")
	_snapshots.finish()

	# Standing up moves nothing, and still has to be seen. So does turning.
	_snapshots.note(WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.5, -0.5, true, false, 44)
	_snapshots.note(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, false, 8)
	_snapshots.start(6)
	var sent := _sent_to(WATCHER)
	check(sent.ints.size() == 2 * Snapshots.INTS, "a turn and a change of stance are both sent")
	Server._player_states(sent.ints, sent.floats)
	check(walker._server_yaw == 0.5 and not idler._server_crouched, "and both arrive")
	_snapshots.finish()

	# Someone has just walked in: they need everyone, moving or not.
	for tick: int in [7, 8]:
		_snapshots.note(
			WALKER, Vector3(1, 2, 3.5), Vector3(0.5, 0, -0.25), 0.5, -0.5, true, false, tick
		)
		_snapshots.note(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, false, tick)
		if tick == 7:
			_snapshots.refresh()
		_snapshots.start(tick)
		var count := _sent_to(WATCHER).ints.size()
		check(
			count == (2 * Snapshots.INTS if tick == 7 else 0), "a newcomer is sent everyone, once"
		)
		_snapshots.finish()


## A snapshot that is cut short or names someone unknown changes nothing.
func _check_bad_snapshots(walker: PlayerController) -> void:
	var floats := PackedFloat32Array([9, 9, 9, 0, 0, 0, 0, 0])
	Server._player_states(PackedInt32Array([WALKER, 50]), floats)
	Server._player_states(PackedInt32Array([WALKER, 50, 0]), floats.slice(0, 7))
	Server._player_states(PackedInt32Array([WALKER, 50, 0, IDLER, 51, 0]), floats)
	check(walker._server_position == Vector3(1, 2, 3.5), "a malformed snapshot is ignored")
	Server._player_states(PackedInt32Array([1234, 50, 0]), floats)
	check(walker._last_received_input_sequence == 44, "and so is one for a player who is not here")


## A player who left is forgotten: if they come back, they are new to everyone.
func _check_leaving() -> void:
	Server._despawn_player_local(IDLER)
	Server._despawn_player_local(WALKER)
	check(_snapshots._sent.is_empty(), "players who left are forgotten")


## Someone far away is sent with every second tick only, but what they did in
## between is never lost.
func _check_distance() -> void:
	var far := Vector3(0, 1, 5 + 2 * Snapshots.NEAR)
	_note_both(far, 1)
	_snapshots.start(8)
	_snapshots.finish()
	_note_both(far + Vector3.RIGHT, 2)
	_snapshots.start(9)
	check(_sent_to(IDLER).ints[0] == IDLER, "a mover far away is left out of an odd tick")
	check(_sent_to(IDLER).ints.size() == Snapshots.INTS, "which carries nobody else")
	check(_sent_to(WALKER).ints[0] == WALKER, "but not for the mover")
	_snapshots.finish()
	# Back where everyone last saw them: whoever is near saw them leave.
	_note_both(far, 3)
	_snapshots.start(10)
	check(_sent_to(IDLER).ints[0] == WALKER, "the next tick carries the mover to everyone")
	_snapshots.finish()
	_note_both(Vector3(0, 1, 5), 4)
	_snapshots.start(11)
	check(_sent_to(IDLER).ints[0] == WALKER, "a mover close by is sent every tick")
	_snapshots.finish()


## A player who has stood still for a while hears of its inputs less often,
## unless it is pushing against something.
func _check_resting() -> void:
	var told := 0
	var told_pushing := 0
	_snapshots.forget(IDLER)
	for tick in range(12, 12 + 2 * Snapshots.SETTLE_TICKS):
		_note_both(Vector3(0, 1, 5), tick)
		_snapshots.start(tick)
		var refresh := tick % Snapshots.REFRESH_TICKS == 0
		var settled := tick > 12 + Snapshots.SETTLE_TICKS
		if settled and not refresh:
			told += _snapshots.for_client(IDLER, false).ints.size()
			told_pushing += _snapshots.for_client(IDLER, true).ints.size()
		elif not settled:
			check(
				not _sent_to(IDLER).ints.is_empty(), "one who has just stopped is told every tick"
			)
		_snapshots.finish()
	check(told > 0, "one who has stood still is told now and then")
	check(told * (Snapshots.ACK_TICKS - 1) < told_pushing, "but not every tick")


## A body that trembles in a corner has not moved; one creeping along has.
func _check_drift() -> void:
	var at := Vector3(0, 1, 5)
	_note_both(at + Vector3(0.000002, 0, 0), 200)
	_snapshots.start(200)
	check(_sent_to(WATCHER).ints.is_empty(), "a trembling body is not sent around")
	_snapshots.finish()
	var sent := 0
	for step in range(1, 9):
		_note_both(at + Vector3(0.0002 * step, 0, 0), 200 + step)
		_snapshots.start(200 + 2 * step)
		sent += _sent_to(WATCHER).ints.size()
		_snapshots.finish()
	check(sent > 0, "one that creeps along is, once it has got somewhere")


## What a player sees of their own movement is what the server makes of it, at
## any delay: the client replays its inputs from the server's floor and gravity.
func _check_jumps(world: Node3D) -> void:
	_block(world, Vector3(0, -1.3, 0), Vector3(60, 0.2, 60))
	_block(world, Vector3(20, -1.1, -3.25), Vector3(4, 0.6, 2.5))
	_block(world, Vector3(-20, 0.55, -5.3), Vector3(4, 0.2, 14)).rotation.x = deg_to_rad(15)
	# What the client sends ends up in its line to the server.
	var line := Line.new()
	var client_root := Node3D.new()
	client_root.name = "Client"
	world.add_child(client_root)
	get_tree().set_multiplayer(line, client_root.get_path())
	for tick in 3:
		await get_tree().physics_frame
	var ahead := Vector2(0, -1)
	for delay in DELAYS:
		_check_jump(world, client_root, line, delay, "standing", Vector3.ZERO, Vector2.ZERO)
		_check_jump(world, client_root, line, delay, "walking", Vector3.ZERO, ahead)
		_check_jump(world, client_root, line, delay, "sprinting", Vector3.ZERO, ahead, "sprint")
		_check_jump(world, client_root, line, delay, "crouching", Vector3.ZERO, ahead, "crouch")
		_check_jump(world, client_root, line, delay, "over a step", Vector3(20, 0, 0), ahead)
		_check_jump(world, client_root, line, delay, "on a ramp", Vector3(-20, 0, 2), ahead)
	get_tree().set_multiplayer(null, client_root.get_path())


## Plays one jump with the server and the client `delay` ticks apart, and
## compares where each of them has the player after the same input.
func _check_jump(
	world: Node3D,
	client_root: Node3D,
	line: Line,
	delay: int,
	how: String,
	at: Vector3,
	move: Vector2,
	held := ""
) -> void:
	var server := _jumper(world, at)
	var client := _jumper(client_root, at)
	line.sent.clear()
	var arriving: Dictionary[int, Array] = {}
	var answers: Dictionary[int, Array] = {}
	var client_at: Array[Vector3] = []
	var last := PlayerInputFrame.new()
	var worst := 0.0
	var top := -INF
	for tick in JUMP_TICKS + delay:
		if answers.has(tick):
			client._sync_state.callv(answers[tick])
		var frame := PlayerInputFrame.new()
		frame.delta = 1.0 / 60
		frame.move = move if tick >= 20 and tick < 95 else Vector2.ZERO
		frame.sprint = held == "sprint"
		frame.crouch = held == "crouch" and tick >= 25 and tick < 60
		frame.jump = tick == 40
		client._submit_and_predict(frame)
		client_at.append(client.global_position)
		if not line.sent.is_empty():
			arriving[tick + delay] = line.sent.pop_back()
		if tick < delay:
			continue
		last.jump = false
		if arriving.has(tick):
			_read(arriving[tick], last)
		server._simulate_input(1.0 / 60, last)
		top = maxf(top, server.global_position.y)
		worst = maxf(worst, server.global_position.distance_to(client_at[tick - delay]))
		answers[tick + delay] = [
			server.global_position,
			server.velocity,
			server.rotation.y,
			server.camera.rotation.x,
			server.is_on_floor(),
			last.sequence,
			server._movement.crouched
		]
	print("jump %s, delay %d: %.4f m off at worst" % [how, delay, worst])
	check(top > at.y + 0.5, "the server saw the jump (%s, delay %d)" % [how, delay])
	check(worst < JUMP_ERROR, "a jump %s is %.3f m off at delay %d" % [how, worst, delay])
	if how == "on a ramp":
		check(server.is_on_floor() and server.global_position.y > at.y + 1, "and went up the ramp")
	server.free()
	client.free()


## Takes over what PlayerController._submit_input would from one message.
func _read(message: Array, frame: PlayerInputFrame) -> void:
	frame.sequence = message[0]
	frame.move = message[1]
	frame.jump = message[2]
	frame.sprint = message[3]
	frame.yaw = message[4]
	frame.pitch = message[5]
	frame.crouch = message[6]


## A player nobody else bumps into, standing on the floor.
func _jumper(parent: Node3D, at: Vector3) -> PlayerController:
	var player := PLAYER.instantiate() as PlayerController
	player.position = at
	player.collision_layer = 0
	parent.add_child(player)
	player.set_physics_process(false)
	player.set_process(false)
	var frame := PlayerInputFrame.new()
	for tick in 30:
		player._simulate_input(1.0 / 60, frame)
	check(player.is_on_floor(), "a player starts on the floor")
	return player


func _block(world: Node3D, at: Vector3, size: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	body.add_child(collision)
	body.position = at
	world.add_child(body)
	return body


## Notes the walker at `at`, and the idler where it always stands.
func _note_both(at: Vector3, sequence: int) -> void:
	_snapshots.note(WALKER, at, Vector3(0.5, 0, -0.25), 0.75, -0.5, true, false, sequence)
	_snapshots.note(IDLER, Vector3(-4, 1.25, 8), Vector3.ZERO, -1.5, 0.25, false, true, sequence)


func _sent_to(peer: int) -> Snapshots.State:
	return _snapshots.for_client(peer, false)


func _player(world: Node3D, id: int) -> PlayerController:
	var player := PLAYER.instantiate() as PlayerController
	player.name = "%s%d" % [Server.PLAYER_NODE_PREFIX, id]
	world.add_child(player)
	player.set_physics_process(false)
	player.set_process(false)
	return player


## Stands in for the connection of a client: keeps what it sends.
class Line:
	extends MultiplayerAPIExtension
	var sent: Array[Array] = []

	func _rpc(_peer: int, _object: Object, _method: StringName, args: Array) -> Error:
		sent.append(args)
		return OK

	func _get_unique_id() -> int:
		return 2
