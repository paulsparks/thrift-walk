class_name Cards
extends RefCounted
## Playing cards, for the casino's card tables.
##
## A card is a whole number from 0 to 51. Its rank is `card % 13`: 0 is the
## ace, 1 to 9 are the two to the ten, then jack, queen and king. Its suit is
## `card / 13`: spades, hearts, diamonds, clubs.
##
## Every card is drawn afresh from all 52 (`draw`), as from a shoe that never
## runs down. No card is less likely for having just been dealt, so there is
## nothing to count, and the same card can turn up twice in a hand, as it can
## from a shoe of several packs.

enum Suit { SPADES, HEARTS, DIAMONDS, CLUBS }

const COUNT := 52
const RANKS := 13
const ACE := 0
const RANK_NAMES: Array[String] = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"]


## Server only: one card, drawn from CasinoRng.
static func draw() -> int:
	return CasinoRng.below(COUNT)


## Server only: a whole pack of 52 in a random order, for a game in which no
## card can turn up twice. The top `count` cards of it, if fewer are needed.
static func shuffled(count: int = COUNT) -> PackedInt32Array:
	var pack := PackedInt32Array()
	pack.resize(COUNT)
	for card in COUNT:
		pack[card] = card
	# Each place in turn gets one of the cards not yet placed.
	for place in mini(count, COUNT - 1):
		var other := place + CasinoRng.below(COUNT - place)
		var card := pack[place]
		pack[place] = pack[other]
		pack[other] = card
	return pack.slice(0, count)


static func valid(card: int) -> bool:
	return card >= 0 and card < COUNT


static func rank(card: int) -> int:
	return card % RANKS


static func suit(card: int) -> Suit:
	@warning_ignore("integer_division")
	return (card / RANKS) as Suit


## Hearts and diamonds.
static func is_red(card: int) -> bool:
	return suit(card) == Suit.HEARTS or suit(card) == Suit.DIAMONDS


## The cards in something a message carried: nothing if it is not a list of
## whole numbers from 0 to 51, at most `most` of them.
static func hand(value: Variant, most: int) -> PackedInt32Array:
	var cards := value as PackedInt32Array if value is PackedInt32Array else PackedInt32Array()
	if cards.size() > most:
		return PackedInt32Array()
	for card in cards:
		if not valid(card):
			return PackedInt32Array()
	return cards
