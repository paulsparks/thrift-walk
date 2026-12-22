extends Node3D
## No backend needed: checks the casino's two card tables.
##
## - Baccarat: every way the cards can fall is dealt and added up, and each
##   bet must return exactly what the rules say it does.
## - Blackjack: hands are scored and paid as the rules say, and the return of
##   the game played as well as it can be is worked out from those rules.
## - The game server's side (baccarat_game.gd, blackjack_game.gd) is run
##   against the stand-in for the bank that casino_smoke.gd has: whole rounds
##   and hands dealt from known cards, the limits, doubles and splits, a
##   player who cannot pay or does not act, and a backend out of reach.
## - The two tables in the map. (tables_smoke.gd checks how they are played
##   on screen.)
##
## Run with THRIFT_API_URL=http://127.0.0.1:1.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const CasinoSmoke := preload("res://tests/casino_smoke.gd")
const RANKS: Array[String] = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"]
# Every way six cards can fall, counted in thirteenths: 13 to the sixth.
const WAYS := 4826809

var _failed := false
var _bank: CasinoSmoke.Bank
var _mall: Node3D
# For the best return at blackjack: what is already worked out.
var _memo: Dictionary[String, float] = {}
var _dealt: Dictionary[String, Dictionary] = {}


func _ready() -> void:
	_mall = MALL.instantiate() as Node3D
	get_tree().root.add_child.call_deferred(_mall)
	await _mall.ready
	get_tree().current_scene = _mall
	await get_tree().physics_frame
	_check_cards()
	_check_baccarat_rules()
	_check_baccarat_returns()
	_check_blackjack_rules()
	_check_blackjack_return()
	_check_room()
	await _check_opening()
	await _check_baccarat_rounds()
	await _check_baccarat_limits()
	_check_baccarat_client()
	await _check_blackjack_hands()
	await _check_blackjack_moves()
	await _check_blackjack_trouble()
	await _check_blackjack_books()
	print("CARDS_SMOKE_PASS" if not _failed else "CARDS_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("CARDS_SMOKE_FAIL: " + description)


## Cards by name, in spades: "K 5 A" is a king, a five and an ace.
func _hand(names: String) -> PackedInt32Array:
	var cards := PackedInt32Array()
	for card_name in names.split(" ", false):
		cards.append(RANKS.find(card_name))
	return cards


func _stack(names: String) -> Array[int]:
	var cards: Array[int] = []
	cards.assign(_hand(names))
	return cards


# --- The rules -------------------------------------------------------------------


func _check_cards() -> void:
	var seen: Dictionary[String, bool] = {}
	var reds := 0
	for card in Cards.COUNT:
		seen["%d of %d" % [Cards.rank(card), Cards.suit(card)]] = true
		reds += 1 if Cards.is_red(card) else 0
	check(seen.size() == 52 and reds == 26, "52 different cards, half of them red")
	check(Cards.rank(13) == Cards.ACE and Cards.suit(13) == Cards.Suit.HEARTS, "card 13")
	check(
		Cards.valid(0) and Cards.valid(51) and not Cards.valid(52) and not Cards.valid(-1), "0-51"
	)
	for turn in 200:
		check(Cards.valid(Cards.draw()), "a drawn card is a card")
	check(Cards.hand(PackedInt32Array([0, 51]), 3).size() == 2, "a hand from a message")
	check(Cards.hand(PackedInt32Array([0, 52]), 3).is_empty(), "but not with a card that is none")
	check(Cards.hand(PackedInt32Array([0, 1, 2, 3]), 3).is_empty(), "nor with too many")
	check(
		Cards.hand("0 1", 3).is_empty() and Cards.hand(null, 3).is_empty(), "nor of anything else"
	)


func _check_baccarat_rules() -> void:
	check(Baccarat.value(_hand("A")[0]) == 1 and Baccarat.value(_hand("9")[0]) == 9, "pips count")
	for picture in _hand("10 J Q K"):
		check(Baccarat.value(picture) == 0, "tens and pictures count nothing")
	check(Baccarat.total(_hand("7 8")) == 5 and Baccarat.total(_hand("K 9 A")) == 0, "last digit")
	# A natural: nobody draws.
	var hands := _round(_hand("9 2 K K 5 5"))
	check(hands[0] == _hand("9 K") and hands[1] == _hand("2 K"), "a natural stands")
	check(Baccarat.winner(hands[0], hands[1]) == Baccarat.Spot.PLAYER, "and wins")
	# The Player draws on 5 and stands on 6; the Banker on 5 draws if they stood.
	hands = _round(_hand("K A 5 2 K 4"))
	check(hands[0] == _hand("K 5 K") and hands[1] == _hand("A 2 4"), "both draw")
	check(Baccarat.barred(hands[0], hands[1]), "a Banker win with three cards making 7")
	check(Baccarat.returns(Baccarat.Spot.BANKER, hands[0], hands[1]) == 1, "returns the bet")
	check(Baccarat.returns(Baccarat.Spot.PLAYER, hands[0], hands[1]) == 0, "Player loses")
	hands = _round(_hand("K 3 6 2 9 9"))
	check(hands[0] == _hand("K 6") and hands[1] == _hand("3 2 9"), "the Player stands on 6")
	# The Banker's table, against what the Player's third card counts.
	var draws := {3: "0123456 79", 4: "  234567", 5: "    4567", 6: "      67", 7: ""}
	for held in range(0, 8):
		for third in 10:
			var wanted := held <= 2 or str(draws.get(held, "")).contains(str(third))
			check(
				Baccarat.banker_draws(held, third) == wanted,
				"Banker on %d against %d" % [held, third]
			)
		check(Baccarat.banker_draws(held, -1) == (held <= 5), "Banker on %d, Player stood" % held)
	var tie := _round(_hand("4 4 3 3 K K"))
	check(Baccarat.winner(tie[0], tie[1]) == Baccarat.Spot.TIE, "7 and 7 tie")
	check(Baccarat.returns(Baccarat.Spot.TIE, tie[0], tie[1]) == 9, "a tie pays 8 to 1")
	check(Baccarat.returns(Baccarat.Spot.PLAYER, tie[0], tie[1]) == 1, "and returns the rest")
	check(Baccarat.payout({0: 4, 1: 6, 2: 2}, tie[0], tie[1]) == 4 + 6 + 18, "all together")
	check(Baccarat.describe(tie[0], tie[1]) == "A tie at 7", "a tie is announced")
	check(Baccarat.describe(_hand("9 K"), _hand("2 K")) == "Player wins, 9 to 2", "and a win")
	check(Baccarat.valid(_hand("9 K"), _hand("2 K")), "a round the rules can deal")
	check(not Baccarat.valid(_hand("9 K 5"), _hand("2 K")), "no third card on a natural")
	check(not Baccarat.valid(_hand("K 6"), _hand("3 2")), "nor a Banker who should have drawn")
	check(not Baccarat.valid(_hand("K"), _hand("3 2")), "nor half a hand")


## Deals every way six cards can fall and adds up what each bet brings back.
## Only what a card counts matters, so a ten stands for the four ranks that
## count nothing, and rounds that use fewer cards are dealt once.
func _check_baccarat_returns() -> void:
	var card_of: Array[int] = [9, 0, 1, 2, 3, 4, 5, 6, 7, 8]
	var ranks: Array[int] = [4, 1, 1, 1, 1, 1, 1, 1, 1, 1]
	var back: Array[int] = [0, 0, 0]
	var pack := PackedInt32Array([0, 0, 0, 0, 0, 0])
	for first in 10000:
		var ways := 1
		var digits := first
		for index in 4:
			pack[index] = card_of[digits % 10]
			ways *= ranks[digits % 10]
			digits /= 10
		pack[4] = 0
		pack[5] = 0
		var hands := _round(pack)
		if hands[0].size() + hands[1].size() == 4:
			_add_returns(back, hands, ways * 169)
			continue
		for fifth in 10:
			pack[4] = card_of[fifth]
			pack[5] = 0
			hands = _round(pack)
			var used := hands[0].size()
			used += hands[1].size()
			if used == 5:
				_add_returns(back, hands, ways * ranks[fifth] * 13)
				continue
			for sixth in 10:
				pack[5] = card_of[sixth]
				_add_returns(back, _round(pack), ways * ranks[fifth] * ranks[sixth])
	# In 4,826,809ths of what is staked.
	check(back[Baccarat.Spot.PLAYER] == 4767529, "Player returns 98.77%%: %d" % back[0])
	check(back[Baccarat.Spot.BANKER] == 4777343, "Banker returns 98.98%%: %d" % back[1])
	check(back[Baccarat.Spot.TIE] == 4145409, "a tie returns 85.88%%: %d" % back[2])
	for spot in Baccarat.SPOTS:
		check(back[spot] < WAYS, "the house keeps an edge on %s" % Baccarat.spot_name(spot))


func _add_returns(back: Array[int], hands: Array[PackedInt32Array], ways: int) -> void:
	for spot in Baccarat.SPOTS:
		back[spot] += ways * Baccarat.returns(spot, hands[0], hands[1])


## What the rules deal from `pack`: the Player's hand, then the Banker's.
func _round(pack: PackedInt32Array) -> Array[PackedInt32Array]:
	var dealt := Baccarat.play(pack)
	return [dealt.player as PackedInt32Array, dealt.banker as PackedInt32Array]


func _check_blackjack_rules() -> void:
	check(Blackjack.total(_hand("K 7")) == 17 and not Blackjack.soft(_hand("K 7")), "hard 17")
	check(Blackjack.total(_hand("A 6")) == 17 and Blackjack.soft(_hand("A 6")), "soft 17")
	check(
		Blackjack.total(_hand("A 6 K")) == 17 and not Blackjack.soft(_hand("A 6 K")), "hard again"
	)
	check(Blackjack.total(_hand("A A 9")) == 21 and Blackjack.total(_hand("A A K K")) == 22, "aces")
	check(Blackjack.bust(_hand("K 6 6")) and not Blackjack.bust(_hand("K 6 5")), "over 21 is bust")
	check(Blackjack.natural(_hand("A K")) and Blackjack.natural(_hand("10 A")), "a blackjack")
	check(not Blackjack.natural(_hand("7 7 7")), "21 in three cards is not one")
	check(
		Blackjack.pair(_hand("8 8")) and Blackjack.pair(_hand("K 10")), "cards that count the same"
	)
	check(not Blackjack.pair(_hand("8 9")) and not Blackjack.pair(_hand("8 8 8")), "and not")
	check(
		Blackjack.dealer_draws(_hand("K 6")) and not Blackjack.dealer_draws(_hand("K 7")), "to 17"
	)
	check(not Blackjack.dealer_draws(_hand("A 6")), "the dealer stands on soft 17")
	check(Blackjack.dealer_peeks(_hand("A")[0]) and Blackjack.dealer_peeks(_hand("Q")[0]), "peeks")
	check(not Blackjack.dealer_peeks(_hand("9")[0]), "but not under a nine")
	var dealer := _hand("K 8")
	check(Blackjack.returns(_hand("K 9"), 4, dealer) == 8, "a better hand pays 1 to 1")
	check(Blackjack.returns(_hand("K 8"), 4, dealer) == 4, "the same total returns the bet")
	check(Blackjack.returns(_hand("K 7"), 4, dealer) == 0, "a worse hand loses")
	check(Blackjack.returns(_hand("K 6 9"), 4, _hand("K 6 K")) == 0, "a bust loses to a bust")
	check(Blackjack.returns(_hand("K 6"), 4, _hand("K 6 K")) == 8, "the dealer's bust pays")
	check(Blackjack.returns(_hand("A K"), 4, dealer) == 10, "a blackjack pays 3 to 2")
	check(Blackjack.returns(_hand("A K"), 4, _hand("7 7 7")) == 10, "against 21 as well")
	check(Blackjack.returns(_hand("A K"), 4, _hand("K A")) == 4, "two blackjacks return the bet")
	check(Blackjack.returns(_hand("7 7 7"), 4, _hand("K A")) == 0, "21 loses to a blackjack")
	check(Blackjack.returns(_hand("A K"), 4, dealer, true) == 8, "21 on a split hand pays 1 to 1")
	for stake in Blackjack.BETS:
		check(stake % 2 == 0, "a bet of %d pays a whole number at 3 to 2" % stake)
	check(Blackjack.describe(_hand("A K")) == "blackjack", "a blackjack is named")
	check(Blackjack.describe(_hand("A 6")) == "soft 17", "and a soft hand")
	check(Blackjack.describe(_hand("K 6 9")) == "bust", "and a bust")


## The most a player can expect back for each token first bet, by trying
## every move at every turn of the cards: 99.43%.
func _check_blackjack_return() -> void:
	var expected := 0.0
	for showing in 10:
		for first in 10:
			for second in 10:
				var chance := _chance(showing) * _chance(first) * _chance(second)
				expected += chance * _opening(_cards(first, second), _card(showing))
	check(absf(expected - 0.9942961) < 0.000001, "the best play returns 99.43%%: %f" % expected)
	check(expected < 1.0, "the house keeps an edge at blackjack")


## One card for each thing a card can count: an ace, a two to a nine, a ten.
func _card(index: int) -> int:
	return index


func _cards(first: int, second: int) -> PackedInt32Array:
	return PackedInt32Array([_card(first), _card(second)])


## How likely that card is: four ranks in thirteen count ten.
func _chance(index: int) -> float:
	return (4.0 if index == 9 else 1.0) / 13.0


## What two dealt cards bring back for a bet of 1 against the dealer's card
## `showing`, played as well as they can be.
func _opening(cards: PackedInt32Array, showing: int) -> float:
	# The dealer has a blackjack: the hand ends before any move.
	var hole := (
		9 if Cards.rank(showing) == Cards.ACE else (0 if Blackjack.value(showing) == 10 else -1)
	)
	var theirs := _chance(hole) if hole >= 0 else 0.0
	var lost := 0.0
	if hole >= 0:
		lost = Blackjack.returns(cards, 2, PackedInt32Array([showing, _card(hole)])) / 2.0
	if Blackjack.natural(cards):
		return theirs * lost + (1.0 - theirs) * 2.5
	var best := _first(cards, showing, false)
	if Blackjack.pair(cards):
		# Split: two hands, each this card and one more. Aces stop there.
		var halves := 0.0
		for next in 10:
			var half := PackedInt32Array([cards[0], _card(next)])
			if Cards.rank(cards[0]) == Cards.ACE:
				halves += _chance(next) * _stand(half, showing, true)
			else:
				halves += _chance(next) * _first(half, showing, true)
		# Two bets ride on them, and one bet's worth was staked first.
		best = maxf(best, 2.0 * halves - 1.0)
	return theirs * lost + (1.0 - theirs) * best


## The best of standing, hitting and doubling on two cards.
func _first(cards: PackedInt32Array, showing: int, split: bool) -> float:
	var doubled := 0.0
	for next in 10:
		var more := cards.duplicate()
		more.append(_card(next))
		doubled += _chance(next) * _stand(more, showing, split)
	# A double puts two bets on the hand: 2 back for each, less the second bet.
	return maxf(_later(cards, showing, split), 2.0 * doubled - 1.0)


## The best of standing and hitting.
func _later(cards: PackedInt32Array, showing: int, split: bool) -> float:
	if Blackjack.bust(cards):
		return 0.0
	var key := "%d %s %d %s" % [Blackjack.total(cards), Blackjack.soft(cards), showing, split]
	if cards.size() > 2 and _memo.has(key):
		return _memo[key]
	var hit := 0.0
	for next in 10:
		var more := cards.duplicate()
		more.append(_card(next))
		hit += _chance(next) * _later(more, showing, split)
	var best := maxf(_stand(cards, showing, split), hit)
	if cards.size() > 2:
		_memo[key] = best
	return best


## What standing on `cards` brings back for a bet of 1, the dealer having no
## blackjack.
func _stand(cards: PackedInt32Array, showing: int, split: bool) -> float:
	var back := 0.0
	var ends := _dealer(showing)
	for total: int in ends:
		# A hand of the dealer's that ends on that total, or bust.
		var dealer := _hand("K 2 %s" % RANKS[total - 13]) if total <= 21 else _hand("K 6 K")
		back += (ends[total] as float) * Blackjack.returns(cards, 2, dealer, split) / 2.0
	return back


## How the dealer's hand ends when `showing` is face up and there is no
## blackjack: total (22 for a bust) -> how likely.
func _dealer(showing: int) -> Dictionary:
	var key := str(showing)
	if not _dealt.has(key):
		var ends: Dictionary = {}
		var left := 0.0
		for hole in 10:
			var cards := PackedInt32Array([showing, _card(hole)])
			if not Blackjack.natural(cards):
				left += _chance(hole)
				_draw_out(cards, _chance(hole), ends)
		for total: int in ends:
			ends[total] = (ends[total] as float) / left
		_dealt[key] = ends
	return _dealt[key]


func _draw_out(cards: PackedInt32Array, chance: float, ends: Dictionary) -> void:
	if not Blackjack.dealer_draws(cards):
		var total := mini(Blackjack.total(cards), 22)
		ends[total] = (ends.get(total, 0.0) as float) + chance
		return
	for next in 10:
		var more := cards.duplicate()
		more.append(_card(next))
		_draw_out(more, chance * _chance(next), ends)


# --- The room and the panels ------------------------------------------------------


func _check_room() -> void:
	for game: String in ["baccarat", "blackjack"]:
		var tables := get_tree().get_nodes_in_group(game + "_table")
		check(tables.size() == 1, "one %s table" % game)
		var table := tables[0] as Node3D
		check(table.get_node_or_null("Body/InteractComponent") != null, "it can be used")
		check(table.get_node_or_null("Cards") is Marker3D, "it has a place for the cards")
		check(absf(table.global_position.z - 21.5) < 0.01, "it stands beyond the roulette table")
		# The cloth is at hand height, and a player can stand in front of it.
		var space := get_world_3d().direct_space_state
		var over := table.global_transform * Vector3(0, 3, 0.5)
		var felt := space.intersect_ray(
			PhysicsRayQueryParameters3D.create(over, over + Vector3.DOWN * 3, 3)
		)
		check(
			not felt.is_empty() and absf((felt.position as Vector3).y - 0.92) < 0.1,
			"the %s table is solid" % game
		)
		var stand := table.global_transform * Vector3(0, 1.6, 2.0)
		check(
			(
				space
				. intersect_ray(PhysicsRayQueryParameters3D.create(stand, stand + Vector3.DOWN, 1))
				. is_empty()
			),
			"there is room to stand at it"
		)
		var aim := space.intersect_ray(
			PhysicsRayQueryParameters3D.create(
				stand, table.global_transform * Vector3(0, 0.95, 0.6), 3
			)
		)
		check((aim.get("collider") as Node) == table.get_node("Body"), "and it can be aimed at")
	var baccarat := get_tree().get_first_node_in_group("baccarat_table") as Node3D
	check(baccarat.get_node("Spots").get_child_count() == Baccarat.SPOTS, "three places for chips")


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


func _phase_is(phase: BaccaratGame.Phase) -> Callable:
	return func() -> bool: return BaccaratGame.phase == phase


func _settled() -> Callable:
	return func() -> bool: return _bank.open.is_empty()


func _held(user_id: String) -> int:
	return _bank.balances[user_id]


## The hand a player is in the middle of, or null.
func _playing(user_id: String) -> BlackjackGame.Deal:
	return (BlackjackGame.get("_deals") as Dictionary).get(user_id)


func _check_opening() -> void:
	_bank = CasinoSmoke.Bank.new()
	_bank.tree = get_tree()
	_bank.users = {11: "alice", 12: "bob", 13: "cara"}
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	Casino.bank = _bank
	Casino.retry_ms = 40
	Casino.void_ms = 60
	BaccaratGame.bet_ms = 400
	BaccaratGame.closed_ms = 100
	BaccaratGame.deal_ms = 150
	BaccaratGame.result_ms = 200
	BlackjackGame.turn_ms = 400
	BaccaratGame.serve()
	BlackjackGame.serve()
	var early := await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.PLAYER, 5)
	check(
		not (early.ok as bool) and str(early.message) == Casino.NOT_OPEN, "no bets before opening"
	)
	early = await BlackjackGame.start(11, "alice", 2)
	check(
		not (early.ok as bool) and str(early.message) == Casino.NOT_OPEN, "no hands before opening"
	)
	check(_bank.count("debit") == 0, "and nothing is taken")
	Casino.serve()
	check(await _until(func() -> bool: return Casino.is_open()), "the casino opens")
	# Nobody bets: no cards are dealt.
	var round_was := BaccaratGame.round_number
	await _wait(1.0)
	check(
		BaccaratGame.phase == BaccaratGame.Phase.OPEN and BaccaratGame.round_number == round_was,
		"no cards are dealt for nobody"
	)


