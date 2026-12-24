extends Node
## The poker table, played for tokens: limit Texas hold'em between the
## players sitting at it (Poker has the rules, PokerRound plays a hand).
##
## Everything that matters happens on the game server, as for the rest of the
## casino (casino.gd, whose rules about money hold here too). A client only
## asks to sit down, to add chips, to make a move and to get up; the server
## shuffles the pack and is never told a card. A player's own two cards go to
## that player alone, and the others' are sent to nobody until they are shown
## at the end of a hand.
##
## Chips. A player buys chips with tokens to sit down, plays with those
## chips, and is paid a token for every chip they get up with. At this table
## tokens do pass from one player to another: what one wins the others lost.
##
## Winnings count towards a player's lifetime total only as far as they take
## the player's poker for the day (tokens paid for chips less tokens paid for
## them) past its best so far. Chips passed back and forth between friends,
## hand after hand or sitting after sitting, therefore count once at most.
##
## On the backend a player's chips are an open bet, like any other bet in
## the casino. After every hand each player whose chips changed is paid for
## the chips they now have and buys the same chips again, all of them in one
## request that is done as a whole or not at all (PokerBill), so the backend
## always knows what each player held as of the last finished hand. If the
## game server stops, the bets left open are refunded when it next starts:
## everyone gets back the chips they had after that hand, and the hand that
## was being played does not count.
##
## One player alone at the table is joined by the house's own player
## (PokerHouse), so there is always a game. It plays with the house's chips
## and leaves when a second player sits down.
##
## Whoever sits down starts as the big blind (PokerRound.line_up), so that nobody
## saves the blinds by getting up before them and sitting down again after.
##
## A player who does not move for `turn_ms` checks if they can and folds if
## they cannot, so a hand always ends. One who lets that happen `idle_limit`
## times running or `slow_limit` times in their last ten turns, who walks away
## from the table or who leaves the mall is stood up and paid for their chips.

## Client: the table changed (see `table`, `seat`, `hole`).
signal changed
## Client: the answer to this player's own request. {"ok", "message"}.
signal answered(reply: Dictionary)
## Client: something the table tells this player unasked, such as why they
## were stood up.
signal told(message: String)

## How a seat stands in what the server tells clients.
enum SeatState { EMPTY, WAITING, PLAYING, FOLDED }

const CasinoPeers := preload("res://scripts/casino/casino_peers.gd")
const PokerBill := preload("res://scripts/casino/poker_bill.gd")
const Seat := preload("res://scripts/casino/poker_seat.gd")

# A player must stand this close to the middle of the table to sit at it.
const REACH := 4.5
## The house's player, where a seat has an account.
const HOUSE := "house"
const HOUSE_NAME := "House"
const NOT_PAID := "You stood up, but your chips could not be paid for just now."
# What the house's player has in front of it at the start of every hand:
# more than a hand can cost.
const HOUSE_CHIPS := 400
const NAME_LENGTH := 16
const RESULTS := 6
## Names that read as somebody else in a sentence (see `called`).
const TAKEN_NAMES: Array[String] = ["you", "house", "the house"]

## Server only. How long a player has for a move, how long a finished hand
## stays on the table before the next is dealt, and how long the house's
## player takes over a move, in milliseconds.
var turn_ms := 30000
var pause_ms := 6000
var house_ms := 1500
## Server only. For how long before a hand is dealt no chips are sold, in
## milliseconds: the deal waits for a purchase that is under way.
var closing_ms := 500
## Server only. Turns a player may let run out before they are stood up: this
## many in a row, or this many of their last ten.
var idle_limit := 2
var slow_limit := 3
## Server only. Whether the house's player sits in with a player who is
## alone.
var house_sits := true
## Server only. Whether players who walk away or leave the mall are stood
## up. Tests, whose players are not really in the mall, turn it off.
var watch_players := true
## Server only, for tests: the cards of the next hand, in place of a shuffled
## pack (see PokerRound), and what the house's player does in place of its
## own judgement: (hand: PokerRound, seat: int) -> Poker.Action.
var stacked := PackedInt32Array()
var house_plays := Callable()

