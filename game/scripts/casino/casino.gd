extends Node
## The casino: slot machines and one shared roulette table, played for tokens.
## The card tables are in baccarat_game.gd, blackjack_game.gd and
## poker_game.gd; they take and pay tokens through the functions here, by
## the same rules.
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
## - A round's name says which run of the game server it belongs to
##   (`round_name`), so that refund only touches the bets of older runs.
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

## How a bet taken off a table went (`give_back`).
enum Back { BACK, KEPT, COMING }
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

const CasinoPeers := preload("res://scripts/casino/casino_peers.gd")
const Allowance := preload("res://scripts/server/allowance.gd")
# A player may send BURST requests at once, then one every REFILL_SECONDS.
const BURST := 12
const REFILL_SECONDS := 0.4
const TOO_FAST := "Slow down a little."
const NOT_OPEN := "The casino is just opening. Try again in a moment."
const BETS_STAY := "No more bets this round: what is on the table stays there."
const NOTHING_THERE := "You have nothing on that bet to take back."
const NOT_BACK := "Those chips could not be taken back just now: they stay on the bet."
const NOT_BACK_AFTER_ALL := "The bank would not give back the %d you took off %s after all: that bet stays in the round."
const KEPT_AFTER_ALL := "The bank kept the %d you bet on %s after all: that bet is in the round."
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

## Server only. This run of the game server: 16 hexadecimal digits, new each
## time it starts. They begin with the time, so that of two runs the older one
## sorts first, which is how the backend tells.
static var run := (
	"%012x" % int(Time.get_unix_time_from_system() * 1000.0)
	+ Crypto.new().generate_random_bytes(2).hex_encode()
)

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
## Server only. How long after opening left-over bets are looked for again, and
## how long between one look and the next, in milliseconds (see `_sweep`).
var first_sweep_ms := 60000
var sweep_ms := 300000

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
# Server: how many unconfirmed bets are still to be called off, by round.
var _voiding: Dictionary[String, int] = {}
var _serving := false
# Whether left-over bets have been refunded, so new ones may be taken.
var _open := false
# The players whose left-over bets the backend last said it could not refund.
var _stuck := []
# How fast each player may make requests, by account, so connecting again
# does not start anyone afresh.
var _allowance := Allowance.new(BURST, REFILL_SECONDS)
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
# What can be taken back: each player's bets in the order they were placed.
var _slips := BetSlips.new()


func _ready() -> void:
	table.resize(Roulette.SPOTS)
	mine.resize(Roulette.SPOTS)
	bank = Tokens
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


## Asks the server to take this player's latest chips on a roulette spot off
## the table again. The answer arrives as `roulette_answered`.
func take_back(spot: int) -> void:
	if multiplayer.has_multiplayer_peer() and not multiplayer.is_server():
		_roulette_take.rpc_id(1, spot)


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
	# (A take-back that went wrong is not ok, and still says what is left.)
	if reply.has("mine") and spot >= 0 and spot < Roulette.SPOTS:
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
		return "Roulette: the round was called off. Your %s returned." % tokens_were(staked)
	var result := Roulette.describe(outcome.get("number", 0) as int)
	var payout := outcome.get("payout", 0) as int
	if payout <= 0:
		return "Roulette: %s. Your %s lost." % [result, tokens(staked)]
	return (
		"Roulette: %s. You bet %s and get %s back."
		% [result, tokens(staked), TokenHud.amount_text(payout)]
	)


static func tokens(amount: int) -> String:
	return "%s token%s" % [TokenHud.amount_text(amount), "" if amount == 1 else "s"]


static func tokens_were(amount: int) -> String:
	return "%s %s" % [tokens(amount), "was" if amount == 1 else "were"]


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


## Gives back every bet an earlier run left open (see the top of this file),
## then starts taking bets. Tries until the backend answers: no bet is taken
## while an old one might still be waiting for its refund.
func _reopen() -> void:
	var result: Dictionary = await bank.call(&"refund_older_runs", run, false)
	while Api.is_outage(result.status as int):
		await get_tree().create_timer(retry_ms / 1000.0).timeout
		result = await bank.call(&"refund_older_runs", run, false)
	if result.ok as bool:
		_note_refund(result)
	else:
		push_error("Casino: could not refund left-over bets: %s" % str(result.message))
	_open = true
	_sweep()


