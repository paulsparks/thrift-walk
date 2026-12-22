extends RefCounted
## Server only. Works out which players' states each client is sent after a
## physics tick (Server._player_states carries them). Mostly a mall is people
## standing and looking, and someone who has not moved is sent to nobody but
## their own client, which needs to hear which of its inputs the server has
## got to. Loaded where it is used (`preload`), as Snapshots.

## One player in a snapshot: INTS whole numbers (peer id, the last input the
## server simulated, flags) and FLOATS numbers (position, velocity, yaw, pitch).
const INTS := 3
const FLOATS := 8
const ON_FLOOR := 1
const CROUCHED := 2
## Every player is sent to everyone at least this often, in physics ticks.
const REFRESH_TICKS := 60
## A player who has moved (meters) or whose speed has changed (meters a second)
## by no more than this has not moved: against a wall, the physics can shift a
## resting body back and forth by a millionth of a meter forever.
const STILL := 0.0005
## Every tick, a client is sent the players who move within NEAR meters of its
## own. Those farther away come with every second tick only: that far off, half
## a tick's worth of motion is less than a pixel.
const NEAR := 16.0
## Clients whose players are this close together (a square, in meters) are sent
## the same players, worked out once.
const CELL := 4.0
## A player who has stood still, without any input, for SETTLE_TICKS hears of
## its inputs every ACK_TICKS only. Until then it does every tick, which is
## what evens out its last few steps.
const SETTLE_TICKS := 60
const ACK_TICKS := 6


## Where one player is this tick, or several players' states one after another.
class State:
	var ints: PackedInt32Array
	var floats: PackedFloat32Array
	var position: Vector3
	var velocity: Vector3
	## Differs from what everyone was last sent.
	var changed := false
	## For how many ticks it has not.
	var still := 0

	func add(other: State) -> void:
		ints.append_array(other.ints)
		floats.append_array(other.floats)


# This tick's states by peer id, and what was last sent to everyone.
var _states: Dictionary[int, State] = {}
var _sent: Dictionary[int, State] = {}
var _tick := 0
var _refresh := true
# What every client is sent this tick, or null when that depends on where its
# player stands: then `_movers`, sorted out into `_near`.
var _shared: State
var _movers: Array[State] = []
var _near: Dictionary[Vector2i, State] = {}


## Notes where a player is after this physics tick.
func note(
	id: int,
	position: Vector3,
	velocity: Vector3,
	yaw: float,
	pitch: float,
	on_floor: bool,
	crouched: bool,
	sequence: int
) -> void:
	var state := State.new()
	state.ints = PackedInt32Array(
		[id, sequence, (ON_FLOOR if on_floor else 0) | (CROUCHED if crouched else 0)]
	)
	state.floats = PackedFloat32Array(
		[position.x, position.y, position.z, velocity.x, velocity.y, velocity.z, yaw, pitch]
	)
	state.position = position
	state.velocity = velocity
	var sent: State = _sent.get(id)
	state.changed = sent == null or _differs(state, sent)
	if not state.changed:
		sent.still += 1
		state.still = sent.still
	_states[id] = state


## Someone has come in who has not been sent anyone standing still: the next
## snapshot carries everyone.
func refresh() -> void:
	_refresh = true


func forget(id: int) -> void:
	_states.erase(id)
	_sent.erase(id)


func is_empty() -> bool:
	return _states.is_empty()


## Call this once all players are noted, then for_client() for each client,
## then finish().
func start(tick: int) -> void:
	_tick = tick
	if _refresh or tick % 2 == 0:
		_shared = _for_everyone(_refresh or tick % REFRESH_TICKS == 0)
		_refresh = false
		return
	_shared = null
	for id: int in _states:
		if _states[id].changed:
			_movers.append(_states[id])
			# Not everyone hears of this, so it goes out next tick as well, even
			# if the player is back where everyone last saw them by then.
			_sent.erase(id)


func finish() -> void:
	_states.clear()
	_movers.clear()
	_near.clear()


## What this client is sent, which may be nothing. A player pushing against
## something (`has_input`) may see it differently, so it is told every tick.
func for_client(peer: int, has_input: bool) -> State:
	var own: State = _states.get(peer)
	var others := _shared if _shared != null else _near_to(own)
	if own == null or own.changed:
		return others
	if own.still > SETTLE_TICKS and not has_input and (_tick + peer) % ACK_TICKS != 0:
		return others
	var states := State.new()
	states.add(others)
	states.add(own)
	return states


## Whether anyone but the player themself needs to hear of `state`, having been
## sent `sent`. The input count moves on every tick; only its owner needs it.
func _differs(state: State, sent: State) -> bool:
	if state.ints[2] != sent.ints[2]:
		return true
	if state.floats == sent.floats:
		return false
	return (
		state.position.distance_to(sent.position) > STILL
		or state.velocity.distance_to(sent.velocity) > STILL
		or state.floats[6] != sent.floats[6]
		or state.floats[7] != sent.floats[7]
	)


## The players who changed, or `all` of them.
func _for_everyone(all: bool) -> State:
	var shared := State.new()
	for id: int in _states:
		var state := _states[id]
		if state.changed or all:
			state.changed = true
			shared.add(state)
			_sent[id] = state
	return shared


## The movers within NEAR of the square of floor that `own` stands on.
func _near_to(own: State) -> State:
	var cell := Vector2i.ZERO
	if own != null:
		cell = Vector2i((Vector2(own.position.x, own.position.z) / CELL).floor())
	if _near.has(cell):
		return _near[cell]
	var near := State.new()
	var middle := (Vector2(cell) + Vector2(0.5, 0.5)) * CELL
	var reach := NEAR + CELL * sqrt(0.5)
	for state in _movers:
		if middle.distance_to(Vector2(state.position.x, state.position.z)) <= reach:
			near.add(state)
	_near[cell] = near
	return near