## Client: the table as the server last described it, or empty before it
## has.
##
##   "seats"    Poker.SEATS of them, each {"name", "chips" (what they have
##              left to bet with), "state" (SeatState), "bet" (what they have
##              put in this betting round), "cards" (their two cards once
##              they are shown, else empty), "house" (it is the house's
##              player), "waits" (they are dealt in once the big blind
##              reaches them)}
##   "button"   the seat with the dealer button, or -1
##   "street"   Poker.Street
##   "board"    PackedInt32Array: the cards face up on the table
##   "pot"      everything put in this hand
##   "turn"     the seat whose move it is, or -1
##   "call"     what that seat must put in to stay in (0: it can check)
##   "raise"    what its bet would be after a bet or raise, or 0 if it
##              cannot make one
##   "over"     the hand is finished, and then "results" says how the pots
##              went (see PokerRound.results) and "rake" what the house kept
##   "hand"     which hand this is, counted from when the server started
##   "moves"    moves made so far in it (see PokerRound.moves)
var table: Dictionary = {}
## Client: this player's seat, or -1 if they are not sitting; and their own
## two cards, if they were dealt in.
var seat := -1
var hole := PackedInt32Array()
## Client: when the player whose turn it is runs out of time, in this
## client's Time.get_ticks_msec(). 0 when it is nobody's turn.
var turn_ends := 0

# Server only from here on.
var _serving := false
var _house := PokerHouse.new()
var _seats: Array[Seat] = []
# The hand on the table: being played, or finished and still to be read.
var _round: PokerRound
var _button := -1
var _hand := 0
# When the seat whose turn it is has had its time.
var _deadline := 0
# When the next hand is dealt; 0 while the table waits for players.
var _next_at := 0
# Payments under way that the next hand waits for.
var _banking := 0
# What the hand just finished came to for each player.
var _bills: Array[PokerBill] = []
# Accounts whose first chips are being bought.
var _sitting: Dictionary[String, bool] = {}
# Tokens for chips that were refused, which the backend took after all and
# would not give back, by the round they are open on: paid back with it.
var _kept: Dictionary[String, int] = {}
# What each account's poker has come to today, for its lifetime total.
var _tally := PokerTally.new()
var _watched := 0


func _ready() -> void:
	set_process(false)
	for index in Poker.SEATS:
		_seats.append(Seat.new())
	if Server.is_dedicated():
		Server.player_entered.connect(_player_entered)
		serve()
	else:
		Server.entered_world.connect(_forget)
		Api.account_changed.connect(_forget)


# --- Client ----------------------------------------------------------------------


## Asks the server for a seat, buying `buy_in` tokens' worth of chips. The
## answer arrives as `answered`, and the table as `changed`.
func sit(buy_in: int) -> void:
	if _asking():
		_sit.rpc_id(1, buy_in)


## Asks the server for `amount` more tokens' worth of chips.
func add_chips(amount: int) -> void:
	if _asking():
		_buy.rpc_id(1, amount)


## Asks the server to do `action` (Poker.Action) for this player's turn: the
## turn the table last showed, which the server checks is still on.
func act(action: int) -> void:
	if _asking():
		_act.rpc_id(1, action, table.get("hand", -1), table.get("moves", -1))


## Tells the server this player is getting up from the table. A hand they
## are in is folded, and they are paid for their chips.
func leave() -> void:
	if _asking():
		_leave.rpc_id(1)


## Client: whether this player is sitting at the table.
func seated() -> bool:
	return seat != -1


## Client: whether it is this player's turn.
func my_turn() -> bool:
	return seated() and (table.get("turn", -1) as int) == seat


## Client: milliseconds until the turn runs out.
func turn_left() -> int:
	return maxi(turn_ends - Time.get_ticks_msec(), 0) if turn_ends > 0 else 0


func _asking() -> bool:
	# Not in the tree while the game is closing, when a prompt may still ask.
	return is_inside_tree() and multiplayer.has_multiplayer_peer() and not multiplayer.is_server()


func _forget() -> void:
	table = {}
	seat = -1
	hole = PackedInt32Array()
	turn_ends = 0
	changed.emit()


## The table as the server has it, and this player's place at it.
## Everything in it is checked before it is shown.
@rpc("authority", "reliable")
func _state(state: Dictionary) -> void:
	var checked := checked_state(state)
	if checked.is_empty():
		_forget()
		return
	var finished := (checked.over as bool) and not (table.get("over", false) as bool)
	table = checked
	seat = clampi(Casino.whole(state.get("you")), -1, Poker.SEATS - 1)
	hole = Cards.hand(state.get("hole"), Poker.HOLE)
	var left := Casino.whole(state.get("left"), 0)
	turn_ends = Time.get_ticks_msec() + left if left > 0 else 0
	changed.emit()
	if finished and seated() and hole.size() == Poker.HOLE:
		# Said in the chat box as well: the player may not be watching.
		Chat.notice("Poker: " + result_text(table, seat))


