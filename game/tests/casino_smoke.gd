extends Node3D
## No backend needed: checks the casino's rules and the way it handles money.
##
## - Slot machines: every possible spin is added up, and must return exactly
##   95% to the player.
## - Roulette: every bet, on every number, must pay what European roulette
##   pays, which returns 36/37 of what is staked.
## - The game server's side (casino.gd) is run against a stand-in for the
##   bank (the Bank class below, which behaves as the backend does): a whole
##   round, the betting window, the limits, a player who cannot pay, a round
##   that is called off, bets left open by a game server that stopped, and a
##   backend that is out of reach.
## - The casino room in the map: the machines, the table, the way in and out.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const LAYOUT := "../tools/mall/layout.py"

var _failed := false
var _bank: Bank
var _mall: Node3D


## The backend's token calls, kept in memory. It follows the same rules: a
## bet is open from the moment it is paid until its round is settled, called
## off or refunded, and a request sent twice counts once.
class Bank:
	extends RefCounted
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

	func refund_round(round_id: String = "") -> Dictionary:
		if not await _work("refund " + round_id):
			return _refusal(0, "UNREACHABLE")
		var bets := 0
		for bet_id: String in open.keys():
			if round_id == "" or open[bet_id].round == round_id:
				_give_back(bet_id)
				bets += 1
		return _answer("", {"bets": bets, "refunded": []})

	func count(prefix: String) -> int:
		return calls.filter(func(entry: String) -> bool: return entry.begins_with(prefix)).size()


