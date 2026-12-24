extends "res://tests/holdem_smoke.gd"
## No backend needed: checks who is dealt in at the poker table, and when, so
## that nobody plays for free or keeps the others waiting. The table and the
## stand-in for the bank are holdem_smoke.gd's.
##
## - Whoever sits down starts as the big blind: at once with nobody or one
##   other to play, and once it reaches their seat with more.
## - Getting up before the blinds and sitting down again saves nothing.
## - Neither does asking for chips just as the cards are dealt.
## - Letting turns run out now and then, but too often, costs the seat.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.


func _ready() -> void:
	_set_up()
	_check_line_up()
	_check_turns()
	Casino.serve()
	check(await _until(func() -> bool: return Casino.is_open()), "the casino opens")
	await _check_newcomer()
	await _check_alone()
	await _check_heads_up()
	await _check_dodger()
	await _check_purchase()
	await _check_slow()
	print("SEATS_SMOKE_PASS" if not _failed else "SEATS_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("SEATS_SMOKE_FAIL: " + description)


# --- The rules by themselves -------------------------------------------------------------


func _line(players: Array[int], regulars: Array[int], expected: Array[int], what: String) -> void:
	var line := PokerRound.line_up(players, regulars)
	check(line == expected, "%s: %s" % [what, str(line)])


## The first seat has the button. With three or more the next two have the
## blinds; with two, the button has the small one.
func _check_line_up() -> void:
	_line([0, 1, 2], [], [0, 1, 2], "a game that starts is dealt to everyone")
	_line([2, 4], [], [2, 4], "to two as well")
	_line([1, 2, 3], [1, 2, 3], [1, 2, 3], "as is one that goes on")
	_line([3, 0], [0], [0, 3], "a second player is the big blind")
	_line([0, 3], [0], [0, 3], "on either side of the other")
	_line([0, 1, 2], [0], [0, 1, 2], "several who join one player are dealt in at once")
	_line([0, 1, 2], [0, 1], [0, 1, 2], "a third is, where the big blind falls")
	_line([0, 1, 2], [0, 2], [0, 2], "and waits a hand where it does not")
	_line([2, 0, 1], [2, 0], [2, 0, 1], "until it does")
	_line([0, 1, 2, 3], [0, 2, 3], [0, 2, 3], "past the button: a wait")
	_line([2, 3, 0, 1], [2, 3, 0], [2, 3, 0], "past the small blind too")
	_line([3, 0, 1, 2], [3, 0, 2], [3, 0, 2, 1], "then they are in")
	_line([0, 1, 2, 3], [0, 1], [0, 1, 2], "one big blind a hand: the next newcomer waits")


func _check_turns() -> void:
	var place := PokerGame.Seat.new()
	for turn in 30:
		place.turn_ended(turn % 5 == 0)
		check(place.slow_turns() <= 2, "two of ten turns run out are not three")
	check(place.idle == 0, "and are not in a row")
	place.turn_ended(true)
	place.turn_ended(false)
	place.turn_ended(true)
	check(place.slow_turns() == 3 and place.idle == 1, "three are, however they are spread")
	place.clear()
	check(place.slow_turns() == 0, "the next to have the seat starts afresh")


# --- At the table ------------------------------------------------------------------------


## Waits for the next hand. Returns whether it came.
func _next_hand(limit: float = 5.0) -> bool:
	return await _until(_dealt(_number() + 1), limit)


## Plays the hand on the table to its end, everyone calling or checking.
func _call_out() -> bool:
	while not _round().over:
		if not (PokerGame.play(_place(_round().turn).user_id, CALL).ok as bool):
			return false
	return await _until(_paid_out)


func _index(user_id: String) -> int:
	for index in Poker.SEATS:
		if _place(index).user_id == user_id:
			return index
	return -1


func _plays(user_id: String) -> bool:
	return _index(user_id) != -1 and _round().dealt[_index(user_id)]


## Which account has the big blind in the hand just dealt.
func _big_blind() -> String:
	var order := _round().after(_round().button)
	return _place(order[0] if order.size() == 2 else order[1]).user_id


func _empty_table() -> void:
	for user_id: String in _users:
		PokerGame.leave_seat(user_id)
	check(await _until(func() -> bool: return _settled() and _round() == null), "table cleared")


func _refill() -> void:
	_bank.balances = {"alice": 1000, "bob": 1000, "cat": 1000}


## Bob joins alice and cat, who have been playing, in the seat between them.
func _check_newcomer() -> void:
	_refill()
	for user_id: String in ["alice", "bob", "cat"]:
		check((await _sit(user_id, 40)).ok as bool, "%s sits down" % user_id)
	if not await _next_hand():
		check(false, "a game that starts afresh")
		return
	# (The first hand may be dealt before the third has sat down.)
	for hand in 3:
		check(await _call_out() and await _next_hand(), "the game goes on")
	check(_plays("alice") and _plays("bob") and _plays("cat"), "with all three in it")
	check(PokerGame.leave_seat("bob").ok as bool and await _call_out(), "bob gets up")
	check(await _next_hand(), "the others play on")
	check((await _sit("bob", 40)).ok as bool and _index("bob") == 1, "bob has his seat again")
	var waited := 0
	while waited < 4:
		var told := _state_seat(1).waits as bool
		check(await _call_out() and await _next_hand(), "a hand")
		if _plays("bob"):
			break
		check(told, "bob is told that he waits")
		waited += 1
	check(waited < 2, "for one hand at the most: %d" % waited)
	check(_plays("bob") and _big_blind() == "bob", "and is dealt in as the big blind")
	check(not (_state_seat(1).waits as bool), "he waits no more")
	for hand in 4:
		check(await _call_out() and await _next_hand() and _plays("bob"), "and is in every hand")
	await _empty_table()


## Nobody waits for a game that only they would be in.
func _check_alone() -> void:
	_refill()
	PokerGame.house_sits = true
	PokerGame.house_plays = func(_hand: PokerRound, _seat_index: int) -> int: return CALL
	for visit in 3:
		check((await _sit("alice", 10)).ok as bool, "alice sits down with the house")
		check(not (_state_seat(_index("alice")).waits as bool), "she has nothing to wait for")
		check(await _next_hand() and _plays("alice"), "the next hand is hers")
		check(PokerGame.leave_seat("alice").ok as bool, "she gets up in it")
		check(await _until(func() -> bool: return _seat("alice") == null), "and is up")
	PokerGame.house_sits = false
	PokerGame.house_plays = Callable()
	await _empty_table()


## With two at the table the one who gets up and sits down again has the big
## blind every time.
func _check_heads_up() -> void:
	_refill()
	await _sit("alice", 40)
	await _sit("bob", 40)
	check(await _next_hand(), "two play")
	for visit in 4:
		check(PokerGame.leave_seat("bob").ok as bool and await _until(_paid_out), "bob gets up")
		check(await _until(func() -> bool: return _seat("bob") == null), "his seat comes free")
		check((await _sit("bob", 40)).ok as bool, "he sits down again")
		check(await _next_hand() and _big_blind() == "bob", "as the big blind")
	await _empty_table()


## Bob gets up whenever the next hand would cost him a blind, and sits down
## again once it is dealt.
func _check_dodger() -> void:
	_refill()
	for user_id: String in ["alice", "bob", "cat"]:
		await _sit(user_id, 40)
	var dealt := {"alice": 0, "bob": 0, "cat": 0}
	var blinds := {"alice": 0, "bob": 0, "cat": 0}
	var dodged := 0
	for hand in 36:
		if not await _next_hand():
			check(false, "hand %d is dealt" % hand)
			break
		for user_id: String in dealt:
			dealt[user_id] += 1 if _plays(user_id) else 0
		blinds[_big_blind()] += 1
		if _seat("bob") == null:
			await _sit("bob", 40)
		check(await _call_out(), "hand %d is played" % hand)
		for user_id: String in ["alice", "cat"]:
			# Neither runs out of chips.
			if _seat(user_id) == null or _seat(user_id).gone:
				await _until(func() -> bool: return _seat(user_id) == null)
				await _sit(user_id, 40)
		if _seat("bob") != null and not _seat("bob").gone and _seat("bob").joined:
			var next := _round().after(_round().button)
			if next.size() > 1 and next[0] != _index("bob"):
				PokerGame.leave_seat("bob")
				dodged += 1
	check(dodged > 5, "bob got up before a blind: %d times" % dodged)
	check((dealt.bob as int) > 0, "and still played: %s" % str(dealt))
	# With three players everyone owes a big blind for every three hands.
	check(
		(blinds.bob as int) * 3 >= (dealt.bob as int) - 2,
		"for no fewer blinds than the others: %s in %s hands" % [str(blinds), str(dealt)]
	)
	await _empty_table()


## Chips are asked for just as the cards are dealt, and the bank is slow.
func _check_purchase() -> void:
	_bank.balances = {"alice": 1000, "bob": 20, "cat": 1000}
	for user_id: String in ["alice", "bob", "cat"]:
		await _sit(user_id, 20)
	check(await _next_hand() and await _call_out(), "a hand")
	check(await _next_hand() and _plays("bob"), "with bob in it")
	PokerGame.pause_ms = 200
	for attempt in 4:
		if _place(_index("bob")).chips < 4:
			break
		check(await _call_out(), "it is played")
		_bank.delay = 0.3
		var number := _number() + 1
		var slow: Array[Dictionary] = []
		# He has no tokens left, so it is refused in the end: he only wants
		# to be left out of the hand.
		(func() -> void: slow.append(await PokerGame.buy_chips(12, "bob", 10))).call()
		_bank.delay = 0.0
		check(slow.is_empty() and _seat("bob").busy, "bob asks for chips")
		check(await _until(_dealt(number)), "the next hand is dealt")
		check(slow.size() == 1 and _refused(slow[0], "enough tokens"), "once he has his answer")
		check(_plays("bob"), "and he is in it")
	check(await _call_out(), "it is played")
	# Right before the deal none are sold, so that it cannot be put off.
	PokerGame.closing_ms = 200
	var asked := await PokerGame.buy_chips(11, "alice", 10)
	check(_refused(asked, "about to be dealt"), "too late to buy: %s" % str(asked))
	PokerGame.closing_ms = -60000
	PokerGame.pause_ms = 30
	await _empty_table()


## Bob lets every other turn of his run out, and calls in the rest.
func _check_slow() -> void:
	_refill()
	await _sit("alice", 40)
	await _sit("bob", 40)
	PokerGame.turn_ms = 60
	var turns := 0
	var ran_out := 0
	while ran_out < 10:
		var ready := func() -> bool: return _round() != null and not _round().over
		if _seat("bob") == null or _seat("bob").gone or not await _until(ready):
			break
		var hand := _round()
		if _place(hand.turn).user_id == "alice":
			PokerGame.play("alice", CALL)
			continue
		turns += 1
		if turns % 2 == 0:
			PokerGame.play("bob", CALL)
			continue
		var moves := hand.moves
		check(await _until(func() -> bool: return hand.moves > moves), "bob's time runs out")
		ran_out += 1
	PokerGame.turn_ms = 60000
	check(ran_out >= 3 and ran_out <= 5, "he is stood up for it after %d turns" % ran_out)
	check(await _until(func() -> bool: return _open("bob") == 0), "and paid for his chips")
	check(_seat("alice") != null and not _seat("alice").gone, "alice, who plays on, is not")
	await _empty_table()