## What the server sent, made safe to show (see `table`): empty if it is not
## a table.
static func checked_state(state: Dictionary) -> Dictionary:
	var sent: Array = state.get("seats", []) if state.get("seats") is Array else []
	var board := Cards.hand(state.get("board"), Poker.BOARD)
	if sent.size() != Poker.SEATS or board.size() in [1, 2]:
		return {}
	var you := Casino.whole(state.get("you"))
	var seen := board.duplicate()
	var seats: Array[Dictionary] = []
	for entry: Variant in sent:
		var place: Dictionary = entry if entry is Dictionary else {}
		var cards := Cards.hand(place.get("cards"), Poker.HOLE)
		if cards.size() == 1:
			return {}
		# This player's own cards are counted once, below.
		if seats.size() != you:
			seen.append_array(cards)
		seats.append(
			{
				"name": str(place.get("name", "")).left(NAME_LENGTH),
				"chips": maxi(Casino.whole(place.get("chips"), 0), 0),
				"state": clampi(Casino.whole(place.get("state"), 0), 0, SeatState.FOLDED),
				"bet": maxi(Casino.whole(place.get("bet"), 0), 0),
				"cards": cards,
				"house": place.get("house") is bool and (place.house as bool),
				"waits": place.get("waits") is bool and (place.waits as bool)
			}
		)
	var own := Cards.hand(state.get("hole"), Poker.HOLE)
	seen.append_array(own)
	# All from one pack, and nobody shown cards that are not theirs.
	var shown := own
	if you >= 0 and you < Poker.SEATS:
		shown = seats[you].cards as PackedInt32Array
	if not Poker.distinct(seen) or (not shown.is_empty() and shown != own):
		return {}
	var results: Array[Dictionary] = []
	var listed: Array = state.get("results", []) if state.get("results") is Array else []
	for entry: Variant in listed.slice(0, RESULTS):
		var result: Dictionary = entry if entry is Dictionary else {}
		var winners := PackedInt32Array()
		if result.get("seats") is PackedInt32Array:
			for winner: int in result.seats as PackedInt32Array:
				if winner >= 0 and winner < Poker.SEATS:
					winners.append(winner)
		results.append(
			{
				"amount": maxi(Casino.whole(result.get("amount"), 0), 0),
				"seats": winners,
				"score":
				clampi(Casino.whole(result.get("score"), 0), 0, (Poker.NAMES.size() << 20) - 1)
			}
		)
	return {
		"seats": seats,
		"button": clampi(Casino.whole(state.get("button")), -1, Poker.SEATS - 1),
		"street": clampi(Casino.whole(state.get("street"), 0), 0, Poker.Street.SHOWDOWN),
		"board": board,
		"pot": maxi(Casino.whole(state.get("pot"), 0), 0),
		"turn": clampi(Casino.whole(state.get("turn")), -1, Poker.SEATS - 1),
		"call": maxi(Casino.whole(state.get("call"), 0), 0),
		"raise": maxi(Casino.whole(state.get("raise"), 0), 0),
		"over": state.get("over") is bool and (state.over as bool),
		"rake": maxi(Casino.whole(state.get("rake"), 0), 0),
		"results": results,
		"hand": maxi(Casino.whole(state.get("hand"), 0), 0),
		"moves": maxi(Casino.whole(state.get("moves"), 0), 0)
	}


@rpc("authority", "reliable")
func _reply(reply: Dictionary) -> void:
	answered.emit(reply)


@rpc("authority", "reliable")
func _tell(message: String) -> void:
	message = message.left(200)
	told.emit(message)
	Chat.notice("Poker: " + message)


## What the player at seat `index` is called in a sentence said to the one at
## seat `you`. Members choose their own names, so one that would read as the
## reader or as the house's player is put in quotation marks.
static func called(seats: Array, index: int, you: int) -> String:
	var place: Dictionary = seats[index]
	if index == you:
		return "You"
	if place.get("house", false) as bool:
		return "The house"
	var player := str(place.name)
	return '"%s"' % player if player.strip_edges().to_lower() in TAKEN_NAMES else player


