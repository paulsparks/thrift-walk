extends Node3D
## No backend needed: checks the rules of the casino's poker table, limit
## Texas hold'em between the players at it, and the chips the tables stand
## bets in. (holdem_smoke.gd checks the game server's side of the table, and
## tables_smoke.gd how it is played on screen.)
##
## - Poker hands: every five-card hand there is, counted by kind, and the
##   best hand of seven cards against a second way of finding it written
##   here, which tries every five of the seven.
## - The stakes, the rake, and how what was put in is shared into pots.
## - Hands played move by move (poker_round.gd): the blinds, whose turn it
##   is, the cap on raises, a bet nobody called, players all in for less
##   than the rest, pots that are split.
## - Thousands of moves made at random: every hand ends, and every chip is
##   accounted for, by a second way of sharing the pots written here.
## - The house's player (poker_house.gd).
## - What a client will show of what the server tells it.
## - The table in the map, and the chip model.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const CHIP := preload("res://resources/models/mall/chip.glb")
const RANKS: Array[String] = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K"]
const SUITS := "shdc"
# How many of the 2,598,960 five-card hands are of each kind, weakest first.
const KINDS: Array[int] = [1302540, 1098240, 123552, 54912, 10200, 5108, 3744, 624, 36, 4]

var _failed := false
var _mall: Node3D


