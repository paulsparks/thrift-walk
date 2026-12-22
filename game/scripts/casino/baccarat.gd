class_name Baccarat
extends RefCounted
## The rules of the baccarat table: punto banco, with no commission.
##
## Two hands are dealt, the Player's and the Banker's, and the one nearer to
## nine wins. Nobody at the table plays either hand: a bet goes on which of
## them will win, or on a tie. An ace counts 1, a two to a nine its number,
## a ten or a picture nothing, and only the last digit of a hand's total
## counts (7 + 8 is 5).
##
## Each hand gets two cards. With 8 or 9 on either (a natural) both stand.
## Otherwise the Player draws a third card on 0 to 5, and the Banker draws by
## the table in `banker_draws`. No hand has more than three cards.
##
## A winning bet comes back with its winnings:
##
##   Player    1 to 1   (2 back for 1 bet)
##   Banker    1 to 1   (2 back), but a Banker win with three cards making
##                      7 only returns the bet
##   Tie       8 to 1   (9 back)
##
## On a tie, bets on Player and Banker are returned. There is no commission
## on the Banker's wins: the win that pays nothing stands in for it.
##
## On average a bet on Banker returns 98.98% of what is staked, on Player
## 98.77% and on a tie 85.88%. tests/cards_smoke.gd adds up every way the
## cards can fall and checks those figures.

## The three bets, in the order the game numbers them.
enum Spot { PLAYER, BANKER, TIE }

const SPOTS := 3
## Tokens one player may have on one bet in a round.
const MIN_BET := 1
const MAX_BET := 10
## The chips a player can pick from.
const CHIPS: Array[int] = [1, 2, 5, 10]
## What a winning bet on a tie brings back for each token on it.
const TIE_RETURNS := 9
## The most cards a round uses: three to each hand.
const PACK := 6


## What a card counts: 0 to 9.
static func value(card: int) -> int:
	var rank := Cards.rank(card)
	return rank + 1 if rank < 9 else 0


## What a hand counts: the last digit of the sum of its cards.
static func total(hand: PackedInt32Array) -> int:
	var sum := 0
	for card in hand:
		sum += value(card)
	return sum % 10


## Server only: a round, dealt from freshly drawn cards. See `play`.
static func deal() -> Dictionary:
	var pack := PackedInt32Array()
	for index in PACK:
		pack.append(Cards.draw())
	return play(pack)


## The round that the six cards of `pack` make, dealt from the front: Player,
## Banker, Player, Banker, then the third cards the rules call for. Cards left
## over are not used. Returns {"player", "banker"}, each a PackedInt32Array.
static func play(pack: PackedInt32Array) -> Dictionary:
	var player := PackedInt32Array([pack[0], pack[2]])
	var banker := PackedInt32Array([pack[1], pack[3]])
	var next := 4
	if total(player) < 8 and total(banker) < 8:
		var third := -1
		if total(player) <= 5:
			third = value(pack[next])
			player.append(pack[next])
			next += 1
		if banker_draws(total(banker), third):
			banker.append(pack[next])
	return {"player": player, "banker": banker}


## Whether the Banker, holding `held` with two cards and no natural on the
## table, draws a third. `third` is what the Player's third card counts, or
## -1 if the Player stood.
static func banker_draws(held: int, third: int) -> bool:
	if third < 0:
		return held <= 5
	match held:
		0, 1, 2:
			return true
		3:
			return third != 8
		4:
			return third >= 2 and third <= 7
		5:
			return third >= 4 and third <= 7
		6:
			return third == 6 or third == 7
	return false


## Which bet the round came out for.
static func winner(player: PackedInt32Array, banker: PackedInt32Array) -> Spot:
	var ours := total(player)
	var theirs := total(banker)
	if ours == theirs:
		return Spot.TIE
	return Spot.PLAYER if ours > theirs else Spot.BANKER


## Whether the Banker won with three cards making 7: the win that only
## returns a bet on Banker.
static func barred(player: PackedInt32Array, banker: PackedInt32Array) -> bool:
	return winner(player, banker) == Spot.BANKER and banker.size() == 3 and total(banker) == 7


## What a bet on `spot` brings back for each token on it, the stake included,
## when the hands come out as `player` and `banker`.
static func returns(spot: int, player: PackedInt32Array, banker: PackedInt32Array) -> int:
	var won := winner(player, banker)
	if won == Spot.TIE:
		return TIE_RETURNS if spot == Spot.TIE else 1
	if spot != won:
		return 0
	return 1 if barred(player, banker) else 2


## What one player's bets (spot -> tokens) bring back in all.
static func payout(bets: Dictionary, player: PackedInt32Array, banker: PackedInt32Array) -> int:
	var sum := 0
	for spot: int in bets:
		sum += (bets[spot] as int) * returns(spot, player, banker)
	return sum


## All the tokens in a set of bets (spot -> tokens).
static func staked(bets: Dictionary) -> int:
	var sum := 0
	for spot: int in bets:
		sum += bets[spot] as int
	return sum


## A bet as a player reads it.
static func spot_name(spot: int) -> String:
	return ["Player", "Banker", "Tie"][spot] if spot >= 0 and spot < SPOTS else ""


## A result as it is announced: "Banker wins, 7 to 4" or "A tie at 6".
static func describe(player: PackedInt32Array, banker: PackedInt32Array) -> String:
	var ours := total(player)
	var theirs := total(banker)
	if ours == theirs:
		return "A tie at %d" % ours
	if ours > theirs:
		return "Player wins, %d to %d" % [ours, theirs]
	return "Banker wins, %d to %d" % [theirs, ours]


## Whether two hands are a round these rules can deal. Clients check what
## they are sent before showing it.
static func valid(player: PackedInt32Array, banker: PackedInt32Array) -> bool:
	if player.size() < 2 or player.size() > 3 or banker.size() < 2 or banker.size() > 3:
		return false
	for card in player + banker:
		if not Cards.valid(card):
			return false
	# Dealt again from the same cards, the round must come out the same.
	var pack := PackedInt32Array([player[0], banker[0], player[1], banker[1]])
	pack.append_array(player.slice(2))
	pack.append_array(banker.slice(2))
	pack.resize(PACK)
	var again := play(pack)
	return again.player == player and again.banker == banker
