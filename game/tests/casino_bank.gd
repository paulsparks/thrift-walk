extends RefCounted
## For tests: the backend's token calls, kept in memory, to stand in for
## Casino.bank. It follows the same rules: a bet is open from the moment it is
## paid until its round is settled, called off or refunded, and a request sent
## twice counts once. Unlike the backend it only takes bets on rounds named
## after this run of the game server, which every game's must be.

var tree: SceneTree
## Connection -> account, and what each account holds.
var users: Dictionary[int, String] = {}
var balances: Dictionary[String, int] = {}
var earned: Dictionary[String, int] = {}
## Open bets: request id -> {"user", "amount", "round"}.
var open: Dictionary[String, Dictionary] = {}
## Requests already applied: "account request-id" -> its answer. (An ID
## counts once for each account, as on the backend.)
var applied: Dictionary[String, Dictionary] = {}
## Every call made, as "name request-or-round".
var calls: Array[String] = []
var credits: Array[Dictionary] = []
## Seconds each call takes.
var delay := 0.0
## Nothing reaches the backend.
var down := false
## The backend does the work, but its answer is lost on the way back.
var lose_reply := false
## This many credits fail before one gets through.
var failing_credits := 0
## This many voids are refused for good.
var refused_voids := 0
## The players a refund is said to have failed for.
var failed: Array[Dictionary] = []


func _answer(user_id: String, extra: Dictionary = {}) -> Dictionary:
	var answer := {
		"ok": true,
		"status": 200,
		"code": "",
		"message": "",
		"balance": balances.get(user_id, 0),
		"lifetimeEarned": earned.get(user_id, 0),
		"replayed": false
	}
	answer.merge(extra, true)
	return answer


func _refusal(status: int, code: String) -> Dictionary:
	return {
		"ok": false,
		"status": status,
		"code": code,
		"message": code,
		"balance": 0,
		"lifetimeEarned": 0,
		"replayed": false
	}


func _work(call_name: String) -> bool:
	calls.append(call_name)
	var reaches := not down
	if delay > 0.0:
		await tree.create_timer(delay).timeout
	return reaches


func _reply(answer: Dictionary) -> Dictionary:
	return _refusal(0, "UNREACHABLE") if lose_reply else answer


func _give_back(request_id: String) -> int:
	var bet: Dictionary = open[request_id]
	open.erase(request_id)
	balances[bet.user] = (balances[bet.user] as int) + (bet.amount as int)
	return bet.amount as int


func debit(
	id: int, amount: int, _reason: String, request_id: String, round_id: String = ""
) -> Dictionary:
	if not await _work("debit " + request_id):
		return _refusal(0, "UNREACHABLE")
	var user_id: String = users.get(id, "")
	if user_id == "":
		return _refusal(401, "NOT_IN_GAME")
	if round_id != "" and not of_run(round_id, Casino.run):
		return _refusal(422, "NOT_OF_THIS_RUN")
	if applied.has(user_id + " " + request_id):
		return _reply(_answer(user_id, {"replayed": true}))
	if (balances[user_id] as int) < amount:
		return _refusal(409, "INSUFFICIENT_TOKENS")
	balances[user_id] = (balances[user_id] as int) - amount
	if round_id != "":
		open[request_id] = {"user": user_id, "amount": amount, "round": round_id}
	applied[user_id + " " + request_id] = _answer(user_id)
	return _reply(applied[user_id + " " + request_id])


func credit(
	user_id: String,
	amount: int,
	_reason: String,
	request_id: String,
	counted: int = -1,
	round_id: String = ""
) -> Dictionary:
	if not await _work("credit " + request_id):
		return _refusal(0, "UNREACHABLE")
	if failing_credits > 0:
		failing_credits -= 1
		return _refusal(503, "UNAVAILABLE")
	if applied.has(user_id + " " + request_id):
		return _reply(_answer(user_id, {"replayed": true}))
	if round_id != "":
		var settled := 0
		for bet_id: String in open.keys():
			if open[bet_id].user == user_id and open[bet_id].round == round_id:
				open.erase(bet_id)
				settled += 1
		if settled == 0:
			return _refusal(409, "BET_NOT_OPEN")
	balances[user_id] = (balances.get(user_id, 0) as int) + amount
	earned[user_id] = (earned.get(user_id, 0) as int) + (amount if counted < 0 else counted)
	credits.append({"user": user_id, "amount": amount, "earned": counted, "key": request_id})
	applied[user_id + " " + request_id] = _answer(user_id)
	return _reply(applied[user_id + " " + request_id])


func void_bet(user_id: String, request_id: String) -> Dictionary:
	if not await _work("void " + request_id):
		return _refusal(0, "UNREACHABLE")
	if refused_voids > 0:
		refused_voids -= 1
		return _refusal(422, "INVALID")
	var refunded := 0
	if open.has(request_id) and open[request_id].user == user_id:
		refunded = _give_back(request_id)
	return _answer(user_id, {"refunded": refunded})


func close_round(round_id: String) -> Dictionary:
	if not await _work("close " + round_id):
		return _refusal(0, "UNREACHABLE")
	var closed := 0
	for bet_id: String in open.keys():
		if open[bet_id].round == round_id:
			open.erase(bet_id)
			closed += 1
	return _answer("", {"closed": closed})


func refund_round(round_id: String) -> Dictionary:
	if not await _work("refund " + round_id):
		return _refusal(0, "UNREACHABLE")
	return _refund(func(name: String) -> bool: return name == round_id)


## What a game server asks when it starts, and now and then once it is `open`.
func refund_older_runs(run: String, open: bool) -> Dictionary:
	if not await _work(("look " if open else "sweep ") + run):
		return _refusal(0, "UNREACHABLE")
	return _refund(func(name: String) -> bool: return _older(name, run))


## Rounds named before runs had IDs are older than any run.
func _older(name: String, run: String) -> bool:
	var its := name.get_slice("-", 1)
	return its.length() != 16 or not its.is_valid_hex_number() or its < run


## Whether a round's name says it is of this run: "<game>-<run>-<rest>".
func of_run(name: String, run: String) -> bool:
	return name.get_slice("-", 1) == run


## Gives back the open bets on every round that `wanted` picks by its name.
func _refund(wanted: Callable) -> Dictionary:
	var bets := 0
	for bet_id: String in open.keys():
		if wanted.call(open[bet_id].round):
			_give_back(bet_id)
			bets += 1
	return _answer("", {"bets": bets, "refunded": [], "failed": failed})


func count(prefix: String) -> int:
	return calls.filter(func(entry: String) -> bool: return entry.begins_with(prefix)).size()