## Three rounds dealt from known cards: a Player win, a tie, and the Banker
## win that only returns the bet.
func _check_baccarat_rounds() -> void:
	var bet := await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.PLAYER, 5)
	check(bet.ok as bool and (bet.mine as int) == 5, "a bet is taken")
	check(BaccaratGame.phase == BaccaratGame.Phase.BETTING, "the first bet starts the countdown")
	check(_held("alice") == 95 and _bank.open.size() == 1, "its tokens are taken and held open")
	bet = await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.TIE, 2)
	check(bet.ok as bool, "a second bet on another spot")
	bet = await BaccaratGame.place_bet(12, "bob", Baccarat.Spot.BANKER, 5)
	check(
		not (bet.ok as bool) and str(bet.message).contains("enough tokens"), "bob cannot pay for 5"
	)
	bet = await BaccaratGame.place_bet(12, "bob", Baccarat.Spot.BANKER, 3)
	check(bet.ok as bool and _held("bob") == 0, "but can for 3")
	bet = await BaccaratGame.place_bet(13, "cara", Baccarat.Spot.BANKER, 10)
	check(bet.ok as bool, "cara bets the most a bet takes")
	check(BaccaratGame.table[Baccarat.Spot.BANKER] == 13, "everyone's chips are counted together")
	BaccaratGame.stacked = _hand("9 2 K K 5 5")
	check(await _until(_phase_is(BaccaratGame.Phase.CLOSED)), "bets close")
	bet = await BaccaratGame.place_bet(13, "cara", Baccarat.Spot.TIE, 1)
	check(not (bet.ok as bool) and _held("cara") == 50, "no bet once they have closed")
	check(await _until(_phase_is(BaccaratGame.Phase.DEALING)), "the cards are dealt")
	check(
		BaccaratGame.player == _hand("9 K") and BaccaratGame.banker == _hand("2 K"), "from the top"
	)
	check(_bank.count("credit") == 0, "nothing is paid while they are turned over")
	check(await _until(_phase_is(BaccaratGame.Phase.RESULT)), "the result is called")
	check(await _until(_settled()), "and the round is settled")
	check(_held("alice") == 93 + 10, "Player pays 1 to 1, and the tie bet is lost")
	check(_held("bob") == 0 and _held("cara") == 50, "Banker's backers lose")
	check((_bank.earned.get("alice", 0) as int) == 3, "what she won over her 7 counts as earned")
	check(BaccaratGame.history[-1] == Baccarat.Spot.PLAYER, "the result is remembered")
	check(await _until(_phase_is(BaccaratGame.Phase.OPEN)), "the table opens again")
	check(BaccaratGame.table[Baccarat.Spot.BANKER] == 0, "with the chips cleared")
	# A tie.
	_bank.credits.clear()
	await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.PLAYER, 4)
	await BaccaratGame.place_bet(13, "cara", Baccarat.Spot.TIE, 2)
	await BaccaratGame.place_bet(13, "cara", Baccarat.Spot.BANKER, 6)
	BaccaratGame.stacked = _hand("4 4 3 3 K K")
	check(await _until(_phase_is(BaccaratGame.Phase.RESULT)), "a second round is dealt")
	check(await _until(_settled()), "and settled")
	check(_held("alice") == 103, "a tie returns a bet on Player")
	check(_held("cara") == 50 - 8 + 18 + 6, "pays the tie 8 to 1 and returns the bet on Banker")
	for credit in _bank.credits:
		if credit.user == "alice":
			check((credit.earned as int) == 0, "a bet returned earns nothing")
	check(await _until(_phase_is(BaccaratGame.Phase.OPEN)), "the table opens again")
	# The Banker wins with three cards making 7.
	await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.PLAYER, 5)
	await BaccaratGame.place_bet(13, "cara", Baccarat.Spot.BANKER, 10)
	BaccaratGame.stacked = _hand("K A 5 2 K 4")
	check(await _until(_phase_is(BaccaratGame.Phase.RESULT)), "a third round is dealt")
	check(BaccaratGame.banker == _hand("A 2 4"), "the Banker draws to 7")
	check(await _until(_settled()), "and it is settled")
	check(_held("alice") == 98, "the Player's backer loses")
	check(_held("cara") == 66, "and the Banker's only gets the bet back")
	check(await _until(_phase_is(BaccaratGame.Phase.OPEN)), "the table opens again")


