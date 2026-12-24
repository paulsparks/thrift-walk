class_name PokerRound
extends RefCounted
## One hand of limit Texas hold'em, from the blinds to the pot being shared
## out. Poker has the stakes and the ranking of hands; PokerGame seats the
## players, keeps their chips and deals the next hand.
##
## It is only the rules. It knows seats, not players, asks nobody for
## anything and draws no card: the pack it is given decides the hand. Chips
## are whole numbers, and none is made or lost: what the players had before
## the hand is what they have after it, less the rake.
##
## Seats are numbered round the table the way the play goes.

## What each seat has left to bet with. What a seat wins is added when the
## hand is over.
var stacks := PackedInt32Array()
## Whether each seat was dealt in, and whether it has folded since.
var dealt: Array[bool] = []
var folded: Array[bool] = []
## What each seat has put in: in this betting round, and over the hand.
var bets := PackedInt32Array()
var paid := PackedInt32Array()
## Each seat's own two cards.
var hole: Array[PackedInt32Array] = []
## The seat with the dealer button.
var button := 0
var street := Poker.Street.PREFLOP
## What a seat must have put in this betting round to stay in, and how many
## bets and raises have made it that.
var level := 0
var raises := 0
## The seat whose turn it is, or -1 when the hand is over.
var turn := -1
var over := false
## Once the hand is over: what each seat won, what the house kept, and how
## the pots went, the main pot first: {"amount": chips, "seats":
## PackedInt32Array of the seats that shared it, "score": the winning hand
## (Poker.score), or 0 if it was won without showing}.
var wins := PackedInt32Array()
var rake := 0
var results: Array[Dictionary] = []
## Whether the hands left at the end were shown.
var shown := false
## Moves made so far in the hand. A client sends it back with a move, so
## that one meant for a turn that has since passed (it ran out of time) is
## not taken for the next.
var moves := 0

# The five cards for the table, face up or not.
var _cards := PackedInt32Array()
# Whether each seat has had its say since the last bet or raise.
var _acted: Array[bool] = []


## Deals a hand. `chips` is what each seat has to play with: a seat with
## none is not dealt in, and at least two must have some. `button_seat` has
## the dealer button and must be dealt in. `pack` has the cards: two for
## each seat dealt in, in the order the play goes starting after the button,
## then the five for the table.
func _init(chips: PackedInt32Array, button_seat: int, pack: PackedInt32Array) -> void:
	stacks = chips.duplicate()
	button = button_seat
	for seat in chips.size():
		dealt.append(chips[seat] > 0)
		folded.append(false)
		_acted.append(false)
		hole.append(PackedInt32Array())
	bets.resize(chips.size())
	paid.resize(chips.size())
	wins.resize(chips.size())
	var order := after(button)
	var next := 0
	for seat in order:
		hole[seat] = pack.slice(next, next + Poker.HOLE)
		next += Poker.HOLE
	_cards = pack.slice(next, next + Poker.BOARD)
	# With two players the button has the small blind and acts first.
	var small := button if order.size() == 2 else order[0]
	var big := order[0] if order.size() == 2 else order[1]
	_put(small, Poker.SMALL_BLIND)
	_put(big, Poker.BIG_BLIND)
	level = Poker.BIG_BLIND
	if order.size() == 2:
		# Between two, a big blind who had less than the blind is only owed
		# what they put in.
		level = maxi(bets[small], bets[big])
	raises = 1
	_turn_after(big)


## How many cards a pack must have to deal `players` in.
static func pack_size(players: int) -> int:
	return players * Poker.HOLE + Poker.BOARD


## The seats to deal a hand to, the one with the dealer button first.
## `players` are the seats with somebody to play it, in the order the play
## goes, starting after the last hand's button, and `regulars` the ones among
## them who have been dealt a hand since they sat down.
##
## Whoever has just sat down starts as the big blind. While two or more
## others are playing, they wait until it comes round to their seat; with one
## other, that one has the button. When a game starts afresh there is nobody
## to be fair to, and everyone is dealt in at once.
static func line_up(players: Array[int], regulars: Array[int]) -> Array[int]:
	if regulars.is_empty() or (regulars.size() == 1 and players.size() > 2):
		return players
	var order := regulars.duplicate()
	# After the button comes the small blind, and whoever sits next to that,
	# on the side the play goes, is the big blind. (With two players the
	# button has the small blind.)
	var small := regulars[mini(1, regulars.size() - 1)]
	var big := players[(players.find(small) + 1) % players.size()]
	if big not in regulars:
		order.append(big)
	return order


## The seats dealt in, in the order the play goes, starting with the one
## after `seat` and ending with `seat` itself if it was dealt in.
func after(seat: int) -> PackedInt32Array:
	var order := PackedInt32Array()
	for step in range(1, dealt.size() + 1):
		var next := (seat + step) % dealt.size()
		if dealt[next]:
			order.append(next)
	return order


## The cards face up on the table.
func board() -> PackedInt32Array:
	return _cards.slice(0, Poker.board_size(street))


## Everything the players have put in.
func pot() -> int:
	var sum := 0
	for amount in paid:
		sum += amount
	return sum


## Whether a seat is still in the hand.
func live(seat: int) -> bool:
	return dealt[seat] and not folded[seat]


## What it costs `seat` to stay in: 0 when it can check. Never more than it
## has (then it is all in).
func to_call(seat: int) -> int:
	return clampi(level - bets[seat], 0, stacks[seat])


