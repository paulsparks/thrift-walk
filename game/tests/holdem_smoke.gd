extends Node
## No backend needed: checks the game server's side of the poker table
## (poker_game.gd), against the stand-in for the bank (casino_bank.gd).
## (poker_smoke.gd checks the rules, seats_smoke.gd who is dealt in and when,
## and tables_smoke.gd how the table is played on screen.)
##
## - Sitting down, buying chips and getting up: what is refused, and what
##   each costs and returns.
## - Hands dealt from known cards between two players: what everyone is
##   told, who is paid what, and what the backend holds for each player
##   after every hand (which is what a stopped server would refund).
## - A player who does not move, one who gets up in the middle of a hand,
##   and one who leaves the mall. A move meant for a turn whose time ran out
##   is not taken for the next.
## - The house's player: it sits in with a player who is alone, costs the
##   bank nothing, and leaves for a second player.
## - A backend out of reach, slow, or refusing.
## - Every hand is settled in one request, so that a server that stops at any
##   moment leaves everyone's chips open from before it or from after it.
## - Hundreds of hands played by chance between three players: every token
##   is accounted for.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.
const CasinoBank := preload("res://tests/casino_bank.gd")
const RANKS: Array[String] = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K"]
const SUITS := "shdc"
const FOLD := Poker.Action.FOLD
const CALL := Poker.Action.CALL
const RAISE := Poker.Action.RAISE


## The bank, which can also refuse to take tokens.
class Bank:
	extends CasinoBank
	## This many debits are refused before one gets through.
	var failing_debits := 0
	## Hands with this account in them are refused for good.
	var refuse_for := ""
	## The next hand is settled, but its answer is lost.
	var lose_hand := false
	## The seats of every hand that was settled.
	var hands: Array[Array] = []

	func debit(
		id: int, amount: int, reason: String, request_id: String, round_id: String = ""
	) -> Dictionary:
		if failing_debits > 0:
			failing_debits -= 1
			calls.append("refused " + request_id)
			return _refusal(503, "UNAVAILABLE")
		return await super(id, amount, reason, request_id, round_id)

	## As casinoHand in web/src/lib/tokens/procedures.ts: all of it or nothing.
	func settle_hand(request_id: String, seats: Array[Dictionary]) -> Dictionary:
		if not await _work("hand " + request_id):
			return _refusal(0, "UNREACHABLE")
		if failing_credits > 0:
			failing_credits -= 1
			return _refusal(503, "UNAVAILABLE")
		if applied.has(request_id):
			return _reply(_answer("", {"replayed": true}))
		var code := _objection(seats)
		if code != "":
			return _refusal(409, code)
		for seat in seats:
			var user_id := str(seat.playerId)
			var amount := seat.amount as int
			var chips := seat.chips as int
			for bet_id in _on_round(seat):
				open.erase(bet_id)
			balances[user_id] = balances[user_id] + amount - chips
			earned[user_id] = (earned.get(user_id, 0) as int) + (seat.earned as int)
			if amount > 0:
				credits.append(
					{"user": user_id, "amount": amount, "key": user_id + " " + request_id}
				)
			if chips > 0:
				open[user_id + " " + request_id] = {
					"user": user_id, "amount": chips, "round": seat.newRound
				}
		hands.append(seats)
		applied[request_id] = _answer("")
		if lose_hand:
			lose_hand = false
			return _refusal(0, "UNREACHABLE")
		return _reply(applied[request_id])

	func _objection(seats: Array[Dictionary]) -> String:
		for seat in seats:
			if str(seat.playerId) == refuse_for:
				return "TOKEN_LIMIT"
			if _on_round(seat).is_empty():
				return "BET_NOT_OPEN"
			if (seat.chips as int) > (seat.amount as int):
				return "INVALID_AMOUNT"
		return ""

	## The open bets a seat's chips stand on.
	func _on_round(seat: Dictionary) -> Array[String]:
		var bets: Array[String] = []
		for bet_id in open:
			if open[bet_id].user == seat.playerId and open[bet_id].round == seat.round:
				bets.append(bet_id)
		return bets


var _failed := false
var _bank: Bank
var _users: Dictionary[String, int] = {"alice": 11, "bob": 12, "cat": 13}


