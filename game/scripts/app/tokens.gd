extends Node
## Tokens: play money. A player is given some the first time they enter the
## mall each day, and can win or lose them in the casino. They cannot be
## bought, sold or passed to another player.
##
## The web backend keeps every balance (web/src/lib/tokens/procedures.ts) and
## decides the daily grant. Only the game server can ask it to change one, and
## the game server tells each client what its own player holds: a client is
## never asked how many tokens it has.
##
## On a client, read `balance` and `lifetime_earned`, and listen for `changed`
## and `granted`. On the game server, games take and pay tokens with `debit`
## and `credit`.
##
## A bet names the round (the spin) it rides on. The backend then remembers it
## as open until it is settled: paid with `credit`, lost with `close_round`,
## or given back with `void_bet` or `refund_round`. The game server only holds
## a round in memory, so the open bets are what lets a round that never
## finished be refunded: `refund_older_runs` returns them all at start-up.

## This player's tokens changed (or became known, or were forgotten).
signal changed
## The day's free tokens just arrived: `amount` of them.
signal granted(amount: int)

## `balance` before the server has said what this player holds.
const UNKNOWN := -1
const CasinoPeers := preload("res://scripts/casino/casino_peers.gd")
# A call to the backend that could not be reached is made this many times.
const ATTEMPTS := 3
# A player's join is asked again while they stay, with waits doubling up to this.
const JOIN_RETRY_MAX_SECONDS := 60.0

## Tokens this player can spend, or UNKNOWN.
var balance := UNKNOWN
## Every token this player has been given or has won. Spending never lowers it.
var lifetime_earned := 0
## Server only: how long to wait before asking the backend again.
var retry_seconds := 2.0

# Server only: the accounts with a backend call under way (see _backend).
var _calling: Dictionary = {}
var _hud: TokenHud


func _ready() -> void:
	if Server.is_dedicated():
		Server.player_entered.connect(_player_entered)
		return
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	_hud = TokenHud.new()
	layer.add_child(_hud)
	# The server says what this player holds each time they enter the mall.
	Server.entered_world.connect(clear)
	Api.account_changed.connect(clear)
	InputMode.changed.connect(
		func() -> void:
			if InputMode.mode == InputMode.Mode.LOGIN:
				clear()
	)


## Forgets this player's tokens, for sign-out or an account change.
func clear() -> void:
	if balance == UNKNOWN and lifetime_earned == 0:
		return
	balance = UNKNOWN
	lifetime_earned = 0
	changed.emit()


## Server only. Takes `amount` tokens from the player on connection `id`, or
## takes nothing if they do not have that many.
##
## `reason` is recorded in the ledger and must be one the backend knows
## (DEBIT_REASONS in web/src/lib/tokens/procedures.ts, such as "casino_bet").
## `request_id` names this spend (Api.request_id() makes one). Calling again
## with the same ID never takes the tokens twice, so that is how to retry
## after a failure that leaves it unclear whether they were taken.
##
## `round_id` makes the spend a bet on that round, which stays open on the
## backend until it is settled (see the top of this file).
##
## Returns {"ok": bool, "status": int, "code": String, "message": String}
## and, when ok, {"balance": int, "lifetimeEarned": int, "replayed": bool}.
## Not ok with code "INSUFFICIENT_TOKENS" means the player cannot afford it.
## A status that Api.is_outage() accepts means the backend could not be asked,
## and it is not known whether the tokens were taken. The same goes for a
## refusal with "uncertain" true: an earlier attempt at the same call went
## unanswered, and may have taken them, or may yet if it is still on its way.
## The player's client is told its new balance.
func debit(
	id: int, amount: int, reason: String, request_id: String, round_id: String = ""
) -> Dictionary:
	if amount < 1:
		return _refusal("INVALID_AMOUNT", "Token amounts are whole numbers above zero.")
	if not Server.in_world(id):
		return _refusal("NOT_IN_GAME", "That player is not in the mall.")
	var user_id := Server.user_of(id)
	var body := {
		"sessionId": Server.session_of(id),
		"amount": amount,
		"reason": reason,
		"requestId": request_id
	}
	if not round_id.is_empty():
		body["round"] = round_id
	return await _change(user_id, "token-debit", body)