## Asks for the same refund again now and then. A bet the last run asked for
## just before it stopped can reach the backend after `_reopen` has been
## through, and nobody knows its round any more. If the backend does not
## answer, the next look will do.
func _sweep() -> void:
	var wait := first_sweep_ms
	while true:
		await get_tree().create_timer(wait / 1000.0).timeout
		wait = sweep_ms
		var result: Dictionary = await bank.call(&"refund_older_runs", run, true)
		if result.ok as bool:
			_note_refund(result)


## Logs what a refund of left-over bets came to, if there is anything to say.
func _note_refund(result: Dictionary) -> void:
	if (result.get("bets", 0) as int) > 0:
		print("Casino: refunded %d bet(s) left open by an earlier run." % result.bets)
	var failed: Array = result.get("failed", [])
	# The same ones are found at every look: they are reported once.
	if not failed.is_empty() and failed != _stuck:
		push_error("Casino: the left-over bets of these could not be refunded: %s" % str(failed))
	_stuck = failed


## Server only. A name for a new round of `game`, for the backend. The run in
## it is how the backend tells this run's bets from the ones left over
## (casinoRefund in web/src/lib/tokens/procedures.ts).
static func round_name(game: String) -> String:
	return "%s-%s-%s" % [game, run, Api.request_id()]


func _process(_delta: float) -> void:
	if _serving:
		_run_roulette(Time.get_ticks_msec())


## Server only. Whether left-over bets have been refunded, so that new ones
## may be taken.
func is_open() -> bool:
	return _open


## Server only. Takes one request from this player's allowance; false if none
## is left.
func allowed(id: int, now: int = Time.get_ticks_msec()) -> bool:
	return _allowance.spend(id, now)


## A whole number a client sent, or `fallback` if it sent anything else (a
## fraction, text, nothing). Clients are never trusted to send the right type.
static func whole(value: Variant, fallback: int = -1) -> int:
	return value as int if typeof(value) == TYPE_INT else fallback


## Server only. Whether the player on connection `id` stands within `reach`
## of `target`, measured along the floor.
func near(id: int, target: Node3D, reach: float) -> bool:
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


func refusal(message: String) -> Dictionary:
	return {"ok": false, "message": message}


## Server only. Why a bet's tokens were not taken, for the player.
func debit_refusal(result: Dictionary) -> Dictionary:
	if str(result.code) == "INSUFFICIENT_TOKENS":
		return refusal("You do not have enough tokens for that bet.")
	if Tokens.unconfirmed(result):
		return refusal(UNCONFIRMED)
	if (result.status as int) == 401:
		return refusal("Your session has ended. Sign in again to play.")
	return refusal("That bet could not be taken. Try again.")


## Server only. A bet whose tokens may or may not have been taken
## (Tokens.unconfirmed) is called off once that is safe: if they were taken, they
## go back.
##
## `round_id` is the round the bet was to be on. Settling a round settles
## every bet open on it, so `pay` and `close` wait for this first: a bet that
## was refused must come back, not be swept up as lost.
## `wait_ms`: how long to wait before asking; `void_ms` if it is negative.
## Once the backend has answered, `done` is called with whether it still
## holds the bet (it refused for good: true) or gave the tokens back (false),
## before paying or settling the round goes on.
func void_later(
	user_id: String,
	bet_id: String,
	round_id: String = "",
	wait_ms: int = -1,
	done: Callable = Callable()
) -> void:
	_voiding[round_id] = (_voiding.get(round_id, 0) as int) + 1
	await get_tree().create_timer((void_ms if wait_ms < 0 else wait_ms) / 1000.0).timeout
	while true:
		var result: Dictionary = await bank.call(&"void_bet", user_id, bet_id)
		if result.ok as bool:
			if done.is_valid():
				done.call(false)
			break
		if not Api.is_outage(result.status as int):
			push_error("Casino: the bet %s was not called off: %s" % [bet_id, str(result)])
			if done.is_valid():
				done.call(true)
			break
		await get_tree().create_timer(retry_ms / 1000.0).timeout
	_voiding[round_id] -= 1
	if _voiding[round_id] <= 0:
		_voiding.erase(round_id)