func _ready() -> void:
	_mall = MALL.instantiate() as Node3D
	get_tree().root.add_child.call_deferred(_mall)
	await _mall.ready
	get_tree().current_scene = _mall
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check_rng()
	_check_slot_rules()
	_check_roulette_rules()
	_check_layout_file()
	_check_messages()
	_check_room()
	await _check_panels()
	await _check_opening()
	await _check_slot_play()
	await _check_round()
	await _check_late_bet()
	await _check_abort()
	await _check_outages()
	_check_requests()
	print("CASINO_SMOKE_PASS" if not _failed else "CASINO_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


# --- The rules -------------------------------------------------------------------


func _check_rng() -> void:
	check(CasinoRng.below(1) == 0, "one choice is no choice")
	var seen := PackedInt32Array()
	seen.resize(Roulette.NUMBERS)
	var inside := true
	for draw in 37000:
		var value := CasinoRng.below(Roulette.NUMBERS)
		if value < 0 or value >= Roulette.NUMBERS:
			inside = false
		else:
			seen[value] += 1
	check(inside, "random numbers stay in range")
	# 1,000 each on average. Far looser than chance allows (about 31 either
	# way is one standard deviation), so this fails only if something is wrong.
	var fair := true
	for times in seen:
		if times < 800 or times > 1200:
			fair = false
	check(fair, "every pocket comes up about as often as the others")
	var stops_ok := true
	var numbers_ok := true
	for draw in 2000:
		if not Slots.valid(Slots.spin()):
			stops_ok = false
		var pocket := Roulette.spin()
		if pocket < 0 or pocket > 36:
			numbers_ok = false
	check(stops_ok, "slot spins stop where a reel can stop")
	check(numbers_ok, "roulette spins land on 0 to 36")


func _check_slot_rules() -> void:
	check(Slots.REELS.size() == 3, "three reels")
	for reel in Slots.REELS:
		check(reel.size() == Slots.STOPS, "a reel has %d stops" % Slots.STOPS)
		check(reel.all(func(symbol: int) -> bool: return symbol >= 0 and symbol < 6), "symbols")
	# Every possible spin, added up here independently of Slots.expected_return.
	var paid := 0
	var winners := 0
	var biggest := 0
	for first in Slots.STOPS:
		for second in Slots.STOPS:
			for third in Slots.STOPS:
				var pays := Slots.payout(PackedInt32Array([first, second, third]), 1)
				paid += pays
				biggest = maxi(biggest, pays)
				if pays > 0:
					winners += 1
	check(paid == 7600, "8,000 spins of 1 token pay back 7,600: got %d" % paid)
	# In whole numbers: paid / 8000 == 95 / 100 exactly.
	check(paid * 100 == 95 * 8000, "the return to the player is exactly 95%")
	check(Slots.expected_return() == [7600, 8000, winners], "expected_return agrees")
	check(winners == 2682, "2,682 of 8,000 spins pay (33.5%%): got %d" % winners)
	check(biggest == 50, "the most a spin pays is 50 times the bet")
	check(Slots.BETS == [1, 2, 5, 10], "bets of 1, 2, 5 and 10")
	# The line the paytable shows for each prize pays that prize.
	check(Slots.multiple([0, 0, 0]) == 50, "three Sevens pay 50")
	check(Slots.multiple([1, 1, 1]) == 25, "three Tokens pay 25")
	check(Slots.multiple([2, 2, 2]) == 15, "three Stars pay 15")
	check(Slots.multiple([3, 3, 3]) == 10, "three Diamonds pay 10")
	check(Slots.multiple([4, 4, 4]) == 5, "three Bars pay 5")
	check(Slots.multiple([5, 5, 5]) == 5, "three Cherries pay 5")
	check(Slots.multiple([5, 5, 2]) == 3, "two Cherries pay 3")
	check(Slots.multiple([5, 2, 5]) == 3, "two Cherries pay 3 wherever they are")
	check(Slots.multiple([3, 5, 5]) == 3, "two Cherries pay 3 on the last reels too")
	check(Slots.multiple([5, 2, 3]) == 1, "a Cherry on the first reel returns the bet")
	check(Slots.multiple([2, 5, 3]) == 0, "a Cherry elsewhere pays nothing")
	check(Slots.multiple([0, 0, 1]) == 0, "two Sevens pay nothing")
	for row in Slots.PAYTABLE:
		var shown: Array[int] = []
		for symbol: int in row.line:
			shown.append(symbol if symbol >= 0 else Slots.Symbol.STAR)
		check(Slots.multiple(shown) == (row.pays as int), "the paytable shows what is paid")
	check(Slots.line(PackedInt32Array([0, 0, 0])) == [0, 0, 0], "every reel starts on a Seven")
	check(Slots.payout(PackedInt32Array([0, 0, 0]), 10) == 500, "a win grows with the bet")
	check(not Slots.valid(PackedInt32Array([0, 0])), "two stops are not a spin")
	check(not Slots.valid(PackedInt32Array([0, 20, 0])), "nor is a stop off the reel")


func _check_roulette_rules() -> void:
	check(Roulette.SPOTS == 49 and Roulette.NUMBERS == 37, "37 numbers and 12 outside bets")
	check(Roulette.REDS.size() == 18, "eighteen reds")
	var pockets := Roulette.POCKETS.duplicate()
	pockets.sort()
	check(pockets == range(37), "the wheel has every number once")
	# What each bet covers, counted here from the rules of the game.
	var covers: Dictionary[int, int] = {}
	for spot in Roulette.SPOTS:
		var won := 0
		var back := 0
		for number in Roulette.NUMBERS:
			if Roulette.wins(spot, number):
				won += 1
				back += Roulette.returns(spot)
		covers[spot] = won
		# 36 back for 37 staked, whatever the bet: the 2.7% house edge.
		check(back == 36, "%s returns 36 for 37 staked: %d" % [Roulette.spot_name(spot), back])
		check(not Roulette.wins(spot, 0) or spot == 0, "only a bet on 0 wins on 0")
	for spot in Roulette.NUMBERS:
		check(covers[spot] == 1 and Roulette.returns(spot) == 36, "a number pays 35 to 1")
	for spot: int in [
		Roulette.Spot.RED,
		Roulette.Spot.BLACK,
		Roulette.Spot.ODD,
		Roulette.Spot.EVEN,
		Roulette.Spot.LOW,
		Roulette.Spot.HIGH
	]:
		check(covers[spot] == 18 and Roulette.returns(spot) == 2, "even-money bets pay 1 to 1")
	for spot in range(Roulette.Spot.DOZEN_1, Roulette.SPOTS):
		check(covers[spot] == 12 and Roulette.returns(spot) == 3, "dozens and columns pay 2 to 1")
	check(Roulette.Spot.COLUMN_3 == 48, "the last spot is the third column")
	# One of each kind, by hand.
	check(Roulette.wins(17, 17) and not Roulette.wins(17, 18), "a straight bet")
	check(Roulette.wins(Roulette.Spot.RED, 32) and not Roulette.wins(Roulette.Spot.RED, 15), "red")
	check(
		Roulette.wins(Roulette.Spot.BLACK, 15) and not Roulette.wins(Roulette.Spot.BLACK, 32),
		"black"
	)
	check(Roulette.wins(Roulette.Spot.ODD, 7) and not Roulette.wins(Roulette.Spot.ODD, 8), "odd")
	check(Roulette.wins(Roulette.Spot.EVEN, 8) and not Roulette.wins(Roulette.Spot.EVEN, 7), "even")
	check(Roulette.wins(Roulette.Spot.LOW, 18) and not Roulette.wins(Roulette.Spot.LOW, 19), "low")
	check(
		Roulette.wins(Roulette.Spot.HIGH, 19) and not Roulette.wins(Roulette.Spot.HIGH, 18), "high"
	)
	check(
		Roulette.wins(Roulette.Spot.DOZEN_1, 12) and not Roulette.wins(Roulette.Spot.DOZEN_1, 13),
		"the first dozen"
	)
	check(
		Roulette.wins(Roulette.Spot.DOZEN_2, 13) and Roulette.wins(Roulette.Spot.DOZEN_2, 24),
		"the second dozen"
	)
	check(
		Roulette.wins(Roulette.Spot.DOZEN_3, 25) and Roulette.wins(Roulette.Spot.DOZEN_3, 36),
		"the third dozen"
	)
	check(
		Roulette.wins(Roulette.Spot.COLUMN_1, 1) and Roulette.wins(Roulette.Spot.COLUMN_1, 34),
		"the first column"
	)
	check(
		Roulette.wins(Roulette.Spot.COLUMN_2, 2) and Roulette.wins(Roulette.Spot.COLUMN_2, 35),
		"the second column"
	)
	check(
		Roulette.wins(Roulette.Spot.COLUMN_3, 3) and Roulette.wins(Roulette.Spot.COLUMN_3, 36),
		"the third column"
	)
	# Several bets together: 5 on 17, 10 on red, 4 on the second dozen, 2 on
	# the second column, 3 on even.
	var bets := {
		17: 5,
		Roulette.Spot.RED: 10,
		Roulette.Spot.DOZEN_2: 4,
		Roulette.Spot.COLUMN_2: 2,
		Roulette.Spot.EVEN: 3
	}
	check(Roulette.staked(bets) == 24, "bets add up")
	# 17 is black, odd, in the second dozen and the second column.
	check(Roulette.payout(bets, 17) == 5 * 36 + 4 * 3 + 2 * 3, "17 pays the number and both 2:1")
	# 14 is red, even, second dozen, second column.
	check(Roulette.payout(bets, 14) == 10 * 2 + 4 * 3 + 2 * 3 + 3 * 2, "14 pays the outside bets")
	check(Roulette.payout(bets, 0) == 0, "zero takes them all")
	check(Roulette.payout({0: 2}, 0) == 72, "unless the bet is on zero")
	check(Roulette.describe(0) == "0 green", "zero is green")
	check(Roulette.describe(23) == "23 red" and Roulette.describe(26) == "26 black", "colours")


## The model of the table is built from tools/mall/layout.py: the wheel and
## the reds there must be the game's.
func _check_layout_file() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join(LAYOUT)
	if not FileAccess.file_exists(path):
		print("casino_smoke: no tools/mall here, so the layout file is not checked")
		return
	var text := FileAccess.get_file_as_string(path)
	check(_python_list(text, "ROULETTE_POCKETS") == Roulette.POCKETS, "layout.py has the wheel")
	check(_python_list(text, "ROULETTE_REDS") == Roulette.REDS, "layout.py has the reds")


func _python_list(text: String, constant: String) -> Array[int]:
	var found: Array[int] = []
	var start := text.find("\n%s = " % constant)
	if start < 0:
		return found
	# A list in square brackets or a set in curly ones.
	var line_end := text.find("\n", start + 1)
	var curly := text.substr(start, line_end - start).contains("{")
	var open := text.find("{" if curly else "[", start)
	var close := text.find("}" if curly else "]", open)
	for part in text.substr(open + 1, close - open - 1).split(",", false):
		if part.strip_edges().is_valid_int():
			found.append(int(part.strip_edges()))
	return found


func _check_messages() -> void:
	check(
		(
			Casino.outcome_text({"number": 23, "staked": 5, "payout": 180})
			== "Roulette: 23 red. You bet 5 tokens and get 180 back."
		),
		"a win is put into words"
	)
	check(
		(
			Casino.outcome_text({"number": 0, "staked": 1, "payout": 0})
			== "Roulette: 0 green. Your 1 token lost."
		),
		"a loss is put into words"
	)
	check(
		(
			Casino.outcome_text({"cancelled": true, "staked": 12})
			== "Roulette: the round was called off. Your 12 tokens were returned."
		),
		"a refund is put into words"
	)
	check(Casino.whole(5) == 5 and Casino.whole(0) == 0, "whole numbers are taken as sent")
	for value: Variant in [5.0, 5.5, "5", null, true, [5], {"a": 5}, NAN]:
		check(Casino.whole(value) == -1, "%s is not a whole number" % str(value))


# --- The room ---------------------------------------------------------------------


func _check_room() -> void:
	var machines := get_tree().get_nodes_in_group("slot_machine")
	var numbers: Array[int] = []
	for node: Node in machines:
		numbers.append((node as SlotMachine).number)
		check(node.get_node_or_null("Body/InteractComponent") != null, "a machine can be used")
		check(node.get_node_or_null("Reels") != null, "a machine shows its reels")
	numbers.sort()
	check(numbers == [1, 2, 3, 4, 5, 6, 7, 8], "eight slot machines, numbered 1 to 8")
	var tables := get_tree().get_nodes_in_group("roulette_table")
	check(tables.size() == 1, "one roulette table")
	var table := tables[0] as RouletteTable
	check(table.get_node("Spots").get_child_count() == Roulette.SPOTS, "49 places for chips")
	check(table.get_node_or_null("Body/InteractComponent") != null, "the table can be used")
	var space := get_world_3d().direct_space_state
	# In through the lobby's front doors and back out, at knee and at head
	# height, down the middle and near each door post.
	for x: float in [-1.2, 0.0, 1.2]:
		for y: float in [0.4, 1.2, 2.3]:
			check(_clear(space, Vector3(x, y, 8.0), Vector3(x, y, 13.0)), "the doorway is open")
			check(_clear(space, Vector3(x, y, 13.0), Vector3(x, y, 8.0)), "and open going back")
	# A whole player fits through, not only a ray.
	var body := PhysicsShapeQueryParameters3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.45
	capsule.height = 2.3
	body.shape = capsule
	body.collision_mask = 1
	body.transform = Transform3D(Basis.IDENTITY, Vector3(0, 1.3, 7.5))
	body.motion = Vector3(0, 0, 6.5)
	var travel := space.cast_motion(body)
	check(is_equal_approx(travel[0], 1.0), "a player fits through the doorway: %s" % str(travel))
	# Beside the doors the front wall still stands.
	for x: float in [-4.0, 4.0]:
		check(not _clear(space, Vector3(x, 1.2, 8.0), Vector3(x, 1.2, 12.0)), "the wall is solid")
	# The casino has a floor, and walls all round.
	for point: Vector3 in [Vector3(0, 1, 11.5), Vector3(5, 1, 14), Vector3(-6.5, 1, 20.5)]:
		var ground := space.intersect_ray(
			PhysicsRayQueryParameters3D.create(point, point + Vector3.DOWN * 2, 1)
		)
		check(
			not ground.is_empty() and absf((ground.position as Vector3).y) < 0.05,
			"the casino has a floor"
		)
	var middle := Vector3(4.0, 2.6, 21.0)
	for way: Vector3 in [Vector3.RIGHT, Vector3.LEFT, Vector3.BACK]:
		check(not _clear(space, middle, middle + way * 30.0), "the casino has walls")
	# The table stands in the way; its felt is at hand height.
	var felt := space.intersect_ray(
		PhysicsRayQueryParameters3D.create(
			table.global_position + Vector3.UP * 3, table.global_position, 3
		)
	)
	check(
		not felt.is_empty() and absf((felt.position as Vector3).y - 0.92) < 0.1,
		"the roulette table is solid"
	)
	# A player standing where they would use a machine can aim at it.
	for node: Node in machines:
		var machine := node as SlotMachine
		var stand := machine.global_transform * Vector3(0, 1.6, 1.6)
		var aim := space.intersect_ray(
			PhysicsRayQueryParameters3D.create(
				stand, machine.global_transform * Vector3(0, 1.2, 0), 3
			)
		)
		check(
			(aim.get("collider") as Node) == machine.get_node("Body"),
			"machine %d can be aimed at" % machine.number
		)
		check(_clear(space, stand, stand + Vector3.DOWN * 1.5), "and stood in front of")


func _clear(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> bool:
	return space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, 1)).is_empty()