## Server only. Adds `amount` tokens to the account `user_id`, which is what
## Server.user_of(id) gave while the player was connected. They need not still
## be in the mall: what they won is theirs.
##
## `reason` must be one the backend knows (CREDIT_REASONS, such as
## "casino_win"), and `request_id` works as it does for `debit`.
## `earned` is how much of the amount counts towards the player's lifetime
## total. Left out, a win counts in full and a refund not at all.
## `round_id` says this is what the player's bets on that round came to. It
## settles them, and fails with code "BET_NOT_OPEN" if they have none open
## there, so a round is never paid twice, nor paid after it was refunded.
##
## Returns what `debit` returns. If the player is in the mall, their client is
## told its new balance.
func credit(
	user_id: String,
	amount: int,
	reason: String,
	request_id: String,
	earned: int = -1,
	round_id: String = ""
) -> Dictionary:
	if amount < 1:
		return _refusal("INVALID_AMOUNT", "Token amounts are whole numbers above zero.")
	if earned > amount:
		return _refusal("INVALID_AMOUNT", "No more can be earned than was added.")
	var body := {"playerId": user_id, "amount": amount, "reason": reason, "requestId": request_id}
	if earned >= 0:
		body["earned"] = earned
	if not round_id.is_empty():
		body["round"] = round_id
	return await _change(user_id, "token-credit", body)


## Server only. Calls off the bet made with `request_id`: if the backend has
## it as open, the player gets its tokens back. For a bet whose `debit` could
## not be confirmed. Returns what `debit` returns plus {"refunded": int},
## which is 0 when no such bet was open (its tokens were never taken). The
## backend then remembers the ID: a debit with it that arrives later is refused
## with code BET_VOIDED.
func void_bet(user_id: String, request_id: String) -> Dictionary:
	var result := await _backend(
		user_id, "casino-void", {"playerId": user_id, "requestId": request_id}
	)
	var answer := _answer(result)
	if answer.ok as bool:
		answer["refunded"] = (result.data as Dictionary).get("refunded", 0) as int
		_tell(user_id, result.data as Dictionary, 0)
	return answer


## Server only. Settles every bet still open on `round_id` as lost. Call it once
## the round's winners have been paid: a win that arrives later is refused.
## Returns {"ok": bool, ...} and, when ok, {"closed": int}.
func close_round(round_id: String) -> Dictionary:
	var result := await _backend("round:" + round_id, "casino-close", {"round": round_id})
	var answer := _answer(result)
	if answer.ok as bool:
		answer["closed"] = (result.data as Dictionary).get("closed", 0) as int
	return answer


## Server only. Gives back every bet still open on `round_id`. Players in the
## mall are told their new balance.
## Returns {"ok": bool, ...} and, when ok, {"bets": int, "refunded": Array} with
## one {"playerId", "amount", "balance", "lifetimeEarned"} per player, and
## "failed": the players whose bets the backend could not give back.
func refund_round(round_id: String) -> Dictionary:
	return await _refund("round:" + round_id, {"round": round_id})


## Server only. Gives back every open bet on a round of an older run of the game
## server than `run` (Casino.round_name puts the run in a round's name): what a
## game server that stopped in the middle of a round left behind. However late
## this request arrives, it leaves the bets of this run and of later ones alone.
## Returns what `refund_round` returns.
##
## A backend from before runs had IDs gives back every open bet there is, which
## is right when a game server starts. Once it is `open` it asks in a way that
## such a backend refuses.
func refund_older_runs(run: String, open: bool) -> Dictionary:
	var op := "casino-refund-older" if open else "casino-refund"
	return await _refund("run:" + run, {"run": run}, op)


func _refund(calls: String, body: Dictionary, op := "casino-refund") -> Dictionary:
	var result := await _backend(calls, op, body)
	var answer := _answer(result)
	if answer.ok as bool:
		var data: Dictionary = result.data
		answer["bets"] = data.get("bets", 0) as int
		answer["refunded"] = data.get("refunded", [])
		if data.has("failed"):
			answer["failed"] = data.failed
		for player: Dictionary in answer.refunded:
			_tell(str(player.get("playerId", "")), player, 0)
	return answer


## Server only. Settles a poker hand (casinoHand in the backend's procedures.ts):
## every seat in `seats` or, if any is refused, none. Each is {"playerId",
## "round" (their open bets, settled by this), "amount" (what they are paid),
## "earned" (how much of it counts towards the lifetime total), "chips" (how
## much of it is taken again as an open bet, or 0) and, with chips, "newRound"
## (the round that bet is on)}. Calling again with the same `request_id` changes
## nothing more. Returns {"ok": bool, "status": int, "code": String, ...}.
func settle_hand(request_id: String, seats: Array[Dictionary]) -> Dictionary:
	# Each player's other calls wait for this one, as they do for each other.
	var held := seats.map(func(entry: Dictionary) -> String: return str(entry.playerId))
	while held.any(func(user_id: String) -> bool: return _calling.has(user_id)):
		await get_tree().process_frame
	for user_id: String in held:
		_calling[user_id] = true
	var result := await _backend(
		"hand:" + request_id, "casino-hand", {"requestId": request_id, "seats": seats}
	)
	for user_id: String in held:
		_calling.erase(user_id)
	var answer := _answer(result)
	if answer.ok as bool:
		for player: Dictionary in (result.data as Dictionary).get("players", []) as Array:
			_tell(str(player.get("playerId", "")), player, 0)
	return answer