## Waits until no bet on a round is still to be called off.
func voids_done(round_id: String) -> void:
	while _voiding.has(round_id):
		await get_tree().create_timer(0.05).timeout


## Server only. Calls off a bet on `round_id` that a player took off a table,
## giving its tokens back. Returns BACK when they are back (or were already:
## if the backend has no such bet open, the round was called off and
## refunded meanwhile), and KEPT when the backend refused, so still holds
## the bet. When it cannot be reached, it is asked again in the background
## (COMING): the table plays on, and paying or settling the round waits for
## it (`void_later`), so the bet is never swept up as lost. `done` is called
## with the answer it gets then (see `void_later`), before the round is
## settled.
func give_back(
	user_id: String, bet_id: String, round_id: String, done: Callable = Callable()
) -> Back:
	var result: Dictionary = await bank.call(&"void_bet", user_id, bet_id)
	if result.ok as bool:
		return Back.BACK
	if not Api.is_outage(result.status as int):
		push_error("Casino: the bet %s was not given back: %s" % [bet_id, str(result)])
		return Back.KEPT
	void_later(user_id, bet_id, round_id, retry_ms, done)
	return Back.COMING


## Server only. Pays a win, asking again for as long as the backend cannot be
## reached.
## Returns whether it was paid. (If the game server stops before it gets
## through, the bet is still open and is refunded at the next start.)
func pay(user_id: String, amount: int, stake: int, round_id: String) -> bool:
	await voids_done(round_id)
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


## Server only. Settles what is left open on a round as lost, in the same
## patient way. With `give_back` it is given back instead: for a round that
## will not be played out, such as one whose only bet the backend would not
## call off.
func close(round_id: String, give_back: bool = false) -> void:
	await voids_done(round_id)
	while true:
		var result: Dictionary = await bank.call(
			&"refund_round" if give_back else &"close_round", round_id
		)
		if (result.ok as bool) or not Api.is_outage(result.status as int):
			return
		await get_tree().create_timer(retry_ms / 1000.0).timeout


# --- Server: slot machines -----------------------------------------------------------

@rpc("any_peer", "reliable")
func _slot_spin(machine: Variant = null, stake: Variant = null) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	var refused := func(answer: Dictionary) -> void:
		answer["machine"] = whole(machine)
		_slot_reply.rpc_id(id, answer)
	if not CasinoPeers.hears(id, refused):
		return
	var reply := refusal(TOO_FAST)
	if allowed(id):
		if near(id, _slot_machine(whole(machine)), SLOT_REACH):
			reply = await play_slot(id, Server.user_of(id), whole(machine), whole(stake))
		else:
			reply = refusal("Walk up to a slot machine to play it.")
	reply["machine"] = whole(machine)
	if CasinoPeers.present(id):
		_slot_reply.rpc_id(id, reply)


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. One spin of a slot machine for the player on connection `id`
## (account `user_id`). Returns {"ok": false, "message"} if the spin is
## refused, and otherwise {"ok": true, "stops", "bet", "payout"}: the reels
## are turning and the player is paid when they stop.
func play_slot(id: int, user_id: String, machine: int, stake: int) -> Dictionary:
	if not _open:
		return refusal(NOT_OPEN)
	if stake not in Slots.BETS:
		return refusal("Bet 1, 2, 5 or 10 tokens.")
	if _slot_machine(machine) == null:
		return refusal("There is no such machine.")
	if _spinning_users.has(user_id):
		return refusal("Wait for your last spin to finish.")
	if _spinning_machines.has(machine):
		return refusal("Someone else is spinning this machine.")
	_spinning_users[user_id] = true
	_spinning_machines[machine] = true
	# The spin is its own round: one bet, settled when the reels stop.
	var spin_id := round_name("slot")
	var taken: Dictionary = await bank.call(&"debit", id, stake, "casino_bet", spin_id, spin_id)
	if not (taken.ok as bool):
		_spinning_users.erase(user_id)
		_spinning_machines.erase(machine)
		if Tokens.unconfirmed(taken):
			# The spin is its own round: if the backend keeps the bet, the
			# round is refunded, as the player is told.
			var kept_after_all := func(kept: bool) -> void:
				if kept:
					close(spin_id, true)
			void_later(user_id, spin_id, spin_id, -1, kept_after_all)
		return debit_refusal(taken)
	var stops := Slots.spin()
	var payout := Slots.payout(stops, stake)
	for peer: int in CasinoPeers.audience():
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
		await pay(user_id, payout, stake, spin_id)
	else:
		await close(spin_id)


