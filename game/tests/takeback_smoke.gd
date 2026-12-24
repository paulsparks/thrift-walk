extends Node3D
## No backend needed: checks that chips put on the roulette and baccarat
## tables can be taken off again while bets are open, with the stand-in for
## the bank (casino_bank.gd).
##
## - The last chips put on a bet come off first, and their tokens come back.
## - Nothing comes off once the bets have closed, and nobody takes another
##   player's chips.
## - A table with no bets left goes back to waiting: nothing is spun or dealt.
## - What was taken off is neither paid nor lost when the round is settled,
##   even when the backend could not be reached at the time.
## - What a player at a table hears back, over a real connection.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const Bank := preload("res://tests/casino_bank.gd")
const PacketGuard := preload("res://scripts/server/packet_guard.gd")
const RED := Roulette.Spot.RED
const BLACK := Roulette.Spot.BLACK
const PORT := 18298

var _failed := false
var _bank: Bank
var _mall: Node3D


func _ready() -> void:
	_mall = MALL.instantiate() as Node3D
	get_tree().root.add_child.call_deferred(_mall)
	await _mall.ready
	get_tree().current_scene = _mall
	await get_tree().physics_frame
	_bank = Bank.new()
	_bank.tree = get_tree()
	_bank.users = {11: "alice", 12: "bob"}
	_bank.balances = {"alice": 100, "bob": 100}
	Casino.bank = _bank
	Casino.bet_ms = 400
	Casino.closed_ms = 100
	Casino.spin_ms = 150
	Casino.result_ms = 200
	Casino.retry_ms = 40
	Casino.void_ms = 60
	BaccaratGame.bet_ms = 400
	BaccaratGame.closed_ms = 100
	BaccaratGame.deal_ms = 150
	BaccaratGame.result_ms = 200
	Casino.serve()
	BaccaratGame.serve()
	check(await _until(func() -> bool: return Casino.is_open()), "the casino opens")
	await _check_roulette()
	await _check_roulette_round()
	await _check_roulette_outage()
	await _check_baccarat()
	await _check_panels()
	await _check_answers()
	print("TAKEBACK_SMOKE_PASS" if not _failed else "TAKEBACK_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("TAKEBACK_SMOKE_FAIL: " + description)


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


func _roulette_is(phase: Casino.Phase) -> Callable:
	return func() -> bool: return Casino.phase == phase


func _baccarat_is(phase: BaccaratGame.Phase) -> Callable:
	return func() -> bool: return BaccaratGame.phase == phase


func _refused(reply: Dictionary, message: String) -> bool:
	return not (reply.ok as bool) and str(reply.message) == message


func _check_roulette() -> void:
	var reply := await Casino.take_back_bet("alice", RED)
	check(_refused(reply, Casino.NOTHING_THERE), "nothing to take off an empty table")
	check(_bank.count("void") == 0, "and the bank is not asked")
	await Casino.place_bet(11, "alice", RED, 3)
	await Casino.place_bet(11, "alice", RED, 5)
	await Casino.place_bet(12, "bob", RED, 2)
	check(Casino.table[RED] == 10 and _held("alice") == 92, "three bets on red")
	reply = await Casino.take_back_bet("alice", BLACK)
	check(_refused(reply, Casino.NOTHING_THERE), "nothing comes off a bet she has not made")
	reply = await Casino.take_back_bet("alice", 99)
	check(_refused(reply, Casino.NOTHING_THERE), "nor off a bet there is not")
	reply = await Casino.take_back_bet("alice", RED)
	check(reply.ok as bool and (reply.back as int) == 5, "the last chips put down come off first")
	check((reply.mine as int) == 3 and Casino.table[RED] == 5, "and the rest stay")
	check(_held("alice") == 97 and _bank.open.size() == 2, "their tokens come back")
	reply = await Casino.take_back_bet("alice", RED)
	check(
		reply.ok as bool and (reply.back as int) == 3 and (reply.mine as int) == 0, "then the first"
	)
	check(_held("alice") == 100 and Casino.table[RED] == 2, "all her tokens are back")
	reply = await Casino.take_back_bet("alice", RED)
	check(_refused(reply, Casino.NOTHING_THERE), "bob's chips are not hers to take")
	check(_held("bob") == 98 and _bank.open.size() == 1, "and stay where they are")
	check(Casino.phase == Casino.Phase.BETTING, "his bet keeps the round going")
	# Ten on a spot is the limit: what comes off makes room again.
	await Casino.place_bet(11, "alice", 17, 10)
	reply = await Casino.place_bet(11, "alice", 17, 1)
	check(not (reply.ok as bool), "ten on a number is the most")
	await Casino.take_back_bet("alice", 17)
	reply = await Casino.place_bet(11, "alice", 17, 4)
	check(reply.ok as bool and (reply.mine as int) == 4, "taking chips off makes room for others")
	await Casino.take_back_bet("alice", 17)
	# The last bet off the table: it waits again, and nothing is spun.
	var round_was := Casino.round_number
	reply = await Casino.take_back_bet("bob", RED)
	check(reply.ok as bool and _held("bob") == 100, "bob takes his off too")
	check(Casino.phase == Casino.Phase.OPEN and Casino.phase_left() == 0, "the table waits again")
	await _wait(0.9)
	check(
		Casino.phase == Casino.Phase.OPEN and Casino.round_number == round_was, "no spin for nobody"
	)
	check(_bank.open.is_empty() and _bank.count("credit") == 0, "and nothing is owed")
	check(_held("alice") == 100 and _held("bob") == 100, "everyone has what they came with")


## A round played out: what was taken off is neither paid nor lost.
func _check_roulette_round() -> void:
	await Casino.place_bet(11, "alice", RED, 4)
	await Casino.place_bet(11, "alice", BLACK, 4)
	await Casino.place_bet(12, "bob", BLACK, 2)
	# Three at once for the one bet there: one of them gets it.
	var burst: Array[Dictionary] = []
	for index in 3:
		(func() -> void: burst.append(await Casino.take_back_bet("alice", BLACK))).call()
	check(await _until(func() -> bool: return burst.size() == 3), "three requests at once")
	var taken := burst.filter(func(reply: Dictionary) -> bool: return reply.ok as bool).size()
	check(taken == 1 and _held("alice") == 96, "take the one bet off once: %d" % taken)
	check(await _until(_roulette_is(Casino.Phase.CLOSED)), "the bets close")
	var late := await Casino.take_back_bet("alice", RED)
	check(_refused(late, Casino.BETS_STAY), "nothing comes off once they have")
	check(await _until(_roulette_is(Casino.Phase.SPINNING)), "the wheel spins")
	late = await Casino.take_back_bet("alice", RED)
	check(_refused(late, Casino.BETS_STAY) and _held("alice") == 96, "nor while it spins")
	check(await _until(_roulette_is(Casino.Phase.RESULT)), "the ball lands")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "the round is settled")
	var red := Roulette.payout({RED: 4}, Casino.number)
	var black := Roulette.payout({BLACK: 2}, Casino.number)
	check(_held("alice") == 96 + red, "alice is paid for red alone: %d" % _held("alice"))
	check(_held("bob") == 98 + black, "and bob for his black")
	check(await _until(_roulette_is(Casino.Phase.OPEN)), "the table opens again")
	late = await Casino.take_back_bet("alice", RED)
	check(_refused(late, Casino.NOTHING_THERE), "last round's chips are gone from it")