## Whether a debit that was not ok may have taken the tokens all the same, so
## that it must be called off with `void_bet`.
func unconfirmed(result: Dictionary) -> bool:
	return Api.is_outage(result.status as int) or (result.get("uncertain", false) as bool)


func _refusal(code: String, message: String) -> Dictionary:
	return {"ok": false, "status": 422, "code": code, "message": message}


func _change(user_id: String, op: String, body: Dictionary) -> Dictionary:
	var result := await _backend(user_id, op, body)
	var answer := _answer(result)
	if answer.ok as bool:
		var data: Dictionary = result.data
		_tell(user_id, data, 0)
		answer["balance"] = data.get("balance", 0) as int
		answer["lifetimeEarned"] = data.get("lifetimeEarned", 0) as int
		answer["replayed"] = data.get("replayed", false)
	return answer


## What a backend call came to, without the data particular to it.
func _answer(result: Dictionary) -> Dictionary:
	if (result.status as int) == 200:
		return {"ok": true, "status": 200, "code": "", "message": "", "uncertain": false}
	var code := str((result.data as Dictionary).get("code", ""))
	return {
		"ok": false,
		"status": result.status,
		"code": code,
		"message": Api.message(result),
		# Whatever the refusal was, too few tokens as well: the attempt that
		# went unanswered may still be on its way, and be taken when it arrives.
		"uncertain": result.get("unanswered", false) as bool
	}


## Asks the backend to do something with one account's tokens, again if it
## cannot be reached. Calls for the same account go one at a time, so their
## answers come back in the order they happened and the last balance a client
## is told is the latest one. (Calls about a whole round go under the round's name.)
## The result has "unanswered" true if any attempt was an outage: the backend may
## have done that one, whatever it said to the last.
func _backend(user_id: String, op: String, body: Dictionary) -> Dictionary:
	while _calling.has(user_id):
		await get_tree().process_frame
	_calling[user_id] = true
	var result: Dictionary
	var unanswered := false
	for attempt in ATTEMPTS:
		if attempt > 0:
			await get_tree().create_timer(retry_seconds).timeout
		result = await Api.request("/api/market/server/" + op, "POST", body, true)
		if not Api.is_outage(result.status as int):
			break
		unanswered = true
	_calling.erase(user_id)
	result["unanswered"] = unanswered
	return result


## A player has entered the mall: the backend gives them the day's free tokens
## if they have not had them yet, and says what they hold. If it cannot be
## reached, it is asked again for as long as the player stays on this
## connection: until then they have no balance and no grant. Asking twice in a
## day grants nothing more.
func _player_entered(id: int) -> void:
	var user_id := Server.user_of(id)
	var session := Server.session_of(id)
	if user_id.is_empty() or session.is_empty():
		return
	var wait := retry_seconds
	while true:
		var result := await _backend(user_id, "token-join", {"sessionId": session})
		var status := result.status as int
		if status == 200:
			var data: Dictionary = result.data
			_tell(user_id, data, data.get("granted", 0) as int)
			return
		if not Api.is_outage(status):
			return
		await get_tree().create_timer(wait).timeout
		wait = minf(wait * 2.0, JOIN_RETRY_MAX_SECONDS)
		if Server.session_of(id) != session or Server.user_of(id) != user_id:
			return


## Tells an account's client what it holds, if it is in the mall. Also while
## its session is being checked again (CasinoPeers.present): the news is about
## its own account, and a grant announced then would otherwise be lost.
func _tell(user_id: String, data: Dictionary, daily: int) -> void:
	var id := Server.peer_of(user_id)
	if id != 0 and CasinoPeers.present(id):
		_update.rpc_id(
			id, data.get("balance", 0) as int, data.get("lifetimeEarned", 0) as int, daily
		)


## From the server: what this player holds now. `daily` is how many tokens the
## daily grant just added, or 0 when this is not about the grant.
@rpc("authority", "reliable")
func _update(new_balance: int, new_lifetime: int, daily: int) -> void:
	balance = maxi(new_balance, 0)
	lifetime_earned = maxi(new_lifetime, 0)
	changed.emit()
	if daily > 0:
		granted.emit(daily)
