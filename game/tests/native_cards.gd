extends Node
## The card tables' part of the end-to-end test (native_smoke.gd, which
## extends this), and the helpers that test shares with it: walking the
## player about, pressing what is on screen, waiting for the server.


func check(condition: bool, description: String) -> void:
	if not condition:
		push_error("NATIVE_SMOKE_FAIL: " + description)
		get_tree().quit(1)
		assert(condition, description)


## Waits until `done` says so; false if it takes longer than `seconds`.
func _answers(done: Callable, seconds: float = 8.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not (done.call() as bool):
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().create_timer(0.05).timeout
	return true


## Drives the local player with the same input frames the keyboard produces.
## The player ends up facing the way it walked.
func _walk_to(player: PlayerController, target: Vector3) -> bool:
	player.set_physics_process(false)
	var reached := false
	for tick in 1200:
		await get_tree().physics_frame
		var offset := target - player.global_position
		offset.y = 0
		if offset.length() < 0.15:
			reached = true
			break
		var frame := PlayerInputFrame.new()
		frame.move = Vector2(0, -1)
		frame.sprint = offset.length() > 2.0
		frame.yaw = atan2(-offset.x, -offset.z)
		frame.delta = 1.0 / Engine.physics_ticks_per_second
		player._submit_and_predict(frame)
	player.set_physics_process(true)
	# Let the server catch up before it is asked to judge the player's position.
	await get_tree().create_timer(0.5).timeout
	return reached


## A button in the open menu panel, once it has been drawn.
func _menu_button(text: String) -> Button:
	for i in 100:
		for node: Node in (AppUI.get("_box") as Node).find_children("*", "Button", true, false):
			var button := node as Button
			if button.text == text and not button.disabled and not button.is_queued_for_deletion():
				return button
		await get_tree().create_timer(0.1).timeout
	return null


## Three hands of blackjack at the table, played by rote: the first dealt
## from the prompt, the others and every move with the buttons on the cloth.
func _casino_blackjack(player: PlayerController) -> void:
	var replies: Array[Dictionary] = []
	BlackjackGame.answered.connect(func(reply: Dictionary) -> void: replies.append(reply))
	BlackjackGame.deal(2)
	check(await _answers(func() -> bool: return replies.size() == 1), "a deal is answered")
	check(str(replies[0].message).contains("Walk up"), "nobody is dealt in from the doors")
	var table := get_tree().get_first_node_in_group("blackjack_table") as Node3D
	var place := table.global_transform * Vector3(0, 0, 1.9)
	check(await _walk_to(player, Vector3(place.x, 0, 14.0)), "the player walks round the wheel")
	check(await _walk_to(player, Vector3(place.x, 0, place.z)), "up to the blackjack table")
	table.get_node("Body").emit_signal("triggered")
	var deal := await _menu_button("Deal for 2 tokens")
	check(deal != null, "using the table opens its prompt")
	check((table.get("_view") as TableView).is_open(), "and the player looks at the table")
	var moves: Array = table.get("_moves")
	var deal_again := table.get("_deal") as TableButton
	for turn in 3:
		var before := Tokens.balance
		replies.clear()
		if turn == 0:
			deal.pressed.emit()
		else:
			check(deal_again.press(), "the cloth's own button deals the next hand")
		check(await _answers(func() -> bool: return replies.size() == 1), "the deal is answered")
		check(replies[0].ok as bool, "and a hand is dealt: %s" % str(replies[0].get("message", "")))
		var held: Array[PackedInt32Array] = BlackjackGame.hand.hands
		check(held.size() == 1 and held[0].size() == 2, "of two cards")
		if BlackjackGame.playing():
			var showing: PackedInt32Array = BlackjackGame.hand.dealer
			check(showing.size() == 1, "the dealer's second card is face down")
			check(BlackjackGame.turn_left() > 30000, "and the player has time to think")
		# A card below 12, which cannot break the hand; then stand.
		while BlackjackGame.playing():
			held = BlackjackGame.hand.hands
			var low := Blackjack.total(held[0]) < 12
			replies.clear()
			var move := Blackjack.Action.HIT if low else Blackjack.Action.STAND
			check((moves[move] as TableButton).press(), "a button on the cloth is pressed")
			check(await _answers(func() -> bool: return replies.size() == 1), "a move is answered")
			check(replies[0].ok as bool, "and made: %s" % str(replies[0].get("message", "")))
		held = BlackjackGame.hand.hands
		var dealer: PackedInt32Array = BlackjackGame.hand.dealer
		check(
			BlackjackGame.hand.over as bool and dealer.size() >= 2, "the dealer's cards are shown"
		)
		var due := Blackjack.returns(held[0], 2, dealer)
		check((BlackjackGame.hand.payout as int) == due, "the hand pays what the rules say")
		check(
			await _answers(func() -> bool: return Tokens.balance == before - 2 + due),
			"the balance is the bet less, the win more: %d, was %d" % [Tokens.balance, before]
		)
		print("CASINO_BLACKJACK %s" % BlackjackGame.outcome_text(BlackjackGame.hand))
	# What the server refuses. (Sent directly: the panel would not offer these.)
	var kept := Tokens.balance
	replies.clear()
	BlackjackGame.deal(3)
	BlackjackGame.deal(0)
	BlackjackGame.act(Blackjack.Action.HIT)
	BlackjackGame._deal.rpc_id(1, "2")
	BlackjackGame._act.rpc_id(1)
	check(await _answers(func() -> bool: return replies.size() == 5), "bad requests are answered")
	check(
		replies.all(func(reply: Dictionary) -> bool: return not (reply.ok as bool)),
		"and every one is refused"
	)
	await get_tree().create_timer(1.0).timeout
	check(Tokens.balance == kept and not BlackjackGame.playing(), "and takes nothing")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(not (table.get("_view") as TableView).is_open(), "closing the prompt leaves the table")


## This player's seat as the server last described the poker table.
func _poker_seat() -> Dictionary:
	var seats: Array = PokerGame.table.get("seats", [])
	return seats[PokerGame.seat] if PokerGame.seated() and PokerGame.seat < seats.size() else {}


## Whether poker hand number `number` is on the table, finished or not.
func _poker_hand(number: int, over: bool) -> Callable:
	return func() -> bool:
		return (
			(PokerGame.table.get("hand", 0) as int) == number
			and (PokerGame.table.get("over", false) as bool) == over
		)


## Two hands of hold'em against the house's player, who sits in with a
## player who is alone: one called to the end, one folded. Then the prompt is
## closed, which gets the player up and pays them for their chips.
func _casino_poker(player: PlayerController) -> void:
	var replies: Array[Dictionary] = []
	PokerGame.answered.connect(func(reply: Dictionary) -> void: replies.append(reply))
	var table := get_tree().get_first_node_in_group("poker_table") as Node3D
	var place := table.global_transform * Vector3(0, 0, 1.9)
	check(await _walk_to(player, Vector3(place.x, 0, place.z)), "along to the poker table")
	table.get_node("Body").emit_signal("triggered")
	# It opens on chips the player has the tokens for.
	var offer := 20 if Tokens.balance >= 20 else 10
	check(
		await _menu_button("Sit down with %d chips" % offer) != null,
		"using the table opens its prompt"
	)
	check((table.get("_view") as TableView).is_open(), "and the player looks at the table")
	var panel := AppUI.find_children("*", "PokerPanel", true, false)[0] as PokerPanel
	var moves: Array = table.get("_moves")
	check((PokerGame.table.get("seats", []) as Array).size() == Poker.SEATS, "the table is known")
	check(not PokerGame.seated(), "and nobody is sitting at it")
	var before := Tokens.balance
	((panel.get("_choices") as Dictionary)[10] as Button).pressed.emit()
	var sit := await _menu_button("Sit down with 10 chips")
	check(sit != null, "the chips are picked in the prompt")
	sit.pressed.emit()
	check(await _answers(func() -> bool: return replies.size() == 1), "sitting down is answered")
	check(replies[0].ok as bool, "with a seat: %s" % str(replies[0].get("message", "")))
	check(await _answers(PokerGame.seated), "which the player sees")
	check(await _answers(func() -> bool: return Tokens.balance == before - 10), "10 tokens buy in")
	check((_poker_seat().chips as int) == 10, "for 10 chips")
	var seats: Array = PokerGame.table.seats
	var house := -1
	for index in seats.size():
		if (seats[index] as Dictionary).house as bool:
			house = index
	check(house != -1 and house != PokerGame.seat, "the house's player has sat in")
	var number := PokerGame.table.get("hand", 0) as int
	for action: int in [Poker.Action.CALL, Poker.Action.FOLD]:
		number += 1
		check(await _answers(_poker_hand(number, false), 20.0), "a hand is dealt")
		var chips := (_poker_seat().chips as int) + (_poker_seat().bet as int)
		var hole := PokerGame.hole
		check(hole.size() == Poker.HOLE and Poker.distinct(hole), "two cards for this player")
		seats = PokerGame.table.seats
		check(
			((seats[house] as Dictionary).cards as PackedInt32Array).is_empty(),
			"and none of the house's to see"
		)
		check((PokerGame.table.pot as int) == 3, "the blinds are in")
		var moved := 0
		while not (PokerGame.table.over as bool):
			var mine := func() -> bool: return PokerGame.my_turn() or PokerGame.table.over as bool
			check(await _answers(mine, 20.0), "the turn comes round")
			if PokerGame.table.over as bool:
				break
			check(PokerGame.turn_left() > 20000, "with time to think")
			replies.clear()
			check((moves[action] as TableButton).press(), "a button on the rail is pressed")
			check(await _answers(func() -> bool: return replies.size() == 1), "and answered")
			check(
				replies[0].ok as bool, "the move is made: %s" % str(replies[0].get("message", ""))
			)
			moved += 1
			check(moved < 20, "the hand comes to an end")
			await _answers(func() -> bool: return not PokerGame.my_turn(), 3.0)
		seats = PokerGame.table.seats
		var board: PackedInt32Array = PokerGame.table.board
		var results: Array = PokerGame.table.results
		var theirs: PackedInt32Array = (seats[house] as Dictionary).cards
		var won := 0
		for result: Dictionary in results:
			if PokerGame.seat in (result.seats as PackedInt32Array):
				@warning_ignore("integer_division")
				won += (result.amount as int) / (result.seats as PackedInt32Array).size()
		if action == Poker.Action.CALL:
			check(
				board.size() == Poker.BOARD and theirs.size() == Poker.HOLE, "the cards are shown"
			)
			check(Poker.distinct(hole + theirs + board), "all from one pack")
			var better := Poker.best(hole, board) - Poker.best(theirs, board)
			check((better >= 0) == (won > 0), "and the better hand is paid: %d" % won)
		else:
			check(theirs.is_empty() and won == 0, "a fold shows nothing and wins nothing")
		if not PokerGame.seated():
			# Ten chips can all be lost in one hand, which costs the seat too.
			check(won == 0 and Tokens.balance == before - 10, "every chip is lost, and no more")
			InputMode.set_mode(InputMode.Mode.PLAYING)
			print("CASINO_POKER_PASS out of chips, balance=%d" % Tokens.balance)
			return
		var after := _poker_seat().chips as int
		if action == Poker.Action.FOLD:
			check(after < chips, "a fold costs the blind: %d, were %d" % [after, chips])
		elif Poker.best(hole, board) != Poker.best(theirs, board):
			check(
				(after > chips) == (won > 0), "chips go to the winner: %d, were %d" % [after, chips]
			)
		print("CASINO_POKER %s" % PokerGame.result_text(PokerGame.table, PokerGame.seat))
	# The chips are the player's on the backend too, hand by hand, so the
	# balance has not moved since they sat down.
	var chips := _poker_seat().chips as int
	await get_tree().create_timer(1.0).timeout
	check(Tokens.balance == before - 10, "the tokens stay in the chips: %d" % Tokens.balance)
	# Closing the prompt gets the player up, and their chips are paid.
	InputMode.set_mode(InputMode.Mode.PLAYING)
	check(await _answers(func() -> bool: return not PokerGame.seated()), "closing it gets them up")
	check(
		await _answers(func() -> bool: return Tokens.balance == before - 10 + chips),
		"and their %d chips are paid: %d, was %d" % [chips, Tokens.balance, before]
	)
	check(not (table.get("_view") as TableView).is_open(), "back in the room")
	# What the server refuses. (Sent directly: the prompt would not offer these.)
	var kept := Tokens.balance
	await _answers(func() -> bool: return replies.size() >= 1, 2.0)
	replies.clear()
	PokerGame.sit(7)
	PokerGame.act(Poker.Action.CALL)
	PokerGame.add_chips(10)
	PokerGame._sit.rpc_id(1, "10")
	PokerGame._act.rpc_id(1)
	PokerGame.leave()
	check(await _answers(func() -> bool: return replies.size() == 6), "bad requests are answered")
	for reply in replies:
		check(not (reply.ok as bool), "and every one is refused: %s" % str(reply))
	await get_tree().create_timer(1.0).timeout
	check(Tokens.balance == kept and not PokerGame.seated(), "and takes nothing")
	print("CASINO_POKER_PASS balance=%d" % Tokens.balance)


## A round of baccarat at the table: a bet on each of the three, pressed on
## the cloth, and one of them taken back.
func _casino_baccarat(player: PlayerController) -> void:
	var replies: Array[Dictionary] = []
	var outcomes: Array[Dictionary] = []
	BaccaratGame.answered.connect(func(reply: Dictionary) -> void: replies.append(reply))
	BaccaratGame.settled.connect(func(outcome: Dictionary) -> void: outcomes.append(outcome))
	var table := get_tree().get_first_node_in_group("baccarat_table") as Node3D
	var place := table.global_transform * Vector3(0, 0, 1.9)
	check(await _walk_to(player, Vector3(place.x, 0, place.z)), "over to the baccarat table")
	table.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	await get_tree().process_frame
	var panels := AppUI.find_children("*", "BaccaratPanel", true, false)
	check(panels.size() == 1, "using the table opens its prompt")
	check((table.get("_view") as TableView).is_open(), "and the player looks at the table")
	var spots: Array = table.get("_bets")
	var chips: Dictionary = panels[0].get("_chips")
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "the table is waiting for bets")
	var before := Tokens.balance
	var round_was := BaccaratGame.round_number
	(chips[2] as Button).pressed.emit()
	for spot in Baccarat.SPOTS:
		check((spots[spot] as TableButton).press(), "a bet on the cloth is pressed")
	check(await _answers(func() -> bool: return replies.size() == 3), "three bets are answered")
	check(
		replies.all(func(reply: Dictionary) -> bool: return reply.ok as bool),
		"and taken: %s" % str(replies)
	)
	check(BaccaratGame.my_stake() == 6, "the player's chips are on the table")
	check(BaccaratGame.table[Baccarat.Spot.TIE] == 2, "for everyone to see")
	check(await _answers(func() -> bool: return Tokens.balance == before - 6), "6 tokens are taken")
	check(BaccaratGame.phase == BaccaratGame.Phase.BETTING, "the countdown is running")
	# The chips on the tie come off again: the Remove choice, then the bet.
	replies.clear()
	(chips[BaccaratPanel.REMOVE] as Button).pressed.emit()
	check((spots[Baccarat.Spot.TIE] as TableButton).press(), "and the tie pressed again")
	check(
		await _answers(func() -> bool: return replies.size() == 1), "taking chips back is answered"
	)
	check(
		(replies[0].ok as bool) and (replies[0].get("back", 0) as int) == 2,
		"and they come off: %s" % str(replies[0])
	)
	check(
		await _answers(func() -> bool: return BaccaratGame.table[Baccarat.Spot.TIE] == 0),
		"for everyone to see"
	)
	check(BaccaratGame.my_stake() == 4, "4 tokens are left on the table")
	check(await _answers(func() -> bool: return Tokens.balance == before - 4), "and 2 come back")
	# What the server refuses. (Sent directly: the panel would not offer these.)
	replies.clear()
	BaccaratGame.bet(Baccarat.Spot.PLAYER, 9)
	BaccaratGame.bet(7, 1)
	BaccaratGame.bet(Baccarat.Spot.TIE, 0)
	BaccaratGame._bet.rpc_id(1, "0", 2.5)
	BaccaratGame._bet.rpc_id(1)
	BaccaratGame.take_back(Baccarat.Spot.TIE)
	check(await _answers(func() -> bool: return replies.size() == 6), "bad requests are answered")
	check(
		replies.all(func(reply: Dictionary) -> bool: return not (reply.ok as bool)),
		"and every one is refused"
	)
	check(str(replies[0].message).contains("At most 10"), "10 tokens at most on a bet")
	check(
		await _answers(
			func() -> bool: return BaccaratGame.phase == BaccaratGame.Phase.DEALING, 35.0
		),
		"the cards are dealt"
	)
	check(Baccarat.valid(BaccaratGame.player, BaccaratGame.banker), "as the rules deal them")
	check(BaccaratGame.showing()[0].size() < BaccaratGame.player.size(), "and turned over in turn")
	check(outcomes.is_empty() and Tokens.balance == before - 4, "nothing is paid meanwhile")
	check(await _answers(func() -> bool: return outcomes.size() == 1, 15.0), "the result arrives")
	var bets := {Baccarat.Spot.PLAYER: 2, Baccarat.Spot.BANKER: 2}
	var due := Baccarat.payout(bets, BaccaratGame.player, BaccaratGame.banker)
	check(
		(outcomes[0].staked as int) == 4 and (outcomes[0].payout as int) == due,
		"the bets left on the table: %d back" % due
	)
	check(
		await _answers(func() -> bool: return Tokens.balance == before - 4 + due),
		"the winnings are paid: %d, was %d" % [Tokens.balance, before]
	)
	check(
		await _answers(func() -> bool: return BaccaratGame.phase == BaccaratGame.Phase.OPEN, 10.0),
		"the next round opens"
	)
	check(
		BaccaratGame.round_number == round_was + 1 and BaccaratGame.my_stake() == 0,
		"with a clear table"
	)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	print(
		"CASINO_CARDS_PASS %s balance=%d" % [BaccaratGame.outcome_text(outcomes[0]), Tokens.balance]
	)