func _ready() -> void:
	_set_up()
	_check_tally()
	await _check_sitting()
	await _check_hands()
	await _check_clock()
	await _check_house()
	await _check_trouble()
	await _check_races()
	await _check_all_in()
	await _check_books()
	await _check_late_moves()
	await _check_one_hand()
	await _check_stopped()
	await _check_request()
	print("HOLDEM_SMOKE_PASS" if not _failed else "HOLDEM_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


## A table that three accounts can play at, on a clock short enough to test.
func _set_up() -> void:
	_bank = Bank.new()
	_bank.tree = get_tree()
	_bank.users = {11: "alice", 12: "bob", 13: "cat"}
	_bank.balances = {"alice": 100, "bob": 100, "cat": 15}
	Casino.bank = _bank
	Casino.retry_ms = 40
	Casino.void_ms = 60
	# Nobody here is really in the mall, and the hands are between players.
	PokerGame.watch_players = false
	PokerGame.house_sits = false
	PokerGame.turn_ms = 60000
	PokerGame.pause_ms = 30
	# With so short a pause, chips are sold right up to the deal.
	PokerGame.closing_ms = -60000
	PokerGame.house_ms = 10
	PokerGame.serve()


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("HOLDEM_SMOKE_FAIL: " + description)


## Winnings count as earned only past the best a player's day has come to.
func _check_tally() -> void:
	var tally := PokerTally.new()
	var open: Dictionary[String, int] = {}
	tally.spent("alice", 20, open)
	check(tally.earned("alice", 22, open) == 2, "a win counts as earned")
	tally.spent("alice", 22, open)
	check(tally.earned("alice", 20, open) == 0, "a loss counts nothing")
	tally.spent("alice", 20, open)
	check(tally.earned("alice", 22, open) == 0, "nor does winning it back")
	tally.spent("alice", 22, open)
	check(tally.earned("alice", 25, open) == 3, "only what goes past the best")
	var day := tally.day
	tally.spent("alice", 25, open)
	var counted := tally.earned("alice", 30, open)
	tally.unpay("alice", 30, counted, day)
	check(tally.earned("alice", 30, open) == 5, "a payment refused counts nothing")
	# The day turns with chips on the table: they count as bought that day.
	tally.day = "2000-01-01"
	check(tally.earned("alice", 33, {"alice": 30}) == 3, "a new day starts from the table")
	# Eastern time, with summer time from the second Sunday in March to the
	# first in November (8 March and 1 November in 2026).
	check(_eastern("2026-01-01T04:59:00") == "2025-12-31", "Eastern in winter")
	check(_eastern("2026-01-01T05:00:00") == "2026-01-01", "midnight in winter")
	check(_eastern("2026-03-08T06:59:00") == "2026-03-08", "before summer time")
	check(_eastern("2026-07-01T03:59:00") == "2026-06-30", "Eastern in summer")
	check(_eastern("2026-07-01T04:00:00") == "2026-07-01", "midnight in summer")
	check(_eastern("2026-11-01T05:59:00") == "2026-11-01", "the night summer time ends")
	check(_eastern("2026-11-02T04:59:00") == "2026-11-01", "winter again")


## The Eastern date at a time given in UTC.
func _eastern(when: String) -> String:
	return PokerTally.eastern_date(Time.get_unix_time_from_datetime_string(when))


## Cards by name: "As Td" is the ace of spades and the ten of diamonds.
func _cards(names: String) -> PackedInt32Array:
	var cards := PackedInt32Array()
	for card_name in names.split(" ", false):
		cards.append(SUITS.find(card_name[1]) * 13 + RANKS.find(card_name[0]))
	return cards


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


## Waits until `done` says so; false if it takes longer than `limit` seconds.
func _until(done: Callable, limit: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(limit * 1000.0)
	while not (done.call() as bool):
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true


func _held(user_id: String) -> int:
	return _bank.balances[user_id]


## What the backend holds as open bets for a player: their chips.
func _open(user_id: String) -> int:
	var sum := 0
	for bet: Dictionary in _bank.open.values():
		if str(bet.user) == user_id:
			sum += bet.amount as int
	return sum


func _bets(user_id: String) -> int:
	var count := 0
	for bet: Dictionary in _bank.open.values():
		count += 1 if str(bet.user) == user_id else 0
	return count


func _settled() -> bool:
	return _bank.open.is_empty() and _banking() == 0


func _round() -> PokerRound:
	return PokerGame.get("_round") as PokerRound


func _number() -> int:
	return PokerGame.get("_hand") as int


func _banking() -> int:
	return PokerGame.get("_banking") as int


func _place(index: int) -> PokerGame.Seat:
	return (PokerGame.get("_seats") as Array)[index] as PokerGame.Seat


## The seat an account has, even if they have got up from it; or null.
func _seat(user_id: String) -> PokerGame.Seat:
	for index in Poker.SEATS:
		if _place(index).user_id == user_id:
			return _place(index)
	return null


func _chips(user_id: String) -> int:
	return _seat(user_id).chips if _seat(user_id) != null else -1


func _sit(user_id: String, buy_in: int) -> Dictionary:
	return await PokerGame.take_seat(_users[user_id], user_id, user_id.capitalize(), buy_in)


func _refused(reply: Dictionary, words: String) -> bool:
	return not (reply.ok as bool) and str(reply.message).contains(words)


## Whether hand number `number` has been dealt and is being played.
func _dealt(number: int) -> Callable:
	return func() -> bool: return _number() == number and _round() != null and not _round().over


## Whether the hand on the table is over and everyone has been paid.
func _paid_out() -> bool:
	return _round() != null and _round().over and _banking() == 0


## Makes the moves named, each for the player whose turn it is: f to fold, c
## to call or check, r to bet or raise. False as soon as one is refused.
func _play(moves: String) -> bool:
	for move in moves.split(" ", false):
		var hand := _round()
		if hand == null or hand.over:
			return false
		var reply := PokerGame.play(_place(hand.turn).user_id, "fcr".find(move))
		if not (reply.ok as bool):
			return false
	return true


## Characters nobody can see are taken out of a name, or somebody could pass for
## the reader ("You") or the house.
func _check_seat_names() -> void:
	var held := _held("alice")
	for player: String in ["You" + char(0x200b), char(0x200d) + "Yo" + char(0x2060) + "u"]:
		var sat := await PokerGame.take_seat(11, "alice", player, 20)
		check(sat.ok as bool, "she sits down under another name")
		var said := PokerGame.called(PokerGame.public_state().seats as Array, sat.seat as int, -1)
		check(said == '"You"', "others read it in quotation marks: " + said)
		check(PokerGame.leave_seat("alice").ok as bool, "and gets up")
		check(await _until(_settled) and _held("alice") == held, "with all her tokens")


func _state_seat(index: int) -> Dictionary:
	return (PokerGame.public_state().seats as Array)[index]


# --- Sitting down and getting up -------------------------------------------------------


func _check_sitting() -> void:
	var early := await _sit("alice", 20)
	check(_refused(early, Casino.NOT_OPEN), "no seats before the casino has opened")
	Casino.serve()
	check(await _until(func() -> bool: return Casino.is_open()), "the casino opens")
	for buy_in: int in [0, 5, 15, -1, 1000000]:
		check(not ((await _sit("alice", buy_in)).ok as bool), "a buy-in of %d is refused" % buy_in)
	var nobody := await PokerGame.take_seat(99, "", "Nobody", 20)
	check(_refused(nobody, "Sign in"), "nobody sits without an account")
	nobody = await PokerGame.take_seat(11, PokerGame.HOUSE, "House", 20)
	check(not (nobody.ok as bool), "or as the house")
	check(_bank.count("debit") == 0, "and no tokens were asked for")
	var sat := await PokerGame.take_seat(11, "alice", "Alice of the very long name", 20)
	check(sat.ok as bool and (sat.seat as int) == 0, "alice has the first seat")
	check(_held("alice") == 80 and _open("alice") == 20, "for 20 tokens, which are an open bet")
	check(_chips("alice") == 20, "and 20 chips")
	var told := _state_seat(0)
	check(str(told.name) == "Alice of the ver", "a long name is cut: %s" % str(told.name))
	check((told.chips as int) == 20, "everyone is told her chips")
	check((told.state as int) == PokerGame.SeatState.WAITING, "and that she waits for a hand")
	check(_refused(await _sit("alice", 20), "already"), "one seat each")
	check(_refused(PokerGame.play("alice", CALL), "not your turn"), "no moves without a hand")
	check(_refused(PokerGame.play("bob", CALL), "Sit down"), "or without a seat")
	check(_refused(await PokerGame.buy_chips(12, "bob", 20), "Sit down"), "no chips without one")
	check(not ((await PokerGame.buy_chips(11, "alice", 5)).ok as bool), "chips come in set amounts")
	check((await PokerGame.buy_chips(11, "alice", 20)).ok as bool, "more chips can be bought")
	check(_chips("alice") == 40 and _held("alice") == 60 and _open("alice") == 40, "20 more")
	check(_refused(await PokerGame.buy_chips(11, "alice", 10), "plenty"), "up to a limit")
	check(_refused(await _sit("cat", 20), "enough tokens"), "cat has 15 tokens, not 20")
	check(not _place(1).taken() and _held("cat") == 15, "the seat stays free, and her tokens hers")
	await _wait(0.15)
	check(_round() == null and _number() == 0, "one player alone is dealt nothing")
	check((PokerGame.public_state().button as int) == -1, "and there is no hand to tell of")
	check(PokerGame.leave_seat("alice").ok as bool, "alice gets up")
	check(await _until(_settled) and _held("alice") == 100, "and has her 40 tokens back")
	check(not _place(0).taken(), "her seat is free at once")
	check(_refused(PokerGame.leave_seat("alice"), "not at the table"), "nobody gets up twice")
	await _check_seat_names()
	check((_bank.earned.get("alice", 0) as int) == 0, "chips bought and returned earn nothing")


# --- Hands between two players ---------------------------------------------------------


func _check_hands() -> void:
	await _sit("alice", 40)
	await _sit("bob", 20)
	# The first hand: bob has the button, so alice is dealt first.
	PokerGame.stacked = _cards("As Ah Ks Kh 2d 7c 9h Jd 3s")
	check(await _until(_dealt(1)), "with two at the table a hand is dealt")
	var hand := _round()
	check(hand.button == 1 and hand.turn == 1, "bob has the button, the small blind and the move")
	check(hand.hole[0] == _cards("As Ah") and hand.hole[1] == _cards("Ks Kh"), "from the pack")
	var told := PokerGame.public_state()
	check(
		(told.pot as int) == 3 and (told.turn as int) == 1, "everyone is told the pot and the turn"
	)
	check((told.call as int) == 1 and (told.raise as int) == 4, "what a call and a raise cost")
	check(
		(told.left as int) > 50000 and (told.board as PackedInt32Array).is_empty(), "the time left"
	)
	check(not told.has("hole") and not told.has("you"), "and nobody's place or cards")
	for index in Poker.SEATS:
		var entry: Dictionary = told.seats[index]
		check((entry.cards as PackedInt32Array).is_empty(), "no card is told while it is face down")
	check((told.seats[0].state as int) == PokerGame.SeatState.PLAYING, "alice is in the hand")
	check((told.seats[0].bet as int) == 2 and (told.seats[0].chips as int) == 38, "her blind is in")
	check((told.seats[2].state as int) == PokerGame.SeatState.EMPTY, "an empty seat is empty")
	check(_refused(PokerGame.play("alice", CALL), "not your turn"), "nobody moves out of turn")
	check(_refused(PokerGame.play("bob", 7), "no such move"), "or makes a move there is not")
	check(_refused(await PokerGame.buy_chips(12, "bob", 20), "hand is over"), "no chips mid-hand")
	check(_play("c c") and hand.street == Poker.Street.FLOP, "a call and a check: the flop")
	check(hand.turn == 0, "alice is first after it")
	check(_play("r r c c c") and hand.street == Poker.Street.RIVER, "bets, and on to the river")
	check(not _play("x") and not hand.over, "a move that is none changes nothing")
	check(_play("r c") and hand.over, "a bet and a call end the hand")
	check(await _until(_paid_out), "and it is paid")
	check(_chips("alice") == 49 and _chips("bob") == 10, "20 in the pot: 19 to the aces, 1 kept")
	told = PokerGame.public_state()
	check(told.over as bool and (told.rake as int) == 1, "everyone is told how it ended")
	var result: Dictionary = (told.results as Array)[0]
	check((result.amount as int) == 19 and (result.seats as PackedInt32Array)[0] == 0, "who won")
	check((told.seats[0].cards as PackedInt32Array) == _cards("As Ah"), "with what")
	check((told.seats[1].cards as PackedInt32Array) == _cards("Ks Kh"), "against what")
	check((told.board as PackedInt32Array).size() == 5, "on which cards")
	check((told.seats[0].chips as int) == 49 and (told.seats[1].chips as int) == 10, "for how much")
	# The backend holds what each now has, as one bet each.
	check(_held("alice") == 60 and _open("alice") == 49, "alice's 49 chips are her open bet")
	check(_held("bob") == 80 and _open("bob") == 10, "and bob's 10 his")
	check(_bets("alice") == 1 and _bets("bob") == 1, "one bet each")
	check((_bank.earned.get("alice", 0) as int) == 9, "the 9 she won count as earned")
	check((_bank.earned.get("bob", 0) as int) == 0, "and bob earned nothing")
	# The second: the button moves to alice, who folds her small blind.
	PokerGame.stacked = _cards("Ks Kh 7c 2d 2s 7d 9c Jh 3d")
	check(await _until(_dealt(2)), "the next hand is dealt by itself")
	hand = _round()
	check(hand.button == 0 and hand.turn == 0, "the button has moved on")
	check(_play("f") and hand.over and await _until(_paid_out), "a fold ends it")
	check(_chips("alice") == 48 and _chips("bob") == 11, "for the small blind")
	told = PokerGame.public_state()
	check((told.seats[1].cards as PackedInt32Array).is_empty(), "a hand won unseen stays unseen")
	check(((told.results as Array)[0].score as int) == 0 and (told.rake as int) == 0, "and unraked")
	check(_open("alice") == 48 and _open("bob") == 11, "the backend has it")
	check(_held("alice") == 60 and _held("bob") == 80, "and no token went astray")
	# The third: bob gets up in the middle of it.
	check(await _until(_dealt(3)) and _play("c c r"), "a hand, and a bet to bob")
	hand = _round()
	check(PokerGame.leave_seat("bob").ok as bool and hand.over, "bob gets up: his hand is folded")
	check(await _until(_paid_out), "and everyone is paid")
	check(_held("bob") == 89 and _open("bob") == 0, "bob for the 9 chips he had left")
	check(_chips("alice") == 50 and _open("alice") == 50, "alice won his 2")
	check((_state_seat(1).state as int) == PokerGame.SeatState.FOLDED, "his seat shows the fold")
	check((_state_seat(1).chips as int) == 0, "and no chips")
	check(_refused(await _sit("bob", 10), "next hand"), "it is his until the hand is cleared")
	check(await _until(func() -> bool: return _round() == null), "then the table is cleared")
	check(not _place(1).taken() and _number() == 3, "his seat is free, and alice waits")


# --- The clock ---------------------------------------------------------------------------


func _check_clock() -> void:
	check((await _sit("bob", 10)).ok as bool and _held("bob") == 79, "bob sits down again")
	PokerGame.turn_ms = 250
	check(await _until(_dealt(4)), "a hand")
	var hand := _round()
	check(hand.button == 0 and _play("c"), "alice calls")
	# Bob does nothing: he checks while he can, and folds when he cannot.
	check(await _until(func() -> bool: return hand.street == Poker.Street.FLOP), "bob is checked")
	check(_seat("bob").idle == 1 and hand.turn == 1, "and it is his turn again")
	check(await _until(func() -> bool: return hand.turn == 0), "and checked again")
	check(_seat("bob").idle == 2 and _play("r"), "alice bets")
	check(await _until(func() -> bool: return hand.over), "and bob, who cannot check, is folded")
	check(_seat("alice").idle == 0, "a player who moves is not idle")
	check(await _until(_paid_out), "the hand is paid")
	# Having sat out his turns, he is stood up.
	check(_seat("bob").gone and _held("bob") == 87, "bob is stood up and paid for his 8 chips")
	check(_open("bob") == 0 and _chips("alice") == 52, "alice has his 2")
	PokerGame.turn_ms = 60000
	check(await _until(func() -> bool: return _round() == null), "the table is cleared")
	check(PokerGame.leave_seat("alice").ok as bool and await _until(_settled), "alice gets up")
	check(_held("alice") == 112 and _held("bob") == 87, "199 tokens: the house kept 1")


# --- The house's player ------------------------------------------------------------------


## Plays alice's hand against the house: she calls or checks every time.
func _call_down(number: int) -> bool:
	if not await _until(_dealt(number)):
		return false
	var hand := _round()
	while not hand.over:
		if not await _until(func() -> bool: return hand.over or hand.turn == 0):
			return false
		if not hand.over:
			PokerGame.play("alice", CALL)
	return await _until(_paid_out)


func _check_house() -> void:
	PokerGame.house_sits = true
	PokerGame.house_plays = func(_hand: PokerRound, _seat_index: int) -> int: return CALL
	var calls := _bank.calls.size()
	check((await _sit("alice", 10)).ok as bool, "alice sits down alone")
	check(_place(1).user_id == PokerGame.HOUSE, "and the house's player sits in")
	check(str(_state_seat(1).name) == PokerGame.HOUSE_NAME, "under its own name")
	check((_state_seat(1).chips as int) == PokerGame.HOUSE_CHIPS, "with its own chips")
	check(_refused(await PokerGame.take_seat(13, PokerGame.HOUSE, "Cat", 10), "Sign in"), "alone")
	# Aces against its kings, checked down.
	PokerGame.stacked = _cards("As Ah Ks Kh 2d 7c 9h Jd 3s")
	check(await _call_down(5), "a hand against the house")
	check(_round().shown and _chips("alice") == 12, "alice wins its 2 chips")
	check(_held("alice") == 102 and _open("alice") == 12, "which are tokens like any others")
	check(_place(1).chips == PokerGame.HOUSE_CHIPS, "the house starts every hand with the same")
	# A second player: the house gets up when the next hand is dealt.
	check((await _sit("bob", 20)).ok as bool and (_state_seat(2).chips as int) == 20, "bob sits")
	check(_place(1).user_id == PokerGame.HOUSE, "the house stays while its hand is read")
	check(await _until(_dealt(6)), "the next hand")
	check(not _place(1).taken(), "is without the house")
	check(_round().dealt == ([true, false, true, false, false] as Array[bool]), "alice and bob")
	check((_state_seat(1).state as int) == PokerGame.SeatState.EMPTY, "its seat is empty")
	check(_round().button == 0, "and bob, who has just sat down, is the big blind")
	check(PokerGame.leave_seat("bob").ok as bool and await _until(_paid_out), "bob gets up")
	check(_held("bob") == 85 and _open("bob") == 0, "for the 2 it cost him")
	# Alone again, alice loses everything to the house.
	PokerGame.house_plays = func(hand: PokerRound, index: int) -> int:
		return RAISE if hand.can_raise(index) else CALL
	# The button has moved on to the house, so alice is dealt first: the kings.
	PokerGame.stacked = _cards("Ks Kh As Ah 2d 7c 9h Jd 3s")
	var before := _held("alice")
	check(await _call_down(7), "the house is back for the next hand")
	check(_round().dealt[1] or _round().dealt[2], "in a seat of its own")
	check(_seat("alice").gone and _chips("alice") == 0, "alice is out of chips, and stood up")
	check(
		_held("alice") == before and _open("alice") == 0, "her chips are gone, and her bet closed"
	)
	check(await _until(func() -> bool: return _round() == null), "the table is cleared")
	for index in Poker.SEATS:
		check(not _place(index).taken(), "seat %d is empty" % index)
	for index in range(calls, _bank.calls.size()):
		check(not _bank.calls[index].contains(PokerGame.HOUSE), "the house has no account")
	for credit in _bank.credits:
		check(str(credit.user) != PokerGame.HOUSE, "and is never paid")
	PokerGame.house_sits = false
	PokerGame.house_plays = Callable()


# --- Trouble -----------------------------------------------------------------------------


func _check_trouble() -> void:
	_bank.balances = {"alice": 100, "bob": 100, "cat": 15}
	_bank.earned = {}
	# The backend cannot be reached: no seat, and nothing taken.
	_bank.down = true
	var refused := await _sit("alice", 20)
	_bank.down = false
	check(_refused(refused, Casino.UNCONFIRMED), "no answer, no seat")
	check(not _place(0).taken() and _held("alice") == 100, "and nothing taken")
	# The tokens are taken but the answer is lost: they come back.
	_bank.lose_reply = true
	refused = await _sit("alice", 20)
	_bank.lose_reply = false
	check(not (refused.ok as bool) and not _place(0).taken(), "a lost answer gives no seat")
	check(await _until(func() -> bool: return _held("alice") == 100), "and the tokens come back")
	_bank.failing_debits = 1
	check(not ((await _sit("alice", 20)).ok as bool) and _held("alice") == 100, "a refusal is one")
	# While tokens are on their way the seat is kept, and nothing else is done.
	_bank.delay = 0.1
	var slow: Array[Dictionary] = []
	(func() -> void: slow.append(await _sit("alice", 20))).call()
	await get_tree().process_frame
	check(_place(0).taken() and _place(0).busy, "the seat is alice's while she pays")
	check(_refused(await _sit("alice", 20), "already"), "she cannot sit down twice")
	var beside := await _sit("bob", 20)
	check(beside.ok as bool and (beside.seat as int) == 1, "bob is given the next seat")
	check(await _until(func() -> bool: return slow.size() == 1) and slow[0].ok as bool, "she sits")
	# Getting up while more chips are being bought waits for them.
	(func() -> void: slow.append(await PokerGame.buy_chips(11, "alice", 10))).call()
	await get_tree().process_frame
	check(PokerGame.leave_seat("alice").ok as bool and _place(0).taken(), "asked to get up")
	check(await _until(func() -> bool: return slow.size() == 2), "the chips are bought")
	_bank.delay = 0.0
	check(await _until(func() -> bool: return _held("alice") == 100), "and she is paid for all 30")
	check(_seat("alice") == null or _seat("alice").gone, "and is up")
	check(_open("alice") == 0, "with nothing left open")
	check(await _until(func() -> bool: return _seat("alice") == null), "her seat comes free")
	# A hand whose winnings cannot be paid at first: the next waits for them.
	check((await _sit("alice", 20)).ok as bool, "alice sits down again")
	var number := _number() + 1
	check(await _until(_dealt(number)), "a hand")
	var hand := _round()
	_bank.failing_credits = 3
	check(PokerGame.play(_place(hand.turn).user_id, FOLD).ok as bool and hand.over, "a fold")
	await _wait(0.07)
	check(_banking() > 0 and _number() == number, "no new hand while the last is being paid")
	check(await _until(_paid_out) and _bank.failing_credits == 0, "it is paid in the end")
	check(_open("alice") == _chips("alice") and _open("bob") == _chips("bob"), "to the chip")
	check(_held("alice") + _held("bob") + _open("alice") + _open("bob") == 200, "200 tokens")
	# Chips asked for and never confirmed are not chips, and the tokens taken
	# for them come back, though the hand that ends meanwhile settles her bet.
	_bank.lose_reply = true
	refused = await PokerGame.buy_chips(11, "alice", 10)
	_bank.lose_reply = false
	check(_refused(refused, Casino.UNCONFIRMED), "chips the bank did not confirm are refused")
	check(_open("alice") == _chips("alice") + 10, "though their tokens were taken")
	number += 1
	check(await _until(_dealt(number)), "a hand is dealt meanwhile")
	check(PokerGame.play(_place(_round().turn).user_id, FOLD).ok as bool, "and folded")
	check(await _until(_paid_out), "it is paid once the tokens are back")
	check(_open("alice") == _chips("alice") and _bets("alice") == 1, "the backend holds her chips")
	check(
		_held("alice") + _held("bob") + _open("alice") + _open("bob") == 200, "and no token is lost"
	)
	# A hand that is settled, but whose answer is lost, is asked for again
	# and changes nothing more.
	number += 1
	check(await _until(_dealt(number)), "another hand")
	_bank.lose_hand = true
	var settled := _bank.hands.size()
	check(PokerGame.play(_place(_round().turn).user_id, FOLD).ok as bool, "another fold")
	check(await _until(_paid_out) and not _bank.lose_hand, "is paid")
	check(_bank.hands.size() == settled + 1, "once, though it was asked for twice")
	check(_open("alice") == _chips("alice") and _open("bob") == _chips("bob"), "to the chip")
	check(_held("alice") + _held("bob") + _open("alice") + _open("bob") == 200, "all 200 are there")
	check(PokerGame.leave_seat("alice").ok as bool, "alice gets up")
	# A player who has left the mall is stood up and paid.
	check(await _until(func() -> bool: return _round() == null), "the table is cleared")
	PokerGame.watch_players = true
	check(await _until(func() -> bool: return _seat("bob") == null), "bob, who is not there, is up")
	PokerGame.watch_players = false
	check(await _until(_settled) and _held("alice") + _held("bob") == 200, "with his tokens")


## What happens while tokens are on their way.
func _check_races() -> void:
	_bank.balances = {"alice": 100, "bob": 5, "cat": 15}
	var slow: Array[Dictionary] = []
	# Getting up while more chips are asked for, which are then refused.
	check((await _sit("alice", 10)).ok as bool, "alice sits down")
	_bank.balances["alice"] = 5
	_bank.delay = 0.1
	(func() -> void: slow.append(await PokerGame.buy_chips(11, "alice", 10))).call()
	await get_tree().process_frame
	check(PokerGame.leave_seat("alice").ok as bool and _place(0).taken(), "asked to get up")
	check(await _until(func() -> bool: return slow.size() == 1), "the chips are answered")
	check(_refused(slow[0], "enough tokens"), "with a refusal")
	_bank.delay = 0.0
	check(await _until(func() -> bool: return _seat("alice") == null), "and she is up all the same")
	check(await _until(_settled) and _held("alice") == 15, "paid for the chips she had")
	# A seat asked for and refused: the house's player does not get up for
	# somebody who never sat down, and the game goes on.
	_bank.balances["alice"] = 100
	PokerGame.house_sits = true
	PokerGame.house_plays = func(_hand: PokerRound, _seat_index: int) -> int: return CALL
	check((await _sit("alice", 10)).ok as bool, "alice sits down with the house")
	var number := _number() + 1
	_bank.delay = 0.3
	(func() -> void: slow.append(await _sit("bob", 10))).call()
	_bank.delay = 0.0
	check(await _until(_dealt(number)) and slow.size() == 1, "a hand is dealt while bob pays")
	check(_place(1).user_id == PokerGame.HOUSE and _round().dealt[1], "with the house in it")
	check(_place(2).user_id == "bob" and not _round().dealt[2], "and bob's seat kept for him")
	check(await _until(func() -> bool: return slow.size() == 2), "bob is answered")
	check(_refused(slow[1], "enough tokens") and not _place(2).taken(), "and has no seat")
	check(await _call_down(number) and await _until(_dealt(number + 1)), "the game goes on")
	check(PokerGame.leave_seat("alice").ok as bool and await _until(_settled), "alice gets up")
	check(await _until(func() -> bool: return _round() == null), "and the table is cleared")
	PokerGame.house_sits = false
	PokerGame.house_plays = Callable()


## A player who gets up with all their chips in the pot, and chips the bank
## will not pay for.
func _check_all_in() -> void:
	_bank.balances = {"alice": 100, "bob": 100, "cat": 100}
	# Alice will have the button, so bob is dealt first: the aces.
	PokerGame.set("_button", Poker.SEATS - 1)
	await _sit("alice", 40)
	_bank.delay = 0.05
	(func() -> void: await _sit("bob", 10)).call()
	(func() -> void: await _sit("cat", 40)).call()
	_bank.delay = 0.0
	var number := _number() + 1
	PokerGame.stacked = _cards("As Ah Ks Kh Qs Qh 2d 7c 9h Jd 3s")
	check(await _until(_dealt(number)) and _round().dealt[2], "three are dealt a hand")
	var hand := _round()
	check(hand.button == 0 and hand.hole[1] == _cards("As Ah"), "bob has the aces")
	check(_play("r r r c c") and hand.street == Poker.Street.FLOP, "the betting is capped")
	check(_play("r c c") and hand.stacks[1] == 0, "bob's last chips go in on the flop")
	check(not hand.over and hand.turn != 1, "and the others play on")
	# He gets up: there is nothing left for him to decide, so his hand is
	# not folded, and he is paid what it wins.
	check(PokerGame.leave_seat("bob").ok as bool and hand.live(1), "bob gets up: his hand stays")
	check(PokerGame.leave_seat("bob").ok as bool and hand.live(1), "however often he asks")
	check(_play("c c c c") and hand.over, "it is checked down")
	check(await _until(_paid_out), "and paid")
	check(_seat("bob").gone and _open("bob") == 0, "bob is up")
	check(_held("bob") == 119, "with the 30 in the pot, less 1 kept")
	check(_chips("alice") == 30 and _chips("cat") == 30, "which the others lost")
	# Chips the bank will not pay for (it holds all it can for her): she is
	# up, and what she bought in with stays open, to be given back when the
	# game server next starts.
	check(await _until(_dealt(number + 1)), "the two play on")
	_bank.refuse_for = "alice"
	var before := _held("alice")
	var chips := _open("alice")
	check(PokerGame.leave_seat("alice").ok as bool and await _until(_paid_out), "alice gets up")
	check(_held("alice") == before and _open("alice") == chips, "unpaid, her bet is still open")
	check(_seat("alice") == null or _seat("alice").gone, "and she is up")
	check(_open("cat") == _chips("cat"), "cat's chips are settled without her")
	_bank.refuse_for = ""
	check(await _until(func() -> bool: return _round() == null), "the table is cleared")
	check(PokerGame.leave_seat("cat").ok as bool, "cat gets up")
	check(await _until(func() -> bool: return _banking() == 0 and _open("cat") == 0), "and is paid")
	# (The big blind she left in the pot comes back with her buy-in, and cat
	# won it too: what a bank that refuses costs.)
	await _bank.refund_older_runs("f".repeat(16), false)
	check(_held("alice") + _held("bob") + _held("cat") == 301, "her tokens come back at a restart")
	check(await _until(func() -> bool: return _seat("cat") == null), "and the table is empty")


# --- Every token -------------------------------------------------------------------------


## Three players, two hundred hands, every move by chance. After each hand
## the backend holds exactly the chips each player has, and at the end the
## tokens there were are all there, less what the house kept. What counts as
## earned is the most each player was ever up on the day, not every hand's
## win added up.
func _check_books() -> void:
	_bank.balances = {"alice": 5000, "bob": 5000, "cat": 5000}
	_bank.earned = {}
	_bank.credits.clear()
	# A new day for the table as well: the earlier checks' winnings are gone.
	PokerGame.set("_tally", PokerTally.new())
	PokerGame.pause_ms = 1
	var dice := RandomNumberGenerator.new()
	dice.seed = 8675309
	var rake := 0
	var hands := 0
	var shown := 0
	var busted := 0
	# The most each player has been up, tokens and chips together.
	var best: Dictionary[String, int] = {"alice": 0, "bob": 0, "cat": 0}
	var deadline := Time.get_ticks_msec() + 60000
	var last := _number()
	while hands < 200 and Time.get_ticks_msec() < deadline:
		for user_id: String in _users:
			if _seat(user_id) == null:
				busted += 1
				check((await _sit(user_id, 20)).ok as bool, "%s sits down" % user_id)
		var hand := _round()
		if hand == null or hand.over or _number() == last:
			await get_tree().process_frame
			continue
		last = _number()
		while not hand.over:
			var luck := dice.randf()
			var action := RAISE if luck < 0.3 else (FOLD if luck < 0.4 else CALL)
			var mover := _place(hand.turn).user_id
			if not (PokerGame.play(mover, action).ok as bool):
				check(PokerGame.play(mover, CALL).ok as bool, "a call is always allowed")
		hands += 1
		rake += hand.rake
		shown += 1 if hand.shown else 0
		if not await _until(_paid_out):
			check(false, "hand %d was not paid" % hands)
			break
		var all := 0
		for user_id: String in _users:
			var place := _seat(user_id)
			var chips := place.chips if place != null and not place.gone else 0
			check(
				_open(user_id) == chips, "hand %d: the backend holds %s's chips" % [hands, user_id]
			)
			check(_bets(user_id) <= 1, "as one bet")
			all += _held(user_id) + chips
			best[user_id] = maxi(best[user_id], _held(user_id) + chips - 5000)
		check(all == 15000 - rake, "hand %d: every token is somewhere" % hands)
	check(hands == 200, "200 hands were played: %d" % hands)
	check(
		shown > 40 and rake > 20 and busted > 3, "of every sort: %d shown, %d kept" % [shown, rake]
	)
	# One more hand may have been dealt by now. It is played out and counted,
	# rather than left to the players getting up (which would fold it, and
	# give the blinds to whoever was left), and is the last.
	PokerGame.pause_ms = 60000
	await _until(func() -> bool: return _number() != last and not _round().over, 1.0)
	var tail := _round()
	if tail != null and not tail.over and _number() != last:
		while not tail.over:
			PokerGame.play(_place(tail.turn).user_id, CALL)
		rake += tail.rake
		check(await _until(_paid_out), "the last hand is paid")
		for user_id: String in _users:
			var place := _seat(user_id)
			var chips := place.chips if place != null and not place.gone else 0
			best[user_id] = maxi(best[user_id], _held(user_id) + chips - 5000)
	for user_id: String in _users:
		PokerGame.leave_seat(user_id)
	check(await _until(_settled), "everyone gets up, and is paid")
	PokerGame.pause_ms = 30
	PokerGame.set("_next_at", 1)
	check(_held("alice") + _held("bob") + _held("cat") == 15000 - rake, "what there was, less rake")
	for user_id: String in _users:
		best[user_id] = maxi(best[user_id], _held(user_id) - 5000)
		check(
			(_bank.earned.get(user_id, 0) as int) == best[user_id],
			(
				"%s earned the most they were up: %d, not %d"
				% [user_id, best[user_id], _bank.earned.get(user_id, 0) as int]
			)
		)
	var keys: Dictionary[String, bool] = {}
	for credit in _bank.credits:
		keys[str(credit.key)] = true
	check(keys.size() == _bank.credits.size(), "every payment has its own ID")
	check(await _until(func() -> bool: return _round() == null), "the table is cleared")
	PokerGame.pause_ms = 30


# --- A server that stops -----------------------------------------------------------------


## If the game server stops, the backend refunds the bets left open: each
## player has what they held after the last hand that finished.
## A move meant for a turn that has passed (its time ran out, and the play
## came round to the player again) is not taken for the turn that is on now.
func _check_late_moves() -> void:
	_bank.balances = {"alice": 100, "bob": 100, "cat": 15}
	await _sit("alice", 20)
	await _sit("bob", 20)
	var number := _number() + 1
	check(await _until(_dealt(number)), "a hand for late moves")
	var hand := _round()
	var first := _place(hand.turn).user_id
	var seen := PokerGame.public_state()
	check((seen.moves as int) == 0 and (seen.hand as int) == number, "the table says which turn")
	check(
		(PokerGame.checked_state(seen).get("moves", -1) as int) == 0,
		"and a client keeps it to send with a move"
	)
	check(PokerGame.play(first, CALL, number, 0).ok as bool, "a move for the turn that is on")
	var second := _place(hand.turn).user_id
	check(
		_refused(PokerGame.play(second, RAISE, number, 0), "That turn is over"),
		"one for a turn that has passed is refused"
	)
	check(
		_refused(PokerGame.play(second, RAISE, number - 1, 1), "That turn is over"),
		"as is one from the last hand"
	)
	check(hand.moves == 1 and hand.street == Poker.Street.PREFLOP, "and changes nothing")
	check(PokerGame.play(second, CALL, number, 1).ok as bool, "the right turn is taken")
	check(PokerGame.play(_place(hand.turn).user_id, FOLD).ok as bool, "as is a move sent without")
	check(await _until(_paid_out), "the hand is paid")
	check(PokerGame.leave_seat("alice").ok as bool and PokerGame.leave_seat("bob").ok as bool, "up")
	check(await _until(func() -> bool: return _settled() and _round() == null), "table cleared")
	check(_held("alice") + _held("bob") == 200, "no token is lost")


## The server stops at any moment from the end of a hand on: what the backend
## holds open is everyone's chips from before the hand or everyone's from
## after it, so refunding them makes and loses nothing. So it is while a hand
## goes on that somebody has got up from.
func _check_one_hand() -> void:
	_bank.balances = {"alice": 100, "bob": 100, "cat": 100}
	await _three_play()
	# Bob, who has put in 6, gets up: he is paid for the rest at once.
	check(PokerGame.leave_seat("bob").ok as bool and not _round().over, "bob gets up: they go on")
	check(await _until(func() -> bool: return _banking() == 0), "and is paid")
	check(_held("bob") == 94 and _open("bob") == 6, "for 14, while his 6 in the pot stay open")
	check(_refunded() == [100, 100, 100], "a stop now gives everyone what they came with")
	_bank.hands.clear()
	_bank.delay = 0.1
	check(_play("f") and _round().over, "alice folds, and cat has won")
	_bank.delay = 0.0
	check(_refunded() == [100, 100, 100], "a stop before the hand is settled: the same")
	check(await _until(_paid_out), "it is settled")
	check(_bank.hands.size() == 1 and _bank.hands[0].size() == 3, "all three in one request")
	check(_refunded() == [96, 94, 110], "and a stop now gives everyone what they have")
	check(_open("bob") == 0, "bob's 6 are gone")
	await _all_leave()
	# Again, with the backend out of reach from before bob gets up until
	# after the hand: he is paid first, and then the hand is settled.
	await _three_play()
	_bank.down = true
	check(PokerGame.leave_seat("bob").ok as bool and _play("f") and _round().over, "a second hand")
	await _wait(0.1)
	check(_refunded() == [96, 94, 110], "nothing is settled, for anyone")
	_bank.hands.clear()
	_bank.down = false
	check(await _until(_paid_out), "it is settled in the end")
	check(_bank.hands.size() == 2 and _bank.hands[1].size() == 3, "bob, and then the hand")
	check(_refunded() == [92, 88, 120], "to the chip")
	await _all_leave()
	check(_refunded() == [92, 88, 120], "300 tokens in all")


## Alice, bob and cat sit down with 20 each, and bet 4, 6 and 8 before the
## flop: it is alice's move.
func _three_play() -> void:
	PokerGame.set("_button", Poker.SEATS - 1)
	await _sit("alice", 20)
	_bank.delay = 0.05
	(func() -> void: await _sit("bob", 20)).call()
	(func() -> void: await _sit("cat", 20)).call()
	_bank.delay = 0.0
	check(await _until(_dealt(_number() + 1)) and _round().dealt[2], "three are dealt a hand")
	check(_play("r r r") and _round().turn == 0, "and bet")


func _all_leave() -> void:
	for user_id: String in _users:
		PokerGame.leave_seat(user_id)
	check(await _until(func() -> bool: return _settled() and _round() == null), "table cleared")


## What alice, bob and cat would have if the server stopped now and the next
## one refunded every bet left open.
func _refunded() -> Array[int]:
	var all: Array[int] = []
	for user_id: String in _users:
		all.append(_held(user_id) + _open(user_id))
	return all


func _check_stopped() -> void:
	_bank.balances = {"alice": 100, "bob": 100, "cat": 15}
	await _sit("alice", 20)
	await _sit("bob", 20)
	var number := _number() + 1
	PokerGame.stacked = _cards("As Ah Ks Kh 2d 7c 9h Jd 3s")
	check(await _until(_dealt(number)) and _play("r r r c c c c c c c"), "a hand to the end")
	check(await _until(_paid_out), "is paid")
	var alice := _chips("alice")
	var bob := _chips("bob")
	check(
		alice + bob == 40 and alice != bob, "the chips have changed hands: %d and %d" % [alice, bob]
	)
	# Half way through the next, with bets on the table, the server stops.
	check(await _until(_dealt(number + 1)) and _play("r r"), "and a second hand is under way")
	await _bank.refund_older_runs("f".repeat(16), false)
	check(_held("alice") == 80 + alice, "alice has what she had after the first hand")
	check(_held("bob") == 80 + bob, "and so has bob: the unfinished hand does not count")


# --- What the backend is sent ------------------------------------------------------------


## The one request a hand is settled with (Tokens.settle_hand), to a stand-in
## for the backend that does not answer the first time it is asked.
func _check_request() -> void:
	var base_url := Api.base_url
	var server := TCPServer.new()
	check(server.listen(0, "127.0.0.1") == OK, "the stand-in backend starts")
	Api.base_url = "http://127.0.0.1:%d" % server.get_local_port()
	Tokens.retry_seconds = 0.05
	var seats: Array[Dictionary] = [
		{"playerId": "alice", "round": "r1", "amount": 28, "earned": 8, "chips": 28},
		{"playerId": "bob", "round": "r2", "amount": 0, "earned": 0, "chips": 0},
	]
	seats[0]["newRound"] = "r3"
	var results: Array[Dictionary] = []
	(func() -> void: results.append(await Tokens.settle_hand("hand-1", seats))).call()
	var calling := Tokens.get("_calling") as Dictionary
	check(calling.has("alice") and calling.has("bob"), "their other calls wait for it")
	var sent: Array[String] = []
	for reply: String in ["503 Service Unavailable", "200 OK"]:
		check(await _until(server.is_connection_available), "the backend is asked")
		var connection := server.take_connection()
		var received := ""
		while not received.ends_with("}") and connection.poll() == OK:
			if connection.get_available_bytes() > 0:
				received += connection.get_utf8_string(connection.get_available_bytes())
			await get_tree().process_frame
		sent.append(received)
		var answer := '{"players":[{"playerId":"alice","balance":9,"lifetimeEarned":9}]}'
		var head := "HTTP/1.1 %s\r\nContent-Type: application/json\r\n" % reply
		head += "Content-Length: %d\r\nConnection: close\r\n\r\n" % answer.length()
		connection.put_data((head + answer).to_utf8_buffer())
		await _wait(0.1)
		connection.disconnect_from_host()
	check(await _until(func() -> bool: return results.size() == 1), "and answers")
	check(results[0].ok as bool and calling.is_empty(), "the hand is settled")
	check(sent[0].begins_with("POST /api/market/server/casino-hand "), "by the hand's own request")
	var body := sent[0].get_slice("\r\n\r\n", 1)
	check(sent[1].get_slice("\r\n\r\n", 1) == body, "asked again as it was")
	check(body.contains('"requestId":"hand-1"'), "under its ID")
	check(body.contains('"amount":28,') and body.contains('"newRound":"r3"'), "to the chip")
	server.stop()
	Api.base_url = base_url
