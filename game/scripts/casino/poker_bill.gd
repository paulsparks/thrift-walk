extends RefCounted
## What the backend is to do for one seat at the poker table (PokerGame): settle
## the bets behind its chips for `amount` tokens, and take `chips` of those
## again as a bet of their own. The bills of a hand are settled together, all
## or none (casinoHand in web/src/lib/tokens/procedures.ts), so that a server
## that stops at any moment leaves everyone's chips open from the same hand.

var place: PokerGame.Seat
## The connection and the account they were at the table on, and the round
## their bets are open on.
var peer := 0
var user_id := ""
var round_id := ""
var amount := 0
var chips := 0
## What the hand brought them, less than 0 if they lost.
var won := 0

var _new_round := ""
var _earned := 0
# What the tally was told, and on which day, to take it back.
var _counted := 0
var _day := ""


## The seat is counted as holding the new bet, if there is one, from now on.
## `open` is what is open on the backend for each account (see PokerTally).
func _init(
	seat: PokerGame.Seat, paid: int, held: int, tally: PokerTally, open: Dictionary[String, int]
) -> void:
	place = seat
	peer = seat.peer
	user_id = seat.user_id
	amount = paid
	chips = held
	won = paid - seat.banked
	round_id = seat.round_id
	_earned = tally.earned(user_id, paid, open)
	_counted = paid - held
	_day = tally.day
	seat.banked = held
	seat.round_id = ""
	if held > 0:
		open.erase(user_id)
		tally.spent(user_id, held, open)
		_new_round = "poker-" + Api.request_id()
		seat.round_id = _new_round


## Refused for good: nothing was paid or taken.
func undo(tally: PokerTally) -> void:
	tally.unpay(user_id, _counted, _earned, _day)
	if chips > 0:
		place.banked = 0
		place.round_id = ""


## The bill as the backend is sent it (see Tokens.settle_hand). `kept` is what
## it kept for chips that were refused: that is given back with the rest, and
## does not count as earned.
func entry(kept: int) -> Dictionary:
	amount += kept
	var seat := {
		"playerId": user_id, "round": round_id, "amount": amount, "earned": _earned, "chips": chips
	}
	if chips > 0:
		seat["newRound"] = _new_round
	return seat


## Asks the backend to settle these seats, again for as long as it cannot be
## reached. Returns whether it did: if not, nothing was changed.
static func settle(seats: Array[Dictionary]) -> bool:
	var hand_id := "hand-" + Api.request_id()
	while true:
		var result: Dictionary = await Casino.bank.call(&"settle_hand", hand_id, seats)
		if result.ok as bool:
			return true
		if not Api.is_outage(result.status as int):
			push_error("Poker: %d seat(s) were not settled: %s" % [seats.size(), str(result)])
			return false
		await Casino.get_tree().create_timer(Casino.retry_ms / 1000.0).timeout
	return false
