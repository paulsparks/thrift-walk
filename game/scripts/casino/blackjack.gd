class_name Blackjack
extends RefCounted
## The rules of the blackjack table.
##
## Each player plays their own hand against the dealer, and the hand nearer
## to 21 without going over wins. A two to a ten counts its number, a picture
## 10, and an ace 11, or 1 when 11 would take the hand over 21.
##
## The player bets and is dealt two cards; the dealer takes two, one of them
## face down. Then the player may:
##
##   hit       take another card
##   stand     take no more
##   double    on the first two cards: bet as much again, take exactly one
##             more card and stand
##   split     on two cards that count the same: bet as much again and play
##             them as two hands. Once only. Split aces get one card each,
##             and 21 on a split hand is not a blackjack.
##
## A hand over 21 is bust and loses at once. When the player is done the
## dealer turns the other card over and draws to 17 or more, standing on
## every 17.
##
##   blackjack (an ace and a ten-card dealt)   3 to 2   (5 back for 2 bet)
##   a hand that beats the dealer's            1 to 1   (2 back for 1)
##   the same total as the dealer              the bet is returned
##
## The dealer looks at the face-down card when the other is an ace or a
## ten-card: if they make a blackjack the hand ends there, and the player
## loses unless they have one too, which returns the bet.
##
## Bets are even numbers of tokens, so that 3 to 2 always comes out whole.
## Played as well as it can be, the game returns 99.43% of the first bet on
## average; tests/cards_smoke.gd works that out from these rules.

## What a player can do with a hand.
enum Action { HIT, STAND, DOUBLE, SPLIT }

## The bets a player can pick from. All even: see above.
const BETS: Array[int] = [2, 4, 6, 10]
## Hands one player can have after splitting.
const HANDS := 2
## The most cards a hand can hold, for checking messages: twenty aces and
## the card that follows them. (Cards are dealt with every card as likely
## each time, so there is no end to the aces.)
const MOST := 21
const TARGET := 21
## The dealer draws below this, and stands on it and above.
const DEALER_STANDS := 17


## What a card counts, an ace as 11.
static func value(card: int) -> int:
	var rank := Cards.rank(card)
	if rank == Cards.ACE:
		return 11
	return mini(rank + 1, 10)


## What a hand counts: each ace as 11 unless that takes it over 21.
static func total(hand: PackedInt32Array) -> int:
	var sum := 0
	var aces := 0
	for card in hand:
		sum += value(card)
		if Cards.rank(card) == Cards.ACE:
			aces += 1
	while sum > TARGET and aces > 0:
		sum -= 10
		aces -= 1
	return sum


## Whether an ace in the hand is counting as 11.
static func soft(hand: PackedInt32Array) -> bool:
	var hard := 0
	var aces := false
	for card in hand:
		hard += mini(Cards.rank(card) + 1, 10)
		aces = aces or Cards.rank(card) == Cards.ACE
	return aces and hard + 10 <= TARGET


static func bust(hand: PackedInt32Array) -> bool:
	return total(hand) > TARGET


## An ace and a ten-card as the first two cards. (Not on a split hand: the
## caller knows whether the hand was split.)
static func natural(hand: PackedInt32Array) -> bool:
	return hand.size() == 2 and total(hand) == TARGET


## Whether two cards may be split: they count the same.
static func pair(hand: PackedInt32Array) -> bool:
	return hand.size() == 2 and value(hand[0]) == value(hand[1])


## Whether the dealer, holding `hand`, takes another card.
static func dealer_draws(hand: PackedInt32Array) -> bool:
	return total(hand) < DEALER_STANDS


## Whether the dealer looks at the face-down card before the player plays:
## when the card showing is an ace or counts ten.
static func dealer_peeks(showing: int) -> bool:
	return value(showing) >= 10


## What a finished hand brings back, the bet included, for `bet` tokens on it
## against the dealer's finished hand. `split`: the hand came from a split.
static func returns(
	hand: PackedInt32Array, bet: int, dealer: PackedInt32Array, split: bool = false
) -> int:
	if bust(hand):
		return 0
	var ours := natural(hand) and not split
	var theirs := natural(dealer)
	if ours:
		@warning_ignore("integer_division")
		return bet if theirs else bet * 5 / 2
	if theirs:
		return 0
	if bust(dealer) or total(hand) > total(dealer):
		return bet * 2
	return bet if total(hand) == total(dealer) else 0


## A hand as it is read out: "blackjack", "bust", "soft 17" or "20".
static func describe(hand: PackedInt32Array, split: bool = false) -> String:
	if natural(hand) and not split:
		return "blackjack"
	if bust(hand):
		return "bust"
	return ("soft %d" if soft(hand) and total(hand) < TARGET else "%d") % total(hand)
