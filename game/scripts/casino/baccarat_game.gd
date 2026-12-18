extends Node
## The baccarat table: one round for everyone at it, played for tokens.
##
## It runs as the roulette table does (casino.gd), and the same rules about
## money hold: the game server takes a bet's tokens before the bet counts,
## deals the cards itself (Baccarat.deal), pays winners to their accounts,
## and a round is either settled in full or refunded. A client only asks to
## bet (`bet`).
##
## The round goes round in phases (see Phase). The first bet starts the
## countdown, so no cards are dealt for nobody.

## Client: the round, the chips on the table or this player's bets changed.
signal changed
## Client: the answer to this player's own bet. {"ok", "message", "spot"}.
signal answered(reply: Dictionary)
## Client: how a round this player bet on came out for them.
## {"player", "banker", "staked", "payout"}, or {"cancelled": true, "staked"}.
signal settled(outcome: Dictionary)

## How the round stands.
enum Phase {
	## Waiting for the first bet. No clock is running.
	OPEN,
	## Someone has bet: more bets are taken until the countdown ends.
	BETTING,
	## No more bets. Bets already on their way are finished off.
	CLOSED,
	## The cards are dealt, and are being turned over one at a time.
	DEALING,
	## Every card is up and winners are being paid.
	RESULT
}

const CasinoPeers := preload("res://scripts/casino/casino_peers.gd")

# A player must stand this close to the middle of the table to bet.
const REACH := 4.5
# Results kept to show which way the table has been running.
const HISTORY := 12
# The part of the DEALING phase the cards take to be turned over. The rest
# leaves the last card a moment on its own before the result is called.
const TURNING := 0.8

## Server only. The length of each phase, in milliseconds.
var bet_ms := 20000
var closed_ms := 3000
var deal_ms := 7000
var result_ms := 7000
## Server only, for tests: six cards to deal the next round from, instead of
## drawing them.
var stacked := PackedInt32Array()

## How the round stands. Kept by the server, and copied to clients.
var phase := Phase.OPEN
## Rounds played since the game server started.
var round_number := 0
## The two hands, empty until they are dealt. A client shows only the cards
## `showing` gives: they are turned over one at a time.
var player := PackedInt32Array()
var banker := PackedInt32Array()
## Which bet each of the latest rounds came out for (Baccarat.Spot), newest
## last.
var history := PackedInt32Array()
## Client: when the current phase ends, and when it began, in this client's
## Time.get_ticks_msec(). Both 0 while no clock is running.
var phase_ends := 0
var phase_began := 0
## Tokens on each bet: everyone's together, and this player's own.
var table := PackedInt32Array()
var mine := PackedInt32Array()

# Server only from here on.
var _serving := false
# The round's name on the backend, when the phase ends (ticks, ms), and its
# bets: user id -> {spot -> tokens}.
var _round := ""
var _deadline := 0
var _began := 0
var _bets: Dictionary = {}
# Bets whose tokens are being taken: user id -> {spot -> tokens}, and how many.
var _reserved: Dictionary = {}
var _pending := 0
# What can be taken back: each player's bets in the order they were placed.
var _slips := BetSlips.new()


func _ready() -> void:
	table.resize(Baccarat.SPOTS)
	mine.resize(Baccarat.SPOTS)
	set_process(false)
	if Server.is_dedicated():
		Server.player_entered.connect(_player_entered)
		serve()
	else:
		Server.entered_world.connect(_forget)
		Api.account_changed.connect(_forget)


# --- Client ----------------------------------------------------------------------


