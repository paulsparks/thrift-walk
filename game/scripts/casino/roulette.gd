class_name Roulette
extends RefCounted
## The rules of the roulette table: European roulette, with one zero.
##
## The wheel has 37 pockets, 0 to 36, each as likely as the others. A bet goes
## on a spot, and a winning bet comes back with its winnings:
##
##   a single number (0-36)            35 to 1   (36 back for 1 bet)
##   a dozen (1-12, 13-24, 25-36)       2 to 1   (3 back)
##   a column                           2 to 1   (3 back)
##   red, black, odd, even, 1-18, 19-36   1 to 1   (2 back)
##
## Zero is neither red nor black, odd nor even, low nor high, and is in no
## dozen or column: it wins only for a bet on 0 itself. Every bet therefore
## returns 36/37 of what is staked on average: a house edge of 1/37, 2.70%.
## tests/casino_smoke.gd checks that for each of the 49 spots.

## Spots 0 to 36 are the numbers themselves. The rest follow in this order,
## which tools/mall/layout.py (roulette_spots) uses too.
enum Spot {
	RED = 37, BLACK, ODD, EVEN, LOW, HIGH, DOZEN_1, DOZEN_2, DOZEN_3, COLUMN_1, COLUMN_2, COLUMN_3
}

const NUMBERS := 37
const SPOTS := 49
## Tokens one player may have on one spot in a round, and on the whole table.
const MIN_BET := 1
const MAX_BET := 10
const MAX_ROUND := 50
## The chips a player can pick from.
const CHIPS: Array[int] = [1, 2, 5, 10]
## The pockets, clockwise round the wheel as seen from above.
## tools/mall/layout.py (ROULETTE_POCKETS) has the same list.
const POCKETS: Array[int] = [
	0,
	32,
	15,
	19,
	4,
	21,
	2,
	25,
	17,
	34,
	6,
	27,
	13,
	36,
	11,
	30,
	8,
	23,
	10,
	5,
	24,
	16,
	33,
	1,
	20,
	14,
	31,
	9,
	22,
	18,
	29,
	7,
	28,
	12,
	35,
	3,
	26
]
const REDS: Array[int] = [1, 3, 5, 7, 9, 12, 14, 16, 18, 19, 21, 23, 25, 27, 30, 32, 34, 36]


## Server only: the pocket the ball lands in, drawn from CasinoRng.
static func spin() -> int:
	return CasinoRng.below(NUMBERS)


static func is_red(number: int) -> bool:
	return number in REDS


## "red", "black" or "green".
static func color_name(number: int) -> String:
	if number == 0:
		return "green"
	return "red" if is_red(number) else "black"


## A result as it is announced: "23 red".
static func describe(number: int) -> String:
	return "%d %s" % [number, color_name(number)]


## Whether a bet on `spot` wins when the ball lands on `number`.
static func wins(spot: int, number: int) -> bool:
	if spot < NUMBERS:
		return spot == number
	if number == 0:
		return false
	match spot:
		Spot.RED:
			return is_red(number)
		Spot.BLACK:
			return not is_red(number)
		Spot.ODD:
			return number % 2 == 1
		Spot.EVEN:
			return number % 2 == 0
		Spot.LOW:
			return number <= 18
		Spot.HIGH:
			return number >= 19
		Spot.DOZEN_1, Spot.DOZEN_2, Spot.DOZEN_3:
			@warning_ignore("integer_division")
			return (number - 1) / 12 == spot - Spot.DOZEN_1
		Spot.COLUMN_1, Spot.COLUMN_2, Spot.COLUMN_3:
			return (number - 1) % 3 == spot - Spot.COLUMN_1
	return false


## What a winning bet on `spot` brings back for each token on it, the stake
## included: 36, 3 or 2.
static func returns(spot: int) -> int:
	if spot < NUMBERS:
		return 36
	if spot >= Spot.DOZEN_1:
		return 3
	return 2


## A spot as a player reads it: "17", "Red", "1st dozen".
static func spot_name(spot: int) -> String:
	if spot < NUMBERS:
		return str(spot)
	match spot:
		Spot.RED:
			return "Red"
		Spot.BLACK:
			return "Black"
		Spot.ODD:
			return "Odd"
		Spot.EVEN:
			return "Even"
		Spot.LOW:
			return "1-18"
		Spot.HIGH:
			return "19-36"
		Spot.DOZEN_1:
			return "1st dozen"
		Spot.DOZEN_2:
			return "2nd dozen"
		Spot.DOZEN_3:
			return "3rd dozen"
	return "Column %d" % (spot - Spot.COLUMN_1 + 1)


## What one player's bets (spot -> tokens) bring back in all when the ball
## lands on `number`.
static func payout(bets: Dictionary, number: int) -> int:
	var total := 0
	for spot: int in bets:
		if wins(spot, number):
			total += (bets[spot] as int) * returns(spot)
	return total


## All the tokens in a set of bets (spot -> tokens).
static func staked(bets: Dictionary) -> int:
	var total := 0
	for spot: int in bets:
		total += bets[spot] as int
	return total