## How a finished hand went, in a sentence: "You win 14 with two pair."
## `you` is the seat of the player it is said to, or -1.
static func result_text(state: Dictionary, you: int) -> String:
	var seats: Array = state.get("seats", [])
	var lines := PackedStringArray()
	for result: Dictionary in state.get("results", []) as Array:
		var names := PackedStringArray()
		var winners: PackedInt32Array = result.seats
		for winner in winners:
			names.append(called(seats, winner, you))
		if names.is_empty():
			continue
		var verb := "share"
		if names.size() == 1:
			verb = "win" if winners[0] == you else "wins"
		var line := "%s %s %d" % [" and ".join(names), verb, result.amount as int]
		if (result.score as int) > 0:
			line += " with " + Poker.kind_name(result.score as int)
		lines.append(line + ".")
	return " ".join(lines) if not lines.is_empty() else "The hand is over."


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
	if watch_players and now - _watched >= 1000:
		_watched = now
		_watch()
	if _playing():
		if now >= _deadline:
			_time_up()
	elif (
		_next_at > 0
		and now >= _next_at
		and _banking == 0
		and not _seats.any(func(place: Seat) -> bool: return place.adds_chips())
		and Casino.is_open()
	):
		_deal()


func _table() -> Node3D:
	return get_tree().get_first_node_in_group("poker_table") as Node3D


## Whether a hand is being played.
func _playing() -> bool:
	return _round != null and not _round.over


## The seat an account is sitting at, or -1.
func _seat_of(user_id: String) -> int:
	for index in _seats.size():
		if _seats[index].user_id == user_id and not _seats[index].gone:
			return index
	return -1


@rpc("any_peer", "reliable")
func _sit(buy_in: Variant = null) -> void:
	_answer(
		func(id: int) -> Dictionary:
			return await take_seat(
				id, Server.user_of(id), str(Server.speaker(id).name), Casino.whole(buy_in)
			)
	)


@rpc("any_peer", "reliable")
func _buy(amount: Variant = null) -> void:
	_answer(
		func(id: int) -> Dictionary:
			return await buy_chips(id, Server.user_of(id), Casino.whole(amount))
	)


## `hand` and `moves`: the turn the client meant (see `act`). A client from
## before they were sent leaves them out, and is not checked.
@rpc("any_peer", "reliable")
func _act(action: Variant = null, hand: Variant = null, moves: Variant = null) -> void:
	_answer(
		func(id: int) -> Dictionary:
			return play(
				Server.user_of(id), Casino.whole(action), Casino.whole(hand), Casino.whole(moves)
			)
	)


@rpc("any_peer", "reliable")
func _leave() -> void:
	_answer(func(id: int) -> Dictionary: return leave_seat(Server.user_of(id)), false)


## Answers a request from a client who is not asking too fast and, unless
## `at_table` is false, is standing at the table. `request` does the work,
## given their connection.
func _answer(request: Callable, at_table: bool = true) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not at_table:
		# Getting up: always heard, even while the player's session is being
		# checked again (it only pays them for their chips), or a player
		# whose prompt has closed would be left sitting at the table.
		if CasinoPeers.present(id):
			_reply.rpc_id(id, await request.call(id) as Dictionary)
		return
	if not CasinoPeers.hears(id, func(answer: Dictionary) -> void: _reply.rpc_id(id, answer)):
		return
	var reply := Casino.refusal(Casino.TOO_FAST)
	if Casino.allowed(id):
		if Casino.near(id, _table(), REACH):
			reply = await request.call(id)
		else:
			reply = Casino.refusal("Walk up to the poker table to play.")
	if CasinoPeers.present(id):
		_reply.rpc_id(id, reply)


## Server only. Sits the player on connection `id` (account `user_id`,
## called `player` at the table) down with `buy_in` tokens' worth of chips.
## Returns {"ok": false, "message"} if that is refused and {"ok": true,
## "seat"} otherwise. They are dealt in as PokerRound.line_up says.
func take_seat(id: int, user_id: String, player: String, buy_in: int) -> Dictionary:
	var index := _free_seat()
	var objection := _no_seat(user_id, buy_in, index)
	if not objection.is_empty():
		return Casino.refusal(objection)
	# The seat is theirs while their tokens are taken, so that nobody else
	# is given it meanwhile.
	var place := _seats[index]
	place.user_id = user_id
	place.peer = id
	# An invisible character would get a name past `called`.
	var shown := ChatFilter.clean(player, NAME_LENGTH)
	place.name = shown if not shown.is_empty() else "Player"
	place.busy = true
	_sitting[user_id] = true
	var refused := await _buy_for(place, id, buy_in)
	_sitting.erase(user_id)
	place.busy = false
	if not refused.is_empty():
		_drop_round(place.round_id)
		place.clear()
		_seats_changed()
		return refused
	place.chips = buy_in
	if not _left(place):
		_seats_changed()
	return {"ok": true, "seat": index}


