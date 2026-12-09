class_name Slots
extends RefCounted
## The rules of the slot machines: what is on the reels, what pays, and how a
## spin is drawn. The game server decides every spin (see casino.gd); clients
## only use this to draw the reels and the paytable.
##
## A machine has three reels of STOPS symbols each. A spin picks one stop per
## reel, each stop equally likely, and the three symbols on the line pay:
##
##   three Sevens     50      three Bars                    5
##   three Tokens     25      three Cherries                5
##   three Stars      15      two Cherries, anywhere        3
##   three Diamonds   10      one Cherry, on the first reel 1
##
## times the bet, which is what comes back in all (so 1 is the stake
## returned). Over the 8,000 possible spins that pays back 7,600 for every
## 8,000 bet: a return to the player of exactly 95%, a house edge of 5%.
## About one spin in three (33.5%) pays something. `expected_return` works
## this out from the reels below, and tests/casino_smoke.gd checks it, so
## change the reels or the pays and the test says what the return has become.

enum Symbol { SEVEN, TOKEN, STAR, DIAMOND, BAR, CHERRY }

const SYMBOL_NAMES: Array[String] = ["Seven", "Token", "Star", "Diamond", "Bar", "Cherry"]
## What a player may bet on one spin, in tokens.
const BETS: Array[int] = [1, 2, 5, 10]
const STOPS := 20
## The symbols on each reel, in the order they come round.
const REELS: Array[Array] = [
	[0, 5, 3, 4, 2, 5, 3, 4, 1, 5, 3, 4, 2, 5, 3, 4, 2, 5, 3, 4],
	[0, 5, 3, 5, 4, 2, 5, 3, 1, 5, 0, 4, 2, 5, 3, 1, 5, 4, 2, 3],
	[0, 5, 1, 4, 5, 2, 3, 5, 1, 0, 5, 4, 2, 5, 3, 1, 5, 4, 2, 3]
]
## What three of a symbol pay, by symbol, as a multiple of the bet.
const THREE: Array[int] = [50, 25, 15, 10, 5, 5]
const TWO_CHERRIES := 3
const FIRST_CHERRY := 1
## The paytable as the machines show it: the symbols on the line (-1 is any
## symbol that is not a Cherry) and what they pay.
const PAYTABLE: Array[Dictionary] = [
	{"line": [0, 0, 0], "pays": 50},
	{"line": [1, 1, 1], "pays": 25},
	{"line": [2, 2, 2], "pays": 15},
	{"line": [3, 3, 3], "pays": 10},
	{"line": [4, 4, 4], "pays": 5},
	{"line": [5, 5, 5], "pays": 5},
	{"line": [5, 5, -1], "pays": 3, "note": "any two"},
	{"line": [5, -1, -1], "pays": 1, "note": "first reel"}
]
const ATLAS := "res://resources/textures/mall/slot_symbols.png"

static var _strips: ImageTexture


## Server only: where each of the three reels stops, drawn from CasinoRng.
static func spin() -> PackedInt32Array:
	return PackedInt32Array(
		[CasinoRng.below(STOPS), CasinoRng.below(STOPS), CasinoRng.below(STOPS)]
	)


## Whether `stops` is three places a reel can stop.
static func valid(stops: PackedInt32Array) -> bool:
	if stops.size() != 3:
		return false
	for stop in stops:
		if stop < 0 or stop >= STOPS:
			return false
	return true


## The three symbols on the line when the reels stand at `stops`.
static func line(stops: PackedInt32Array) -> Array[int]:
	var symbols: Array[int] = []
	for reel in 3:
		symbols.append(REELS[reel][stops[reel]] as int)
	return symbols


## What a line pays, as a multiple of the bet: 0 if it pays nothing.
static func multiple(symbols: Array[int]) -> int:
	if symbols[0] == symbols[1] and symbols[1] == symbols[2]:
		return THREE[symbols[0]]
	var cherries := symbols.count(Symbol.CHERRY)
	if cherries == 2:
		return TWO_CHERRIES
	if cherries == 1 and symbols[0] == Symbol.CHERRY:
		return FIRST_CHERRY
	return 0


## The tokens that come back for `bet` tokens when the reels stand at `stops`.
static func payout(stops: PackedInt32Array, bet: int) -> int:
	return multiple(line(stops)) * bet


## Every possible spin, added up: [what they pay in all for a bet of 1, how
## many spins there are, how many of them pay anything]. The first divided by
## the second is the return to the player.
static func expected_return() -> Array[int]:
	var paid := 0
	var winners := 0
	for first in STOPS:
		for second in STOPS:
			for third in STOPS:
				var pays := multiple(line(PackedInt32Array([first, second, third])))
				paid += pays
				if pays > 0:
					winners += 1
	return [paid, STOPS * STOPS * STOPS, winners]


## The three reels laid out side by side as one picture, STOPS symbols tall:
## what the machines in the mall wind past their windows.
static func strips() -> ImageTexture:
	if _strips != null:
		return _strips
	var atlas := (load(ATLAS) as Texture2D).get_image()
	atlas.decompress()
	atlas.clear_mipmaps()
	atlas.convert(Image.FORMAT_RGB8)
	var cell := atlas.get_width()
	var picture := Image.create(cell * 3, cell * STOPS, false, Image.FORMAT_RGB8)
	for reel in 3:
		for stop in STOPS:
			picture.blit_rect(
				atlas,
				Rect2i(0, (REELS[reel][stop] as int) * cell, cell, cell),
				Vector2i(reel * cell, stop * cell)
			)
	picture.generate_mipmaps()
	_strips = ImageTexture.create_from_image(picture)
	return _strips
