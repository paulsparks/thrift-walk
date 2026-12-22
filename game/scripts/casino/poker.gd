class_name Poker
extends RefCounted
## The rules of the poker table: limit Texas hold'em, played between the
## players sitting at it, as in a casino's card room.
##
## Each player is dealt two cards of their own. Five more are turned up on
## the table for everyone: three (the flop), then one (the turn), then one
## (the river), with a round of betting before the flop and after each of
## those. Whoever is left at the end makes the best five-card hand they can
## from their own two and the five on the table, and the best hand takes the
## pot. A player who is the only one left takes it without showing.
##
##   blinds   before the cards, the player after the dealer button puts in
##            SMALL_BLIND and the next BIG_BLIND. With two players the button
##            has the small blind.
##   bets     a bet or a raise is a fixed amount: SMALL_BET before the flop
##            and on it, BIG_BET on the turn and the river. A betting round
##            takes at most MAX_BETS of them (the big blind counts as one).
##   all in   a player without the chips to call puts in what they have and
##            plays for the part of the pot they matched (see `pots`).
##   rake     the house keeps a token of every RAKE_PER in a pot that saw the
##            flop, RAKE_MAX at most.
##
## Players buy chips with tokens to sit down and are paid for the chips they
## leave with (PokerGame). PokerRound plays one hand.
##
## Every hand is dealt from a full pack of 52, shuffled for it. A card is a
## number from 0 to 51 (see Cards).

## What a player can do when it is their turn. CALL is a check when there is
## nothing to call, and RAISE a bet when nothing has been bet.
enum Action { FOLD, CALL, RAISE }

## How far a hand has got: which cards are on the table.
enum Street { PREFLOP, FLOP, TURN, RIVER, SHOWDOWN }

## The kinds of poker hand, the weakest first.
enum Kind {
	HIGH_CARD, PAIR, TWO_PAIR, THREE, STRAIGHT, FLUSH, FULL_HOUSE, FOUR, STRAIGHT_FLUSH, ROYAL_FLUSH
}

## Places at the table.
const SEATS := 5
## Cards each player is dealt, cards in the flop, and cards on the table in
## all.
const HOLE := 2
const FLOP := 3
const BOARD := 5
## The stakes, in chips. A chip is a token.
const SMALL_BLIND := 1
const BIG_BLIND := 2
const SMALL_BET := 2
const BIG_BET := 4
## Bets and raises in one betting round.
const MAX_BETS := 4
## What a player can sit down with, and add to their chips, in tokens.
const BUY_INS: Array[int] = [10, 20, 40]
## The house's share of a pot that saw the flop: a chip of every RAKE_PER,
## and RAKE_MAX at most.
const RAKE_PER := 20
const RAKE_MAX := 3
const NAMES: Array[String] = [
	"high card",
	"a pair",
	"two pair",
	"three of a kind",
	"a straight",
	"a flush",
	"a full house",
	"four of a kind",
	"a straight flush",
	"a royal flush"
]
const ACE_HIGH := 14


## What a card counts: 2 to 10, then 11, 12, 13 for the pictures and 14 for
## an ace.
static func high(card: int) -> int:
	var rank := Cards.rank(card)
	return ACE_HIGH if rank == Cards.ACE else rank + 1


## How good the best five-card hand in `cards` (five to seven of them) is: of
## two hands the one with the higher score wins, and equal scores tie. The
## kind of hand is the score's top part (see `kind`), and below it are the
## cards that decide between two hands of a kind, the most telling first.
static func score(cards: PackedInt32Array) -> int:
	# Bit v of a mask is set when a card that counts v is there.
	var counts := PackedInt32Array()
	counts.resize(ACE_HIGH + 1)
	var suits := PackedInt32Array([0, 0, 0, 0])
	var held := PackedInt32Array([0, 0, 0, 0])
	var all := 0
	for card in cards:
		var value := high(card)
		@warning_ignore("integer_division")
		var suit := card / Cards.RANKS
		counts[value] += 1
		suits[suit] |= 1 << value
		held[suit] += 1
		all |= 1 << value
	var flush := 0
	for suit in 4:
		if held[suit] >= 5:
			flush = suits[suit]
	if flush != 0:
		var run := _run(flush)
		if run > 0:
			return (
				((Kind.ROYAL_FLUSH if run == ACE_HIGH else Kind.STRAIGHT_FLUSH) << 20) | run << 16
			)
	# The highest four and three of a kind, and the two highest pairs: three
	# of a kind below another three counts as a pair.
	var four := 0
	var three := 0
	var pair := 0
	var second := 0
	for value in range(ACE_HIGH, 1, -1):
		var count := counts[value]
		if count == 4:
			four = value
		elif count == 3 and three == 0:
			three = value
		elif count >= 2:
			if pair == 0:
				pair = value
			elif second == 0:
				second = value
	if four > 0:
		return Kind.FOUR << 20 | four << 16 | _top(all & ~(1 << four), 1) << 12
	if three > 0 and pair > 0:
		return Kind.FULL_HOUSE << 20 | three << 16 | pair << 12
	if flush != 0:
		return Kind.FLUSH << 20 | _top(flush, 5)
	var straight := _run(all)
	if straight > 0:
		return Kind.STRAIGHT << 20 | straight << 16
	if three > 0:
		return Kind.THREE << 20 | three << 16 | _top(all & ~(1 << three), 2) << 8
	if second > 0:
		var rest := all & ~(1 << pair) & ~(1 << second)
		return Kind.TWO_PAIR << 20 | pair << 16 | second << 12 | _top(rest, 1) << 8
	if pair > 0:
		return Kind.PAIR << 20 | pair << 16 | _top(all & ~(1 << pair), 3) << 4
	return Kind.HIGH_CARD << 20 | _top(all, 5)