## Why an account cannot be given seat `index` (-1: there is none free) for
## `buy_in` tokens; "" if it can.
func _no_seat(user_id: String, buy_in: int, index: int) -> String:
	if not Casino.is_open():
		return Casino.NOT_OPEN
	if buy_in not in Poker.BUY_INS:
		return "Buy in for 10, 20 or 40 tokens."
	if user_id.is_empty() or user_id == HOUSE:
		return "Sign in to play."
	if _sitting.has(user_id) or _seat_of(user_id) != -1:
		return "You are already at the table."
	if _holds_seat(user_id):
		return "Wait for the next hand to sit down again."
	return "The table is full. A seat will come free." if index == -1 else ""


## Server only. Sells the seated player `amount` more tokens' worth of
## chips, between hands.
func buy_chips(id: int, user_id: String, amount: int) -> Dictionary:
	var index := _seat_of(user_id)
	var objection := _no_chips(index, amount)
	if not objection.is_empty():
		return Casino.refusal(objection)
	var place := _seats[index]
	place.busy = true
	var refused := await _buy_for(place, id, amount)
	place.busy = false
	if not refused.is_empty():
		if not _left(place):
			_seats_changed()
		return refused
	place.chips += amount
	if not _left(place):
		_seats_changed()
	return {"ok": true}


# Each check that fails ends the request there.
# gdlint: disable=max-returns
## Why the player at seat `index` (-1: not sitting) cannot be sold `amount`
## more tokens' worth of chips; "" if they can.
func _no_chips(index: int, amount: int) -> String:
	if index == -1:
		return "Sit down first."
	if amount not in Poker.BUY_INS:
		return "Chips come in 10, 20 or 40 tokens' worth."
	if _seats[index].busy:
		return "Wait a moment."
	if _playing() and _round.dealt[index]:
		return "Wait until the hand is over."
	if _next_at > 0 and Time.get_ticks_msec() >= _next_at - closing_ms:
		return "The next hand is about to be dealt. Add chips after it."
	if _seats[index].chips >= (Poker.BUY_INS.max() as int):
		return "You have plenty of chips already."
	return ""


## Server only. Does `action` (Poker.Action) for the seated player, if it is
## their turn. With `hand` (0 or more), only if it is still the turn they
## saw: hand number `hand` with `moves` made in it.
func play(user_id: String, action: int, hand: int = -1, moves: int = -1) -> Dictionary:
	var index := _seat_of(user_id)
	if index == -1:
		return Casino.refusal("Sit down to play.")
	if not _playing() or _round.turn != index:
		return Casino.refusal("It is not your turn.")
	if hand >= 0 and (hand != _hand or moves != _round.moves):
		# Their time for the move they meant ran out, and the play has come
		# round to them again since.
		return Casino.refusal("That turn is over. Look at the table and move again.")
	if action not in [Poker.Action.FOLD, Poker.Action.CALL, Poker.Action.RAISE]:
		return Casino.refusal("There is no such move.")
	if not _round.act(index, action):
		return Casino.refusal("You cannot raise now.")
	_seats[index].turn_ended(false)
	_moved()
	return {"ok": true}


## Server only. The seated player gets up: a hand they are in is folded, and
## they are paid for their chips.
func leave_seat(user_id: String) -> Dictionary:
	var index := _seat_of(user_id)
	if index == -1:
		return Casino.refusal("You are not at the table.")
	if _seats[index].busy:
		# Their tokens are on the way: they get up as soon as that is done.
		_seats[index].leaving = true
	else:
		_stand(index)
	return {"ok": true}


## Stands a player up who asked to leave while their tokens were being taken
## or paid. Returns whether they had.
func _left(place: Seat) -> bool:
	if not place.leaving:
		return false
	place.leaving = false
	_stand(_seats.find(place))
	return true


