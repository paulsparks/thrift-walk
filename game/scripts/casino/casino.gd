extends Node
## The casino: slot machines and one shared roulette table, played for tokens.
##
## Everything that matters happens on the game server. A client only asks to
## spin or to bet (`spin`, `bet`); the server checks the request, takes the
## tokens, draws the result from CasinoRng and pays. A client is never asked
## what it won, what it holds or where a wheel stopped.
##
## Money:
## - A bet's tokens are taken (Tokens.debit) before the bet counts. If the
##   player cannot afford it the bet is refused and nothing is taken.
## - Winnings are paid (Tokens.credit) once the result is in. A player who
##   has left by then is paid all the same: the win goes to their account.
## - Every bet and every payment has an ID of its own, so one that is sent
##   twice (after a lost reply) still moves the tokens once.
## - The backend remembers each bet as open until it is settled. If the game
##   server stops in the middle of a round, the bets it had taken are still
##   open when it next starts, and are refunded then (`_reopen`) before any
##   new bet is taken. A round is either settled in full or refunded.
## - Only what a player wins on top of their stake counts towards their
##   lifetime total; getting a stake back counts for nothing.
##
## Roulette goes round in phases (see Phase). The first bet of a round starts
## its countdown, so the wheel never spins for nobody.

## Client: a slot machine's reels are turning, to stop at `stops`. Anyone's
## spin, so that everyone in the room sees the reels move.
signal slot_spun(machine: int, stops: PackedInt32Array)
## Client: the answer to this player's own spin. {"ok", "message", "machine",
## and when ok "stops", "bet", "payout"}.
signal slot_answered(reply: Dictionary)
## Client: the roulette round, the chips on the table or this player's bets
## changed.
signal roulette_changed
## Client: the answer to this player's own bet. {"ok", "message", "spot"}.
signal roulette_answered(reply: Dictionary)
## Client: how a round this player bet on came out for them.
## {"number", "staked", "payout"}, or {"cancelled": true, "staked"}.
signal roulette_settled(outcome: Dictionary)

## How the roulette table's round stands.
enum Phase {
	## Waiting for the first bet. No clock is running.
	OPEN,
	## Someone has bet: more bets are taken until the countdown ends.
	BETTING,
	## No more bets. Bets already on their way are finished off.
	CLOSED,
	## The ball is running. The result is drawn, and shown when it lands.
	SPINNING,
	## The result is on the board and winners are being paid.
	RESULT
}

# A player may send BURST requests at once, then one every REFILL_SECONDS.
const BURST := 12
const REFILL_SECONDS := 0.4
const TOO_FAST := "Slow down a little."
const NOT_OPEN := "The casino is just opening. Try again in a moment."
const UNCONFIRMED := (
	"The bank did not answer, so that bet does not count. "
	+ "Any tokens taken for it will be returned."
)
# A player must stand this close to a machine (to the middle of the table) to
# play it. A little further than the reach that opens its panel.
const SLOT_REACH := 4.5
const TABLE_REACH := 6.5
# Results kept to show which numbers came up lately.
const HISTORY := 10
# How long a slot machine's reels take to stop: the first after SLOT_FIRST
# seconds, the others SLOT_STEP apart.
const SLOT_FIRST := 1.0
const SLOT_STEP := 0.6

## Server only. What takes and pays tokens: the Tokens autoload, or a
## stand-in with the same functions in tests.
var bank: Object
## Server only. The length of each roulette phase and of a slot spin, and how
## long to wait before asking the backend again, in milliseconds.
var bet_ms := 25000
var closed_ms := 3000
var spin_ms := 9000
var result_ms := 7000
var slot_ms := 2600
var retry_ms := 5000
# A bet that could not be confirmed is called off this long afterwards, when
# the request that may still have been on its way has surely ended.
var void_ms := 15000

## How the roulette round stands. Kept by the server, and copied to clients.
var phase := Phase.OPEN
## Rounds played since the game server started.
var round_number := 0
## The pocket the ball is heading for or lies in: -1 until a round is drawn.
## A client must not show it before the phase is RESULT.
var number := -1
## The latest results, newest last.
var history := PackedInt32Array()
## Client: when the current phase ends, and when it began, in this client's
## Time.get_ticks_msec(). Both 0 while no clock is running.
var phase_ends := 0
var phase_began := 0
## Tokens on each spot: everyone's together, and this player's own.
var table := PackedInt32Array()
var mine := PackedInt32Array()

