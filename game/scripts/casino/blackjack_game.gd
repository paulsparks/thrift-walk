extends Node
## The blackjack table, played for tokens. Each player plays their own hand
## against the dealer (Blackjack has the rules), so nobody waits for anyone
## else and any number can play at once.
##
## Everything that matters happens on the game server, as for the rest of the
## casino (casino.gd, whose rules about money hold here too). A client only
## asks to deal and to hit, stand, double or split (`deal`, `act`); the server
## draws every card and is never told one. The dealer's face-down card stays
## on the server until the hand is over.
##
## A hand is a round of its own on the backend: its first bet, and the second
## one a double or a split takes, stay open there until the hand is settled.
## If the game server stops in the middle of a hand, those bets are refunded
## when it next starts.
##
## A player who does not act for `turn_ms` stands, so a hand always ends: the
## same if they walk off, close the game or lose their connection. What the
## hand wins is paid to their account all the same.

## Client: this player's hand changed (see `hand`).
signal changed
## Client: the answer to this player's own request. {"ok", "message"}.
signal answered(reply: Dictionary)

const CasinoPeers := preload("res://scripts/casino/casino_peers.gd")

# A player must stand this close to the middle of the table to play.
const REACH := 4.5


## Server only: one player's hand in play.
class Deal:
	extends RefCounted
	var user_id := ""
	## The hand's name on the backend: its bets are open on this round.
	var round_id := ""
	## What was first bet. A double or a split bets as much again.
	var stake := 0
	## The player's hands (two after a split) and the tokens on each.
	var hands: Array[PackedInt32Array] = []
	var bets := PackedInt32Array()
	## The dealer's cards. The second is face down until the hand is over.
	var dealer := PackedInt32Array()
	## Which of `hands` is being played.
	var active := 0
	var split := false
	## Tokens for a double or a split are being taken: nothing else may be
	## done to the hand until that is settled.
	var busy := false
	## When the player stands if they have done nothing (ticks, ms).
	var deadline := 0
	var over := false
	var payout := 0
	## Tokens for a double or a split that was refused, which the backend
	## took after all and would not give back: they go back with the payout.
	var kept := 0

	func staked() -> int:
		var total := 0
		for amount in bets:
			total += amount
		return total


## Server only. How long a player has to act before they stand, in
## milliseconds.
var turn_ms := 40000
## Server only, for tests: cards to deal from the front of, before any is
## drawn.
var stacked: Array[int] = []

## Client: this player's hand as the server last described it, or empty if
## they have none.
##
##   "hands"    Array[PackedInt32Array]: their cards, two hands after a split
##   "bets"     PackedInt32Array: the tokens on each hand
##   "dealer"   PackedInt32Array: the dealer's cards that are face up
##   "active"   which hand is being played
##   "split"    whether the hand was split
##   "double", "can_split"   whether the active hand may be doubled or split
##   "over"     the hand is finished, and then "payout" is what it brought
##              back and "staked" what was bet
var hand: Dictionary = {}
## Client: when this player stands if they do nothing, in this client's
## Time.get_ticks_msec(). 0 while no hand is being played.
var turn_ends := 0

# Server only from here on.
var _serving := false
# Hands in play: user id -> Deal.
var _deals: Dictionary[String, Deal] = {}
# Accounts whose first bet is being taken.
var _starting: Dictionary[String, bool] = {}


func _ready() -> void:
	set_process(false)
	if Server.is_dedicated():
		Server.player_entered.connect(_player_entered)
		serve()
	else:
		Server.entered_world.connect(_forget)
		Api.account_changed.connect(_forget)


# --- Client ----------------------------------------------------------------------