func _check_panels() -> void:
	Tokens._update(40, 40, 0)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	var machine := get_tree().get_first_node_in_group("slot_machine") as SlotMachine
	machine.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	check(InputMode.mode == InputMode.Mode.CASINO, "using a machine opens the casino panel")
	var slots := AppUI.find_children("*", "SlotPanel", true, false)
	check(slots.size() == 1, "the slot panel is shown")
	check((Tokens.get("_hud") as TokenHud).visible, "the token counter stays in view")
	check(InputMode.menu_cursor_active(), "the pointer is free for the panel")
	# A win stands though it is paid after the reels stop, and a spin that
	# answers after the panel gave up waiting is still shown.
	var panel := slots[0] as SlotPanel
	var said := panel.get("_message") as Label
	var reels := panel.get("_reels") as SlotReels
	var shows := func(text: String) -> Callable: return func() -> bool: return said.text == text
	var answer := func(reply: Dictionary) -> void:
		reply.merge({"ok": true, "machine": panel.get("_machine")})
		Casino.slot_answered.emit(reply)
	panel.call("_choose", 10)
	panel.call("_pull")
	Tokens._update(0, 40, 0)
	answer.call({"stops": PackedInt32Array([0, 0, 0]), "bet": 10, "payout": 500})
	check(await _until(shows.call("You win 500 tokens!") as Callable), "a win is announced")
	Tokens._update(40, 40, 0)
	panel.call("_choose", 1)
	panel.call("_pull")
	panel.set("_asked", Time.get_ticks_msec() - 21000)
	await get_tree().process_frame
	check(said.text.contains("slow to answer"), "the panel stops waiting after 20 seconds")
	answer.call({"ok": false, "message": "Wait for your last spin to finish."})
	check(said.text.contains("slow to answer"), "a late refusal is not shown")
	answer.call({"stops": PackedInt32Array([2, 0, 0]), "bet": 1, "payout": 0})
	check(reels.turning(), "a spin that answers late is shown")
	check(await _until(shows.call("No win this time.") as Callable), "with its result")
	var table := get_tree().get_first_node_in_group("roulette_table") as RouletteTable
	table.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	await get_tree().process_frame
	check(AppUI.find_children("*", "SlotPanel", true, false).is_empty(), "one panel at a time")
	var panels := AppUI.find_children("*", "RoulettePanel", true, false)
	check(panels.size() == 1, "using the table opens the roulette panel")
	var spots: Array = (panels[0] as RoulettePanel).get("_spots")
	check(spots.size() == Roulette.SPOTS, "a button for every bet")
	var screen := get_viewport().get_visible_rect()
	var fits := true
	var roomy := true
	for spot in spots.size():
		var button := spots[spot] as Button
		var rect := button.get_global_rect()
		if not screen.encloses(rect):
			fits = false
		if rect.size.x < 40.0 or rect.size.y < 36.0:
			roomy = false
		for other in spot:
			if rect.grow(-0.5).intersects((spots[other] as Button).get_global_rect()):
				fits = false
	check(fits, "the betting layout fits on screen and no two bets overlap")
	check(roomy, "every bet is big enough for a fingertip")
	# The table is closed by the server: the layout says so and takes nothing.
	Casino.phase = Casino.Phase.SPINNING
	Casino.roulette_changed.emit()
	check((spots[0] as Button).disabled, "no betting on screen while the wheel spins")
	Casino.phase = Casino.Phase.OPEN
	Casino.roulette_changed.emit()
	check(not (spots[0] as Button).disabled, "and betting again when it opens")
	var close := AppUI.find_children("*", "Button", true, false).filter(
		func(node: Node) -> bool: return (node as Button).text == "Close"
	)
	check(close.size() == 1, "the panel has a Close button")
	if close.size() == 1:
		(close[0] as Button).pressed.emit()
	check(InputMode.mode == InputMode.Mode.PLAYING, "closing returns to the mall")
	Tokens.clear()