func _check_baccarat_limits() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	for spot: int in [-1, 3, 99]:
		var refused := await BaccaratGame.place_bet(11, "alice", spot, 1)
		check(not (refused.ok as bool), "there is no bet %d" % spot)
	for amount: int in [0, -3, 11, 1000000]:
		var refused := await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.TIE, amount)
		check(not (refused.ok as bool), "a bet of %d is refused" % amount)
	check(_held("alice") == 100 and _bank.open.is_empty(), "refused bets take nothing")
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "and start no round")
	# Ten on a bet, however it is put there, even all at once.
	await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.BANKER, 6)
	var over := await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.BANKER, 5)
	check(not (over.ok as bool) and str(over.message).contains("At most 10"), "ten on one bet")
	_bank.delay = 0.05
	var burst: Array[Dictionary] = []
	for index in 4:
		(func() -> void: burst.append(await BaccaratGame.place_bet(13, "cara", 0, 4))).call()
	check(await _until(func() -> bool: return burst.size() == 4), "four bets sent at once")
	_bank.delay = 0.0
	var taken := burst.filter(func(reply: Dictionary) -> bool: return reply.ok as bool).size()
	check(taken == 2 and _held("cara") == 52, "only as many count as the limit allows: %d" % taken)
	# A round called off: every bet on it comes back.
	var paid := _bank.count("credit")
	await BaccaratGame.abort_round()
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "a round called off starts afresh")
	check(_held("alice") == 100 and _held("cara") == 60, "and its bets are returned")
	check(_bank.open.is_empty() and _bank.count("credit") == paid, "by refund, not as a win")
	# A backend out of reach: the bet does not count, and is called off.
	_bank.lose_reply = true
	var lost := await BaccaratGame.place_bet(11, "alice", Baccarat.Spot.PLAYER, 5)
	_bank.lose_reply = false
	check(not (lost.ok as bool) and str(lost.message) == Casino.UNCONFIRMED, "an unanswered bet")
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "does not start a round")
	check(await _until(func() -> bool: return _held("alice") == 100), "and its tokens come back")
	check(_bank.open.is_empty(), "nothing is left open")