# Server only from here on.
var _serving := false
# Whether left-over bets have been refunded, so new ones may be taken.
var _open := false
# peer id -> {"tokens": float, "at": ticks in ms}.
var _allowance: Dictionary = {}
# Accounts with a slot spin not yet settled, and machines that are turning.
var _spinning_users: Dictionary = {}
var _spinning_machines: Dictionary = {}
# The roulette round's name on the backend, when the phase ends (ticks, ms),
# and its bets: user id -> {spot -> tokens}.
var _round := ""
var _deadline := 0
var _began := 0
var _bets: Dictionary = {}
# Bets whose tokens are being taken: user id -> {spot -> tokens}, and how many.
var _reserved: Dictionary = {}
var _pending := 0


func _ready() -> void:
	table.resize(Roulette.SPOTS)
	mine.resize(Roulette.SPOTS)
	bank = Tokens
	multiplayer.peer_disconnected.connect(func(id: int) -> void: _allowance.erase(id))
	if Server.is_dedicated():
		Server.player_entered.connect(_player_entered)
		serve()
	else:
		set_process(false)
		Server.entered_world.connect(_forget)
		Api.account_changed.connect(_forget)


# --- Client ----------------------------------------------------------------------


## Asks the server to spin slot machine `machine` for `bet` tokens. The answer
## arrives as `slot_answered`.
func spin(machine: int, bet: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_slot_spin.rpc_id(1, machine, bet)


## Asks the server to put `amount` tokens on a roulette spot. The answer
## arrives as `roulette_answered`.
func bet(spot: int, amount: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_roulette_bet.rpc_id(1, spot, amount)


## Client: milliseconds until the current roulette phase ends, 0 if no clock
## is running.
func phase_left() -> int:
	return maxi(phase_ends - Time.get_ticks_msec(), 0) if phase_ends > 0 else 0


## Client: this player's tokens on the table this round.
func my_stake() -> int:
	var total := 0
	for amount in mine:
		total += amount
	return total


## Forgets what the last mall visit knew, for a new visit or another account.
func _forget() -> void:
	phase = Phase.OPEN
	number = -1
	phase_ends = 0
	phase_began = 0
	history = PackedInt32Array()
	table.fill(0)
	mine.fill(0)
	roulette_changed.emit()


@rpc("authority", "reliable")
func _slot_show(machine: int, stops: PackedInt32Array) -> void:
	if Slots.valid(stops):
		slot_spun.emit(machine, stops)


@rpc("authority", "reliable")
func _slot_reply(reply: Dictionary) -> void:
	slot_answered.emit(reply)


## The roulette round as the server has it. `left` and `length` are how long
## the phase has to run and how long it is in all, in ms (0: no clock).
## "table" and "mine" come with a full update: on entering the mall and when a
## round begins.
@rpc("authority", "reliable")
func _roulette_state(state: Dictionary) -> void:
	phase = state.get("phase", Phase.OPEN) as Phase
	round_number = state.get("round", 0) as int
	number = state.get("number", -1) as int
	history = state.get("history", PackedInt32Array()) as PackedInt32Array
	var left := state.get("left", 0) as int
	var now := Time.get_ticks_msec()
	phase_ends = now + left if left > 0 else 0
	phase_began = phase_ends - (state.get("length", 0) as int) if left > 0 else 0
	if state.has("table"):
		table = _spots(state.table)
		mine = _spots(state.get("mine"))
	roulette_changed.emit()


## Everyone's tokens on one spot changed.
@rpc("authority", "reliable")
func _roulette_chips(spot: int, total: int) -> void:
	if spot >= 0 and spot < Roulette.SPOTS:
		table[spot] = total
		roulette_changed.emit()


@rpc("authority", "reliable")
func _roulette_reply(reply: Dictionary) -> void:
	var spot := reply.get("spot", -1) as int
	if (reply.get("ok", false) as bool) and spot >= 0 and spot < Roulette.SPOTS:
		mine[spot] = reply.get("mine", 0) as int
		roulette_changed.emit()
	roulette_answered.emit(reply)


@rpc("authority", "reliable")
func _roulette_outcome(outcome: Dictionary) -> void:
	roulette_settled.emit(outcome)
	# Said in the chat box as well: the player may have closed the table's
	# panel, or walked off, before the ball landed.
	Chat.notice(outcome_text(outcome))


## What a round came to for a player, in a sentence.
static func outcome_text(outcome: Dictionary) -> String:
	var staked := outcome.get("staked", 0) as int
	if outcome.get("cancelled", false) as bool:
		return "Roulette: the round was called off. Your %s returned." % _tokens_were(staked)
	var result := Roulette.describe(outcome.get("number", 0) as int)
	var payout := outcome.get("payout", 0) as int
	if payout <= 0:
		return "Roulette: %s. Your %s lost." % [result, _tokens(staked)]
	return (
		"Roulette: %s. You bet %s and get %s back."
		% [result, _tokens(staked), TokenHud.amount_text(payout)]
	)


static func _tokens(amount: int) -> String:
	return "%s token%s" % [TokenHud.amount_text(amount), "" if amount == 1 else "s"]


static func _tokens_were(amount: int) -> String:
	return "%s %s" % [_tokens(amount), "was" if amount == 1 else "were"]


## A full table's worth of whole numbers from something a message carried.
func _spots(value: Variant) -> PackedInt32Array:
	var spots := value as PackedInt32Array if value is PackedInt32Array else PackedInt32Array()
	spots.resize(Roulette.SPOTS)
	return spots


# --- Server: shared ----------------------------------------------------------------


## Server only: starts running the casino. The dedicated server does this
## when it starts; tests call it themselves.
func serve() -> void:
	_serving = true
	set_process(true)
	_new_round()
	_reopen()


## Gives back every bet the last game server left open (see the top of this
## file), then starts taking bets. Tries until the backend answers: no bet is
## taken while an old one might still be waiting for its refund.
func _reopen() -> void:
	while true:
		var result: Dictionary = await bank.call(&"refund_round")
		if result.ok as bool:
			if (result.get("bets", 0) as int) > 0:
				print("Casino: refunded %d bet(s) left open by the last run." % result.bets)
			break
		if not Api.is_outage(result.status as int):
			push_error("Casino: could not refund left-over bets: %s" % str(result.message))
			break
		await get_tree().create_timer(retry_ms / 1000.0).timeout
	_open = true


func _process(_delta: float) -> void:
	if _serving:
		_run_roulette(Time.get_ticks_msec())


## Takes one request from this player's allowance; false if none is left.
func _allowed(id: int, now: int = Time.get_ticks_msec()) -> bool:
	var state: Dictionary = _allowance.get(id, {"tokens": float(BURST), "at": now})
	var tokens := minf(
		BURST, (state.tokens as float) + (now - (state.at as int)) / 1000.0 / REFILL_SECONDS
	)
	var allowed := tokens >= 1.0
	_allowance[id] = {"tokens": tokens - 1.0 if allowed else tokens, "at": now}
	return allowed


## A whole number a client sent, or `fallback` if it sent anything else (a
## fraction, text, nothing). Clients are never trusted to send the right type.
static func whole(value: Variant, fallback: int = -1) -> int:
	return value as int if typeof(value) == TYPE_INT else fallback


## Whether the player on connection `id` stands within `reach` of `target`,
## measured along the floor.
func _near(id: int, target: Node3D, reach: float) -> bool:
	var world := Server.current_world()
	if world == null or target == null:
		return false
	var player := (
		world.get_node_or_null(NodePath("%s%s" % [Server.PLAYER_NODE_PREFIX, id])) as Node3D
	)
	if player == null:
		return false
	var offset := target.global_position - player.global_position
	return Vector2(offset.x, offset.z).length() <= reach


func _slot_machine(machine: int) -> Node3D:
	for node: Node in get_tree().get_nodes_in_group("slot_machine"):
		if node is SlotMachine and (node as SlotMachine).number == machine:
			return node as Node3D
	return null


func _roulette_table() -> Node3D:
	return get_tree().get_first_node_in_group("roulette_table") as Node3D


func _refusal(message: String) -> Dictionary:
	return {"ok": false, "message": message}


## Why a bet's tokens were not taken, for the player.
func _debit_refusal(result: Dictionary) -> Dictionary:
	if str(result.code) == "INSUFFICIENT_TOKENS":
		return _refusal("You do not have enough tokens for that bet.")
	if Api.is_outage(result.status as int):
		return _refusal(UNCONFIRMED)
	if (result.status as int) == 401:
		return _refusal("Your session has ended. Sign in again to play.")
	return _refusal("That bet could not be taken. Try again.")


## A bet whose tokens may or may not have been taken (the backend never
## answered) is called off once that is safe: if they were taken, they go back.
func _void_later(user_id: String, bet_id: String) -> void:
	await get_tree().create_timer(void_ms / 1000.0).timeout
	while true:
		var result: Dictionary = await bank.call(&"void_bet", user_id, bet_id)
		if (result.ok as bool) or not Api.is_outage(result.status as int):
			return
		await get_tree().create_timer(retry_ms / 1000.0).timeout


## Pays a win, asking again for as long as the backend cannot be reached.
## Returns whether it was paid. (If the game server stops before it gets
## through, the bet is still open and is refunded at the next start.)
func _pay(user_id: String, amount: int, stake: int, round_id: String) -> bool:
	while true:
		var result: Dictionary = await bank.call(
			&"credit",
			user_id,
			amount,
			"casino_win",
			round_id + ":win",
			maxi(amount - stake, 0),
			round_id
		)
		if result.ok as bool:
			return true
		if not Api.is_outage(result.status as int):
			push_error(
				(
					"Casino: a win of %d on %s was not paid: %s %s"
					% [amount, round_id, str(result.code), str(result.message)]
				)
			)
			return false
		await get_tree().create_timer(retry_ms / 1000.0).timeout
	return false


## Settles what is left open on a round as lost, in the same patient way.
func _close(round_id: String) -> void:
	while true:
		var result: Dictionary = await bank.call(&"close_round", round_id)
		if (result.ok as bool) or not Api.is_outage(result.status as int):
			return
		await get_tree().create_timer(retry_ms / 1000.0).timeout


# --- Server: slot machines -----------------------------------------------------------

@rpc("any_peer", "reliable")
func _slot_spin(machine: Variant = null, stake: Variant = null) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not Server.in_world(id):
		return
	var reply := {"ok": false, "machine": whole(machine), "message": TOO_FAST}
	if _allowed(id):
		if _near(id, _slot_machine(whole(machine)), SLOT_REACH):
			reply.merge(await play_slot(id, Server.user_of(id), whole(machine), whole(stake)), true)
		else:
			reply.message = "Walk up to a slot machine to play it."
	if Server.in_world(id):
		_slot_reply.rpc_id(id, reply)


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. One spin of a slot machine for the player on connection `id`
## (account `user_id`). Returns {"ok": false, "message"} if the spin is
## refused, and otherwise {"ok": true, "stops", "bet", "payout"}: the reels
## are turning and the player is paid when they stop.
func play_slot(id: int, user_id: String, machine: int, stake: int) -> Dictionary:
	if not _open:
		return _refusal(NOT_OPEN)
	if stake not in Slots.BETS:
		return _refusal("Bet 1, 2, 5 or 10 tokens.")
	if _slot_machine(machine) == null:
		return _refusal("There is no such machine.")
	if _spinning_users.has(user_id):
		return _refusal("Wait for your last spin to finish.")
	if _spinning_machines.has(machine):
		return _refusal("Someone else is spinning this machine.")
	_spinning_users[user_id] = true
	_spinning_machines[machine] = true
	# The spin is its own round: one bet, settled when the reels stop.
	var spin_id := "slot-" + Api.request_id()
	var taken: Dictionary = await bank.call(&"debit", id, stake, "casino_bet", spin_id, spin_id)
	if not (taken.ok as bool):
		_spinning_users.erase(user_id)
		_spinning_machines.erase(machine)
		if Api.is_outage(taken.status as int):
			_void_later(user_id, spin_id)
		return _debit_refusal(taken)
	var stops := Slots.spin()
	var payout := Slots.payout(stops, stake)
	for peer: int in Server.ready_peers():
		_slot_show.rpc_id(peer, machine, stops)
	_settle_slot(user_id, machine, spin_id, stake, payout)
	return {"ok": true, "stops": stops, "bet": stake, "payout": payout}


## Pays a spin once its reels have stopped on every screen, and frees the
## machine.
func _settle_slot(user_id: String, machine: int, spin_id: String, stake: int, payout: int) -> void:
	if slot_ms > 0:
		await get_tree().create_timer(slot_ms / 1000.0).timeout
	_spinning_users.erase(user_id)
	_spinning_machines.erase(machine)
	if payout > 0:
		await _pay(user_id, payout, stake, spin_id)
	else:
		await _close(spin_id)


# --- Server: roulette ----------------------------------------------------------------

@rpc("any_peer", "reliable")
func _roulette_bet(spot: Variant = null, amount: Variant = null) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not Server.in_world(id):
		return
	var reply := {"ok": false, "spot": whole(spot), "message": TOO_FAST}
	if _allowed(id):
		if _near(id, _roulette_table(), TABLE_REACH):
			reply.merge(await place_bet(id, Server.user_of(id), whole(spot), whole(amount)), true)
		else:
			reply.message = "Walk up to the roulette table to bet."
	if Server.in_world(id):
		_roulette_reply.rpc_id(id, reply)


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. Puts `amount` tokens on `spot` for the player on connection
## `id` (account `user_id`). Returns {"ok": false, "message"} if the bet is
## refused, and otherwise {"ok": true, "mine": their tokens on that spot now}.
func place_bet(id: int, user_id: String, spot: int, amount: int) -> Dictionary:
	if not _open:
		return _refusal(NOT_OPEN)
	if phase != Phase.OPEN and phase != Phase.BETTING:
		return _refusal("No more bets this round. Wait for the next one.")
	if spot < 0 or spot >= Roulette.SPOTS:
		return _refusal("There is no such bet.")
	if amount < Roulette.MIN_BET or amount > Roulette.MAX_BET:
		return _refusal("Bets are %d to %d tokens." % [Roulette.MIN_BET, Roulette.MAX_BET])
	var placed: Dictionary = _bets.get(user_id, {})
	var coming: Dictionary = _reserved.get(user_id, {})
	var on_spot := (placed.get(spot, 0) as int) + (coming.get(spot, 0) as int)
	if on_spot + amount > Roulette.MAX_BET:
		return _refusal(
			"At most %d tokens on one bet. You have %d there." % [Roulette.MAX_BET, on_spot]
		)
	if Roulette.staked(placed) + Roulette.staked(coming) + amount > Roulette.MAX_ROUND:
		return _refusal("At most %d tokens on the table in one round." % Roulette.MAX_ROUND)
	# Held against the limits while the tokens are taken, so several bets sent
	# at once cannot add up to more than is allowed.
	coming[spot] = (coming.get(spot, 0) as int) + amount
	_reserved[user_id] = coming
	_pending += 1
	var round_id := _round
	var bet_id := "bet-" + Api.request_id()
	var taken: Dictionary = await bank.call(&"debit", id, amount, "casino_bet", bet_id, round_id)
	_pending -= 1
	coming[spot] = (coming[spot] as int) - amount
	if not (taken.ok as bool):
		if Api.is_outage(taken.status as int):
			_void_later(user_id, bet_id)
		return _debit_refusal(taken)
	if round_id != _round:
		# The round was called off while the tokens were being taken.
		_void_later(user_id, bet_id)
		return _refusal("That round was called off. Your tokens are being returned.")
	# The wheel waits for bets on their way (see _run_roulette), so a bet
	# whose tokens were taken is always in the round. The player's bets are
	# looked up afresh: another of theirs may have landed in the meantime.
	placed = _bets.get(user_id, {})
	placed[spot] = (placed.get(spot, 0) as int) + amount
	_bets[user_id] = placed
	table[spot] += amount
	for peer: int in Server.ready_peers():
		_roulette_chips.rpc_id(peer, spot, table[spot])
	if phase == Phase.OPEN:
		_enter(Phase.BETTING, bet_ms)
	return {"ok": true, "mine": placed[spot]}


## Moves the round on when its phase has run out.
func _run_roulette(now: int) -> void:
	match phase:
		Phase.BETTING:
			if now >= _deadline:
				_enter(Phase.CLOSED, closed_ms)
		Phase.CLOSED:
			# Bets whose tokens are still being taken are let finish: the
			# result is not drawn until every bet is either in or refused.
			if now >= _deadline and _pending == 0:
				if _bets.is_empty():
					_new_round()
				else:
					number = Roulette.spin()
					_enter(Phase.SPINNING, spin_ms)
		Phase.SPINNING:
			if now >= _deadline:
				history.append(number)
				if history.size() > HISTORY:
					history.remove_at(0)
				_enter(Phase.RESULT, result_ms)
				_settle_roulette(_round, number, _bets)
		Phase.RESULT:
			if now >= _deadline:
				_new_round()


func _enter(next: Phase, length_ms: int) -> void:
	phase = next
	_began = Time.get_ticks_msec()
	_deadline = _began + length_ms
	_send_roulette()


## Clears the table for the next round, which waits for its first bet.
func _new_round() -> void:
	round_number += 1
	_round = "round-" + Api.request_id()
	phase = Phase.OPEN
	number = -1
	_deadline = 0
	_began = 0
	_bets = {}
	# A bet still on its way belongs to the round that has ended, and will be
	# called off: it no longer counts against anyone's limits.
	_reserved = {}
	table.fill(0)
	_send_roulette(true)


## Pays a finished round: each winner what their bets came to, then the bets
## still open (the ones that lost) are closed. `bets` is that round's.
func _settle_roulette(round_id: String, result: int, bets: Dictionary) -> void:
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var staked := Roulette.staked(placed)
		var payout := Roulette.payout(placed, result)
		var id := Server.peer_of(user_id)
		if id != 0 and Server.in_world(id):
			_roulette_outcome.rpc_id(id, {"number": result, "staked": staked, "payout": payout})
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var payout := Roulette.payout(placed, result)
		if payout > 0:
			await _pay(user_id, payout, Roulette.staked(placed), round_id)
	# Only once every winner is paid: closing settles whatever is still open.
	await _close(round_id)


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
		if id != 0 and Server.in_world(id):
			_roulette_outcome.rpc_id(
				id, {"cancelled": true, "staked": Roulette.staked(bets[user_id] as Dictionary)}
			)
	while true:
		var result: Dictionary = await bank.call(&"refund_round", round_id)
		if (result.ok as bool) or not Api.is_outage(result.status as int):
			return
		await get_tree().create_timer(retry_ms / 1000.0).timeout


## Tells clients how the round stands: everyone, or only `only`. A full
## update also carries the chips on the table and each player's own bets.
func _send_roulette(full: bool = false, only: int = 0) -> void:
	var now := Time.get_ticks_msec()
	var state := {
		"phase": phase,
		"round": round_number,
		"number": number if phase >= Phase.SPINNING else -1,
		"history": history,
		"left": maxi(_deadline - now, 1) if _deadline > 0 else 0,
		"length": _deadline - _began
	}
	var peers: Array[int] = [only]
	for peer: int in peers if only != 0 else Server.ready_peers():
		var message := state
		if full:
			message = state.duplicate()
			message["table"] = table
			message["mine"] = _spot_list(_bets.get(Server.user_of(peer), {}) as Dictionary)
		_roulette_state.rpc_id(peer, message)


func _spot_list(bets: Dictionary) -> PackedInt32Array:
	var spots := PackedInt32Array()
	spots.resize(Roulette.SPOTS)
	for spot: int in bets:
		spots[spot] = bets[spot] as int
	return spots


## A player has entered the mall: they are told how the table stands, with
## their own bets if they left and came back during a round.
func _player_entered(id: int) -> void:
	_send_roulette(true, id)