# --- The game server's side ---------------------------------------------------------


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


func _phase_is(phase: Casino.Phase) -> Callable:
	return func() -> bool: return Casino.phase == phase


func _held(user_id: String) -> int:
	return _bank.balances[user_id]


## A game server starting: bets the last one left open are given back before
## any new bet is taken.
func _check_opening() -> void:
	_bank = Bank.new()
	_bank.tree = get_tree()
	_bank.users = {11: "alice", 12: "bob", 13: "cara"}
	_bank.balances = {"alice": 93, "bob": 3, "cara": 60}
	# Alice had 7 tokens on a round when the last game server stopped.
	_bank.open["bet-old"] = {"user": "alice", "amount": 7, "round": "round-old"}
	_bank.down = true
	Casino.bank = _bank
	Casino.bet_ms = 500
	Casino.closed_ms = 120
	Casino.spin_ms = 200
	Casino.result_ms = 250
	Casino.slot_ms = 150
	Casino.retry_ms = 40
	Casino.void_ms = 60
	Casino.serve()
	await _wait(0.1)
	var early := await Casino.place_bet(11, "alice", 17, 5)
	check(
		not (early.ok as bool) and str(early.message) == Casino.NOT_OPEN, "no bets before opening"
	)
	early = await Casino.play_slot(11, "alice", 1, 1)
	check(
		not (early.ok as bool) and str(early.message) == Casino.NOT_OPEN, "no spins before opening"
	)
	check(_bank.count("debit") == 0, "and nothing is taken")
	check(_bank.count("refund") >= 2, "the refund is asked for until it gets through")
	_bank.down = false
	check(await _until(func() -> bool: return Casino.is_open()), "the casino opens")
	check(_held("alice") == 100 and _bank.open.is_empty(), "left-over bets were refunded first")
	# Nobody bets: the wheel does not spin.
	var round_was := Casino.round_number
	await _wait(1.3)
	check(
		Casino.phase == Casino.Phase.OPEN and Casino.round_number == round_was,
		"the wheel does not spin for nobody"
	)