# --- Server: roulette ----------------------------------------------------------------

@rpc("any_peer", "reliable")
func _roulette_bet(spot: Variant = null, amount: Variant = null) -> void:
	_roulette_ask(
		whole(spot),
		func(id: int) -> Dictionary:
			return await place_bet(id, Server.user_of(id), whole(spot), whole(amount))
	)


@rpc("any_peer", "reliable")
func _roulette_take(spot: Variant = null) -> void:
	_roulette_ask(
		whole(spot),
		func(id: int) -> Dictionary: return await take_back_bet(Server.user_of(id), whole(spot))
	)


## Answers a player's request about `spot` with what `request` returns, if
## they may ask: they are in the mall, not asking too fast, and at the table.
func _roulette_ask(spot: int, request: Callable) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	var refused := func(answer: Dictionary) -> void:
		answer["spot"] = spot
		_roulette_reply.rpc_id(id, answer)
	if not CasinoPeers.hears(id, refused):
		return
	var reply := refusal(TOO_FAST)
	if allowed(id):
		if near(id, _roulette_table(), TABLE_REACH):
			reply = await request.call(id)
		else:
			reply = refusal("Walk up to the roulette table to bet.")
	reply["spot"] = spot
	if CasinoPeers.present(id):
		_roulette_reply.rpc_id(id, reply)


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Server only. Puts `amount` tokens on `spot` for the player on connection
## `id` (account `user_id`). Returns {"ok": false, "message"} if the bet is
## refused, and otherwise {"ok": true, "mine": their tokens on that spot now}.
func place_bet(id: int, user_id: String, spot: int, amount: int) -> Dictionary:
	if not _open:
		return refusal(NOT_OPEN)
	if phase != Phase.OPEN and phase != Phase.BETTING:
		return refusal("No more bets this round. Wait for the next one.")
	if spot < 0 or spot >= Roulette.SPOTS:
		return refusal("There is no such bet.")
	if amount < Roulette.MIN_BET or amount > Roulette.MAX_BET:
		return refusal("Bets are %d to %d tokens." % [Roulette.MIN_BET, Roulette.MAX_BET])
	var placed: Dictionary = _bets.get(user_id, {})
	var coming: Dictionary = _reserved.get(user_id, {})
	var on_spot := (placed.get(spot, 0) as int) + (coming.get(spot, 0) as int)
	if on_spot + amount > Roulette.MAX_BET:
		return refusal(
			"At most %d tokens on one bet. You have %d there." % [Roulette.MAX_BET, on_spot]
		)
	if Roulette.staked(placed) + Roulette.staked(coming) + amount > Roulette.MAX_ROUND:
		return refusal("At most %d tokens on the table in one round." % Roulette.MAX_ROUND)
	# Held against the limits while the tokens are taken, so several bets sent
	# at once cannot add up to more than is allowed.
	coming = _hold(user_id, spot, amount)
	_pending += 1
	var round_id := _round
	var bets := _bets
	var bet_id := "bet-" + Api.request_id()
	var taken: Dictionary = await bank.call(&"debit", id, amount, "casino_bet", bet_id, round_id)
	_pending -= 1
	coming[spot] = (coming[spot] as int) - amount
	if not (taken.ok as bool):
		if Tokens.unconfirmed(taken):
			# If the backend took the tokens after all and will not give them
			# back, the bet is on the round: it is put on the table, so the
			# round settles it as it does every other bet.
			var kept_after_all := func(kept: bool) -> void:
				if kept:
					_restore(user_id, spot, bet_id, amount, round_id, bets, KEPT_AFTER_ALL)
			void_later(user_id, bet_id, round_id, -1, kept_after_all)
		return debit_refusal(taken)
	if round_id != _round:
		# The round was called off while the tokens were being taken.
		var kept_anyway := func(kept: bool) -> void:
			if kept:
				close(round_id, true)
		void_later(user_id, bet_id, round_id, -1, kept_anyway)
		return refusal("That round was called off. Your tokens are being returned.")
	# The wheel waits for bets on their way (see _run_roulette), so a bet
	# whose tokens were taken is always in the round. The player's bets are
	# looked up afresh: another of theirs may have landed in the meantime.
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
		_roulette_chips.rpc_id(peer, spot, table[spot])
	if phase == Phase.OPEN:
		_enter(Phase.BETTING, bet_ms)
	return placed[spot]


