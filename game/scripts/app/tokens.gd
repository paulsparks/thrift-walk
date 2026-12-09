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

## This player's tokens changed (or became known, or were forgotten).
signal changed
## The day's free tokens just arrived: `amount` of them.
signal granted(amount: int)

## `balance` before the server has said what this player holds.
const UNKNOWN := -1
# A call to the backend that could not be reached is made this many times.
const ATTEMPTS := 3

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
## Returns {"ok": bool, "status": int, "code": String, "message": String}
## and, when ok, {"balance": int, "lifetimeEarned": int, "replayed": bool}.
## Not ok with code "INSUFFICIENT_TOKENS" means the player cannot afford it.
## A status that Api.is_outage() accepts means the backend could not be asked.
## The player's client is told its new balance.
func debit(id: int, amount: int, reason: String, request_id: String) -> Dictionary:
	if amount < 1:
		return _refusal("INVALID_AMOUNT", "Token amounts are whole numbers above zero.")
	if not Server.in_world(id):
		return _refusal("NOT_IN_GAME", "That player is not in the mall.")
	var user_id := Server.user_of(id)
	return await _change(
		user_id,
		"token-debit",
		{
			"sessionId": Server.session_of(id),
			"amount": amount,
			"reason": reason,
			"requestId": request_id
		}
	)


## Server only. Adds `amount` tokens to the account `user_id`, which is what
## Server.user_of(id) gave while the player was connected. They need not still
## be in the mall: what they won is theirs.
##
## `reason` must be one the backend knows (CREDIT_REASONS, such as
## "casino_win"), and `request_id` works as it does for `debit`.
## `earned` is how much of the amount counts towards the player's lifetime
## total. Left out, a win counts in full and a refund not at all.
##
## Returns what `debit` returns. If the player is in the mall, their client is
## told its new balance.
func credit(
	user_id: String, amount: int, reason: String, request_id: String, earned: int = -1
) -> Dictionary:
	if amount < 1:
		return _refusal("INVALID_AMOUNT", "Token amounts are whole numbers above zero.")
	if earned > amount:
		return _refusal("INVALID_AMOUNT", "No more can be earned than was added.")
	var body := {"playerId": user_id, "amount": amount, "reason": reason, "requestId": request_id}
	if earned >= 0:
		body["earned"] = earned
	return await _change(user_id, "token-credit", body)


func _refusal(code: String, message: String) -> Dictionary:
	return {"ok": false, "status": 422, "code": code, "message": message}


func _change(user_id: String, op: String, body: Dictionary) -> Dictionary:
	var result := await _backend(user_id, op, body)
	var data: Dictionary = result.data
	if (result.status as int) != 200:
		return {
			"ok": false,
			"status": result.status,
			"code": str(data.get("code", "")),
			"message": Api.message(result)
		}
	_tell(user_id, data, 0)
	return {
		"ok": true,
		"status": 200,
		"code": "",
		"message": "",
		"balance": data.get("balance", 0) as int,
		"lifetimeEarned": data.get("lifetimeEarned", 0) as int,
		"replayed": data.get("replayed", false)
	}


## Asks the backend to do something with one account's tokens, again if it
## cannot be reached. Calls for the same account go one at a time, so their
## answers come back in the order they happened and the last balance a client
## is told is the latest one.
func _backend(user_id: String, op: String, body: Dictionary) -> Dictionary:
	while _calling.has(user_id):
		await get_tree().process_frame
	_calling[user_id] = true
	var result: Dictionary
	for attempt in ATTEMPTS:
		if attempt > 0:
			await get_tree().create_timer(retry_seconds).timeout
		result = await Api.request("/api/market/server/" + op, "POST", body, true)
		if not Api.is_outage(result.status as int):
			break
	_calling.erase(user_id)
	return result


## A player has entered the mall: the backend gives them the day's free tokens
## if they have not had them yet, and says what they hold.
func _player_entered(id: int) -> void:
	var user_id := Server.user_of(id)
	var result := await _backend(user_id, "token-join", {"sessionId": Server.session_of(id)})
	if (result.status as int) != 200:
		return
	var data: Dictionary = result.data
	_tell(user_id, data, data.get("granted", 0) as int)


## Tells an account's client what it holds, if it is in the mall.
func _tell(user_id: String, data: Dictionary, daily: int) -> void:
	var id := Server.peer_of(user_id)
	if id != 0 and Server.in_world(id):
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