## The backend cannot be reached when chips come off: the wheel waits until
## their tokens are back, so the bet is not settled with the round.
func _check_roulette_outage() -> void:
	_bank.balances = {"alice": 100, "bob": 100}
	await Casino.place_bet(11, "alice", RED, 5)
	await Casino.place_bet(12, "bob", BLACK, 1)
	_bank.down = true
	var answers: Array[Dictionary] = []
	(func() -> void: answers.append(await Casino.take_back_bet("alice", RED))).call()
	check(Casino.table[RED] == 0, "the chips are off the table at once")
	check(await _until(func() -> bool: return answers.size() == 1), "she is answered at once")
	check(answers[0].ok as bool and answers[0].coming as bool, "the tokens are on their way")
	# The table does not wait for the bank: one take-back cannot hold up the
	# wheel for everyone.
	check(await _until(_roulette_is(Casino.Phase.RESULT)), "the wheel spins")
	await _wait(0.3)
	check(_bank.open.size() == 2 and _held("alice") == 95, "nothing is settled without the bank")
	_bank.down = false
	check(await _until(func() -> bool: return _bank.open.is_empty()), "then the round is settled")
	check(_held("alice") == 100, "without the bet that came off")
	var result := Casino.history[Casino.history.size() - 1]
	check(_held("bob") == 99 + Roulette.payout({BLACK: 1}, result), "bob's bet is played")
	check(await _until(_roulette_is(Casino.Phase.OPEN)), "the table opens again")
	# A bet the bank no longer holds (the round was refunded meanwhile): its
	# tokens are back, and the player is told so.
	await Casino.place_bet(11, "alice", RED, 5)
	_bank.open.clear()
	_bank.balances["alice"] = 100
	var gone := await Casino.take_back_bet("alice", RED)
	check(gone.ok as bool and (gone.back as int) == 5, "a bet already given back is back")
	check(Casino.table[RED] == 0 and Casino.phase == Casino.Phase.OPEN, "and off the table")
	# The bank refuses: it still holds the bet, so the chips stay on it.
	await Casino.place_bet(11, "alice", RED, 5)
	_bank.refused_voids = 1
	var kept := await Casino.take_back_bet("alice", RED)
	check(_refused(kept, Casino.NOT_BACK) and (kept.mine as int) == 5, "a refused take-back")
	check(Casino.table[RED] == 5 and _held("alice") == 95, "leaves the chips on the bet")
	check(Casino.phase == Casino.Phase.BETTING, "and the countdown running")
	check((await Casino.take_back_bet("alice", RED)).ok as bool, "they come off at the next try")
	check(_held("alice") == 100 and Casino.phase == Casino.Phase.OPEN, "with the tokens")
	# Out of reach, then refused once the bank answers: the backend still
	# holds the bets, so they are put back in the round and played with it.
	# (Red and black: one of them wins unless the ball finds zero, which only
	# a bet back in the round can be paid for.)
	await Casino.place_bet(11, "alice", RED, 5)
	await Casino.place_bet(11, "alice", BLACK, 5)
	await Casino.place_bet(12, "bob", BLACK, 1)
	_bank.down = true
	var later := await Casino.take_back_bet("alice", RED)
	check(later.ok as bool and later.coming as bool, "the tokens were on their way")
	later = await Casino.take_back_bet("alice", BLACK)
	check(later.ok as bool and later.coming as bool, "both bets' tokens")
	check(await _until(_roulette_is(Casino.Phase.RESULT)), "the wheel spins without them")
	_bank.refused_voids = 2
	_bank.down = false
	check(await _until(func() -> bool: return _bank.open.is_empty()), "the round is settled")
	var landed := Casino.history[Casino.history.size() - 1]
	check(
		_held("alice") == 90 + Roulette.payout({RED: 5, BLACK: 5}, landed),
		"with her bets back in it, played as if never taken off"
	)
	check(await _until(_roulette_is(Casino.Phase.OPEN)), "and the table opens again")
	# Chips on their way back still count against the limits, since they may
	# yet go back on the bet: nothing can be put in their place till then.
	_bank.balances = {"alice": 100, "bob": 100}
	await Casino.place_bet(11, "alice", RED, Roulette.MAX_BET)
	_bank.delay = 0.2
	var off: Array[Dictionary] = []
	(func() -> void: off.append(await Casino.take_back_bet("alice", RED))).call()
	var instead := await Casino.place_bet(11, "alice", RED, Roulette.MAX_BET)
	check(not (instead.ok as bool), "no bet goes in their place while they come off")
	check(await _until(func() -> bool: return off.size() == 1), "they come off")
	_bank.delay = 0.0
	check(
		(await Casino.place_bet(11, "alice", RED, Roulette.MAX_BET)).ok as bool,
		"and once they are back, a new bet can take their place"
	)
	check((await Casino.take_back_bet("alice", RED)).ok as bool, "which comes off again")
	check(_held("alice") == 100 and Casino.phase == Casino.Phase.OPEN, "leaving the table empty")
	# A bet whose answer is lost, which the bank then will not call off: it
	# holds the tokens, so the bet goes on the table after all.
	_bank.lose_reply = true
	_bank.refused_voids = 1
	var lost := await Casino.place_bet(11, "alice", RED, 5)
	_bank.lose_reply = false
	check(_refused(lost, Casino.UNCONFIRMED), "a bet not confirmed")
	check(
		await _until(func() -> bool: return Casino.table[RED] == 5),
		"is put on the table when the bank keeps it"
	)
	check(_held("alice") == 95 and Casino.phase == Casino.Phase.BETTING, "and plays")
	check((await Casino.take_back_bet("alice", RED)).ok as bool, "it comes off like any other")
	check(_held("alice") == 100 and Casino.phase == Casino.Phase.OPEN, "with its tokens")