## What a client makes of the server's messages.
func _check_baccarat_client() -> void:
	var state := {
		"phase": BaccaratGame.Phase.DEALING,
		"round": 7,
		"player": _hand("K 5 K"),
		"banker": _hand("A 2 4"),
		"history": PackedInt32Array([0, 1]),
		"left": 60000,
		"length": 60000,
		"table": PackedInt32Array([5, 10, 0]),
		"mine": PackedInt32Array([5, 0, 0])
	}
	BaccaratGame._state(state)
	check(BaccaratGame.my_stake() == 5 and BaccaratGame.table[1] == 10, "the chips are shown")
	var up := BaccaratGame.showing()
	check(up[0] == _hand("K") and up[1].is_empty(), "the first card is turned over")
	state.left = 30000
	BaccaratGame._state(state)
	up = BaccaratGame.showing()
	check(up[0].size() + up[1].size() >= 3 and up[0].size() + up[1].size() < 6, "then more")
	state.phase = BaccaratGame.Phase.RESULT
	BaccaratGame._state(state)
	up = BaccaratGame.showing()
	check(up[0] == _hand("K 5 K") and up[1] == _hand("A 2 4"), "and all of them at the result")
	state.banker = _hand("A 2")
	BaccaratGame._state(state)
	check(BaccaratGame.showing()[0].is_empty(), "a round the rules cannot deal is not shown")
	var text := BaccaratGame.outcome_text(
		{"player": _hand("9 K"), "banker": _hand("2 K"), "staked": 7, "payout": 10}
	)
	check(text == "Baccarat: Player wins, 9 to 2. You bet 7 tokens and get 10 back.", text)
	text = BaccaratGame.outcome_text({"cancelled": true, "staked": 1})
	check(text == "Baccarat: the round was called off. Your 1 token was returned.", text)
	BaccaratGame._forget()
	check(BaccaratGame.phase == BaccaratGame.Phase.OPEN, "a new visit starts with a clear table")


