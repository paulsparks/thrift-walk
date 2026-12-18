extends RefCounted
## Server only. How often each player may do something: `burst` times at once,
## then once every `refill_seconds`. Kept by account, not by connection, so
## connecting again does not start a player with a full allowance. Loaded
## where it is used (`preload`), as Allowance.

var burst: float
var refill_seconds: float
# key -> {"tokens": float, "at": ticks in ms}.
var _state: Dictionary = {}
var _next_sweep := 0


func _init(at_once: int, seconds: float) -> void:
	burst = float(at_once)
	refill_seconds = seconds


## Takes one from the allowance of the player on connection `id`; false if
## none is left.
func spend(id: int, now: int = Time.get_ticks_msec()) -> bool:
	_sweep(now)
	var key := key_of(id)
	var state: Dictionary = _state.get(key, {"tokens": burst, "at": now})
	var tokens := minf(
		burst, (state.tokens as float) + (now - (state.at as int)) / 1000.0 / refill_seconds
	)
	var allowed := tokens >= 1.0
	_state[key] = {"tokens": tokens - 1.0 if allowed else tokens, "at": now}
	return allowed


## The player's account, or the connection itself if it has none yet.
static func key_of(id: int) -> String:
	var user_id := Server.user_of(id)
	return "user:" + user_id if not user_id.is_empty() else "peer:%d" % id


## How many players have an allowance on record (for tests).
func size() -> int:
	return _state.size()


## Forgets allowances that have filled up again: they are what a newcomer gets.
func _sweep(now: int) -> void:
	if now < _next_sweep:
		return
	_next_sweep = now + 10000
	var full_after := int(burst * refill_seconds * 1000.0)
	for key: String in _state.keys():
		if now - ((_state[key] as Dictionary).at as int) >= full_after:
			_state.erase(key)