func _check_baccarat() -> void:
	_bank.balances = {"alice": 100, "bob": 100}
	var player := Baccarat.Spot.PLAYER
	var tie := Baccarat.Spot.TIE
	var reply := await BaccaratGame.take_back_bet("alice", player)
	check(_refused(reply, Casino.NOTHING_THERE), "nothing to take off an empty baccarat table")
	await BaccaratGame.place_bet(11, "alice", player, 10)
	reply = await BaccaratGame.take_back_bet("alice", player)
	check(reply.ok as bool and (reply.back as int) == 10 and _held("alice") == 100, "ten come back")
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "and the table waits again")
	var round_was := BaccaratGame.round_number
	await _wait(0.8)
	check(BaccaratGame.round_number == round_was, "no cards are dealt for nobody")
	# The bank refuses to call a bet off: it stays on the table, and in play.
	await BaccaratGame.place_bet(11, "alice", player, 3)
	_bank.refused_voids = 1
	reply = await BaccaratGame.take_back_bet("alice", player)
	check(_refused(reply, Casino.NOT_BACK) and (reply.mine as int) == 3, "a refused take-back")
	check(BaccaratGame.table[player] == 3 and _held("alice") == 97, "leaves the bet down")
	check(BaccaratGame.phase == BaccaratGame.Phase.BETTING, "and the table counting down")
	reply = await BaccaratGame.take_back_bet("alice", player)
	check(reply.ok as bool and _held("alice") == 100, "it comes off at the next try")
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "and the table waits again")
	# A round played out with one bet taken off: a tie, which would have paid.
	await BaccaratGame.place_bet(11, "alice", player, 4)
	await BaccaratGame.place_bet(11, "alice", tie, 2)
	await BaccaratGame.place_bet(11, "alice", tie, 1)
	await BaccaratGame.place_bet(12, "bob", tie, 1)
	reply = await BaccaratGame.take_back_bet("alice", tie)
	check(
		reply.ok as bool and (reply.back as int) == 1 and (reply.mine as int) == 2,
		"one off the tie"
	)
	check(BaccaratGame.table[tie] == 3 and _held("alice") == 94, "two of hers and bob's one stay")
	reply = await BaccaratGame.take_back_bet("bob", player)
	check(_refused(reply, Casino.NOTHING_THERE), "bob has nothing on Player")
	# 7 and 7.
	BaccaratGame.stacked = PackedInt32Array([3, 3, 2, 2, 12, 12])
	check(await _until(_baccarat_is(BaccaratGame.Phase.CLOSED)), "the bets close")
	reply = await BaccaratGame.take_back_bet("alice", tie)
	check(_refused(reply, Casino.BETS_STAY), "nothing comes off once they have")
	check(await _until(_baccarat_is(BaccaratGame.Phase.RESULT)), "the cards are dealt")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "and the round is settled")
	check(_held("alice") == 94 + 4 + 18, "the tie pays the two left on it, not the one taken off")
	check(_held("bob") == 99 + 9, "and bob's one")
	check(await _until(_baccarat_is(BaccaratGame.Phase.OPEN)), "the table opens again")