## Hands dealt from known cards. A hand is dealt player, dealer, player,
## dealer (face down), and then from the top as cards are asked for.
func _check_blackjack_hands() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	_bank.earned = {}
	_bank.credits.clear()
	for stake: int in [0, 1, 3, 12, -2, 1000000]:
		var refused := await BlackjackGame.start(11, "alice", stake)
		check(not (refused.ok as bool), "a bet of %d is refused" % stake)
	var none := await BlackjackGame.play(11, "alice", Blackjack.Action.HIT)
	check(not (none.ok as bool), "no card without a hand")
	var poor := await BlackjackGame.start(12, "bob", 4)
	check(not (poor.ok as bool) and str(poor.message).contains("enough tokens"), "bob cannot pay")
	check(_held("alice") == 100 and _held("bob") == 3 and _bank.open.is_empty(), "nothing is taken")
	# A blackjack.
	BlackjackGame.stacked = _stack("A 5 K 9")
	var dealt := await BlackjackGame.start(11, "alice", 2)
	check(dealt.ok as bool and _playing("alice") == null, "a blackjack ends the hand at once")
	check(await _until(_settled()), "and is settled")
	check(_held("alice") == 103, "it pays 3 to 2")
	check(_bank.earned["alice"] == 3, "of which the winnings count as earned")
	# The dealer's blackjack.
	BlackjackGame.stacked = _stack("K A Q K 2")
	await BlackjackGame.start(11, "alice", 2)
	check(_playing("alice") == null and await _until(_settled()), "so does the dealer's")
	check(_held("alice") == 101 and BlackjackGame.stacked == _stack("2"), "which wins, undrawn to")
	# One each.
	BlackjackGame.stacked = _stack("A K K A")
	await BlackjackGame.start(11, "alice", 6)
	check(await _until(_settled()) and _held("alice") == 101, "two blackjacks return the bet")
	# Hit and bust: the dealer draws nothing.
	BlackjackGame.stacked = _stack("10 6 6 10 K 5")
	await BlackjackGame.start(11, "alice", 4)
	var game := _playing("alice")
	check(game != null and _held("alice") == 97, "a hand to play, its bet taken")
	var told := BlackjackGame.message(game)
	check(
		(told.dealer as PackedInt32Array) == _hand("6"),
		"the player is told the dealer's first card only"
	)
	check(told.double as bool and not (told.can_split as bool), "and what they may do")
	var again := await BlackjackGame.start(11, "alice", 2)
	check(not (again.ok as bool) and _held("alice") == 97, "one hand at a time")
	await BlackjackGame.play(11, "alice", Blackjack.Action.HIT)
	check(_playing("alice") == null and game.over, "over 21 ends the hand")
	check(
		game.payout == 0 and BlackjackGame.stacked == _stack("5"), "lost, and the dealer stays put"
	)
	check(
		(BlackjackGame.message(game).dealer as PackedInt32Array) == _hand("6 10"),
		"the dealer's cards are shown now"
	)
	check(await _until(_settled()) and _held("alice") == 97, "the bet is gone")
	# Stand, and the dealer draws to 17 or over.
	BlackjackGame.stacked = _stack("10 6 9 10 5")
	await BlackjackGame.start(11, "alice", 4)
	game = _playing("alice")
	await BlackjackGame.play(11, "alice", Blackjack.Action.STAND)
	check(game.dealer == _hand("6 10 5") and game.payout == 0, "the dealer makes 21 and wins")
	check(await _until(_settled()) and _held("alice") == 93, "the bet is gone")
	BlackjackGame.stacked = _stack("10 6 9 10 K")
	await BlackjackGame.start(11, "alice", 4)
	await BlackjackGame.play(11, "alice", Blackjack.Action.STAND)
	check(await _until(_settled()) and _held("alice") == 97, "the dealer's bust pays 1 to 1")
	BlackjackGame.stacked = _stack("10 7 8 A")
	await BlackjackGame.start(11, "alice", 4)
	game = _playing("alice")
	await BlackjackGame.play(11, "alice", Blackjack.Action.STAND)
	check(game.dealer.size() == 2, "the dealer stands on soft 18")
	check(await _until(_settled()) and _held("alice") == 97, "and the same total returns the bet")
	# 21 is played no further.
	BlackjackGame.stacked = _stack("5 10 6 7 K")
	await BlackjackGame.start(11, "alice", 2)
	await BlackjackGame.play(11, "alice", Blackjack.Action.HIT)
	check(_playing("alice") == null, "a hand that reaches 21 stands")
	check(await _until(_settled()) and _held("alice") == 99, "and beats 17")
	# A player who does nothing stands when their time is up.
	BlackjackGame.stacked = _stack("10 6 8 10 K")
	await BlackjackGame.start(11, "alice", 2)
	check(_playing("alice") != null, "a hand left alone")
	check(await _until(func() -> bool: return _playing("alice") == null), "is stood on in time")
	check(await _until(_settled()) and _held("alice") == 101, "and paid like any other")