func _ready() -> void:
	_mall = MALL.instantiate() as Node3D
	get_tree().root.add_child.call_deferred(_mall)
	await _mall.ready
	get_tree().current_scene = _mall
	await get_tree().physics_frame
	_check_hands()
	_check_every_hand()
	_check_seven_cards()
	_check_stakes()
	_check_pack()
	_check_round()
	_check_heads_up()
	_check_all_in()
	_check_leaving()
	_check_random_hands()
	_check_house()
	_check_state()
	_check_names()
	_check_chips()
	_check_room()
	print("POKER_SMOKE_PASS" if not _failed else "POKER_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("POKER_SMOKE_FAIL: " + description)


## Cards by name: "As Td 9c" is the ace of spades, the ten of diamonds and
## the nine of clubs.
func _cards(names: String) -> PackedInt32Array:
	var cards := PackedInt32Array()
	for card_name in names.split(" ", false):
		cards.append(SUITS.find(card_name[1]) * 13 + RANKS.find(card_name[0]))
	return cards


func _score(names: String) -> int:
	return Poker.score(_cards(names))


# --- The rules -------------------------------------------------------------------


func _check_hands() -> void:
	# One of each kind, the weakest first: each beats the one before.
	var ladder: Array[String] = [
		"As Kd 9c 7h 3s",
		"2s 2d 5c 4h 3s",
		"3s 3d 2c 2h 4s",
		"2s 2d 2c 4h 3s",
		"As 2d 3c 4h 5s",
		"2s 4s 5s 7s 8s",
		"2s 2d 2c 3h 3s",
		"2s 2d 2c 2h 3s",
		"As 2s 3s 4s 5s",
		"Ts Js Qs Ks As"
	]
	for index in ladder.size():
		var points := _score(ladder[index])
		check(Poker.kind(points) == index, "%s is %s" % [ladder[index], Poker.NAMES[index]])
		check(Poker.kind_name(points) == Poker.NAMES[index], "and is called that")
		if index > 0:
			check(points > _score(ladder[index - 1]), "%s beats the kind below" % ladder[index])
	# Within a kind.
	check(_score("As Kd 9c 7h 3s") > _score("As Kd 9c 7h 2s"), "the last card decides")
	check(_score("As Kd 9c 7h 3s") == _score("Ah Kc 9s 7d 3c"), "suits do not")
	check(_score("9s 9d Ac 7h 3s") > _score("8s 8d Ac Kh Qs"), "the higher pair wins")
	check(_score("9s 9d Ac 7h 3s") > _score("9h 9c Kc Qh Js"), "then the side cards")
	check(_score("9s 9d 5c 5h As") > _score("9h 9c 4c 4h As"), "two pair by the lower pair")
	check(_score("9s 9d 5c 5h As") > _score("9h 9c 5d 5s Ks"), "then by the card left over")
	check(
		_score("2s 3d 4c 5h 6s") > _score("As 2d 3c 4h 5s"), "a straight to the six beats a wheel"
	)
	check(_score("Ts Jd Qc Kh As") > _score("9s Td Jc Qh Ks"), "and ace high beats them all")
	check(
		Poker.kind(_score("Qs Kd Ac 2h 3s")) == Poker.Kind.HIGH_CARD, "no straight round the corner"
	)
	check(_score("3s 3d 3c 2h 2s") > _score("2s 2d 2c Ah As"), "a full house by its three")
	check(_score("As 9s 7s 5s 3s") > _score("Ks Qs Js 9s 8s"), "a flush by its top card")
	# Seven cards: the best five are found.
	check(Poker.kind(_score("As Ad Ac Kh Ks Kd 2c")) == Poker.Kind.FULL_HOUSE, "two threes fill up")
	check(_score("As Ad Ac Kh Ks Kd 2c") == _score("As Ad Ac Kh Ks 3d 2c"), "aces over kings")
	check(_score("As Ad Kc Kh Qs Qd 2c") == _score("As Ad Kc Kh Qs 3d 2c"), "three pairs are two")
	check(Poker.kind(_score("2s 3s 4s 5s 6s Ad Ah")) == Poker.Kind.STRAIGHT_FLUSH, "over a pair")
	check(Poker.kind(_score("2s 3s 4s 5s 9s 6d 7h")) == Poker.Kind.FLUSH, "a flush over a straight")
	check(
		Poker.kind(_score("2s 3s 4s 5s 6s 9s 7h")) == Poker.Kind.STRAIGHT_FLUSH, "the five in a row"
	)
	check(
		((_score("5s 6d 7c 8h 9s Td Jc") >> 16) & 15) == 11, "the highest straight of seven cards"
	)
	check(
		Poker.kind(_score("As 2s 3s 4s 5d 5s Kd")) == Poker.Kind.STRAIGHT_FLUSH, "a wheel in spades"
	)


## Every five-card hand there is, counted by kind.
func _check_every_hand() -> void:
	var counts := PackedInt32Array()
	counts.resize(Poker.NAMES.size())
	var hand := PackedInt32Array([0, 0, 0, 0, 0])
	for first in Cards.COUNT:
		hand[0] = first
		for second in range(first + 1, Cards.COUNT):
			hand[1] = second
			for third in range(second + 1, Cards.COUNT):
				hand[2] = third
				for fourth in range(third + 1, Cards.COUNT):
					hand[3] = fourth
					for fifth in range(fourth + 1, Cards.COUNT):
						hand[4] = fifth
						counts[Poker.score(hand) >> 20] += 1
	for index in KINDS.size():
		check(
			counts[index] == KINDS[index],
			"%d hands are %s: %d" % [KINDS[index], Poker.NAMES[index], counts[index]]
		)


## The best hand in seven cards, against trying every five of them here.
func _check_seven_cards() -> void:
	var shuffle := RandomNumberGenerator.new()
	shuffle.seed = 20261210
	var kinds := {}
	for round in 1500:
		var pack := _shuffled(shuffle, 9)
		var board := pack.slice(4)
		var ours := pack.slice(0, 2)
		var theirs := pack.slice(2, 4)
		var mine := Poker.best(ours, board)
		var other := Poker.best(theirs, board)
		var wanted := _compare(_best_of(ours + board), _best_of(theirs + board))
		check(signi(mine - other) == wanted, "who wins with %s %s on %s" % [ours, theirs, board])
		check(Poker.kind(mine) == (_best_of(ours + board)[0] as int), "and with what: %s" % ours)
		kinds[Poker.kind(mine)] = true
	check(kinds.size() >= 7, "a good spread of hands was tried: %d kinds" % kinds.size())


func _shuffled(shuffle: RandomNumberGenerator, count: int) -> PackedInt32Array:
	var pack := PackedInt32Array(range(Cards.COUNT))
	for place in count:
		var other := shuffle.randi_range(place, Cards.COUNT - 1)
		var card := pack[place]
		pack[place] = pack[other]
		pack[other] = card
	return pack.slice(0, count)


## The best five of `cards`, as [kind, then the cards that decide].
func _best_of(cards: PackedInt32Array) -> Array:
	var best: Array = []
	for left in cards.size():
		for out in range(left + 1, cards.size()):
			var five := PackedInt32Array()
			for index in cards.size():
				if index != left and index != out:
					five.append(cards[index])
			var worth := _five(five)
			if best.is_empty() or _compare(worth, best) > 0:
				best = worth
	return best


func _compare(ours: Array, theirs: Array) -> int:
	for index in ours.size():
		if ours[index] != theirs[index]:
			return 1 if (ours[index] as int) > (theirs[index] as int) else -1
	return 0


## What five cards are worth, the plain way: [kind, then their values, those
## there are most of first and the highest first among those].
func _five(cards: PackedInt32Array) -> Array:
	var values: Array[int] = []
	var times := {}
	var suited := true
	for card in cards:
		var value := 14 if card % 13 == 0 else card % 13 + 1
		values.append(value)
		times[value] = (times.get(value, 0) as int) + 1
		@warning_ignore("integer_division")
		suited = suited and card / 13 == cards[0] / 13
	values.sort_custom(
		func(a: int, b: int) -> bool:
			return a > b if times[a] == times[b] else (times[a] as int) > (times[b] as int)
	)
	var straight := times.size() == 5 and values[0] - values[4] == 4
	if times.size() == 5 and values[0] == 14 and values[1] == 5:
		straight = true
		values = [5, 4, 3, 2, 1]
	var most := times[values[0]] as int
	var kind := Poker.Kind.HIGH_CARD
	if straight and suited:
		kind = Poker.Kind.ROYAL_FLUSH if values[0] == 14 else Poker.Kind.STRAIGHT_FLUSH
	elif most == 4:
		kind = Poker.Kind.FOUR
	elif most == 3 and times.size() == 2:
		kind = Poker.Kind.FULL_HOUSE
	elif suited:
		kind = Poker.Kind.FLUSH
	elif straight:
		kind = Poker.Kind.STRAIGHT
	elif most == 3:
		kind = Poker.Kind.THREE
	elif most == 2:
		kind = Poker.Kind.TWO_PAIR if times.size() == 3 else Poker.Kind.PAIR
	var worth: Array = [kind]
	worth.append_array(values)
	return worth


# --- The stakes and the pots ---------------------------------------------------------


## How `paid` is shared into pots, as "9:012 14:12": 9 chips between seats
## 0, 1 and 2, then 14 between seats 1 and 2. The seats in `out` have folded.
func _pots(paid: Array[int], out: Array[int] = []) -> String:
	var live: Array[bool] = []
	for seat in paid.size():
		live.append(paid[seat] > 0 and seat not in out)
	var words := PackedStringArray()
	for pot in Poker.pots(PackedInt32Array(paid), live):
		var seats := ""
		for seat in pot.seats as PackedInt32Array:
			seats += str(seat)
		words.append("%d:%s" % [pot.amount as int, seats])
	return " ".join(words)


func _check_stakes() -> void:
	check(
		Poker.bet_size(Poker.Street.PREFLOP) == 2 and Poker.bet_size(Poker.Street.FLOP) == 2,
		"a bet is 2 before the fourth card"
	)
	check(
		Poker.bet_size(Poker.Street.TURN) == 4 and Poker.bet_size(Poker.Street.RIVER) == 4,
		"and 4 from it"
	)
	var up: Array[int] = []
	for street: int in Poker.Street.values():
		up.append(Poker.board_size(street as Poker.Street))
	check(up == [0, 3, 4, 5, 5], "three cards, then one, then one: %s" % str(up))
	check(Poker.rake(19, true) == 0 and Poker.rake(20, true) == 1, "a chip of every twenty")
	check(Poker.rake(59, true) == 2 and Poker.rake(60, true) == 3, "of every whole twenty")
	check(Poker.rake(400, true) == 3, "and three at most")
	check(Poker.rake(100, false) == 0, "nothing of a pot that saw no flop")
	check((Poker.BUY_INS.min() as int) >= Poker.BIG_BLIND * 5, "the smallest buy-in lasts a while")
	# Pots.
	check(_pots([10, 10, 10]) == "30:012", "one pot when everyone put in the same")
	check(_pots([10, 4, 10], [1]) == "24:02", "what a folded player put in stays in it")
	check(_pots([0, 10, 10]) == "20:12", "a seat that is not in the hand has no part")
	check(_pots([3, 10, 10]) == "9:012 14:12", "all in for 3: a side pot for the rest")
	check(_pots([3, 7, 10, 10]) == "12:0123 12:123 6:23", "two all in: two side pots")
	check(_pots([3, 6, 10, 10], [1]) == "12:023 17:23", "a folded player's chips go where they fit")
	check(_pots([5, 8, 5], [1]) == "18:02", "and over the top of everyone, to the last pot")
	var alone := Poker.pots(PackedInt32Array([1, 2, 0]), [false, false, true] as Array[bool])
	check(alone.size() == 1 and (alone[0].amount as int) == 3, "blinds left behind are a pot")
	check((alone[0].seats as PackedInt32Array) == PackedInt32Array([2]), "for whoever is left")
	check(
		Poker.distinct(_cards("As Kd 9c")) and not Poker.distinct(_cards("As Kd As")),
		"no card twice"
	)
	check(not Poker.distinct(PackedInt32Array([0, 52])), "and nothing that is not a card")


# --- A hand, move by move ------------------------------------------------------------


## A hand for seats with `chips` each (0: nobody there), the dealer button
## at `button`, and the cards named: two for each seat dealt in, starting
## after the button, then five for the table.
func _deal(chips: Array[int], button: int, names: String) -> PokerRound:
	return PokerRound.new(PackedInt32Array(chips), button, _cards(names))


## Makes the moves named, each for the seat whose turn it is: f to fold, c
## to call or check, r to bet or raise. False as soon as one is refused.
func _play(hand: PokerRound, moves: String) -> bool:
	for move in moves.split(" ", false):
		if not hand.act(hand.turn, "fcr".find(move)):
			return false
	return true


func _sum(amounts: PackedInt32Array) -> int:
	var sum := 0
	for amount in amounts:
		sum += amount
	return sum


## Three players, to a showdown: aces at seat 1, kings at seat 2.
func _check_round() -> void:
	var hand := _deal([20, 20, 20], 0, "As Ah Ks Kh 8c 4d 2s 7d 9c Jh 3d")
	check(hand.hole[1] == _cards("As Ah") and hand.hole[0] == _cards("8c 4d"), "cards go round")
	check(hand.bets == PackedInt32Array([0, 1, 2]), "the blinds are in, after the button")
	check(hand.stacks == PackedInt32Array([20, 19, 18]) and hand.pot() == 3, "from their chips")
	check(hand.turn == 0 and hand.to_call(0) == 2, "the seat after the big blind is first")
	check(hand.can_raise(0) and hand.raise_to() == 4, "it can raise to 4")
	check(hand.street == Poker.Street.PREFLOP and hand.board().is_empty(), "no card is up yet")
	check(not hand.act(1, Poker.Action.CALL), "nobody moves out of turn")
	check(not hand.act(0, 7), "and there are three moves, no more")
	check(_play(hand, "c c") and hand.turn == 2, "called round, the big blind has a say")
	check(hand.to_call(2) == 0, "and may check")
	check(_play(hand, "r c c"), "or raise, and be called")
	check(hand.street == Poker.Street.FLOP and hand.board() == _cards("2s 7d 9c"), "the flop")
	check(hand.pot() == 12 and _sum(hand.bets) == 0, "12 in the pot, and a new round of bets")
	check(hand.turn == 1 and hand.to_call(1) == 0, "the seat after the button is first now")
	check(_play(hand, "r r f r r"), "a bet and three raises, and one fold")
	check(hand.raises == Poker.MAX_BETS and not hand.can_raise(1), "that is the cap")
	check(not _play(hand, "r") and hand.turn == 1, "a fifth is refused, and the turn stays")
	check(_play(hand, "c") and hand.street == Poker.Street.TURN, "a call ends the round")
	check(hand.board().size() == 4 and hand.pot() == 28, "the fourth card, with 28 in the pot")
	check(hand.raise_to() == 4, "bets are 4 now")
	check(_play(hand, "c c") and hand.street == Poker.Street.RIVER, "checked round: the river")
	check(not hand.over and _play(hand, "r c"), "a bet and a call")
	check(hand.over and hand.turn == -1 and hand.shown, "end the hand, and the cards are shown")
	check(hand.street == Poker.Street.SHOWDOWN and hand.board().size() == 5, "all five up")
	check(hand.rake == 1, "the house keeps 1 of the 36")
	check(hand.stacks == PackedInt32Array([16, 39, 4]), "the aces take the other 35")
	check(hand.wins == PackedInt32Array([0, 35, 0]), "and nobody else anything")
	check(hand.results.size() == 1, "one pot")
	var result: Dictionary = hand.results[0]
	check(
		(
			(result.amount as int) == 35
			and (result.seats as PackedInt32Array) == PackedInt32Array([1])
		),
		"theirs"
	)
	check(Poker.kind(result.score as int) == Poker.Kind.PAIR, "with a pair")
	check(not hand.act(1, Poker.Action.CALL), "a finished hand takes no more moves")
	# A pot shared: two play the table's straight. The chip that cannot be
	# shared goes to the first of them after the button.
	hand = _deal([20, 20, 20], 0, "2c 3d 2h 3s 2d 3c Ts Js Qd Kh Ac")
	check(_play(hand, "c f c") and hand.street == Poker.Street.FLOP, "one folds the small blind")
	check(hand.turn == 2, "and the next seat still in is first")
	check(_play(hand, "c c c c c c") and hand.over, "checked to the end")
	check(hand.stacks == PackedInt32Array([20, 19, 21]), "5 shared: 3 and 2")
	result = hand.results[0]
	check((result.seats as PackedInt32Array) == PackedInt32Array([2, 0]), "between the two")
	check(Poker.kind(result.score as int) == Poker.Kind.STRAIGHT and hand.rake == 0, "no rake")


## Two players: the button has the small blind and moves first, then last.
func _check_heads_up() -> void:
	var pack := "As Ah Ks Kh 2d 7c 9h Jd 3s"
	var hand := _deal([0, 20, 0, 20, 0], 3, pack)
	check(hand.dealt == ([false, true, false, true, false] as Array[bool]), "two are dealt in")
	check(hand.hole[1] == _cards("As Ah") and hand.hole[3] == _cards("Ks Kh"), "two cards each")
	check(hand.hole[0].is_empty(), "and none for an empty seat")
	check(hand.bets[3] == 1 and hand.bets[1] == 2, "the button has the small blind")
	check(hand.turn == 3, "and moves first")
	# A fold before the flop: the blind is won without a card shown.
	check(_play(hand, "f") and hand.over and not hand.shown, "a fold ends it")
	check(hand.street == Poker.Street.PREFLOP and hand.board().is_empty(), "nothing is turned up")
	check(hand.stacks == PackedInt32Array([0, 21, 0, 19, 0]), "the big blind wins the small")
	check(hand.rake == 0 and (hand.results[0].score as int) == 0, "no rake, no hand named")
	check((hand.results[0].amount as int) == 2, "what nobody called was never in the pot")
	hand = _deal([0, 20, 0, 20, 0], 3, pack)
	check(_play(hand, "c") and hand.turn == 1, "a call, and the big blind may raise")
	check(_play(hand, "c") and hand.street == Poker.Street.FLOP, "or check")
	check(hand.turn == 1, "after the flop the button is last")
	# A bet nobody calls goes back to whoever made it.
	check(_play(hand, "r f") and hand.over and not hand.shown, "a bet, and a fold")
	check(hand.stacks == PackedInt32Array([0, 22, 0, 18, 0]), "wins what was called")
	check((hand.results[0].amount as int) == 4 and hand.pot() == 4, "4, not the 6 on the table")


## Players without the chips for a call play for what they matched.
func _check_all_in() -> void:
	# Aces all in for 3 at seat 0; kings and queens bet on.
	var hand := _deal([3, 20, 20], 2, "As Ah Ks Kh Qs Qh 2d 7c 9h Jd 3s")
	check(_play(hand, "r") and hand.turn == 0, "a raise to 4 comes to the short stack")
	check(hand.to_call(0) == 2 and not hand.can_raise(0), "it can only put in what it has")
	check(_play(hand, "c c") and hand.stacks[0] == 0, "all in")
	check(hand.street == Poker.Street.FLOP and hand.turn == 1, "the others play on")
	check(_play(hand, "r c c c c c") and hand.over, "a bet, a call, and checks to the end")
	check(hand.paid == PackedInt32Array([3, 6, 6]), "3, 6 and 6 were put in")
	check(hand.results.size() == 2, "two pots")
	check((hand.results[0].amount as int) == 9, "9 that the aces could win")
	check((hand.results[0].seats as PackedInt32Array) == PackedInt32Array([0]), "and did")
	check((hand.results[1].amount as int) == 6, "and 6 on the side")
	check((hand.results[1].seats as PackedInt32Array) == PackedInt32Array([1]), "for the kings")
	check(hand.stacks == PackedInt32Array([9, 20, 14]) and hand.rake == 0, "every chip")
	# All in before the flop with nobody left to bet: the cards run out.
	hand = _deal([2, 20], 0, "Ks Kh As Ah 2d 7c 9h Jd 3s")
	check(_play(hand, "c") and hand.over and hand.shown, "a call for the last chip ends it")
	check(hand.board().size() == 5, "with all five cards turned up")
	check(hand.stacks == PackedInt32Array([4, 18]), "and the best hand paid: the aces double")
	# A big blind that is short: the caller gets back what was over it.
	hand = _deal([20, 1], 0, "As Ah Ks Kh 2d 7c 9h Jd 3s")
	check(hand.paid == PackedInt32Array([1, 1]), "a big blind of 1 is all in, for 1 each")
	check(hand.over and hand.shown, "nothing is left to call: the cards run out at once")
	check(hand.stacks == PackedInt32Array([19, 2]), "for 1 each, not 2")
	check((hand.results[0].amount as int) == 2, "a pot of 2")
	# With a third player the blind is still 2 to everyone else.
	hand = _deal([20, 20, 1], 0, "Ks Kh As Ah Qs Qh 2d 7c 9h Jd 3s")
	check(hand.turn == 0 and hand.to_call(0) == 2, "a short big blind is still a blind of 2")
	# Until only the two blinds are left, at 1 each: nothing more to ask.
	check(_play(hand, "f") and hand.over and hand.shown, "the small blind has matched it")
	check(hand.paid == PackedInt32Array([0, 1, 1]), "for 1 each")
	check(hand.stacks == PackedInt32Array([20, 19, 2]), "and the aces win the pot of 2")


## A player who gets up gives up their hand, whoever's turn it is.
func _check_leaving() -> void:
	var pack := "As Ah Ks Kh 8c 4d 2s 7d 9c Jh 3d"
	var hand := _deal([20, 20, 20], 0, pack)
	hand.leave(2)
	check(hand.folded[2] and not hand.over and hand.turn == 0, "out of turn: the hand goes on")
	hand.leave(0)
	check(hand.over and not hand.shown, "in turn it is a fold")
	check(hand.stacks == PackedInt32Array([20, 22, 18]), "the one left takes what was put in")
	hand.leave(1)
	check(hand.stacks == PackedInt32Array([20, 22, 18]), "leaving a finished hand changes nothing")
	# Both blinds get up before anyone has called.
	hand = _deal([20, 20, 20], 0, pack)
	hand.leave(1)
	hand.leave(2)
	check(hand.over and hand.stacks == PackedInt32Array([23, 19, 18]), "the blinds are won")


## Hands played by chance, with chips and seats by chance too: each one
## ends, and each chip is where the rules say.
func _check_random_hands() -> void:
	var dice := RandomNumberGenerator.new()
	dice.seed = 52
	var counted := {"hands": 0, "shown": 0, "side": 0, "raked": 0, "split": 0}
	for round in 1500:
		var chips: Array[int] = []
		var players := 0
		for seat in Poker.SEATS:
			var sits := dice.randf() < 0.7
			chips.append(dice.randi_range(1, 30) if sits else 0)
			players += 1 if sits else 0
		if players < 2:
			continue
		var button := dice.randi_range(0, Poker.SEATS - 1)
		while chips[button] == 0:
			button = (button + 1) % Poker.SEATS
		var pack := _shuffled(dice, PokerRound.pack_size(players))
		var hand := PokerRound.new(PackedInt32Array(chips), button, pack)
		var moves := 0
		while not hand.over and moves < 200:
			moves += 1
			var luck := dice.randf()
			if luck < 0.03:
				hand.leave(dice.randi_range(0, Poker.SEATS - 1))
			elif luck < 0.4 and hand.can_raise(hand.turn):
				check(hand.act(hand.turn, Poker.Action.RAISE), "a raise that is allowed is made")
			elif luck < 0.4:
				check(not hand.act(hand.turn, Poker.Action.RAISE), "one that is not is refused")
			else:
				var action := Poker.Action.FOLD if luck < 0.5 else Poker.Action.CALL
				check(hand.act(hand.turn, action), "a fold or a call is always allowed")
		check(hand.over, "hand %d ends" % round)
		if not hand.over:
			break
		_check_books(hand, chips, "hand %d" % round)
		counted["hands"] += 1
		counted["shown"] += 1 if hand.shown else 0
		counted["side"] += 1 if hand.results.size() > 1 else 0
		counted["raked"] += 1 if hand.rake > 0 else 0
		for result in hand.results:
			counted["split"] += 1 if (result.seats as PackedInt32Array).size() > 1 else 0
	check(
		(
			(counted.hands as int) > 1000
			and (counted.shown as int) > 300
			and (counted.side as int) > 60
			and (counted.raked as int) > 150
			and (counted.split as int) > 5
		),
		"hands of every sort were played: %s" % str(counted)
	)


## A finished hand has every chip accounted for.
func _check_books(hand: PokerRound, chips: Array[int], what: String) -> void:
	var before := 0
	for amount in chips:
		before += amount
	check(_sum(hand.stacks) + hand.rake == before, "%s: no chip is made or lost" % what)
	check(
		_sum(hand.wins) + hand.rake == hand.pot(), "%s: the pot is shared out, less the rake" % what
	)
	check(
		hand.rake <= Poker.RAKE_MAX and hand.rake <= hand.pot() / Poker.RAKE_PER, "%s: rake" % what
	)
	var flop_seen := hand.shown or hand.board().size() >= Poker.FLOP
	check(flop_seen or hand.rake == 0, "%s: no rake without a flop" % what)
	var shared := 0
	for result in hand.results:
		shared += result.amount as int
		check(
			not (result.seats as PackedInt32Array).is_empty(), "%s: every pot is somebody's" % what
		)
	check(shared == _sum(hand.wins), "%s: the pots are what was won" % what)
	var top := 0
	var second := 0
	for seat in chips.size():
		check(hand.stacks[seat] >= 0, "%s: nobody owes" % what)
		check(
			hand.stacks[seat] == chips[seat] - hand.paid[seat] + hand.wins[seat],
			"%s: seat %d has what it had, less its bets, plus its winnings" % [what, seat]
		)
		check(hand.live(seat) or hand.wins[seat] == 0, "%s: a folded hand wins nothing" % what)
		if hand.paid[seat] > hand.paid[top]:
			top = seat
	for seat in chips.size():
		if seat != top:
			second = maxi(second, hand.paid[seat])
	check(
		not hand.live(top) or hand.paid[top] <= second,
		"%s: nobody is left with a bet in that was not called" % what
	)
	if hand.shown:
		check(hand.wins == _shares(hand), "%s: the pots went to the best hands" % what)


## Who wins what at a showdown, the plain way: the pot is built up a layer
## at a time from the smallest stake still in, each layer for the players
## who paid into it, and its best hand found by trying every five cards.
func _shares(hand: PokerRound) -> PackedInt32Array:
	var left := hand.paid.duplicate()
	var wins := PackedInt32Array()
	wins.resize(left.size())
	var layers: Array[Array] = []
	while true:
		var low := 0
		for seat in left.size():
			if hand.live(seat) and left[seat] > 0 and (low == 0 or left[seat] < low):
				low = left[seat]
		if low == 0:
			break
		var amount := 0
		var players: Array[int] = []
		for seat in left.size():
			if hand.live(seat) and left[seat] >= low:
				players.append(seat)
			var take := mini(left[seat], low)
			amount += take
			left[seat] -= take
		layers.append([amount, players])
	layers[-1][0] = (layers[-1][0] as int) + _sum(left)
	var rake := hand.rake
	for layer in layers:
		var kept := mini(rake, layer[0] as int)
		rake -= kept
		var amount := (layer[0] as int) - kept
		var best: Array = []
		var winners: Array[int] = []
		# From the seat after the button, as the odd chips go.
		for step in range(1, left.size() + 1):
			var seat := (hand.button + step) % left.size()
			if seat not in (layer[1] as Array):
				continue
			var worth := _best_of(hand.hole[seat] + hand.board())
			var against := 1 if best.is_empty() else _compare(worth, best)
			if against > 0:
				best = worth
				winners = [seat]
			elif against == 0:
				winners.append(seat)
		for index in winners.size():
			@warning_ignore("integer_division")
			wins[winners[index]] += amount / winners.size()
			wins[winners[index]] += 1 if index < amount % winners.size() else 0
	return wins


# --- The house's player --------------------------------------------------------------


func _check_house() -> void:
	var house := PokerHouse.new(11)
	var none := PackedInt32Array()
	var aces := house.strength(_cards("As Ah"), none)
	var rags := house.strength(_cards("7s 2h"), none)
	check(aces > 0.7 and rags < 0.5, "it knows aces from rags: %.2f and %.2f" % [aces, rags])
	check(
		house.strength(_cards("As Ks"), _cards("Qs Js Ts 2d 3c")) == 1.0,
		"and a hand that cannot lose"
	)
	check(
		house.strength(_cards("2c 3d"), _cards("As Ks Qs Js Ts")) == 0.5,
		"and one that can only tie"
	)
	# It plays itself: every move it chooses is one the hand allows.
	var dice := RandomNumberGenerator.new()
	dice.seed = 99
	var chosen := {}
	var refused := 0
	for round in 60:
		var hand := PokerRound.new(PackedInt32Array([40, 40]), round % 2, _shuffled(dice, 9))
		while not hand.over:
			var action := house.choose(hand, hand.turn)
			chosen[action] = (chosen.get(action, 0) as int) + 1
			if not hand.act(hand.turn, action):
				refused += 1
				break
	check(refused == 0, "the house only makes moves that are allowed")
	check(chosen.size() == 3, "it folds, calls and raises: %s" % str(chosen))
	# With nothing to call it never folds.
	var hand := _deal([40, 40], 0, "7s 2h As Ah 3d 8c 9h Jd 4s")
	check(_play(hand, "c") and hand.to_call(1) == 0, "a hand it may check")
	for attempt in 30:
		check(house.choose(hand, 1) != Poker.Action.FOLD, "the house does not fold for nothing")
	# The same start, the same game: so a test can repeat it.
	var first := PokerHouse.new(5)
	var second := PokerHouse.new(5)
	hand = _deal([40, 40], 0, "Ks Qh As Ah 3d 8c 9h Jd 4s")
	var same := true
	for attempt in 20:
		same = same and first.choose(hand, 0) == second.choose(hand, 0)
	check(same, "two houses started alike choose alike")


# --- What a client shows ---------------------------------------------------------------


## A table as the server describes it to the player in seat 1.
func _table_state() -> Dictionary:
	var none := PackedInt32Array()
	return {
		"seats":
		[
			{"name": "Ann", "chips": 18, "state": 2, "bet": 2, "cards": none},
			{"name": "Dee", "chips": 34, "state": 2, "bet": 4, "cards": none},
			{"name": "House", "chips": 396, "state": 3, "bet": 0, "cards": none, "house": true},
			{"name": "", "chips": 0, "state": 0, "bet": 0, "cards": none},
			{"name": "Bo", "chips": 7, "state": 1, "bet": 0, "cards": none, "waits": true}
		],
		"hand": 3,
		"button": 0,
		"street": Poker.Street.FLOP,
		"board": _cards("As 8s 9h"),
		"pot": 14,
		"turn": 1,
		"over": false,
		"call": 2,
		"raise": 6,
		"left": 21000,
		"you": 1,
		"hole": _cards("Ah Ad")
	}


## The table with one thing in it changed.
func _altered(path: Array, value: Variant) -> Dictionary:
	var state := _table_state().duplicate(true)
	var target: Variant = state
	for step: Variant in path.slice(0, -1):
		target = target[step]
	target[path[-1]] = value
	return state


func _check_state() -> void:
	var state := _table_state()
	var shown := PokerGame.checked_state(state)
	check(not shown.is_empty() and (shown.seats as Array).size() == Poker.SEATS, "a table is shown")
	check(
		(shown.pot as int) == 14 and (shown.call as int) == 2 and (shown.raise as int) == 6,
		"as sent"
	)
	check((shown.board as PackedInt32Array) == _cards("As 8s 9h"), "with its cards")
	check(str(shown.seats[0].name) == "Ann" and (shown.seats[0].chips as int) == 18, "and players")
	for index in Poker.SEATS:
		var place: Dictionary = shown.seats[index]
		check((place.house as bool) == (index == 2), "seat %d: which is the house's player" % index)
		check(
			(place.waits as bool) == (index == 4), "seat %d: and who waits to be dealt in" % index
		)
	PokerGame._state(state)
	check(PokerGame.seated() and PokerGame.seat == 1 and PokerGame.my_turn(), "this player's turn")
	check(PokerGame.hole == _cards("Ah Ad") and PokerGame.turn_left() > 20000, "and cards")
	# What is not a table is not shown at all.
	var bad: Array[Dictionary] = [
		_altered(["seats"], (state.seats as Array).slice(0, 4)),
		_altered(["seats"], "five"),
		_altered(["board"], _cards("As 8s")),
		_altered(["board"], _cards("As 8s 8s")),
		_altered(["seats", 0, "cards"], _cards("Kd")),
		_altered(["seats", 0, "cards"], _cards("As Kd")),
		_altered(["seats", 1, "cards"], _cards("Kd Kc")),
		_altered(["hole"], _cards("As Kd"))
	]
	for index in bad.size():
		check(PokerGame.checked_state(bad[index]).is_empty(), "nonsense %d is not a table" % index)
	PokerGame._state(bad[2])
	check(PokerGame.table.is_empty() and not PokerGame.seated(), "and clears what was shown")
	check(PokerGame.hole.is_empty() and PokerGame.turn_left() == 0, "cards and all")
	# What is only out of range is brought into it.
	shown = PokerGame.checked_state(_altered(["seats", 0, "chips"], -5))
	check((shown.seats[0].chips as int) == 0, "nobody has less than no chips")
	shown = PokerGame.checked_state(_altered(["seats", 0, "name"], "A".repeat(60)))
	check(str(shown.seats[0].name).length() == PokerGame.NAME_LENGTH, "a name is cut to fit")
	shown = PokerGame.checked_state(_altered(["seats", 0, "state"], 9))
	check(
		(shown.seats[0].state as int) == PokerGame.SeatState.FOLDED,
		"a seat's state is one there is"
	)
	shown = PokerGame.checked_state(_altered(["seats", 0, "cards"], PackedInt32Array([52, 3])))
	check(
		(shown.seats[0].cards as PackedInt32Array).is_empty(),
		"cards that are not cards are not shown"
	)
	shown = PokerGame.checked_state(_altered(["turn"], 99))
	check((shown.turn as int) == Poker.SEATS - 1, "the turn is a seat")
	shown = PokerGame.checked_state(_altered(["pot"], "lots"))
	check((shown.pot as int) == 0, "and a pot that is not a number is none")
	var many: Array[Dictionary] = []
	for index in 9:
		many.append({"amount": 2, "seats": PackedInt32Array([index, 1]), "score": 1 << 30})
	shown = PokerGame.checked_state(_altered(["results"], many))
	check((shown.results as Array).size() == PokerGame.RESULTS, "only so many pots are read")
	check(
		(shown.results[5].seats as PackedInt32Array) == PackedInt32Array([1]),
		"a winner that is not a seat is left out"
	)
	check(
		Poker.kind(shown.results[0].score as int) == Poker.Kind.ROYAL_FLUSH, "and a hand is a hand"
	)
	# How a hand that ended is told.
	var board := _cards("As 8s 9h 9d Qc")
	var full := Poker.best(_cards("Ah Ad"), board)
	state["results"] = [{"amount": 14, "seats": PackedInt32Array([1]), "score": full}]
	var said := PokerGame.result_text(state, 1)
	check(said == "You win 14 with a full house.", said)
	said = PokerGame.result_text(state, 0)
	check(said == "Dee wins 14 with a full house.", said)
	state["results"] = [{"amount": 3, "seats": PackedInt32Array([0]), "score": 0}]
	said = PokerGame.result_text(state, 1)
	check(said == "Ann wins 3.", said)
	var pair := Poker.best(_cards("Kh Kd"), board)
	state["results"] = [
		{"amount": 9, "seats": PackedInt32Array([1]), "score": full},
		{"amount": 6, "seats": PackedInt32Array([0, 4]), "score": pair}
	]
	said = PokerGame.result_text(state, 1)
	check(said == "You win 9 with a full house. Ann and Bo share 6 with two pair.", said)
	state["results"] = []
	check(PokerGame.result_text(state, 1) == "The hand is over.", "a hand with no pot is only over")
	PokerGame._forget()


## Members choose their own names, so one may be called what the table calls
## the reader, or the house's player.
func _check_names() -> void:
	var state := _table_state()
	state["results"] = [{"amount": 9, "seats": PackedInt32Array([2]), "score": 0}]
	var said := PokerGame.result_text(state, 1)
	check(said == "The house wins 9.", said)
	state["results"] = [{"amount": 9, "seats": PackedInt32Array([0]), "score": 0}]
	var names: Dictionary[String, String] = {
		"You": '"You"',
		"you ": '"you "',
		"House": '"House"',
		"THE HOUSE": '"THE HOUSE"',
		"Yousef": "Yousef"
	}
	for player in names:
		state["seats"][0]["name"] = player
		said = PokerGame.result_text(state, 1)
		check(said == names[player] + " wins 9.", said)
		said = PokerGame.result_text(state, 0)
		check(said == "You win 9.", "said to themselves: " + said)
	state["seats"][0]["name"] = "You"
	state["results"] = [{"amount": 9, "seats": PackedInt32Array([0, 1]), "score": 0}]
	said = PokerGame.result_text(state, 1)
	check(said == '"You" and You share 9.', said)


func _check_pack() -> void:
	var first := {}
	for round in 300:
		var pack := Cards.shuffled()
		check(pack.size() == 52 and Poker.distinct(pack), "a shuffled pack has every card once")
		first[pack[0]] = true
	check(first.size() > 40, "and a different card on top: %d of 52 seen" % first.size())
	check(
		Cards.shuffled(9).size() == 9 and Poker.distinct(Cards.shuffled(9)),
		"nine cards off the top"
	)


# --- The pack, the chips and the room ------------------------------------------------


func _check_chips() -> void:
	var scene := CHIP.instantiate()
	var chip := scene.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
	var box := chip.mesh.get_aabb()
	check(absf(box.size.x / 2.0 - ChipStacks.RADIUS) < 0.0005, "the chip is as wide as it is piled")
	check(
		absf(box.size.y - ChipStacks.HEIGHT) < 0.0005 and absf(box.position.y) < 0.0005, "as thick"
	)
	var names: Array[String] = []
	for surface in chip.mesh.get_surface_count():
		names.append(chip.get_active_material(surface).resource_name)
	names.sort()
	check(names == ["charcoal", "cream"], "it has a body and stripes: %s" % str(names))
	scene.free()
	var piled := ChipStacks.chip_mesh()
	var tinted := 0
	for surface in piled.get_surface_count():
		var material := piled.surface_get_material(surface) as StandardMaterial3D
		tinted += 1 if material.vertex_color_use_as_albedo else 0
	check(tinted == 1, "only the body takes a pile's color")
	var step := Vector3(0.1, 0, 0)
	var top := ChipStacks.place(Vector3.ZERO, 6, step)
	check(top.is_equal_approx(Vector3(0, 6 * ChipStacks.HEIGHT, 0)), "chips stand one on another")
	var eleventh := ChipStacks.place(Vector3(1, 0, 0), 10, step)
	check(eleventh.is_equal_approx(Vector3(1.1, 0, 0)), "ten to a pile, then the next beside it")
	var last := ChipStacks.place(Vector3(1, 0, 0), 20, step)
	check(last.is_equal_approx(Vector3(0.9, 0, 0)), "and a third on the other side")
	var stacks := ChipStacks.new(40)
	stacks.pile(Vector3.ZERO, 7, Color.WHITE, step)
	check(stacks.showing() == 7, "seven tokens are seven chips")
	stacks.pile(Vector3(1, 0, 0), 25, Color.WHITE, step, 3)
	check(stacks.showing() == 32, "25 more make 32")
	stacks.pile(Vector3(2, 0, 0), 25, Color.WHITE, step, 1)
	check(stacks.showing() == 40, "no more chips than there is room for")
	stacks.clear()
	stacks.pile(Vector3.ZERO, 25, Color.WHITE, step, 2)
	check(stacks.showing() == 20, "and no more piles than asked for")
	stacks.free()


func _check_room() -> void:
	var tables := get_tree().get_nodes_in_group("poker_table")
	check(tables.size() == 1, "one poker table")
	var table := tables[0] as Node3D
	check(table.get_node_or_null("Body/InteractComponent") != null, "it can be used")
	check(table.get_node_or_null("Cards") is Marker3D, "it has a place for the cards")
	check(table.get_node_or_null("Pot") is Marker3D, "for the pot")
	var seats := table.get_node("Seats")
	check(seats.get_child_count() == Poker.SEATS, "and for each player's chips")
	var cloth := (table.get_node("Cards") as Marker3D).position.y
	var pot := (table.get_node("Pot") as Marker3D).position
	for place in seats.get_child_count():
		var ring := (seats.get_child(place) as Node3D).position
		check(absf(ring.y - cloth) < 0.01 and ring.z > 0.0, "seat %d is on the cloth" % place)
		check(Vector2(ring.x, ring.z).length() < PokerTable.RAIL - 0.1, "inside the rail")
		check(ring.distance_to(pot) > 0.45, "and clear of the pot")
		for other in place:
			var beside := (seats.get_child(other) as Node3D).position
			check(
				ring.distance_to(beside) > 0.5, "with room between seats %d and %d" % [other, place]
			)
	var middle := (seats.get_child(PokerTable.OWN_PLACE) as Node3D).position
	check(absf(middle.x) < 0.01, "the middle seat is in front of the player")
	check((table.get_node("Sign") as Label3D).text == "POKER", "it says what it is")
	check((table.get_node("Note") as Label3D).text.contains("hold'em"), "and what is played")
	var space := get_world_3d().direct_space_state
	var over := table.global_transform * Vector3(0, 3, 0.5)
	var felt := space.intersect_ray(
		PhysicsRayQueryParameters3D.create(over, over + Vector3.DOWN * 3, 3)
	)
	check(
		not felt.is_empty() and absf((felt.position as Vector3).y - 0.92) < 0.1,
		"the table is solid"
	)
	var stand := table.global_transform * Vector3(0, 1.6, 2.0)
	check(
		(
			space
			. intersect_ray(PhysicsRayQueryParameters3D.create(stand, stand + Vector3.DOWN, 1))
			. is_empty()
		),
		"there is room to stand at it"
	)
	# Room to walk between it and the tables either side.
	for side: float in [-1.0, 1.0]:
		var between := table.global_transform * Vector3(2.1 * side, 1.0, 0.4)
		check(
			(
				space
				. intersect_ray(
					PhysicsRayQueryParameters3D.create(between, between + Vector3.DOWN * 0.9, 1)
				)
				. is_empty()
			),
			"there is a way past it"
		)
