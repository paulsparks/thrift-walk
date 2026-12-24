extends Node
## No backend needed: checks the token counter on screen, the notice for the
## daily grant, and how the game server's token calls behave when the backend
## cannot be reached, or takes a bet and its answer is lost. Run with THRIFT_API_URL=http://127.0.0.1:1.
const SLOT_MACHINE := preload("res://scenes/objects/casino/slot_machine.tscn")


## The real token calls, for a player who is not really in the mall.
class Bank:
	extends RefCounted

	func debit(
		_id: int, amount: int, reason: String, request_id: String, round_id: String = ""
	) -> Dictionary:
		var body := {"amount": amount, "reason": reason, "requestId": request_id, "round": round_id}
		return await Tokens.call("_change", "user-7", "token-debit", body)

	func void_bet(user_id: String, request_id: String) -> Dictionary:
		return await Tokens.void_bet(user_id, request_id)


var _failed := false
var _changes := 0
var _grants: Array[int] = []
# The stand-in backend for the join checks: what it has been asked for, and
# how many requests it answers with 503 before it answers at all.
var _backend: TCPServer
var _joins := 0
var _down_for := 0
# The same for bets: how many debits it takes without an answer, what it says
# to the next ones, the request IDs it took, and those it was asked to call off.
var _lost_debits := 0
var _debit_status := "200 OK"
var _debit_body := ""
var _taken: Array[String] = []
var _voided: Array[String] = []
# What it was asked to refund, and what it says to that.
var _refunds: Array[Dictionary] = []
var _refund_body := ""