## Server only. Takes the chips the player (account `user_id`) last put on
## `spot` off the table and gives their tokens back, while bets are still
## being taken. Returns {"ok": false, "message"} if that is refused, and
## otherwise {"ok": true, "back": the tokens returned, "mine": what they have
## on that spot now}.
func take_back_bet(user_id: String, spot: int) -> Dictionary:
	if not _open:
		return refusal(NOT_OPEN)
	if phase != Phase.OPEN and phase != Phase.BETTING:
		return refusal(BETS_STAY)
	var slip := _slips.take(user_id, spot)
	if slip.is_empty():
		return refusal(NOTHING_THERE)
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
		_roulette_chips.rpc_id(peer, spot, table[spot])
	if _bets.is_empty() and phase == Phase.BETTING:
		# Nobody has a bet down any more: the table waits again.
		phase = Phase.OPEN
		_deadline = 0
		_began = 0
		_send_roulette()
	# The wheel waits for this as it does for a bet on its way, so the bet
	# is called off before the round it was on can be settled.
	_pending += 1
	# Until the backend has given its tokens back, the bet still counts against
	# the player's limits: it may yet go back on the table.
	var held := _hold(user_id, spot, amount)
	var answered := func(kept: bool) -> void:
		held[spot] = (held[spot] as int) - amount
		if kept:
			_restore(user_id, spot, str(slip[0]), amount, round_id, bets)
	var back := await give_back(user_id, str(slip[0]), round_id, answered)
	_pending -= 1
	if back != Back.COMING:
		held[spot] = (held[spot] as int) - amount
	if back == Back.KEPT and round_id == _round:
		# The backend still holds the bet, so it stays in the round.
		var kept := _lay(user_id, spot, str(slip[0]), amount)
		return {"ok": false, "message": NOT_BACK, "mine": kept}
	var left := (_bets.get(user_id, {}) as Dictionary).get(spot, 0) as int
	return {"ok": true, "back": amount, "mine": left, "coming": back == Back.COMING}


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
	message: String = NOT_BACK_AFTER_ALL
) -> void:
	var id := Server.peer_of(user_id)
	if round_id == _round:
		_lay(user_id, spot, bet_id, amount)
		if CasinoPeers.present(id):
			_send_roulette(true, id)
	else:
		var placed: Dictionary = bets.get(user_id, {})
		placed[spot] = (placed.get(spot, 0) as int) + amount
		bets[user_id] = placed
	if id != 0:
		Chat.tell(id, message % [amount, Roulette.spot_name(spot)])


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
					# A bet still being called off could yet be put back on
					# this round, which no spin will settle: it is given back.
					var old := _round
					_new_round()
					close(old, true)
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
	_round = round_name("round")
	phase = Phase.OPEN
	number = -1
	_deadline = 0
	_began = 0
	_bets = {}
	# A bet still on its way belongs to the round that has ended, and will be
	# called off: it no longer counts against anyone's limits.
	_reserved = {}
	_slips.clear()
	table.fill(0)
	_send_roulette(true)


## Pays a finished round: each winner what their bets came to, then the bets
## still open (the ones that lost) are closed. `bets` is that round's.
func _settle_roulette(round_id: String, result: int, bets: Dictionary) -> void:
	# A bet taken off the table may yet be put back in the round.
	await voids_done(round_id)
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var staked := Roulette.staked(placed)
		var payout := Roulette.payout(placed, result)
		var id := Server.peer_of(user_id)
		if CasinoPeers.present(id):
			_roulette_outcome.rpc_id(id, {"number": result, "staked": staked, "payout": payout})
	for user_id: String in bets:
		var placed: Dictionary = bets[user_id]
		var payout := Roulette.payout(placed, result)
		if payout > 0:
			await pay(user_id, payout, Roulette.staked(placed), round_id)
	# Only once every winner is paid: closing settles whatever is still open.
	await close(round_id)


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
	for peer: int in peers if only != 0 else CasinoPeers.audience():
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