func _check_blackjack_moves() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	BlackjackGame.turn_ms = 5000
	# A double: as much again, one card, and the dealer plays.
	BlackjackGame.stacked = _stack("5 6 6 10 K K")
	await BlackjackGame.start(11, "alice", 4)
	var game := _playing("alice")
	await BlackjackGame.play(11, "alice", Blackjack.Action.DOUBLE)
	check(game.over and game.hands[0] == _hand("5 6 K"), "a double takes one card and stands")
	check(game.bets[0] == 8 and game.payout == 16, "with twice the bet on it")
	check(await _until(_settled()) and _held("alice") == 108, "taken and paid")
	# No double after a card, and none without the tokens: the hand goes on.
	BlackjackGame.stacked = _stack("2 6 3 10 4 K 8")
	await BlackjackGame.start(12, "bob", 2)
	game = _playing("bob")
	await _wait(0.3)
	var due := game.deadline
	var refused := await BlackjackGame.play(12, "bob", Blackjack.Action.DOUBLE)
	check(not (refused.ok as bool) and str(refused.message).contains("enough tokens"), "no tokens")
	check(game.deadline - due < 150, "and no more time: asking again cannot keep a hand open")
	check(_held("bob") == 1 and not game.over and game.bets[0] == 2, "the hand stands as it was")
	await BlackjackGame.play(12, "bob", Blackjack.Action.HIT)
	refused = await BlackjackGame.play(12, "bob", Blackjack.Action.DOUBLE)
	check(
		not (refused.ok as bool) and str(refused.message).contains("first two"), "nor after a card"
	)
	refused = await BlackjackGame.play(12, "bob", Blackjack.Action.SPLIT)
	check(not (refused.ok as bool), "nor a split of what is not two cards alike")
	refused = await BlackjackGame.play(12, "bob", 9)
	check(not (refused.ok as bool), "nor a move there is not")
	await BlackjackGame.play(12, "bob", Blackjack.Action.HIT)
	await BlackjackGame.play(12, "bob", Blackjack.Action.STAND)
	check(game.hands[0] == _hand("2 3 4 K") and game.dealer == _hand("6 10 8"), "played out")
	check(await _until(_settled()) and _held("bob") == 5, "19 beats a bust")
	# A split: two hands, a double on the first, and each paid by itself.
	BlackjackGame.stacked = _stack("8 6 8 10 3 K 10 7")
	await BlackjackGame.start(11, "alice", 2)
	game = _playing("alice")
	check(BlackjackGame.message(game).can_split as bool, "a pair may be split")
	await BlackjackGame.play(11, "alice", Blackjack.Action.SPLIT)
	check(game.hands == [_hand("8 3"), _hand("8 K")] and game.active == 0, "two hands")
	check(_held("alice") == 104 and _bank.open.size() == 2, "a second bet is taken and held open")
	refused = await BlackjackGame.play(11, "alice", Blackjack.Action.SPLIT)
	check(not (refused.ok as bool), "a hand splits once")
	await BlackjackGame.play(11, "alice", Blackjack.Action.DOUBLE)
	check(game.hands[0] == _hand("8 3 10") and game.active == 1, "a double after a split")
	check((BlackjackGame.message(game).active as int) == 1, "the second hand is the one to play")
	await BlackjackGame.play(11, "alice", Blackjack.Action.STAND)
	check(game.over and game.dealer == _hand("6 10 7"), "the dealer plays once for both")
	check(game.payout == 8 + 4 and game.staked() == 6, "each hand is paid on its own bet")
	check(await _until(_settled()) and _held("alice") == 114, "in one payment")
	check(_bank.open.is_empty(), "which settles every bet on the hand")
	# Split aces: one card each, and 21 is not a blackjack.
	BlackjackGame.stacked = _stack("A 6 A 10 K 9 5")
	await BlackjackGame.start(11, "alice", 2)
	game = _playing("alice")
	await BlackjackGame.play(11, "alice", Blackjack.Action.SPLIT)
	check(game.over and game.hands == [_hand("A K"), _hand("A 9")], "split aces get a card each")
	check(game.dealer == _hand("6 10 5") and game.payout == 2, "21 ties 21: not paid as blackjack")
	check(await _until(_settled()) and _held("alice") == 112, "and the other ace loses")
	# What the player's client makes of it.
	BlackjackGame._state(BlackjackGame.message(game, true))
	check(BlackjackGame.hand.over as bool and not BlackjackGame.playing(), "the client sees it end")
	var text := BlackjackGame.outcome_text(BlackjackGame.hand)
	check(
		(
			text
			== "Blackjack: you have 21 and 20, the dealer has 21. You bet 4 tokens and get 2 back."
		),
		text
	)
	BlackjackGame._forget()