func _holds_seat(user_id: String) -> bool:
	for place in _seats:
		if place.user_id == user_id:
			return true
	return false


func _free_seat() -> int:
	for index in _seats.size():
		if not _seats[index].taken():
			return index
	return -1


## Takes `amount` tokens for chips at a seat. Returns nothing if they were
## taken, and otherwise the refusal to send.
func _buy_for(place: Seat, id: int, amount: int) -> Dictionary:
	if place.round_id.is_empty():
		place.round_id = Casino.round_name("poker")
	# A new ID each time it is asked: one that was not confirmed is called
	# off, and asking again under its ID would take nothing.
	var bet_id := "chips-" + Api.request_id()
	var user_id := place.user_id
	var taken: Dictionary = await Casino.bank.call(
		&"debit", id, amount, "casino_bet", bet_id, place.round_id
	)
	if taken.ok as bool:
		_tally.spent(user_id, amount, _open_chips())
		place.banked += amount
		return {}
	if Tokens.unconfirmed(taken):
		var round_id := place.round_id
		var kept_after_all := func(kept: bool) -> void:
			if kept:
				_kept[round_id] = (_kept.get(round_id, 0) as int) + amount
		Casino.void_later(user_id, bet_id, round_id, -1, kept_after_all)
	if str(taken.code) == "INSUFFICIENT_TOKENS":
		return Casino.refusal("You do not have enough tokens for those chips.")
	return Casino.debit_refusal(taken)


## Waits until every refused purchase of chips on `round_id` has been called
## off, and returns the tokens the backend kept for them after all.
func _kept_on(round_id: String) -> int:
	await Casino.voids_done(round_id)
	var kept := _kept.get(round_id, 0) as int
	_kept.erase(round_id)
	return kept


## A seat's first chips could not be bought, so nothing settles `round_id`:
## if the backend kept the tokens after all, the round is refunded.
func _drop_round(round_id: String) -> void:
	var kept := await _kept_on(round_id)
	if kept > 0:
		await Casino.close(round_id, true)


## Pays a player for the chips at their seat and takes the chips away. Their
## bets on the backend are settled by it, or by the hand they were in: what
## they have put in the pot stays open until that is over.
func _cash_out(place: Seat) -> void:
	var chips := place.chips
	place.chips = 0
	if place.user_id == HOUSE or place.round_id.is_empty():
		place.round_id = ""
		place.banked = 0
	elif chips != place.banked and _round.over:
		_bills.append(_bill(place, chips, 0))
	else:
		_banking += 1
		await _settle([_bill(place, place.banked, place.banked - chips)])
		_banking -= 1


func _bill(place: Seat, amount: int, chips: int) -> PokerBill:
	return PokerBill.new(place, amount, chips, _tally, _open_chips())


## Settles these bills all together. If the backend refuses, one account is in
## the way (it was deleted, say, or can hold no more), so each is settled
## alone, the losers first: a server that stops half way must not make tokens.
## A player whose own bill is refused is up, and what they had before the hand
## stays open on the backend until the next start refunds it.
func _settle(bills: Array[PokerBill]) -> void:
	var seats: Array[Dictionary] = []
	for bill in bills:
		seats.append(bill.entry(await _kept_on(bill.round_id)))
	var paid := await PokerBill.settle(seats)
	if not paid and bills.size() > 1:
		bills.sort_custom(func(a: PokerBill, b: PokerBill) -> bool: return a.won < b.won)
		for bill in bills:
			await _settle([bill])
		return
	for bill in bills:
		# (A seat with no chips left in it may be somebody else's by now.)
		var place := bill.place
		var stays := bill.chips > 0 and not place.gone
		if stays:
			place.busy = false
		if not paid:
			bill.undo(_tally)
			if bill.amount > 0:
				_notify(bill.peer, NOT_PAID)
		if stays and paid:
			_left(place)
		elif stays:
			place.leaving = false
			place.chips = 0
			place.gone = true
			_seats_changed()


## The tokens open on the backend for each account at the table now.
func _open_chips() -> Dictionary[String, int]:
	var open: Dictionary[String, int] = {}
	for place in _seats:
		if place.taken() and place.user_id != HOUSE and place.banked > 0:
			open[place.user_id] = place.banked
	return open