func _ready() -> void:
	await get_tree().process_frame
	Tokens.changed.connect(func() -> void: _changes += 1)
	Tokens.granted.connect(func(amount: int) -> void: _grants.append(amount))
	_check_text()
	await _check_counter()
	await _check_notice()
	_check_forgetting()
	_check_touch_layout()
	await _check_server_calls()
	await _check_join_retry()
	await _check_lost_answers()
	print("TOKENS_SMOKE_PASS" if not _failed else "TOKENS_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func _check_text() -> void:
	check(TokenHud.amount_text(0) == "0", "zero")
	check(TokenHud.amount_text(10) == "10", "small amounts are plain")
	check(TokenHud.amount_text(999) == "999", "three digits have no comma")
	check(TokenHud.amount_text(1000) == "1,000", "thousands are grouped")
	check(TokenHud.amount_text(1234567) == "1,234,567", "millions are grouped")
	check(TokenHud.amount_text(100000) == "100,000", "zeros are kept")


func _check_counter() -> void:
	var hud := Tokens.get("_hud") as TokenHud
	var count := hud.get("_count") as Label
	check(Tokens.balance == Tokens.UNKNOWN, "the balance starts unknown")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(not hud.visible, "nothing is shown before the server has said")
	# What the game server sends when a player has already had today's tokens.
	Tokens._update(25, 40, 0)
	await get_tree().process_frame
	check(Tokens.balance == 25 and Tokens.lifetime_earned == 40, "the balance is recorded")
	check(_changes == 1 and _grants.is_empty(), "a change is announced, not a grant")
	check(hud.visible and count.text == "25", "the counter shows the balance")
	check(not (hud.get("_notice") as Control).visible, "no notice without a grant")
	var column := hud.get("_column") as Control
	var screen := get_viewport().get_visible_rect().size
	check(
		column.get_global_rect().end.x <= screen.x - 19.0 and column.global_position.y >= 19.0,
		"the counter sits inside the top-right corner"
	)
	check(column.global_position.x > screen.x / 2.0, "and stays on the right")
	for mode: InputMode.Mode in [InputMode.Mode.PLACING, InputMode.Mode.CHAT]:
		InputMode.set_mode(mode)
		check(hud.visible, "the counter stays while placing and typing")
	for mode: InputMode.Mode in [
		InputMode.Mode.PAUSE, InputMode.Mode.STORE, InputMode.Mode.DETAILS, InputMode.Mode.STALL
	]:
		InputMode.set_mode(mode)
		check(not hud.visible, "the counter is hidden behind menus")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	check(hud.visible, "and returns with play")
	Tokens._update(1234567, 2000000, 0)
	check(count.text == "1,234,567", "large balances are grouped")
	Tokens._update(-5, -5, 0)
	check(Tokens.balance == 0 and count.text == "0", "a balance is never shown below zero")


func _check_notice() -> void:
	var hud := Tokens.get("_hud") as TokenHud
	var notice := hud.get("_notice") as Control
	var amount := hud.get("_notice_amount") as Label
	# The day's free tokens arriving.
	Tokens._update(35, 50, 10)
	await get_tree().process_frame
	check(_grants == [10], "the grant is announced")
	check((hud.get("_count") as Label).text == "35", "the counter includes the grant")
	check(notice.visible and amount.text == "+10 tokens", "the notice says +10 tokens")
	check(is_equal_approx(notice.modulate.a, 1.0), "the notice starts solid")
	var texts: Array = notice.find_children("*", "Label", true, false).map(
		func(node: Node) -> String: return (node as Label).text
	)
	check(texts.has("Daily bonus"), "the notice says what the tokens are for")
	# Nearly over: it fades, then goes.
	hud.set("_notice_until", Time.get_ticks_msec() + TokenHud.FADE_MS / 2)
	await get_tree().process_frame
	check(notice.visible and notice.modulate.a < 0.9, "the notice fades out")
	hud.set("_notice_until", Time.get_ticks_msec() - 1)
	await get_tree().process_frame
	check(not notice.visible, "the notice goes away")
	check(hud.visible, "the counter stays")
	# A later change that is not a grant brings no notice back.
	Tokens._update(30, 50, 0)
	await get_tree().process_frame
	check(not notice.visible and _grants == [10], "spending shows no notice")


func _check_forgetting() -> void:
	var hud := Tokens.get("_hud") as TokenHud
	Tokens._update(30, 50, 0)
	Server.entered_world.emit()
	check(Tokens.balance == Tokens.UNKNOWN, "entering the mall waits for the server again")
	check(not hud.visible, "and hides the old number")
	# (Not emitted here: the menus answer an account change by leaving this scene.)
	check(
		Api.account_changed.is_connected(Tokens.clear), "another account does not see the balance"
	)
	Tokens._update(30, 50, 0)
	InputMode.set_mode(InputMode.Mode.LOGIN)
	check(
		Tokens.balance == Tokens.UNKNOWN and Tokens.lifetime_earned == 0, "signing out forgets it"
	)
	var before := _changes
	Tokens.clear()
	check(_changes == before, "forgetting twice announces nothing")


## With on-screen controls the corner holds a row of round buttons.
func _check_touch_layout() -> void:
	var hud := Tokens.get("_hud") as TokenHud
	var column := hud.get("_column") as Control
	var was := InputMode.touch
	InputMode.touch = true
	hud.call("_place")
	var buttons_bottom := TouchControls.MARGIN + 30.0 + 30.0
	check(column.offset_top >= buttons_bottom + 8.0, "touch: the counter sits below the buttons")
	InputMode.touch = was
	hud.call("_place")
	check(is_equal_approx(column.offset_top, 20.0), "otherwise it sits in the corner")


## The calls a game makes on the game server. Nothing is listening at
## THRIFT_API_URL, which is how a backend outage looks.
func _check_server_calls() -> void:
	Tokens.retry_seconds = 0.05
	var refused := await Tokens.debit(7, 0, "casino_bet", "r1")
	check(
		not (refused.ok as bool) and str(refused.code) == "INVALID_AMOUNT", "no bet of zero tokens"
	)
	refused = await Tokens.debit(7, 5, "casino_bet", "r2")
	check(
		not (refused.ok as bool) and str(refused.code) == "NOT_IN_GAME",
		"no bet from a missing player"
	)
	refused = await Tokens.credit("user-1", -3, "casino_win", "r3")
	check(not (refused.ok as bool) and str(refused.code) == "INVALID_AMOUNT", "no negative win")
	refused = await Tokens.credit("user-1", 3, "casino_win", "r4", 4)
	check(
		not (refused.ok as bool) and str(refused.code) == "INVALID_AMOUNT",
		"no earning more than was won"
	)
	check(Server.session_of(7).is_empty() and Server.user_of(7).is_empty(), "unknown peer")
	check(Server.peer_of("user-1") == 0, "an account that is not connected has no peer")
	if Api.base_url != "http://127.0.0.1:1":
		print("skipped: outage checks need THRIFT_API_URL=http://127.0.0.1:1")
		return
	var started := Time.get_ticks_msec()
	var result := await Tokens.credit("user-1", 3, "casino_win", "r5")
	check(not (result.ok as bool), "a win that cannot be recorded is reported as failed")
	check(Api.is_outage(result.status as int), "and as an outage, so the game can try again")
	check(not result.has("balance"), "with no balance made up")
	check(
		(
			Time.get_ticks_msec() - started
			>= int(Tokens.retry_seconds * 1000.0 * (Tokens.ATTEMPTS - 1))
		),
		"after asking the backend several times"
	)
	check((Tokens.get("_calling") as Dictionary).is_empty(), "and the account is free again")
	# Two calls for one account take turns; both come back.
	var answers: Array[Dictionary] = []
	var both := func(request_id: String) -> void:
		answers.append(await Tokens.credit("user-1", 3, "casino_win", request_id))
	both.call("r6")
	both.call("r7")
	for i in 200:
		if answers.size() == 2:
			break
		await get_tree().create_timer(0.05).timeout
	check(answers.size() == 2, "calls for one account all finish")
	check(Tokens.balance == Tokens.UNKNOWN, "a failed call tells no client anything")


## A player who enters while the backend is down is still given the day's
## tokens once it is back, and is not asked about once they have gone.
func _check_join_retry() -> void:
	var base_url := Api.base_url
	Tokens.retry_seconds = 0.05
	_start_backend()
	# Down for longer than one call's attempts, then back.
	_down_for = Tokens.ATTEMPTS + 1
	Server._identities[7] = {"sessionId": "s7", "userId": "user-7", "ready": true}
	Tokens._player_entered(7)
	await _until(func() -> bool: return _joins > Tokens.ATTEMPTS + 1, 10000)
	check(
		_joins == Tokens.ATTEMPTS + 2, "a join the backend missed is asked again until it answers"
	)
	await get_tree().create_timer(0.5).timeout
	check(_joins == Tokens.ATTEMPTS + 2, "and not after it has answered")
	# Down for good, and the player leaves.
	_joins = 0
	_down_for = 1000
	Server._identities[8] = {"sessionId": "s8", "userId": "user-8", "ready": true}
	Tokens._player_entered(8)
	await _until(func() -> bool: return _joins > Tokens.ATTEMPTS, 10000)
	check(_joins > Tokens.ATTEMPTS, "the backend is asked again while it is down")
	Server._identities.erase(8)
	await _until(func() -> bool: return (Tokens.get("_calling") as Dictionary).is_empty(), 3000)
	var asked := _joins
	await get_tree().create_timer(1.0).timeout
	check(_joins == asked, "a player who has gone is not asked about")
	Server._identities.erase(7)
	_backend.stop()
	_backend = null
	Api.base_url = base_url


## A bet the backend took, whose answer was lost, and whose retry is then
## refused (the player's session ended meanwhile): every game calls it off, so
## that it is not swept up as lost with the round.
func _check_lost_answers() -> void:
	var base_url := Api.base_url
	Tokens.retry_seconds = 0.05
	_start_backend()
	var bank := Bank.new()
	Casino.bank = bank
	# What Tokens says of it.
	_debit_says("401 Unauthorized", '{"code":"SESSION_ENDED","message":"No."}')
	_lost_debits = 1
	var result := await bank.debit(7, 5, "casino_bet", "b1", "round")
	check((result.status as int) == 401 and result.uncertain as bool, "a refusal after an outage")
	result = await bank.debit(7, 5, "casino_bet", "b2", "round")
	check((result.status as int) == 401 and not (result.uncertain as bool), "a plain refusal")
	_debit_says("409 Conflict", '{"code":"INSUFFICIENT_TOKENS","message":"No."}')
	_lost_debits = 1
	result = await bank.debit(7, 5, "casino_bet", "b3", "round")
	check(result.uncertain as bool, "too few tokens, but the lost one may yet arrive and be taken")
	result = await bank.debit(7, 5, "casino_bet", "b5", "round")
	check(not (result.uncertain as bool), "too few tokens at the first attempt: none were taken")
	_debit_says("200 OK", '{"balance":5,"lifetimeEarned":10}')
	_lost_debits = 1
	result = await bank.debit(7, 5, "casino_bet", "b4", "round")
	check(result.ok as bool and not (result.uncertain as bool), "taken at the second attempt")
	await _check_refunds()
	# What the games do about it.
	var machine := SLOT_MACHINE.instantiate() as SlotMachine
	add_child(machine)
	Casino.void_ms = 20
	Casino.set("_open", true)
	for status: String in ["401 Unauthorized", "403 Forbidden", "426 Upgrade Required"]:
		_debit_says(status, '{"code":"REFUSED","message":"No."}')
		await _check_called_off(
			"roulette " + status, Casino.place_bet.bind(7, "user-7", Roulette.Spot.RED, 5)
		)
	await _check_games(machine.number, Casino.UNCONFIRMED)
	# Refused for too few tokens, while the first request is still on its way:
	# the player is told that, and the bet is called off all the same.
	_debit_says("409 Conflict", '{"code":"INSUFFICIENT_TOKENS","message":"No."}')
	await _check_games(machine.number, "You do not have enough tokens")
	machine.queue_free()
	Casino.set("_open", false)
	Casino.bank = Tokens
	_backend.stop()
	_backend = null
	Api.base_url = base_url


## A bet at each of the games: refused with `message`, and called off.
func _check_games(machine: int, message: String) -> void:
	await _check_called_off(
		"roulette", Casino.place_bet.bind(7, "user-7", Roulette.Spot.RED, 5), message
	)
	await _check_called_off(
		"a slot machine", Casino.play_slot.bind(7, "user-7", machine, Slots.BETS[0]), message
	)
	await _check_called_off(
		"baccarat", BaccaratGame.place_bet.bind(7, "user-7", Baccarat.Spot.PLAYER, 5), message
	)
	await _check_called_off(
		"blackjack", BlackjackGame.start.bind(7, "user-7", Blackjack.BETS[0]), message
	)
	var deal := BlackjackGame.Deal.new()
	deal.user_id = "user-7"
	deal.stake = 2
	deal.round_id = "blackjack-test"
	await _check_called_off(
		"a double",
		func() -> Dictionary: return await BlackjackGame.call("_raise", 7, deal, "double"),
		message
	)
	await _check_called_off(
		"poker chips", PokerGame.take_seat.bind(7, "user-7", "Seven", Poker.BUY_INS[0]), message
	)


## What the backend is asked for a round's refund, and at the start.
func _check_refunds() -> void:
	_refund_body = '{"bets":0,"refunded":[]}'
	var result := await Tokens.refund_round("round-1")
	check(str(_refunds) == '[{ "round": "round-1" }]', "a round is refunded by its name")
	check(result.ok as bool and not result.has("failed"), "by an older backend as well")
	_refund_body = '{"bets":3,"refunded":[],"failed":[{"playerId":"p","code":"TOKEN_LIMIT"}]}'
	result = await Tokens.refund_older_runs(Casino.run, false)
	check(str(_refunds[1]) == str({"run": Casino.run}), "the bets of older runs by this run's ID")
	check((result.bets as int) == 3, "with how many bets came back")
	check((result.failed as Array).size() == 1, "and who could not be given theirs")
	# This stand-in does not know the other name either.
	result = await Tokens.refund_older_runs(Casino.run, true)
	check(not (result.ok as bool), "an older backend refuses it once players bet")
	check(_refunds.size() == 2, "and refunds nothing")


func _check_called_off(what: String, bet: Callable, message := Casino.UNCONFIRMED) -> void:
	_taken.clear()
	_voided.clear()
	_lost_debits = 1
	var reply: Dictionary = await bet.call()
	check(str(reply.get("message", "")).contains(message), what + ": the bet does not count")
	check(_taken.size() == 1, what + ": though the backend took it")
	await _until(func() -> bool: return not _voided.is_empty(), 3000)
	check(_voided == _taken, what + ": and it is called off")


func _debit_says(status: String, body: String) -> void:
	_debit_status = status
	_debit_body = body


func _start_backend() -> void:
	_backend = TCPServer.new()
	var port := int(OS.get_environment("TOKENS_TEST_BACKEND_PORT"))
	if port == 0:
		port = 18299
	check(_backend.listen(port, "127.0.0.1") == OK, "the stand-in backend starts")
	Api.base_url = "http://127.0.0.1:%d" % port
	_serve()


func _serve() -> void:
	while _backend != null:
		if _backend.is_connection_available():
			_answer(_backend.take_connection())
		await get_tree().process_frame


func _answer(connection: StreamPeerTCP) -> void:
	var received := ""
	for frame in 300:
		connection.poll()
		if connection.get_available_bytes() > 0:
			received += connection.get_utf8_string(connection.get_available_bytes())
		var head := received.find("\r\n\r\n")
		if head >= 0 and received.length() - head - 4 >= _content_length(received.left(head)):
			break
		await get_tree().process_frame
	var status := "404 Not Found"
	var body := '{"message":"No."}'
	if received.begins_with("POST /api/market/server/token-join "):
		_joins += 1
		status = "503 Service Unavailable"
		if _joins > _down_for:
			status = "200 OK"
			body = '{"balance":10,"lifetimeEarned":10,"granted":10}'
	elif received.begins_with("POST /api/market/server/token-debit "):
		status = _debit_status
		body = _debit_body
		if _lost_debits > 0:
			_lost_debits -= 1
			_taken.append(_request_id(received))
			status = "503 Service Unavailable"
	elif received.begins_with("POST /api/market/server/casino-void "):
		_voided.append(_request_id(received))
		status = "200 OK"
		body = '{"balance":10,"lifetimeEarned":10,"refunded":5}'
	elif received.begins_with("POST /api/market/server/casino-refund "):
		_refunds.append(_sent(received))
		status = "200 OK"
		body = _refund_body
	var response := "HTTP/1.1 %s\r\nContent-Type: application/json\r\n" % status
	response += "Content-Length: %d\r\nConnection: close\r\n\r\n%s" % [body.length(), body]
	connection.put_data(response.to_utf8_buffer())
	for frame in 30:
		await get_tree().process_frame
	connection.disconnect_from_host()


func _request_id(received: String) -> String:
	return str(_sent(received).get("requestId", ""))


func _sent(received: String) -> Dictionary:
	var sent: Variant = JSON.parse_string(received.substr(received.find("\r\n\r\n") + 4))
	return sent if sent is Dictionary else {}


func _content_length(head: String) -> int:
	for line in head.split("\r\n"):
		if line.to_lower().begins_with("content-length:"):
			return line.substr(15).strip_edges().to_int()
	return 0


func _until(done: Callable, ms: int) -> void:
	var end := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < end:
		if done.call():
			return
		await get_tree().process_frame


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("TOKENS_SMOKE_FAIL: " + description)