func _check_blackjack_trouble() -> void:
	_bank.balances = {"alice": 100, "bob": 3, "cara": 60}
	# The backend cannot be reached for the first bet: no hand is dealt.
	_bank.down = true
	var refused := await BlackjackGame.start(11, "alice", 4)
	_bank.down = false
	check(
		not (refused.ok as bool) and str(refused.message) == Casino.UNCONFIRMED,
		"no answer, no hand"
	)
	check(_playing("alice") == null and _held("alice") == 100, "and nothing taken")
	# The bet is taken but the answer is lost: it is called off and returned.
	_bank.lose_reply = true
	refused = await BlackjackGame.start(11, "alice", 4)
	_bank.lose_reply = false
	check(not (refused.ok as bool) and _playing("alice") == null, "a lost answer deals no hand")
	check(await _until(func() -> bool: return _held("alice") == 100), "and the tokens come back")
	# The same for a double: the hand goes on with the bet it had.
	BlackjackGame.stacked = _stack("5 6 6 10 9 K")
	await BlackjackGame.start(11, "alice", 4)
	var game := _playing("alice")
	_bank.lose_reply = true
	refused = await BlackjackGame.play(11, "alice", Blackjack.Action.DOUBLE)
	_bank.lose_reply = false
	check(
		not (refused.ok as bool) and game.bets[0] == 4 and not game.over, "a double not confirmed"
	)
	check(await _until(func() -> bool: return _held("alice") == 96), "has its tokens returned")
	# Not confirmed, and then the bank will not call it off: it holds those
	# tokens, so they are given back with what the hand wins.
	_bank.lose_reply = true
	_bank.refused_voids = 1
	refused = await BlackjackGame.play(11, "alice", Blackjack.Action.DOUBLE)
	_bank.lose_reply = false
	check(not (refused.ok as bool) and game.bets[0] == 4, "a double the bank keeps")
	check(await _until(func() -> bool: return game.kept == 4), "is set aside for the hand")
	# While tokens are being taken nothing else can be done to the hand.
	_bank.delay = 0.1
	var slow: Array[Dictionary] = []
	(
		(func() -> void:
			slow.append(await BlackjackGame.play(11, "alice", Blackjack.Action.DOUBLE)))
		. call()
	)
	await get_tree().process_frame
	refused = await BlackjackGame.play(11, "alice", Blackjack.Action.HIT)
	check(not (refused.ok as bool) and game.hands[0].size() == 2, "one thing at a time")
	# A win that cannot be paid at first is paid in the end.
	_bank.failing_credits = 2
	check(await _until(func() -> bool: return slow.size() == 1), "the double goes through")
	_bank.delay = 0.0
	check(slow[0].ok as bool and game.over and game.hands[0] == _hand("5 6 9"), "and ends the hand")
	check(game.payout == 16 and await _until(_settled()), "the win is asked for until it is paid")
	check(_held("alice") == 108 and _bank.failing_credits == 0, "once, with the kept double")
	# A player who has left is paid all the same.
	BlackjackGame.stacked = _stack("10 6 9 10 K")
	BlackjackGame.turn_ms = 200
	await BlackjackGame.start(13, "cara", 10)
	_bank.users.erase(13)
	check(await _until(func() -> bool: return _playing("cara") == null), "their hand is stood on")
	check(await _until(_settled()) and _held("cara") == 70, "and the win goes to their account")
	_bank.users[13] = "cara"