## Stands the player at a seat up and pays them. The seat stays theirs, and
## empty, until the next hand is dealt.
func _stand(index: int, reason: String = "") -> void:
	var place := _seats[index]
	if not place.taken() or place.gone:
		return
	var folds := _playing() and _round.dealt[index]
	if folds and _round.live(index) and _round.stacks[index] == 0:
		# All in, with nothing left to decide: the hand is played out for
		# them, and they get up with what it wins when it is over.
		place.leaving = true
		return
	var turn := _round.turn if folds else -1
	if folds:
		_round.leave(index)
		place.chips = _round.stacks[index]
	place.gone = true
	if not reason.is_empty():
		_notify(place.peer, reason)
	_cash_out(place)
	if _round == null:
		# No hand lies on the table to be read: the seat is free at once.
		place.clear()
	if folds and (_round.over or _round.turn != turn):
		_moved()
	elif folds:
		# Whoever's turn it is goes on with the time they had.
		_send()
	else:
		_seats_changed()


func _notify(id: int, message: String) -> void:
	if CasinoPeers.present(id):
		_tell.rpc_id(id, message)


## Stands up players who have left the mall or walked away from the table.
func _watch() -> void:
	var table_node := _table()
	for index in _seats.size():
		var place := _seats[index]
		if not place.taken() or place.gone or place.busy or place.user_id == HOUSE:
			continue
		if not CasinoPeers.present(place.peer) or Server.user_of(place.peer) != place.user_id:
			_stand(index)
		elif not Casino.near(place.peer, table_node, REACH + 1.5):
			_stand(index, "You walked away from the table and were paid for your chips.")


## The players at the table changed: the house's player sits in with one who
## is alone and gets up for a second, and a hand is called for if there are
## the players for one.
func _seats_changed() -> void:
	if not _playing():
		_seat_house(_round == null)
		if _next_at == 0 and _players() >= 2:
			_next_at = Time.get_ticks_msec() + pause_ms
	_send()


## How many seats have a player with chips to play the next hand.
func _players() -> int:
	var count := 0
	for place in _seats:
		if place.plays():
			count += 1
	return count


## `may_leave`: no finished hand is lying on the table for it to be read
## from.
func _seat_house(may_leave: bool = true) -> void:
	var guests := 0
	var house := -1
	for index in _seats.size():
		var place := _seats[index]
		if place.user_id == HOUSE:
			house = index
		elif place.taken() and not place.gone and place.chips > 0:
			# (One whose first chips are still being paid for is not at the
			# table yet.)
			guests += 1
	if house_sits and guests == 1 and house == -1:
		var index := _free_seat()
		if index != -1:
			_seats[index].user_id = HOUSE
			_seats[index].name = HOUSE_NAME
			_seats[index].chips = HOUSE_CHIPS
			_seats[index].joined = true
	elif guests != 1 and house != -1 and may_leave:
		_seats[house].clear()


## Deals the next hand, if there are two to play it.
func _deal() -> void:
	_next_at = 0
	for place in _seats:
		if place.gone:
			place.clear()
	_seat_house()
	var players: Array[int] = []
	for step in range(1, Poker.SEATS + 1):
		var index := (maxi(_button, 0) + step) % Poker.SEATS
		if _seats[index].plays():
			players.append(index)
	if players.size() < 2:
		_round = null
		_send()
		return
	players = PokerRound.line_up(
		players, players.filter(func(index: int) -> bool: return _seats[index].joined)
	)
	_button = players[0]
	var chips := PackedInt32Array()
	chips.resize(Poker.SEATS)
	for index in players:
		chips[index] = _seats[index].chips
		_seats[index].joined = true
	var need := PokerRound.pack_size(players.size())
	var pack := stacked if stacked.size() == need else Cards.shuffled(need)
	stacked = PackedInt32Array()
	_hand += 1
	_round = PokerRound.new(chips, _button, pack)
	_moved()


## A move was made, or the cards were dealt: the next player's time starts,
## or the hand is over.
func _moved() -> void:
	if _round.over:
		_end_hand()
		return
	var house := _seats[_round.turn].user_id == HOUSE
	_deadline = Time.get_ticks_msec() + (house_ms if house else turn_ms)
	_send()


## The seat whose turn it is has had its time: the house's player moves, and
## anybody else checks if they can and folds if they cannot.
func _time_up() -> void:
	var index := _round.turn
	var place := _seats[index]
	if place.user_id == HOUSE:
		var action := _house.choose(_round, index)
		if house_plays.is_valid():
			action = house_plays.call(_round, index) as int
		if not _round.act(index, action):
			_round.act(index, Poker.Action.CALL)
	else:
		place.turn_ended(true)
		var free := _round.to_call(index) == 0
		_round.act(index, Poker.Action.CALL if free else Poker.Action.FOLD)
	_moved()