func _check_slot_play() -> void:
	var refused := await Casino.play_slot(11, "alice", 1, 3)
	check(not (refused.ok as bool), "a bet of 3 is not offered")
	for stake: int in [0, -5, 11, 1000000]:
		refused = await Casino.play_slot(11, "alice", 1, stake)
		check(not (refused.ok as bool), "a bet of %d is refused" % stake)
	refused = await Casino.play_slot(11, "alice", 99, 1)
	check(not (refused.ok as bool), "there is no machine 99")
	refused = await Casino.play_slot(12, "bob", 1, 5)
	check(
		not (refused.ok as bool) and str(refused.message).contains("enough tokens"),
		"a player who cannot pay is told so"
	)
	check(_held("bob") == 3 and _held("alice") == 100, "refused spins take nothing")
	check(_bank.open.is_empty(), "and leave no bet open")
	var shown: Array[PackedInt32Array] = []
	var show := func(_machine: int, stops: PackedInt32Array) -> void: shown.append(stops)
	Casino.slot_spun.connect(show)
	var spin := await Casino.play_slot(11, "alice", 1, 5)
	Casino.slot_spun.disconnect(show)
	check(spin.ok as bool, "a spin is taken")
	var stops: PackedInt32Array = spin.stops
	check(Slots.valid(stops), "it stops where a reel can stop")
	check((spin.payout as int) == Slots.payout(stops, 5), "it pays what the paytable says")
	check(_held("alice") == 95, "the bet is taken before the reels turn")
	check(_bank.open.size() == 1, "and held open while they turn")
	refused = await Casino.play_slot(11, "alice", 2, 1)
	check(not (refused.ok as bool), "one spin at a time for a player")
	refused = await Casino.play_slot(13, "cara", 1, 1)
	check(not (refused.ok as bool), "one spin at a time on a machine")
	var other := await Casino.play_slot(13, "cara", 2, 1)
	check(other.ok as bool, "another machine is free")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "the spins are settled")
	check(_held("alice") == 95 + (spin.payout as int), "the win is paid when the reels stop")
	check(_held("cara") == 59 + (other.payout as int), "to each player their own")
	# Many spins, one after another: every token is accounted for.
	Casino.slot_ms = 0
	_bank.balances["alice"] = 5000
	_bank.earned["alice"] = 0
	_bank.credits.clear()
	var expected := 5000
	var gained := 0
	for index in 300:
		var stake := Slots.BETS[index % 4]
		var result := await Casino.play_slot(11, "alice", 1 + index % 8, stake)
		if not (result.ok as bool):
			check(false, "spin %d was refused: %s" % [index, str(result.message)])
			break
		expected += (result.payout as int) - stake
		gained += maxi((result.payout as int) - stake, 0)
	check(_held("alice") == expected, "300 spins: the balance is bets and wins, nothing else")
	check(_bank.earned["alice"] == gained, "only winnings above the stake count as earned")
	check(_bank.open.is_empty(), "no spin is left open")
	var keys: Dictionary[String, bool] = {}
	for credit in _bank.credits:
		keys[str(credit.key)] = true
	check(keys.size() == _bank.credits.size(), "every payment has its own ID")
	Casino.slot_ms = 150
	_bank.balances["alice"] = 100