## Remove is chosen like a chip, and a tap then asks for chips back.
## (Baccarat's bets are pressed on the table: tables_smoke.gd.)
func _check_panels() -> void:
	Tokens._update(40, 40, 0)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	var table := get_tree().get_first_node_in_group("roulette_table")
	table.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	await get_tree().process_frame
	var panels := AppUI.find_children("*", "RoulettePanel", true, false)
	check(panels.size() == 1, "the roulette panel is shown")
	var panel := panels[0] as Control
	var chips: Dictionary = panel.get("_chips")
	var spots: Array = panel.get("_spots")
	var remove := chips.get(RoulettePanel.REMOVE) as Button
	check(remove != null and remove.text == "Remove", "roulette has a Remove choice")
	var screen := get_viewport().get_visible_rect()
	check(screen.encloses(remove.get_global_rect()), "which fits on screen")
	for amount: int in chips:
		var rect := (chips[amount] as Button).get_global_rect()
		check(
			amount == 0 or not rect.grow(-0.5).intersects(remove.get_global_rect()),
			"and overlaps no chip"
		)
	remove.pressed.emit()
	check((panel.get("_chip") as int) == 0, "choosing it puts the chip down")
	(spots[0] as Button).pressed.emit()
	var said := (panel.get("_message") as Label).text
	check(said.contains("nothing on that bet"), "with no chips there, it says so: %s" % said)
	(chips[2] as Button).pressed.emit()
	check((panel.get("_chip") as int) == 2, "and a chip can be picked up again")
	# Getting back less than was bet is not a win, and is not shown as one.
	var message := panel.get("_message") as Label
	var colors: Array[Color] = []
	for payout: int in [0, 20, 30, 40]:
		Casino.roulette_settled.emit({"number": 4, "staked": 30, "payout": payout})
		colors.append(message.get_theme_color("font_color"))
	check(message.text.contains("get 40 back"), "the outcome is said: %s" % message.text)
	check(colors[0] == colors[1] and colors[1] == colors[2], "a loss is not in a win's color")
	check(colors[3] != colors[2], "and a win is")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	Tokens.clear()