## The hand is over: everyone has the chips it left them, the backend is
## told, in one request for them all, and the next hand is called for.
func _end_hand() -> void:
	_next_at = Time.get_ticks_msec() + pause_ms
	for index in _seats.size():
		var place := _seats[index]
		if _round.dealt[index] and not place.gone:
			place.chips = _round.stacks[index]
	_send()
	for index in _seats.size():
		var place := _seats[index]
		if not _round.dealt[index]:
			continue
		if place.user_id == HOUSE:
			place.chips = HOUSE_CHIPS
		elif place.gone:
			# They got up during the hand: what they put in the pot is lost.
			if not place.round_id.is_empty():
				_bills.append(_bill(place, 0, 0))
		elif place.chips == 0:
			_stand(index, "You are out of chips. Buy in again to keep playing.")
		elif place.leaving:
			place.leaving = false
			_stand(index, "Your hand was played out and you were paid for your chips.")
		elif place.idle >= idle_limit:
			_stand(index, "You were away from the game, so you were paid for your chips.")
		elif place.slow_turns() >= slow_limit:
			_stand(index, "Your time ran out too often, so you were paid for your chips.")
		elif place.chips != place.banked:
			_bills.append(_bill(place, place.chips, place.chips))
			place.busy = true
	var bills := _bills
	_bills = []
	if bills.is_empty():
		return
	_banking += 1
	# Whoever got up during the hand is paid first: their bill here is for the
	# bet that leaves open.
	while _banking > 1:
		await get_tree().process_frame
	await _settle(bills)
	_banking -= 1


## Tells everyone in the mall how the table stands, and each player at it
## their own cards. `only`: one connection alone.
func _send(only: int = 0) -> void:
	var state := public_state()
	var peers: Array[int] = [only]
	for peer: int in peers if only != 0 else CasinoPeers.audience():
		var index := _seat_of(Server.user_of(peer))
		if index == -1:
			_state.rpc_id(peer, state)
			continue
		var own := state.duplicate()
		own["you"] = index
		if _round != null and _round.dealt[index]:
			own["hole"] = _round.hole[index]
		_state.rpc_id(peer, own)


## Server only. What everyone is told about the table (see `table`): no
## card that is still face down is in it.
func public_state() -> Dictionary:
	var hand := _round
	var seats: Array[Dictionary] = []
	var regulars := _seats.filter(func(place: Seat) -> bool: return place.regular()).size()
	for index in _seats.size():
		var place := _seats[index]
		var entry := {
			"name": place.name,
			"chips": place.chips,
			"state": SeatState.WAITING if place.taken() else SeatState.EMPTY,
			"bet": 0,
			"cards": PackedInt32Array(),
			"house": place.user_id == HOUSE,
			"waits": place.plays() and not place.joined and regulars >= 2
		}
		if hand != null and hand.dealt[index] and place.taken():
			entry["state"] = SeatState.FOLDED if hand.folded[index] else SeatState.PLAYING
			entry["bet"] = hand.bets[index]
			# While it is played a hand has their chips. Once it is over
			# they are at the seat again, with any bought since.
			if not hand.over and not place.gone:
				entry["chips"] = hand.stacks[index]
			if hand.over and hand.shown and hand.live(index):
				entry["cards"] = hand.hole[index]
		seats.append(entry)
	var state := {"seats": seats, "hand": _hand, "button": -1, "turn": -1, "over": false}
	if hand == null:
		return state
	state["button"] = hand.button
	state["street"] = hand.street
	state["board"] = hand.board()
	state["pot"] = hand.pot()
	state["turn"] = hand.turn
	state["moves"] = hand.moves
	state["over"] = hand.over
	if hand.over:
		state["rake"] = hand.rake
		state["results"] = hand.results
	else:
		state["call"] = hand.to_call(hand.turn)
		state["raise"] = hand.raise_to() if hand.can_raise(hand.turn) else 0
		state["left"] = maxi(_deadline - Time.get_ticks_msec(), 1)
	return state


## A player has entered the mall: they are told how the table stands.
func _player_entered(id: int) -> void:
	_send(id)