## One whole round of roulette, with three players.
func _check_round() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.earned = {}
	_bank.calls.clear()
	_bank.credits.clear()
	var round_was := Casino.round_number
	var history_was := Casino.history.size()
	# Requests that are not bets.
	for spot: int in [-1, 49, 1000]:
		var refused := await Casino.place_bet(11, "alice", spot, 1)
		check(not (refused.ok as bool), "there is no spot %d" % spot)
	for amount: int in [0, -1, 11, 1000000]:
		var refused := await Casino.place_bet(11, "alice", 17, amount)
		check(not (refused.ok as bool), "a bet of %d is refused" % amount)
	var poor := await Casino.place_bet(12, "bob", Roulette.Spot.EVEN, 5)
	check(
		not (poor.ok as bool) and str(poor.message).contains("enough tokens"),
		"a player who cannot pay is told so"
	)
	check(_held("bob") == 3 and _bank.open.is_empty(), "and nothing is taken")
	check(Casino.phase == Casino.Phase.OPEN, "refused bets do not start the countdown")
	# The first bet starts it.
	var first := await Casino.place_bet(11, "alice", 17, 10)
	check((first.ok as bool) and (first.mine as int) == 10, "a bet is taken")
	check(Casino.phase == Casino.Phase.BETTING, "the first bet starts the countdown")
	check(_held("alice") == 90, "its tokens are taken at once")
	var more := await Casino.place_bet(11, "alice", 17, 1)
	check(not (more.ok as bool), "at most 10 on one spot")
	var alice := {17: 10}
	for spot: int in [
		Roulette.Spot.RED, Roulette.Spot.ODD, Roulette.Spot.LOW, Roulette.Spot.DOZEN_1
	]:
		var bet := await Casino.place_bet(11, "alice", spot, 5)
		bet = await Casino.place_bet(11, "alice", spot, 5)
		check((bet.ok as bool) and (bet.mine as int) == 10, "bets on a spot add up")
		alice[spot] = 10
	more = await Casino.place_bet(11, "alice", 5, 1)
	check(not (more.ok as bool), "at most 50 on the table")
	check(_held("alice") == 50, "alice has 50 on the table")
	var cara := {Roulette.Spot.BLACK: 5, 0: 5}
	for spot: int in cara:
		check((await Casino.place_bet(13, "cara", spot, 5)).ok as bool, "cara bets")
	var bob := {Roulette.Spot.EVEN: 2}
	check((await Casino.place_bet(12, "bob", Roulette.Spot.EVEN, 2)).ok as bool, "bob bets")
	check(_held("bob") == 1 and _held("cara") == 50, "their tokens are taken")
	check(
		Casino.table[17] == 10 and Casino.table[Roulette.Spot.EVEN] == 2 and Casino.table[0] == 5,
		"the chips are on the table"
	)
	check(_bank.open.size() == 12, "every bet is held open")
	check(_bank.count("credit") == 0, "nothing is paid before the result")
	# No more bets.
	check(await _until(_phase_is(Casino.Phase.CLOSED)), "the betting window closes")
	var late := await Casino.place_bet(13, "cara", 5, 1)
	check(
		not (late.ok as bool) and str(late.message).contains("No more bets"),
		"no bet after the window closes"
	)
	check(Casino.number == -1, "the result is not drawn while bets are settling")
	check(await _until(_phase_is(Casino.Phase.SPINNING)), "the wheel spins")
	var result := Casino.number
	check(result >= 0 and result <= 36, "a pocket is drawn")
	late = await Casino.place_bet(13, "cara", 5, 1)
	check(not (late.ok as bool), "no bet while the wheel spins")
	check(_bank.count("credit") == 0, "nothing is paid while the wheel spins")
	check(_held("cara") == 50, "and a refused bet takes nothing")
	check(await _until(_phase_is(Casino.Phase.RESULT)), "the ball lands")
	late = await Casino.place_bet(13, "cara", 5, 1)
	check(not (late.ok as bool), "no bet while the result is shown")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "every bet is settled")
	# Nobody here is connected, so this is also a player who left mid-round.
	var wins := {
		"alice": Roulette.payout(alice, result),
		"bob": Roulette.payout(bob, result),
		"cara": Roulette.payout(cara, result)
	}
	check(_held("alice") == 50 + (wins.alice as int), "alice is paid what her bets came to")
	check(_held("bob") == 1 + (wins.bob as int), "bob is paid what his bet came to")
	check(_held("cara") == 50 + (wins.cara as int), "cara is paid what her bets came to")
	var winners := 0
	for user_id: String in wins:
		if (wins[user_id] as int) > 0:
			winners += 1
	check(_bank.credits.size() == winners, "one payment for each winner")
	var stakes := {"alice": 50, "bob": 2, "cara": 10}
	for credit in _bank.credits:
		var user_id := str(credit.user)
		check((credit.amount as int) == (wins[user_id] as int), "the payment is the whole win")
		check(
			(credit.earned as int) == maxi((wins[user_id] as int) - (stakes[user_id] as int), 0),
			"only the gain counts as earned"
		)
		check(str(credit.key).ends_with(":win"), "the payment is named after its round")
	check(_bank.count("close") == 1, "the losing bets are closed")
	check(await _until(_phase_is(Casino.Phase.OPEN)), "the next round opens")
	check(Casino.round_number == round_was + 1, "it is a new round")
	check(Casino.history.size() == history_was + 1, "the result is remembered")
	check(Casino.history[Casino.history.size() - 1] == result, "newest last")
	var empty := true
	for tokens in Casino.table:
		if tokens != 0:
			empty = false
	check(empty and Casino.number == -1, "the table is cleared")