## Asks the server to put `amount` tokens on a bet (Baccarat.Spot). The answer
## arrives as `answered`.
func bet(spot: int, amount: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_bet.rpc_id(1, spot, amount)


## Asks the server to take this player's latest chips on a bet off the table
## again. The answer arrives as `answered`.
func take_back(spot: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_take.rpc_id(1, spot)


## Client: milliseconds until the current phase ends, 0 if no clock is running.
func phase_left() -> int:
	return maxi(phase_ends - Time.get_ticks_msec(), 0) if phase_ends > 0 else 0


## Client: this player's tokens on the table this round.
func my_stake() -> int:
	var total := 0
	for amount in mine:
		total += amount
	return total


## Client: the cards that are face up now, as [the Player's, the Banker's].
## While the phase is DEALING they are turned over one at a time in the order
## they were dealt: Player, Banker, Player, Banker, then any third cards.
func showing() -> Array[PackedInt32Array]:
	var up: Array[PackedInt32Array] = [PackedInt32Array(), PackedInt32Array()]
	if phase < Phase.DEALING or not Baccarat.valid(player, banker):
		return up
	var cards := player.size() + banker.size()
	var turned := cards
	if phase == Phase.DEALING and phase_ends > phase_began:
		var spent := float(Time.get_ticks_msec() - phase_began) / (phase_ends - phase_began)
		turned = clampi(floori(spent / TURNING * cards) + 1, 1, cards)
	# The first four go to the hands in turn; the Player's third comes before
	# the Banker's.
	var order: Array[int] = [0, 1, 0, 1]
	if player.size() == 3:
		order.append(0)
	if banker.size() == 3:
		order.append(1)
	for index in turned:
		var hand := player if order[index] == 0 else banker
		up[order[index]].append(hand[up[order[index]].size()])
	return up


## Forgets what the last mall visit knew, for a new visit or another account.
func _forget() -> void:
	phase = Phase.OPEN
	player = PackedInt32Array()
	banker = PackedInt32Array()
	phase_ends = 0
	phase_began = 0
	history = PackedInt32Array()
	table.fill(0)
	mine.fill(0)
	changed.emit()


## The round as the server has it. `left` and `length` are how long the phase
## has to run and how long it is in all, in ms (0: no clock). "table" and
## "mine" come with a full update: on entering the mall and when a round
## begins.
@rpc("authority", "reliable")
func _state(state: Dictionary) -> void:
	phase = state.get("phase", Phase.OPEN) as Phase
	round_number = state.get("round", 0) as int
	player = Cards.hand(state.get("player"), 3)
	banker = Cards.hand(state.get("banker"), 3)
	history = state.get("history", PackedInt32Array()) as PackedInt32Array
	var left := state.get("left", 0) as int
	var now := Time.get_ticks_msec()
	phase_ends = now + left if left > 0 else 0
	phase_began = phase_ends - (state.get("length", 0) as int) if left > 0 else 0
	if state.has("table"):
		table = _spots(state.table)
		mine = _spots(state.get("mine"))
	changed.emit()


## Everyone's tokens on one bet changed.
@rpc("authority", "reliable")
func _chips(spot: int, total: int) -> void:
	if spot >= 0 and spot < Baccarat.SPOTS:
		table[spot] = total
		changed.emit()


@rpc("authority", "reliable")
func _reply(reply: Dictionary) -> void:
	var spot := reply.get("spot", -1) as int
	if reply.has("mine") and spot >= 0 and spot < Baccarat.SPOTS:
		mine[spot] = reply.get("mine", 0) as int
		changed.emit()
	answered.emit(reply)


@rpc("authority", "reliable")
func _outcome(outcome: Dictionary) -> void:
	settled.emit(outcome)
	# Said in the chat box as well: the player may have closed the table's
	# panel, or walked off, before the cards were up.
	Chat.notice(outcome_text(outcome))


## What a round came to for a player, in a sentence.
static func outcome_text(outcome: Dictionary) -> String:
	var staked := outcome.get("staked", 0) as int
	if outcome.get("cancelled", false) as bool:
		return "Baccarat: the round was called off. Your %s returned." % Casino.tokens_were(staked)
	var result := Baccarat.describe(
		Cards.hand(outcome.get("player"), 3), Cards.hand(outcome.get("banker"), 3)
	)
	var payout := outcome.get("payout", 0) as int
	if payout <= 0:
		return "Baccarat: %s. Your %s lost." % [result, Casino.tokens(staked)]
	return (
		"Baccarat: %s. You bet %s and get %s back."
		% [result, Casino.tokens(staked), TokenHud.amount_text(payout)]
	)


## A full table's worth of whole numbers from something a message carried.
func _spots(value: Variant) -> PackedInt32Array:
	var spots := value as PackedInt32Array if value is PackedInt32Array else PackedInt32Array()
	spots.resize(Baccarat.SPOTS)
	return spots


# --- Server ------------------------------------------------------------------------


## Server only: starts running the table. The dedicated server does this when
## it starts; tests call it themselves. Bets are taken once the casino has
## refunded what the last run left open (Casino.is_open).
func serve() -> void:
	_serving = true
	set_process(true)
	_new_round()


func _process(_delta: float) -> void:
	if _serving:
		_run(Time.get_ticks_msec())


func _seat() -> Node3D:
	return get_tree().get_first_node_in_group("baccarat_table") as Node3D


@rpc("any_peer", "reliable")
func _bet(spot: Variant = null, amount: Variant = null) -> void:
	_ask(
		Casino.whole(spot),
		func(id: int) -> Dictionary:
			return await place_bet(id, Server.user_of(id), Casino.whole(spot), Casino.whole(amount))
	)


@rpc("any_peer", "reliable")
func _take(spot: Variant = null) -> void:
	_ask(
		Casino.whole(spot),
		func(id: int) -> Dictionary:
			return await take_back_bet(Server.user_of(id), Casino.whole(spot))
	)


## Answers a player's request about `spot` with what `request` returns, if
## they may ask: they are in the mall, not asking too fast, and at the table.
func _ask(spot: int, request: Callable) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	var refused := func(answer: Dictionary) -> void:
		answer["spot"] = spot
		_reply.rpc_id(id, answer)
	if not CasinoPeers.hears(id, refused):
		return
	var reply := {"ok": false, "spot": spot, "message": Casino.TOO_FAST}
	if Casino.allowed(id):
		if Casino.near(id, _seat(), REACH):
			reply.merge(await request.call(id) as Dictionary, true)
		else:
			reply.message = "Walk up to the baccarat table to bet."
	if CasinoPeers.present(id):
		_reply.rpc_id(id, reply)


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. Puts `amount` tokens on `spot` for the player on connection
## `id` (account `user_id`). Returns {"ok": false, "message"} if the bet is
## refused, and otherwise {"ok": true, "mine": their tokens on that bet now}.
func place_bet(id: int, user_id: String, spot: int, amount: int) -> Dictionary:
	if not Casino.is_open():
		return Casino.refusal(Casino.NOT_OPEN)
	if phase != Phase.OPEN and phase != Phase.BETTING:
		return Casino.refusal("No more bets this round. Wait for the next one.")
	if spot < 0 or spot >= Baccarat.SPOTS:
		return Casino.refusal("There is no such bet.")
	if amount < Baccarat.MIN_BET or amount > Baccarat.MAX_BET:
		return Casino.refusal("Bets are %d to %d tokens." % [Baccarat.MIN_BET, Baccarat.MAX_BET])
	var placed: Dictionary = _bets.get(user_id, {})
	var coming: Dictionary = _reserved.get(user_id, {})
	var on_spot := (placed.get(spot, 0) as int) + (coming.get(spot, 0) as int)
	if on_spot + amount > Baccarat.MAX_BET:
		return Casino.refusal(
			"At most %d tokens on one bet. You have %d there." % [Baccarat.MAX_BET, on_spot]
		)
	# Held against the limit while the tokens are taken, so several bets sent
	# at once cannot add up to more than is allowed.
	coming = _hold(user_id, spot, amount)
	_pending += 1
	var round_id := _round
	var bets := _bets
	var bet_id := "bet-" + Api.request_id()
	var taken: Dictionary = await Casino.bank.call(
		&"debit", id, amount, "casino_bet", bet_id, round_id
	)
	_pending -= 1
	coming[spot] = (coming[spot] as int) - amount
	if not (taken.ok as bool):
		if Api.is_outage(taken.status as int):
			# If the backend took the tokens after all and will not give them
			# back, the bet is on the round: it is put on the table, so the
			# round settles it as it does every other bet.
			var kept_after_all := func(kept: bool) -> void:
				if kept:
					_restore(user_id, spot, bet_id, amount, round_id, bets, Casino.KEPT_AFTER_ALL)
			Casino.void_later(user_id, bet_id, round_id, -1, kept_after_all)
		return Casino.debit_refusal(taken)
	if round_id != _round:
		# The round was called off while the tokens were being taken.
		var kept_anyway := func(kept: bool) -> void:
			if kept:
				Casino.close(round_id, true)
		Casino.void_later(user_id, bet_id, round_id, -1, kept_anyway)
		return Casino.refusal("That round was called off. Your tokens are being returned.")
	# The deal waits for bets on their way (see _run), so a bet whose tokens
	# were taken is always in the round. The player's bets are looked up
	# afresh: another of theirs may have landed in the meantime.
	return {"ok": true, "mine": _lay(user_id, spot, bet_id, amount)}


## Counts `amount` on `spot` against the player's limits while it is on its
## way, and returns where it is counted, to take it off again from there.
func _hold(user_id: String, spot: int, amount: int) -> Dictionary:
	var coming: Dictionary = _reserved.get(user_id, {})
	coming[spot] = (coming.get(spot, 0) as int) + amount
	_reserved[user_id] = coming
	return coming


## Puts a bet whose tokens the backend holds on the table. Returns what the
## player now has on that spot.
func _lay(user_id: String, spot: int, bet_id: String, amount: int) -> int:
	var placed: Dictionary = _bets.get(user_id, {})
	placed[spot] = (placed.get(spot, 0) as int) + amount
	_bets[user_id] = placed
	_slips.add(user_id, spot, bet_id, amount)
	table[spot] += amount
	for peer: int in CasinoPeers.audience():
		_chips.rpc_id(peer, spot, table[spot])
	if phase == Phase.OPEN:
		_enter(Phase.BETTING, bet_ms)
	return placed[spot]


## Server only. Takes the chips the player (account `user_id`) last put on
## `spot` off the table and gives their tokens back, while bets are still
## being taken. Returns {"ok": false, "message"} if that is refused, and
## otherwise {"ok": true, "back": the tokens returned, "mine": what they have
## on that bet now}.
func take_back_bet(user_id: String, spot: int) -> Dictionary:
	if not Casino.is_open():
		return Casino.refusal(Casino.NOT_OPEN)
	if phase != Phase.OPEN and phase != Phase.BETTING:
		return Casino.refusal(Casino.BETS_STAY)
	var slip := _slips.take(user_id, spot)
	if slip.is_empty():
		return Casino.refusal(Casino.NOTHING_THERE)
	var amount := slip[1] as int
	var round_id := _round
	var bets := _bets
	var placed: Dictionary = _bets[user_id]
	placed[spot] = (placed[spot] as int) - amount
	if (placed[spot] as int) <= 0:
		placed.erase(spot)
	if placed.is_empty():
		_bets.erase(user_id)
	table[spot] -= amount
	for peer: int in CasinoPeers.audience():
		_chips.rpc_id(peer, spot, table[spot])
	if _bets.is_empty() and phase == Phase.BETTING:
		# Nobody has a bet down any more: the table waits again.
		phase = Phase.OPEN
		_deadline = 0
		_began = 0
		_send()
	# The deal waits for this as it does for a bet on its way, so the bet is
	# called off before the round it was on can be settled.
	_pending += 1
	# Until the backend has given its tokens back, the bet still counts against
	# the player's limits: it may yet go back on the table.
	var held := _hold(user_id, spot, amount)
	var answered := func(kept: bool) -> void:
		held[spot] = (held[spot] as int) - amount
		if kept:
			_restore(user_id, spot, str(slip[0]), amount, round_id, bets)
	var back := await Casino.give_back(user_id, str(slip[0]), round_id, answered)
	_pending -= 1
	if back != Casino.Back.COMING:
		held[spot] = (held[spot] as int) - amount
	if back == Casino.Back.KEPT and round_id == _round:
		# The backend still holds the bet, so it stays in the round.
		var kept := _lay(user_id, spot, str(slip[0]), amount)
		return {"ok": false, "message": Casino.NOT_BACK, "mine": kept}
	var left := (_bets.get(user_id, {}) as Dictionary).get(spot, 0) as int
	return {"ok": true, "back": amount, "mine": left, "coming": back == Casino.Back.COMING}


## Puts back a bet that a player took off the table and was told was on its
## way back (or was told did not count), when the backend refused to call it
## off after all: it is still on round `round_id`, whose bets are `bets`, and
## is settled with it. `message` tells the player so.
func _restore(
	user_id: String,
	spot: int,
	bet_id: String,
	amount: int,
	round_id: String,
	bets: Dictionary,
	message: String = Casino.NOT_BACK_AFTER_ALL
) -> void:
	var id := Server.peer_of(user_id)
	if round_id == _round:
		_lay(user_id, spot, bet_id, amount)
		if CasinoPeers.present(id):
			_send(true, id)
	else:
		var placed: Dictionary = bets.get(user_id, {})
		placed[spot] = (placed.get(spot, 0) as int) + amount
		bets[user_id] = placed
	if id != 0:
		Chat.tell(id, message % [amount, Baccarat.spot_name(spot)])


## Moves the round on when its phase has run out.
func _run(now: int) -> void:
	match phase:
		Phase.BETTING:
			if now >= _deadline:
				_enter(Phase.CLOSED, closed_ms)
		Phase.CLOSED:
			# Bets whose tokens are still being taken are let finish: no card
			# is dealt until every bet is either in or refused.
			if now >= _deadline and _pending == 0:
				if _bets.is_empty():
					# A bet still being called off could yet be put back on
					# this round, which no deal will settle: it is given back.
					var old := _round
					_new_round()
					Casino.close(old, true)
				else:
					_deal()
					_enter(Phase.DEALING, deal_ms)
		Phase.DEALING:
			if now >= _deadline:
				history.append(Baccarat.winner(player, banker))
				if history.size() > HISTORY:
					history.remove_at(0)
				_enter(Phase.RESULT, result_ms)
				_settle(_round, player, banker, _bets)
		Phase.RESULT:
			if now >= _deadline:
				_new_round()


func _deal() -> void:
	var hands := Baccarat.play(stacked) if stacked.size() == Baccarat.PACK else Baccarat.deal()
	stacked = PackedInt32Array()
	player = hands.player
	banker = hands.banker


func _enter(next: Phase, length_ms: int) -> void:
	phase = next
	_began = Time.get_ticks_msec()
	_deadline = _began + length_ms
	_send()


## Clears the table for the next round, which waits for its first bet.
func _new_round() -> void:
	round_number += 1
	_round = "baccarat-" + Api.request_id()
	phase = Phase.OPEN
	player = PackedInt32Array()
	banker = PackedInt32Array()
	_deadline = 0
	_began = 0
	_bets = {}
	# A bet still on its way belongs to the round that has ended, and will be
	# called off: it no longer counts against anyone's limits.
	_reserved = {}
	_slips.clear()
	table.fill(0)
	_send(true)


## Pays a finished round: each player what their bets came to (a returned bet
## is paid back as well), then the bets still open, the ones that lost, are
## closed. `bets` is that round's.
func _settle(
	round_id: String, ours: PackedInt32Array, theirs: PackedInt32Array, bets: Dictionary
) -> void:
	# A bet taken off the table may yet be put back in the round.
	await Casino.voids_done(round_id)
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var id := Server.peer_of(user_id)
		if CasinoPeers.present(id):
			_outcome.rpc_id(
				id,
				{
					"player": ours,
					"banker": theirs,
					"staked": Baccarat.staked(placed),
					"payout": Baccarat.payout(placed, ours, theirs)
				}
			)
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var payout := Baccarat.payout(placed, ours, theirs)
		if payout > 0:
			await Casino.pay(user_id, payout, Baccarat.staked(placed), round_id)
	# Only once every winner is paid: closing settles whatever is still open.
	await Casino.close(round_id)


## Server only. Calls the current round off, whatever phase it is in short of
## its result: every bet on it is refunded and a new round begins. For a round
## that cannot be played out.
func abort_round() -> void:
	if phase == Phase.OPEN or phase == Phase.RESULT:
		return
	var round_id := _round
	var bets := _bets
	_new_round()
	for user_id: String in bets:
		var id := Server.peer_of(user_id)
		if CasinoPeers.present(id):
			_outcome.rpc_id(
				id, {"cancelled": true, "staked": Baccarat.staked(bets[user_id] as Dictionary)}
			)
	while true:
		var result: Dictionary = await Casino.bank.call(&"refund_round", round_id)
		if (result.ok as bool) or not Api.is_outage(result.status as int):
			return
		await get_tree().create_timer(Casino.retry_ms / 1000.0).timeout


## Tells clients how the round stands: everyone, or only `only`. A full
## update also carries the chips on the table and each player's own bets.
func _send(full: bool = false, only: int = 0) -> void:
	var now := Time.get_ticks_msec()
	var dealt := phase >= Phase.DEALING
	var state := {
		"phase": phase,
		"round": round_number,
		"player": player if dealt else PackedInt32Array(),
		"banker": banker if dealt else PackedInt32Array(),
		"history": history,
		"left": maxi(_deadline - now, 1) if _deadline > 0 else 0,
		"length": _deadline - _began
	}
	var peers: Array[int] = [only]
	for peer: int in peers if only != 0 else CasinoPeers.audience():
		var message := state
		if full:
			message = state.duplicate()
			message["table"] = table
			message["mine"] = _spot_list(_bets.get(Server.user_of(peer), {}) as Dictionary)
		_state.rpc_id(peer, message)


func _spot_list(bets: Dictionary) -> PackedInt32Array:
	var spots := PackedInt32Array()
	spots.resize(Baccarat.SPOTS)
	for spot: int in bets:
		spots[spot] = bets[spot] as int
	return spots


## A player has entered the mall: they are told how the table stands, with
## their own bets if they left and came back during a round.
func _player_entered(id: int) -> void:
	_send(true, id)