## Two hundred hands from shuffled cards, played by rote: every token is
## accounted for, by rules worked out here and not by the game server.
func _check_blackjack_books() -> void:
	_bank.balances = {"alice": 5000, "bob": 3, "cara": 60}
	_bank.earned = {}
	_bank.credits.clear()
	BlackjackGame.turn_ms = 5000
	var shuffle := RandomNumberGenerator.new()
	shuffle.seed = 20261210
	var expected := 5000
	var gained := 0
	for index in 200:
		var cards: Array[int] = []
		for card in 16:
			cards.append(shuffle.randi_range(0, Cards.COUNT - 1))
		var stake := Blackjack.BETS[index % Blackjack.BETS.size()]
		var result := _by_rote(cards, stake)
		BlackjackGame.stacked = cards.duplicate()
		var dealt := await BlackjackGame.start(11, "alice", stake)
		if not (dealt.ok as bool):
			check(false, "hand %d was refused: %s" % [index, str(dealt.message)])
			break
		for move: int in result.moves:
			var moved := await BlackjackGame.play(11, "alice", move)
			check(moved.ok as bool, "hand %d: move %d was refused" % [index, move])
		check(_playing("alice") == null, "hand %d is over when its moves are made" % index)
		expected += (result.payout as int) - (result.staked as int)
		gained += maxi((result.payout as int) - (result.staked as int), 0)
		if not await _until(_settled()):
			check(false, "hand %d was not settled" % index)
			break
	BlackjackGame.stacked.clear()
	check(_held("alice") == expected, "200 hands: the balance is bets and wins, nothing else")
	check(
		(_bank.earned.get("alice", 0) as int) == gained,
		"only winnings above the bets count as earned"
	)
	check(_bank.open.is_empty(), "no hand is left open")
	var keys: Dictionary[String, bool] = {}
	for credit in _bank.credits:
		keys[str(credit.key)] = true
	check(keys.size() == _bank.credits.size(), "every payment has its own ID")


## One hand played by a fixed rule from `cards`, worked out from the rules
## alone: split a pair of eights or aces, double on 10 or 11, hit below 17.
## Returns {"moves": the moves made, "staked", "payout"}.
func _by_rote(cards: Array[int], stake: int) -> Dictionary:
	var pack := cards.duplicate()
	var first := pack.pop_front() as int
	var dealer := PackedInt32Array([pack.pop_front() as int])
	var hands: Array[PackedInt32Array] = [PackedInt32Array([first, pack.pop_front() as int])]
	dealer.append(pack.pop_front() as int)
	var bets: Array[int] = [stake]
	var moves: Array[int] = []
	var split := false
	var live := not Blackjack.natural(dealer) and not Blackjack.natural(hands[0])
	if live and Blackjack.pair(hands[0]) and Blackjack.value(hands[0][0]) in [8, 11]:
		moves.append(Blackjack.Action.SPLIT)
		split = true
		var pair := hands[0]
		hands = [
			PackedInt32Array([pair[0], pack.pop_front() as int]),
			PackedInt32Array([pair[1], pack.pop_front() as int])
		]
		bets = [stake, stake]
		live = Blackjack.value(pair[0]) != 11
	for index in hands.size() if live else 0:
		var hand := hands[index]
		if Blackjack.total(hand) in [10, 11]:
			moves.append(Blackjack.Action.DOUBLE)
			bets[index] += stake
			hand.append(pack.pop_front() as int)
		else:
			while Blackjack.total(hand) < 17:
				moves.append(Blackjack.Action.HIT)
				hand.append(pack.pop_front() as int)
			if Blackjack.total(hand) < Blackjack.TARGET:
				moves.append(Blackjack.Action.STAND)
		hands[index] = hand
	var standing := false
	for hand in hands:
		if not Blackjack.bust(hand) and not (Blackjack.natural(hand) and not split):
			standing = true
	while standing and not Blackjack.natural(dealer) and Blackjack.dealer_draws(dealer):
		dealer.append(pack.pop_front() as int)
	var payout := 0
	var staked := 0
	for index in hands.size():
		staked += bets[index]
		payout += Blackjack.returns(hands[index], bets[index], dealer, split)
	return {"moves": moves, "staked": staked, "payout": payout}
