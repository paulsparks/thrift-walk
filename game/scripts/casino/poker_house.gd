class_name PokerHouse
extends RefCounted
## The house's own player at the poker table. It sits in when one player is
## at the table alone, so that there is always a game, and gets up when a
## second player sits down (PokerGame).
##
## It plays with the house's chips: what it loses to a player is new tokens
## and what it wins is gone, as at the casino's other games. It sees only
## what a player in its seat would see: its own two cards and the table.
##
## It only ever plays one opponent. It works out how often its hand would
## win against an unknown one (`strength`), bets when that is likely, calls
## when the pot is paying enough for the chance, and now and then bets with
## nothing.

## How many times the rest of the cards are dealt to judge a hand.
const SAMPLES := 100

var _dice := RandomNumberGenerator.new()


## `sequence`, if given, makes its choices repeat: for tests.
func _init(sequence: int = 0) -> void:
	if sequence != 0:
		_dice.seed = sequence
	else:
		_dice.randomize()


## How often `hole` beats one unknown hand with `board` on the table, from 0
## to 1: a tie counts as half a win. Found by dealing the other hand and the
## rest of the table SAMPLES times from the cards not seen.
func strength(hole: PackedInt32Array, board: PackedInt32Array) -> float:
	var seen := 0
	for card in hole:
		seen |= 1 << card
	for card in board:
		seen |= 1 << card
	var rest := PackedInt32Array()
	for card in Cards.COUNT:
		if not seen & (1 << card):
			rest.append(card)
	var needed := Poker.HOLE + Poker.BOARD - board.size()
	var won := 0.0
	for sample in SAMPLES:
		# The first `needed` places each get one of the cards not yet placed.
		for place in needed:
			var other := place + _dice.randi_range(0, rest.size() - place - 1)
			var card := rest[place]
			rest[place] = rest[other]
			rest[other] = card
		var table := board.duplicate()
		table.append_array(rest.slice(Poker.HOLE, needed))
		var mine := Poker.best(hole, table)
		var theirs := Poker.best(rest.slice(0, Poker.HOLE), table)
		if mine > theirs:
			won += 1.0
		elif mine == theirs:
			won += 0.5
	return won / SAMPLES


## What the house does at `seat`, whose turn it is: a Poker.Action that the
## hand allows.
func choose(hand: PokerRound, seat: int) -> int:
	var chance := strength(hand.hole[seat], hand.board())
	var call := hand.to_call(seat)
	var can_raise := hand.can_raise(seat)
	var luck := _dice.randf()
	if call == 0:
		# Bets a good hand, sometimes a fair one, and sometimes nothing at
		# all.
		var bets := chance > 0.62 or (chance > 0.5 and luck < 0.3) or (chance < 0.3 and luck < 0.15)
		return Poker.Action.RAISE if can_raise and bets else Poker.Action.CALL
	# A player who has raised has more than an unknown hand does.
	chance -= 0.06 * maxi(hand.raises - 1, 0)
	if can_raise and (chance > 0.72 or (chance > 0.6 and luck < 0.25)):
		return Poker.Action.RAISE
	# Calls when the pot pays more than the chance of losing costs.
	var price := float(call) / float(hand.pot() + call)
	if chance > price + 0.04:
		return Poker.Action.CALL
	return Poker.Action.FOLD
