class_name BetSlips
extends RefCounted
## Server only. The bets each player has put on a shared table this round,
## one slip for each time they put chips down, in the order they did. It is
## what lets the last chips put on a bet be taken off again: each slip is a
## bet the backend holds open under its own ID, and calling that one off
## gives exactly its tokens back.

# Account -> {spot -> Array of [bet ID, tokens]}, the latest last.
var _slips: Dictionary = {}


## Notes that the player put `amount` tokens on `spot` as the bet `bet_id`.
func add(user_id: String, spot: int, bet_id: String, amount: int) -> void:
	var theirs: Dictionary = _slips.get_or_add(user_id, {})
	(theirs.get_or_add(spot, []) as Array).append([bet_id, amount])


## Takes the player's latest slip on `spot` out. Returns [bet ID, tokens], or
## nothing if they have none there.
func take(user_id: String, spot: int) -> Array:
	var theirs: Dictionary = _slips.get(user_id, {})
	var on_spot: Array = theirs.get(spot, [])
	if on_spot.is_empty():
		return []
	return on_spot.pop_back() as Array


## Forgets every slip: the round is over.
func clear() -> void:
	_slips.clear()