## A bet whose tokens are still being taken when the window closes: the wheel
## waits for it, and it is in the round.
func _check_late_bet() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.credits.clear()
	check((await Casino.place_bet(11, "alice", Roulette.Spot.RED, 10)).ok as bool, "alice bets")
	check((await Casino.place_bet(11, "alice", Roulette.Spot.BLACK, 10)).ok as bool, "both ways")
	# Two bets from one player on their way at the same time: both count.
	_bank.delay = 0.1
	var pair: Array[Dictionary] = []
	var both := func(spot: int) -> void: pair.append(await Casino.place_bet(12, "bob", spot, 1))
	both.call(7)
	both.call(Roulette.Spot.COLUMN_1)
	_bank.delay = 0.0
	check(await _until(func() -> bool: return pair.size() == 2), "two bets at once are answered")
	check((pair[0].ok as bool) and (pair[1].ok as bool), "and both are taken")
	var bobs: Dictionary = (Casino.get("_bets") as Dictionary).get("bob", {})
	check(
		bobs == {7: 1, Roulette.Spot.COLUMN_1: 1},
		"both are on the table for the player: %s" % str(bobs)
	)
	check(_held("bob") == 1, "and both are paid for")
	# Sent just before the window closes, and the bank is slow to answer.
	await _wait(0.35)
	_bank.delay = 0.9
	var slow := [{}]
	var send := func() -> void: slow[0] = await Casino.place_bet(13, "cara", Roulette.Spot.RED, 5)
	send.call()
	# The limits count a bet that is on its way.
	_bank.delay = 0.0
	var over := await Casino.place_bet(13, "cara", Roulette.Spot.RED, 10)
	check(not (over.ok as bool), "a bet on its way counts towards the limit")
	check(await _until(_phase_is(Casino.Phase.CLOSED)), "the window closes")
	await _wait(0.3)
	check(
		Casino.phase == Casino.Phase.CLOSED and Casino.number == -1,
		"the wheel waits for a bet that is being paid for"
	)
	check(await _until(func() -> bool: return not (slow[0] as Dictionary).is_empty()), "it arrives")
	check((slow[0] as Dictionary).ok as bool, "and counts")
	check(await _until(_phase_is(Casino.Phase.RESULT)), "then the wheel spins")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "and the round is settled")
	var result := Casino.number
	var red := Roulette.wins(Roulette.Spot.RED, result)
	check(_held("cara") == 55 + (10 if red else 0), "the late bet is paid like any other")
	check(_held("alice") == 80 + (20 if result != 0 else 0), "red and black: one of them wins")
	check(
		_held("bob") == 1 + Roulette.payout({7: 1, Roulette.Spot.COLUMN_1: 1}, result),
		"two bets placed at once are both paid"
	)
	check(await _until(_phase_is(Casino.Phase.OPEN)), "the next round opens")


## A round that is called off: everyone gets their bets back.
func _check_abort() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.credits.clear()
	_bank.calls.clear()
	var round_was := Casino.round_number
	Casino.abort_round()
	check(Casino.round_number == round_was, "an empty round is not called off")
	check((await Casino.place_bet(11, "alice", 4, 10)).ok as bool, "alice bets")
	check((await Casino.place_bet(11, "alice", Roulette.Spot.ODD, 7)).ok as bool, "twice")
	check((await Casino.place_bet(12, "bob", 4, 3)).ok as bool, "bob bets all he has")
	check(_held("alice") == 83 and _held("bob") == 0, "their tokens are taken")
	# A bet whose tokens are on their way when the round is called off.
	_bank.delay = 0.3
	var slow := [{}]
	var send := func() -> void: slow[0] = await Casino.place_bet(13, "cara", 9, 8)
	send.call()
	_bank.delay = 0.0
	await Casino.abort_round()
	check(_held("alice") == 100 and _held("bob") == 3, "every bet is returned")
	check(_bank.credits.is_empty(), "and nothing is paid as a win")
	check(Casino.phase == Casino.Phase.OPEN, "a new round is open")
	check(Casino.round_number == round_was + 1, "under a new number")
	check(Casino.table[4] == 0, "with a clear table")
	check(
		await _until(func() -> bool: return not (slow[0] as Dictionary).is_empty()), "the late bet"
	)
	check(not ((slow[0] as Dictionary).ok as bool), "does not count")
	check(await _until(func() -> bool: return _held("cara") == 60), "and is returned as well")
	check(_bank.open.is_empty(), "nothing is left open")
	check(Casino.phase == Casino.Phase.OPEN, "and it did not start the new round")
	# Called off while the wheel is spinning: the same.
	check((await Casino.place_bet(11, "alice", 4, 10)).ok as bool, "alice bets again")
	check(await _until(_phase_is(Casino.Phase.SPINNING)), "the wheel spins")
	await Casino.abort_round()
	check(_held("alice") == 100 and _bank.open.is_empty(), "a spinning round is refunded too")
	check(_bank.credits.is_empty(), "and nobody is paid for it")
	await _wait(0.6)
	check(Casino.phase == Casino.Phase.OPEN and _held("alice") == 100, "its result never counts")