# --- Over a connection -------------------------------------------------------------


## A bet that is taken is answered without a refusal in it, and one that is
## not says why.
func _check_answers() -> void:
	check(Server.listen(PORT, "127.0.0.1") == OK, "the server listens")
	var root := Node.new()
	root.name = "Client"
	get_tree().root.add_child(root)
	var api := SceneMultiplayer.new()
	get_tree().set_multiplayer(api, root.get_path())
	var casino := (Casino.get_script() as GDScript).new() as Node
	casino.name = "Casino"
	root.add_child(casino)
	var baccarat := (BaccaratGame.get_script() as GDScript).new() as Node
	baccarat.name = "BaccaratGame"
	root.add_child(baccarat)
	var client := WebSocketMultiplayerPeer.new()
	check(client.create_client("ws://127.0.0.1:%d" % PORT) == OK, "a client starts")
	api.multiplayer_peer = client
	var here := func() -> bool: return client.get_unique_id() in multiplayer.get_peers()
	check(await _until(here), "and connects")
	# (The server gives a client its ID as it connects.)
	var id := client.get_unique_id()
	# As if it had been let in, and its player stood between the tables.
	(multiplayer.multiplayer_peer as PacketGuard).admit(id)
	Server._identities[id] = {"userId": "alice", "ready": true, "checked": Time.get_ticks_msec()}
	var controller := PlayerController.new()
	Server._players[id] = controller
	var player := Node3D.new()
	player.name = "%s%s" % [Server.PLAYER_NODE_PREFIX, id]
	_mall.add_child(player)
	_bank.users[id] = "alice"
	var replies: Array[Dictionary] = []
	var hear := func(reply: Dictionary) -> void: replies.append(reply)
	casino.connect("roulette_answered", hear)
	casino.connect("slot_answered", hear)
	baccarat.connect("answered", hear)
	var asks: Array[Array] = [
		["roulette_table", casino, "_roulette_bet", RED, 2],
		["baccarat_table", baccarat, "_bet", Baccarat.Spot.TIE, 2],
		["slot_machine", casino, "_slot_spin", 1, 1]
	]
	for ask in asks:
		var table := get_tree().get_first_node_in_group(str(ask[0])) as Node3D
		if table is SlotMachine:
			ask[3] = (table as SlotMachine).number
		player.global_position = table.global_position
		replies.clear()
		(ask[1] as Node).rpc_id(1, str(ask[2]), ask[3], ask[4])
		check(await _until(func() -> bool: return replies.size() == 1), "%s answers" % ask[0])
		check(replies[0].ok as bool and not replies[0].has("message"), "yes: %s" % replies[0])
		player.global_position = table.global_position + Vector3(50, 0, 0)
		(ask[1] as Node).rpc_id(1, str(ask[2]), ask[3], ask[4])
		check(await _until(func() -> bool: return replies.size() == 2), "and again")
		var no := not (replies[1].ok as bool) and str(replies[1].message).begins_with("Walk up to")
		check(no, "no, and why: %s" % replies[1])
	check(await _until(func() -> bool: return _bank.open.is_empty()), "every round is settled")
	client.close()
	Server._identities.erase(id)
	Server._players.erase(id)
	controller.free()
	get_tree().set_multiplayer(null, root.get_path())
	root.queue_free()
	multiplayer.multiplayer_peer = null
