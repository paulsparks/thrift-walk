extends RefCounted
## Server only. A place at the poker table and whoever has it. Loaded where it
## is used (`preload`), as PokerGame.Seat.

## How many of a player's latest turns are looked at for ones that ran out of
## time.
const TURNS := 10

## Whose it is: an account, PokerGame.HOUSE, or "" for nobody.
var user_id := ""
## The connection they sat down on.
var peer := 0
var name := ""
var chips := 0
## Their chips on the backend: the round their tokens are open bets on, and
## how many tokens that is.
var round_id := ""
var banked := 0
## Tokens are being taken or paid for this seat: it is left alone until that
## is done.
var busy := false
## They have got up. The seat stays theirs until the next hand is dealt, so
## that the hand they were in can be read to the end.
var gone := false
## They asked to get up while `busy`: they are stood up once that is done.
var leaving := false
## They have been dealt a hand since they sat down.
var joined := false
## Turns in a row that ran out of time.
var idle := 0
# Which of the last TURNS turns did.
var _ran_out: Array[bool] = []


func taken() -> bool:
	return not user_id.is_empty()


func plays() -> bool:
	return taken() and not gone and not busy and chips > 0


## More chips are being bought for them. The deal waits for that: otherwise
## asking for chips just then would get a player out of the hand.
func adds_chips() -> bool:
	return busy and chips > 0


## They have been in the game, and are not the house's player.
func regular() -> bool:
	return joined and not gone and chips > 0 and user_id != PokerGame.HOUSE


## Notes how one of their turns ended: with a move, or because it ran out of
## time.
func turn_ended(ran_out: bool) -> void:
	idle = idle + 1 if ran_out else 0
	_ran_out.append(ran_out)
	if _ran_out.size() > TURNS:
		_ran_out.pop_front()


## How many of their last TURNS turns ran out of time.
func slow_turns() -> int:
	return _ran_out.count(true)


func clear() -> void:
	user_id = ""
	peer = 0
	name = ""
	chips = 0
	round_id = ""
	banked = 0
	busy = false
	gone = false
	leaving = false
	joined = false
	idle = 0
	_ran_out.clear()