## The top card of the best straight among the values in `mask`, or 0 if
## there is none. An ace also plays low, below a two.
static func _run(mask: int) -> int:
	if mask & (1 << ACE_HIGH):
		mask |= 2
	for top in range(ACE_HIGH, 4, -1):
		if (mask >> (top - 4)) & 31 == 31:
			return top
	return 0


## The `count` highest values in `mask`, four bits each, the highest first.
static func _top(mask: int, count: int) -> int:
	var packed := 0
	var left := count
	for value in range(ACE_HIGH, 1, -1):
		if mask & (1 << value):
			packed = packed << 4 | value
			left -= 1
			if left == 0:
				return packed
	return packed << (4 * left)


## The kind of hand a score is for.
static func kind(points: int) -> Kind:
	return (points >> 20) as Kind


## "a full house", "two pair", "high card".
static func kind_name(points: int) -> String:
	return NAMES[points >> 20]


## The score of the best hand from a side's own cards and those on the table.
static func best(hole: PackedInt32Array, board: PackedInt32Array) -> int:
	var cards := hole.duplicate()
	cards.append_array(board)
	return score(cards)


## What a bet or a raise is on that street.
static func bet_size(street: Street) -> int:
	return SMALL_BET if street <= Street.FLOP else BIG_BET


## How many of the table's five cards are face up on that street.
static func board_size(street: Street) -> int:
	match street:
		Street.PREFLOP:
			return 0
		Street.FLOP:
			return FLOP
		Street.TURN:
			return FLOP + 1
	return BOARD


## What the house keeps of a pot of `pot` chips.
static func rake(pot: int, flop_seen: bool) -> int:
	@warning_ignore("integer_division")
	return mini(pot / RAKE_PER, RAKE_MAX) if flop_seen else 0


## Shares what the players put in into pots. `paid` is what each seat put in
## over the whole hand and `live` whether it is still in (dealt in and not
## folded). A player who is all in for less than the others only plays for
## what they matched: the rest is a side pot between the players who put in
## more.
##
## Returns the pots, the main pot first: {"amount": chips, "seats":
## PackedInt32Array of the seats that can win it}. Together they hold
## everything that was paid.
static func pots(paid: PackedInt32Array, live: Array[bool]) -> Array[Dictionary]:
	var levels: Array[int] = []
	for seat in paid.size():
		if live[seat] and paid[seat] > 0 and paid[seat] not in levels:
			levels.append(paid[seat])
	levels.sort()
	var shared: Array[Dictionary] = []
	var below := 0
	var total := 0
	for level in levels:
		var amount := 0
		var seats := PackedInt32Array()
		for seat in paid.size():
			amount += mini(paid[seat], level) - mini(paid[seat], below)
			if live[seat] and paid[seat] >= level:
				seats.append(seat)
		shared.append({"amount": amount, "seats": seats})
		total += amount
		below = level
	# What a player who has since folded put in over the top of everyone
	# still in goes with the last pot.
	var over := -total
	for amount in paid:
		over += amount
	if over > 0 and not shared.is_empty():
		shared[-1]["amount"] = (shared[-1].amount as int) + over
	elif over > 0:
		# Nobody still in put anything in (the blinds got up and left): what
		# is there is for whoever is.
		var seats := PackedInt32Array()
		for seat in paid.size():
			if live[seat]:
				seats.append(seat)
		shared.append({"amount": over, "seats": seats})
	return shared


## Whether `cards` could all have come from one pack: every one a card, and
## no card twice.
static func distinct(cards: PackedInt32Array) -> bool:
	var seen := 0
	for card in cards:
		if not Cards.valid(card) or seen & (1 << card):
			return false
		seen |= 1 << card
	return true