## Asks the server to deal this player a hand for `stake` tokens. The answer
## arrives as `answered`, and the cards as `changed`.
func deal(stake: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_deal.rpc_id(1, stake)


## Asks the server to do `action` (Blackjack.Action) with the hand being
## played.
func act(action: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_act.rpc_id(1, action)


## Client: whether this player has a hand that is still being played.
func playing() -> bool:
	return not hand.is_empty() and not (hand.over as bool)


## Client: milliseconds until this player stands if they do nothing.
func turn_left() -> int:
	return maxi(turn_ends - Time.get_ticks_msec(), 0) if turn_ends > 0 else 0


func _forget() -> void:
	hand = {}
	turn_ends = 0
	changed.emit()


## This player's hand as the server has it; an empty message if they have
## none. Everything in it is checked before it is shown.
@rpc("authority", "reliable")
func _state(state: Dictionary) -> void:
	var hands: Array[PackedInt32Array] = []
	var sent: Variant = state.get("hands")
	for cards: Variant in sent as Array if sent is Array else []:
		hands.append(Cards.hand(cards, Blackjack.MOST))
	var bets := (
		state.get("bets") as PackedInt32Array
		if state.get("bets") is PackedInt32Array
		else PackedInt32Array()
	)
	if hands.is_empty() or hands.size() > Blackjack.HANDS or bets.size() != hands.size():
		_forget()
		return
	var over := state.get("over", false) as bool
	hand = {
		"hands": hands,
		"bets": bets,
		"dealer": Cards.hand(state.get("dealer"), Blackjack.MOST),
		"active": clampi(state.get("active", 0) as int, 0, hands.size() - 1),
		"split": state.get("split", false) as bool,
		"double": state.get("double", false) as bool,
		"can_split": state.get("can_split", false) as bool,
		"over": over,
		"payout": state.get("payout", 0) as int,
		"staked": state.get("staked", 0) as int
	}
	var left := state.get("left", 0) as int
	turn_ends = Time.get_ticks_msec() + left if left > 0 and not over else 0
	changed.emit()
	if over and (state.get("fresh", false) as bool):
		# Said in the chat box as well: the player may have closed the
		# table's panel, or walked off, before the hand ended.
		Chat.notice(outcome_text(hand))


@rpc("authority", "reliable")
func _reply(reply: Dictionary) -> void:
	answered.emit(reply)


## What a finished hand came to, in a sentence.
static func outcome_text(state: Dictionary) -> String:
	var split := state.get("split", false) as bool
	var held: Array[String] = []
	for cards: PackedInt32Array in state.get("hands", []) as Array:
		held.append(Blackjack.describe(cards, split).trim_prefix("soft "))
	var theirs := state.get("dealer", PackedInt32Array()) as PackedInt32Array
	var dealer := Blackjack.describe(theirs).trim_prefix("soft ")
	var result := "you have %s, the dealer has %s" % [" and ".join(held), dealer]
	var staked := state.get("staked", 0) as int
	var payout := state.get("payout", 0) as int
	if payout <= 0:
		return "Blackjack: %s. Your %s lost." % [result, Casino.tokens(staked)]
	return (
		"Blackjack: %s. You bet %s and get %s back."
		% [result, Casino.tokens(staked), TokenHud.amount_text(payout)]
	)


# --- Server ------------------------------------------------------------------------


## Server only: starts running the table. The dedicated server does this when
## it starts; tests call it themselves. Hands are dealt once the casino has
## refunded what the last run left open (Casino.is_open).
func serve() -> void:
	_serving = true
	set_process(true)


func _process(_delta: float) -> void:
	if not _serving:
		return
	var now := Time.get_ticks_msec()
	for user_id: String in _deals.keys():
		var game := _deals[user_id]
		if not game.busy and now >= game.deadline:
			# Out of time: every hand still to be played stands.
			game.active = game.hands.size()
			_finish(game)


func _seat() -> Node3D:
	return get_tree().get_first_node_in_group("blackjack_table") as Node3D


func _draw() -> int:
	return stacked.pop_front() as int if not stacked.is_empty() else Cards.draw()


@rpc("any_peer", "reliable")
func _deal(stake: Variant = null) -> void:
	_answer(
		func(id: int) -> Dictionary: return await start(id, Server.user_of(id), Casino.whole(stake))
	)


@rpc("any_peer", "reliable")
func _act(action: Variant = null) -> void:
	_answer(
		func(id: int) -> Dictionary: return await play(id, Server.user_of(id), Casino.whole(action))
	)


## Answers a request from a client, if it comes from a player at the table
## who is not asking too fast. `request` does the work, given their connection.
func _answer(request: Callable) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not CasinoPeers.hears(id, func(answer: Dictionary) -> void: _reply.rpc_id(id, answer)):
		return
	var reply := Casino.refusal(Casino.TOO_FAST)
	if Casino.allowed(id):
		if Casino.near(id, _seat(), REACH):
			reply = await request.call(id)
		else:
			reply = Casino.refusal("Walk up to the blackjack table to play.")
	if CasinoPeers.present(id):
		_reply.rpc_id(id, reply)


## Server only. Deals the player on connection `id` (account `user_id`) a
## hand for `stake` tokens. Returns {"ok": false, "message"} if that is
## refused and {"ok": true} otherwise; the cards go to their client.
func start(id: int, user_id: String, stake: int) -> Dictionary:
	if not Casino.is_open():
		return Casino.refusal(Casino.NOT_OPEN)
	if stake not in Blackjack.BETS:
		return Casino.refusal("Bet 2, 4, 6 or 10 tokens.")
	if _deals.has(user_id) or _starting.has(user_id):
		return Casino.refusal("Finish the hand you are playing first.")
	_starting[user_id] = true
	var game := Deal.new()
	game.user_id = user_id
	game.stake = stake
	game.round_id = "blackjack-" + Api.request_id()
	var taken: Dictionary = await Casino.bank.call(
		&"debit", id, stake, "casino_bet", game.round_id + ":bet", game.round_id
	)
	_starting.erase(user_id)
	if not (taken.ok as bool):
		if Api.is_outage(taken.status as int):
			# No hand is dealt, so nothing else settles the round: if the
			# backend keeps the bet, the round is refunded.
			var round_id := game.round_id
			var kept_after_all := func(kept: bool) -> void:
				if kept:
					Casino.close(round_id, true)
			Casino.void_later(user_id, round_id + ":bet", round_id, -1, kept_after_all)
		return Casino.debit_refusal(taken)
	# Dealt as at a table: a card to the player, one to the dealer, and again.
	var first := _draw()
	game.dealer.append(_draw())
	game.hands = [PackedInt32Array([first, _draw()])]
	game.dealer.append(_draw())
	game.bets = PackedInt32Array([stake])
	_deals[user_id] = game
	# A blackjack ends the hand at once: the player's, or the dealer's when
	# the card showing lets them look.
	var dealers := Blackjack.dealer_peeks(game.dealer[0]) and Blackjack.natural(game.dealer)
	if dealers or Blackjack.natural(game.hands[0]):
		game.active = 1
	_move_on(game)
	return {"ok": true}


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. Does `action` (Blackjack.Action) with the hand the player on
## connection `id` (account `user_id`) is playing. Returns {"ok": false,
## "message"} if that is refused and {"ok": true} otherwise.
func play(id: int, user_id: String, action: int) -> Dictionary:
	var game: Deal = _deals.get(user_id)
	if game == null:
		return Casino.refusal("You have no hand to play. Deal one first.")
	if game.busy:
		return Casino.refusal("Wait a moment.")
	var cards := game.hands[game.active]
	match action:
		Blackjack.Action.HIT:
			cards.append(_draw())
			game.hands[game.active] = cards
		Blackjack.Action.STAND:
			game.active += 1
		Blackjack.Action.DOUBLE:
			if cards.size() != 2:
				return Casino.refusal("You can only double on your first two cards.")
			var refused := await _raise(id, game, "double%d" % game.active)
			if not refused.is_empty():
				return refused
			game.bets[game.active] += game.stake
			cards.append(_draw())
			game.hands[game.active] = cards
			game.active += 1
		Blackjack.Action.SPLIT:
			if game.split or not Blackjack.pair(cards):
				return Casino.refusal("You can split two cards that count the same, once.")
			var refused := await _raise(id, game, "split")
			if not refused.is_empty():
				return refused
			game.split = true
			game.hands = [
				PackedInt32Array([cards[0], _draw()]), PackedInt32Array([cards[1], _draw()])
			]
			game.bets = PackedInt32Array([game.stake, game.stake])
			# Split aces get the one card each and no more.
			if Cards.rank(cards[0]) == Cards.ACE:
				game.active = Blackjack.HANDS
		_:
			return Casino.refusal("There is no such move.")
	_move_on(game)
	return {"ok": true}


## Takes as much again as the first bet, for a double or a split. Returns
## nothing if the tokens were taken, and otherwise the refusal to send: the
## hand then stands as it was.
func _raise(id: int, game: Deal, bet_name: String) -> Dictionary:
	game.busy = true
	# A new ID each time it is asked: one that was not confirmed is called
	# off, and asking again under its ID would take nothing.
	var bet_id := "%s-%s" % [bet_name, Api.request_id()]
	var asked := Time.get_ticks_msec()
	var taken: Dictionary = await Casino.bank.call(
		&"debit", id, game.stake, "casino_bet", bet_id, game.round_id
	)
	game.busy = false
	if taken.ok as bool:
		# The move was made: the player has their time over again.
		game.deadline = Time.get_ticks_msec() + turn_ms
		return {}
	# Refused: they have the time they had when they asked, and no more, so
	# asking over and over cannot keep a hand open.
	game.deadline += Time.get_ticks_msec() - asked
	if Api.is_outage(taken.status as int):
		# The hand is played without these tokens. If the backend took them
		# after all and keeps them, they are paid back with the hand.
		var stake := game.stake
		var kept_after_all := func(kept: bool) -> void:
			if kept:
				game.kept += stake
		Casino.void_later(game.user_id, bet_id, game.round_id, -1, kept_after_all)
	return Casino.debit_refusal(taken)


## After a card or a move: passes over hands that are finished (bust, or on
## 21), and when none is left to play, ends the hand. Tells the player.
func _move_on(game: Deal) -> void:
	while (
		game.active < game.hands.size()
		and Blackjack.total(game.hands[game.active]) >= Blackjack.TARGET
	):
		game.active += 1
	if game.active >= game.hands.size():
		_finish(game)
		return
	game.deadline = Time.get_ticks_msec() + turn_ms
	_send(game)


## The dealer plays, and the hand is paid.
func _finish(game: Deal) -> void:
	_deals.erase(game.user_id)
	game.over = true
	game.active = game.hands.size() - 1
	# The dealer draws only if it can change anything: not against a
	# blackjack, and not when every hand of the player's is bust.
	var live := false
	for index in game.hands.size():
		var cards := game.hands[index]
		if not Blackjack.bust(cards) and not (Blackjack.natural(cards) and not game.split):
			live = true
	while live and not Blackjack.natural(game.dealer) and Blackjack.dealer_draws(game.dealer):
		game.dealer.append(_draw())
	for index in game.hands.size():
		game.payout += Blackjack.returns(
			game.hands[index], game.bets[index], game.dealer, game.split
		)
	_send(game, true)
	# A refused double or split may yet turn out to be held by the backend.
	await Casino.voids_done(game.round_id)
	var owed := game.payout + game.kept
	if owed > 0:
		# What was kept is given back, not won: it counts as staked.
		await Casino.pay(game.user_id, owed, game.staked() + game.kept, game.round_id)
	else:
		await Casino.close(game.round_id)


## Tells a player how their hand stands, if they are in the mall. `fresh`:
## the hand has just ended.
func _send(game: Deal, fresh: bool = false) -> void:
	var id := Server.peer_of(game.user_id)
	if CasinoPeers.present(id):
		_state.rpc_id(id, message(game, fresh))


## Server only. What a player is told about their hand (see `hand`). The
## dealer's face-down card is not in it until the hand is over.
func message(game: Deal, fresh: bool = false) -> Dictionary:
	var cards := game.hands[game.active]
	return {
		"hands": game.hands,
		"bets": game.bets,
		"dealer": game.dealer if game.over else game.dealer.slice(0, 1),
		"active": game.active,
		"split": game.split,
		"double": not game.over and cards.size() == 2,
		"can_split": not game.over and not game.split and Blackjack.pair(cards),
		"over": game.over,
		"payout": game.payout,
		"staked": game.staked(),
		"left": maxi(game.deadline - Time.get_ticks_msec(), 1),
		"fresh": fresh
	}


## A player has entered the mall: if they left in the middle of a hand and it
## is still being played, they get it back. Otherwise their table is clear.
func _player_entered(id: int) -> void:
	var game: Deal = _deals.get(Server.user_of(id))
	if game != null:
		_send(game)