## The backend out of reach at the worst moments.
func _check_outages() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.credits.clear()
	# Nothing reaches the backend: the bet is refused and nothing is taken.
	_bank.down = true
	var bet := await Casino.place_bet(11, "alice", 17, 5)
	check(
		not (bet.ok as bool) and str(bet.message) == Casino.UNCONFIRMED,
		"an unanswered bet is refused"
	)
	check(Casino.phase == Casino.Phase.OPEN, "and does not start a round")
	_bank.down = false
	# The backend takes the tokens but its answer is lost: the bet is still
	# refused, and the tokens come back.
	_bank.lose_reply = true
	bet = await Casino.place_bet(11, "alice", 17, 5)
	var spin := await Casino.play_slot(13, "cara", 3, 10)
	_bank.lose_reply = false
	check(not (bet.ok as bool) and not (spin.ok as bool), "a bet with a lost answer is refused")
	check(_held("alice") == 95 and _held("cara") == 50, "though its tokens were taken")
	check(
		await _until(func() -> bool: return _held("alice") == 100 and _held("cara") == 60),
		"they are returned soon after"
	)
	check(_bank.open.is_empty() and Casino.phase == Casino.Phase.OPEN, "and no bet is left")
	check((await Casino.play_slot(13, "cara", 3, 1)).ok as bool, "the machine is free again")
	check(await _until(func() -> bool: return _bank.open.is_empty()), "that spin is settled")
	# The backend goes away when a win is due: it is paid when it comes back,
	# once. Red and black together, so that one of them wins (unless zero).
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.credits.clear()
	_bank.calls.clear()
	check((await Casino.place_bet(11, "alice", Roulette.Spot.RED, 10)).ok as bool, "red")
	check((await Casino.place_bet(11, "alice", Roulette.Spot.BLACK, 10)).ok as bool, "black")
	check(await _until(_phase_is(Casino.Phase.SPINNING)), "the wheel spins")
	_bank.failing_credits = 3
	check(await _until(func() -> bool: return _bank.open.is_empty()), "the round is settled")
	if Casino.number != 0:
		check(_bank.count("credit") == 4, "the win is asked for until it is paid")
		check(_bank.credits.size() == 1 and _held("alice") == 100, "and paid once")
	else:
		check(_held("alice") == 80, "zero: both bets lose")
	_bank.failing_credits = 0
	check(await _until(_phase_is(Casino.Phase.OPEN)), "the next round opens")


## The checks made on what a player's game sends, before anything else.
func _check_requests() -> void:
	# The rate limit: a burst, then a steady trickle.
	var now := 1000000
	for index in Casino.BURST:
		check(Casino.allowed(77, now), "a burst of requests is allowed")
	check(not Casino.allowed(77, now), "then no more")
	check(not Casino.allowed(77, now + 100), "not straight away")
	check(Casino.allowed(77, now + int(Casino.REFILL_SECONDS * 1000.0) + 100), "one a little later")
	check(not Casino.allowed(77, now + int(Casino.REFILL_SECONDS * 1000.0) + 110), "and only one")
	check(Casino.allowed(78, now), "each player has their own allowance")
	var later := now + 3600000
	for index in Casino.BURST:
		check(Casino.allowed(77, later), "the allowance fills up again")
	check(not Casino.allowed(77, later), "but never beyond a burst")
	# Reach: a player must be standing at a machine or the table to play it.
	var machine := Casino._slot_machine(1)
	var table := Casino._roulette_table()
	check(machine != null and table != null, "the server finds the machines and the table")
	var player := Node3D.new()
	player.name = "%s%d" % [Server.PLAYER_NODE_PREFIX, 77]
	_mall.add_child(player)
	player.global_position = machine.global_transform * Vector3(0, 0, 1.5)
	check(Casino.near(77, machine, Casino.SLOT_REACH), "a player at a machine can play it")
	check(not Casino.near(77, Casino._slot_machine(8), Casino.SLOT_REACH), "but not one far off")
	check(not Casino.near(78, machine, Casino.SLOT_REACH), "and nobody plays from nowhere")
	player.global_position = Vector3(0, 0, 0)
	check(not Casino.near(77, machine, Casino.SLOT_REACH), "nor from the lobby")
	check(not Casino.near(77, table, Casino.TABLE_REACH), "the table is out of reach there too")
	player.global_position = table.global_position + Vector3(0, 0, -2.0)
	check(Casino.near(77, table, Casino.TABLE_REACH), "a player at the table can bet")
	player.global_position = table.global_position + Vector3(3.4, 0, 0)
	check(Casino.near(77, table, Casino.TABLE_REACH), "from either end")
	player.queue_free()
	check(Casino.SLOT_REACH < 6.0 and Casino.TABLE_REACH < 8.0, "reach stays within the room")


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("CASINO_SMOKE_FAIL: " + description)