## Whether `seat` may bet or raise: the betting round has room for another,
## the seat has the chips for the whole of it, and somebody is left to
## answer.
func can_raise(seat: int) -> bool:
	return (
		raises < Poker.MAX_BETS
		and stacks[seat] >= level - bets[seat] + Poker.bet_size(street)
		and _able(seat) > 0
	)


## What `seat` will have put in this betting round after a bet or raise.
func raise_to() -> int:
	return level + Poker.bet_size(street)


## `seat` makes its move (Poker.Action). False, and nothing happens, if it
## is not that seat's turn or the move is not allowed.
func act(seat: int, action: int) -> bool:
	if over or seat != turn:
		return false
	match action:
		Poker.Action.FOLD:
			folded[seat] = true
		Poker.Action.CALL:
			_put(seat, to_call(seat))
		Poker.Action.RAISE:
			if not can_raise(seat):
				return false
			var target := raise_to()
			_put(seat, target - bets[seat])
			level = target
			raises += 1
			_acted.fill(false)
		_:
			return false
	_acted[seat] = true
	moves += 1
	if _count_live() == 1:
		_finish()
	else:
		_turn_after(seat)
	return true


## `seat` gives up its hand whether or not it is its turn: a player who has
## got up from the table.
func leave(seat: int) -> void:
	if over or not live(seat):
		return
	if seat == turn:
		act(seat, Poker.Action.FOLD)
		return
	folded[seat] = true
	if _count_live() == 1:
		_finish()


func _count_live() -> int:
	var count := 0
	for seat in dealt.size():
		if live(seat):
			count += 1
	return count


## How many seats other than `seat` are in the hand with chips left to bet.
func _able(seat: int) -> int:
	var count := 0
	for other in dealt.size():
		if other != seat and live(other) and stacks[other] > 0:
			count += 1
	return count


## The most any seat has put in this betting round.
func _most_in() -> int:
	var most := 0
	for amount in bets:
		most = maxi(most, amount)
	return most


func _put(seat: int, amount: int) -> void:
	amount = mini(amount, stacks[seat])
	stacks[seat] -= amount
	bets[seat] += amount
	paid[seat] += amount


## Gives the turn to the next seat after `seat` that still has something to
## decide, or ends the betting round if there is none.
func _turn_after(seat: int) -> void:
	for next in after(seat):
		if not live(next) or stacks[next] == 0:
			continue
		var asked := bets[next] < level or not _acted[next]
		if _able(next) == 0:
			# Nobody could answer a bet from it, so it only has a say if
			# somebody has put in more than it has. (The level can be more
			# than anybody has: a big blind who is short still makes it 2.)
			asked = bets[next] < _most_in()
		if asked:
			turn = next
			return
	_end_street()


## Turns up the next cards and starts the next betting round, or goes
## straight on to the end when nobody is left who can bet.
func _end_street() -> void:
	while street < Poker.Street.RIVER:
		street = (street + 1) as Poker.Street
		bets.fill(0)
		_acted.fill(false)
		level = 0
		raises = 0
		var first := -1
		var able := 0
		for seat in after(button):
			if live(seat) and stacks[seat] > 0:
				able += 1
				if first == -1:
					first = seat
		if able >= 2:
			turn = first
			return
	_finish()


## Ends the hand and shares out the pot.
func _finish() -> void:
	over = true
	turn = -1
	var alive: Array[bool] = []
	for seat in dealt.size():
		alive.append(live(seat))
	shown = _count_live() > 1
	var flop_seen := street >= Poker.Street.FLOP or shown
	if shown:
		street = Poker.Street.SHOWDOWN
	_return_uncalled()
	var shared := Poker.pots(paid, alive)
	rake = Poker.rake(pot(), flop_seen)
	var left := rake
	for share in shared:
		var kept := mini(left, share.amount as int)
		share["amount"] = (share.amount as int) - kept
		left -= kept
	rake -= left
	var scores := PackedInt32Array()
	scores.resize(dealt.size())
	if shown:
		for seat in dealt.size():
			if alive[seat]:
				scores[seat] = Poker.best(hole[seat], _cards)
	for share in shared:
		_award(share.amount as int, share.seats as PackedInt32Array, scores)
	bets.fill(0)


## A bet nobody matched goes back to the seat that made it: it was never in
## the pot.
func _return_uncalled() -> void:
	var top := 0
	for seat in dealt.size():
		if paid[seat] > paid[top]:
			top = seat
	var second := 0
	for seat in dealt.size():
		if seat != top:
			second = maxi(second, paid[seat])
	if not live(top) or paid[top] <= second:
		return
	stacks[top] += paid[top] - second
	paid[top] = second


## Gives a pot of `amount` to the best hand among `seats`, shared between
## hands that tie: a chip that cannot be shared goes to the first of them
## after the button.
func _award(amount: int, seats: PackedInt32Array, scores: PackedInt32Array) -> void:
	if amount <= 0 or seats.is_empty():
		return
	var best := 0
	for seat in seats:
		best = maxi(best, scores[seat])
	var winners := PackedInt32Array()
	for seat in after(button):
		if seat in seats and scores[seat] == best:
			winners.append(seat)
	@warning_ignore("integer_division")
	var each := amount / winners.size()
	var odd := amount % winners.size()
	for index in winners.size():
		var share := each + (1 if index < odd else 0)
		stacks[winners[index]] += share
		wins[winners[index]] += share
	# Pots that went the same way read as one.
	if not results.is_empty():
		var last := results[-1]
		if (last.seats as PackedInt32Array) == winners and (last.score as int) == best:
			last["amount"] = (last.amount as int) + amount
			return
	results.append({"amount": amount, "seats": winners, "score": best})
