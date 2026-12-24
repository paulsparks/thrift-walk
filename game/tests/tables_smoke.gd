extends Node3D
## No backend needed: checks that the card tables are played looking at the
## table (table_view.gd), with buttons on the cloth (table_button.gd) and the
## game's prompt at the side of the screen.
##
## - Using a table moves the camera to it and opens its prompt beside it;
##   closing the prompt gives the camera back.
## - Every button on the cloth is on screen, clear of the prompt, big enough
##   for a fingertip, and is the one found under the pointer anywhere on it.
## - A click on a button does what the button is for, and a button that is
##   dark or hidden does nothing.
## - What each prompt offers as its game goes on.
## - The boards over the tables: baccarat's says BACCARAT, and roulette's
##   casts no shadow on the table.
##
## Run with THRIFT_API_URL=http://127.0.0.1:1. Headless it presses the
## buttons by touch; on a display (xvfb) with the pointer the game draws.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const RANKS: Array[String] = ["A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K"]
const SUITS := "shdc"

var _failed := false
var _mall: Node3D
var _own := Camera3D.new()
var _presses := 0


func _ready() -> void:
	_mall = MALL.instantiate() as Node3D
	get_tree().root.add_child.call_deferred(_mall)
	await _mall.ready
	get_tree().current_scene = _mall
	await get_tree().physics_frame
	# The camera the player walks about with.
	_own.position = Vector3(0, 1.6, 0)
	add_child(_own)
	_own.make_current()
	# Without a screen there is no mouse to hold, and a click would only ask
	# for it: the buttons are pressed as a finger presses them. With a screen
	# (xvfb) they are pressed with the game's own pointer.
	InputMode.touch = DisplayServer.get_name() == "headless"
	_check_boards()
	await _check_blackjack()
	await _check_baccarat()
	await _check_poker()
	print("TABLES_SMOKE_PASS" if not _failed else "TABLES_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("TABLES_SMOKE_FAIL: " + description)


## Cards by name: "As Td" is the ace of spades and the ten of diamonds.
func _cards(names: String) -> PackedInt32Array:
	var cards := PackedInt32Array()
	for card_name in names.split(" ", false):
		cards.append(SUITS.find(card_name[1]) * 13 + RANKS.find(card_name[0]))
	return cards


func _check_boards() -> void:
	var baccarat := get_tree().get_first_node_in_group("baccarat_table") as Node3D
	for side: String in ["Front", "Back"]:
		var sign := baccarat.get_node("Sign" + side) as Label3D
		check(sign.text == "BACCARAT", "the baccarat board says BACCARAT: %s" % sign.text)
		var note := baccarat.get_node("Note" + side) as Label3D
		check(note.text == "Place your bets", "and under it how the round stands: %s" % note.text)
	var roulette := get_tree().get_first_node_in_group("roulette_table") as Node3D
	var board := roulette.get_node("Model/RouletteBoard") as MeshInstance3D
	check(
		board.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		"the roulette board casts no shadow"
	)
	check(board.is_visible_in_tree() and board.mesh != null, "and still hangs there")
	# The table under it still does: only the board was left out.
	var shadows := 0
	for mesh: MeshInstance3D in roulette.get_node("Model").find_children("*", "MeshInstance3D"):
		if mesh != board and mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON:
			shadows += 1
	check(shadows > 0, "the rest of the roulette table casts its shadow")


# --- Shared ----------------------------------------------------------------------


## Uses a table, as a player standing at it would. Returns the table.
func _use(group: String) -> Node3D:
	var table := get_tree().get_first_node_in_group(group) as Node3D
	table.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	await get_tree().process_frame
	return table


func _prompt(kind: String) -> Control:
	var panels := AppUI.find_children("*", kind, true, false)
	check(panels.size() == 1, "one %s is shown" % kind)
	return panels[0] as Control if panels.size() == 1 else null


## The table is being looked at, with its prompt beside it.
func _check_seated(table: Node3D, prompt: Control, what: String) -> TableView:
	var view := table.get("_view") as TableView
	var screen := get_viewport().get_visible_rect()
	check(InputMode.mode == InputMode.Mode.CASINO, "using the %s table opens its prompt" % what)
	check(view.is_open(), "and seats the player at it")
	var camera := get_viewport().get_camera_3d()
	check(camera != _own and view.is_ancestor_of(camera), "the camera is the %s table's" % what)
	var rect := prompt.get_global_rect()
	check(screen.encloses(rect), "the %s prompt fits on screen" % what)
	check(rect.position.x > screen.size.x * 0.6, "at the right-hand side: %s" % rect)
	# The table is seen square on, in the middle of what the prompt leaves.
	var middle := camera.unproject_position(table.to_global(Vector3(0, 0.9, 0.45)))
	var free := rect.position.x
	check(
		absf(middle.x - free / 2.0) < free * 0.12, "the %s table is beside it: %s" % [what, middle]
	)
	return view


## Where the corners of a button's top are on the screen, a little way in.
func _corners(button: TableButton) -> Array[Vector2]:
	var camera := get_viewport().get_camera_3d()
	var points: Array[Vector2] = []
	for corner: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
		var at := Vector3(corner.x * button.area.x, 0, corner.y * button.area.y) * 0.45
		points.append(
			camera.unproject_position(button.to_global(at + Vector3.UP * TableButton.THICK))
		)
	return points


## Buttons a player can press: on screen, clear of the prompt, big enough
## for a fingertip, and found under the pointer all over.
func _check_buttons(
	view: TableView, prompt: Control, buttons: Array[TableButton], what: String
) -> void:
	var screen := get_viewport().get_visible_rect()
	var covered := prompt.get_global_rect().grow(20.0)
	for button in buttons:
		var middle := view.screen_point(button)
		check(view.button_at(middle) == button, "%s: %s is under the pointer" % [what, button.text])
		var box := Rect2(middle, Vector2.ZERO)
		for point in _corners(button):
			box = box.expand(point)
			check(screen.has_point(point), "%s: %s is on screen" % [what, button.text])
			check(
				not covered.has_point(point), "%s: %s is clear of the prompt" % [what, button.text]
			)
			check(
				view.button_at(point) == button, "%s: %s is pressed all over" % [what, button.text]
			)
		check(
			box.size.x >= 44.0 and box.size.y >= 24.0,
			"%s: %s is big enough to tap: %s" % [what, button.text, box.size]
		)


func _point_at(at: Vector2) -> void:
	var motion := InputEventMouseMotion.new()
	# The prompt's pointer is the game's own (the mouse is held, as in a
	# browser): it goes where the mouse's movement takes it.
	motion.relative = at - (InputMode.get("_cursor_position") as Vector2)
	motion.position = at
	motion.global_position = at
	get_viewport().push_input(motion, true)


## A click with the pointer, or a tap with a finger, at a place on screen.
func _click(at: Vector2) -> void:
	_point_at(at)
	for down: bool in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = down
		click.position = at
		click.global_position = at
		get_viewport().push_input(click, true)


func _count() -> void:
	_presses += 1


## How many times a click on `button` presses it: 1 if it can be pressed.
func _clicked(view: TableView, button: TableButton) -> int:
	_presses = 0
	button.pressed.connect(_count)
	_click(view.screen_point(button))
	button.pressed.disconnect(_count)
	return _presses


func _close() -> void:
	var close := AppUI.find_children("*", "Button", true, false).filter(
		func(node: Node) -> bool: return (node as Button).text == "Close"
	)
	check(close.size() == 1, "the prompt has a Close button")
	if close.size() == 1:
		(close[0] as Button).pressed.emit()
	await get_tree().process_frame


func _check_left(view: TableView, what: String) -> void:
	check(
		InputMode.mode == InputMode.Mode.PLAYING, "closing the %s prompt returns to the mall" % what
	)
	check(not view.is_open(), "and gets the player up")
	check(get_viewport().get_camera_3d() == _own, "with their own camera back")


# --- Blackjack ---------------------------------------------------------------------


func _check_blackjack() -> void:
	Tokens._update(40, 40, 0)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	var table := await _use("blackjack_table")
	var panel := _prompt("BlackjackPanel") as BlackjackPanel
	var view := _check_seated(table, panel, "blackjack")
	var moves: Array[TableButton] = []
	moves.assign(table.get("_moves") as Array)
	var deal := table.get("_deal") as TableButton
	var stake := Blackjack.BETS[0]
	check(moves.size() == BlackjackPanel.MOVES.size(), "a button for each move")
	check(deal.visible and deal.enabled, "with no hand, the cloth offers a deal")
	check(deal.text == "DEAL %d" % stake, "for the bet chosen: %s" % deal.text)
	check(not moves[0].visible, "and no moves")
	_check_buttons(view, panel, [deal], "blackjack")
	check(view.button_at(view.screen_point(moves[0])) == null, "a hidden button is not there")
	var offer := panel.get("_deal") as Button
	check(offer.text == "Deal for %d tokens" % stake and not offer.disabled, "the prompt deals too")
	var stakes: Dictionary = panel.get("_stakes")
	(stakes[Blackjack.BETS[1]] as Button).pressed.emit()
	check(deal.text == "DEAL %d" % Blackjack.BETS[1], "the bet is picked in the prompt")
	# Pointing at a button lights it.
	_point_at(view.screen_point(deal))
	check(deal.hovered, "the button under the pointer is lit")
	_point_at(Vector2(20, 20))
	check(not deal.hovered, "and goes out when the pointer leaves")
	check(_clicked(view, deal) == 1, "a click on DEAL presses it")
	check(panel.get("_waiting") as bool and not deal.enabled, "and asks for a hand, once")
	check(_clicked(view, deal) == 0, "a dark button cannot be pressed")
	BlackjackGame.answered.emit({"ok": false, "message": "Not now."})
	check((panel.get("_message") as Label).text == "Not now.", "a refusal is said in the prompt")
	check(deal.enabled, "and the deal is offered again")
	# The server deals a pair of eights against a six.
	BlackjackGame._state(
		{
			"hands": [_cards("8s 8h")],
			"bets": PackedInt32Array([4]),
			"dealer": _cards("6d"),
			"double": true,
			"can_split": true,
			"staked": 4,
			"left": 30000
		}
	)
	check(BlackjackGame.playing() and BlackjackGame.turn_left() > 29000, "a hand to play")
	check(not deal.visible and offer.disabled, "no second hand while one is played")
	for move in moves:
		check(move.visible and move.enabled, "%s is offered on a pair" % move.text)
	_check_buttons(view, panel, moves, "blackjack")
	Tokens._update(3, 40, 0)
	check(not moves[Blackjack.Action.DOUBLE].enabled, "no double without the tokens")
	check(not moves[Blackjack.Action.SPLIT].enabled, "and no split")
	check(moves[Blackjack.Action.HIT].enabled, "but a card is free")
	check(_clicked(view, moves[Blackjack.Action.SPLIT]) == 0, "a split that is dark does nothing")
	check(_clicked(view, moves[Blackjack.Action.HIT]) == 1, "a click on HIT presses it")
	check(not moves[Blackjack.Action.STAND].enabled, "and nothing more until the server answers")
	BlackjackGame.answered.emit({"ok": true})
	check(moves[Blackjack.Action.STAND].enabled, "then the moves are back")
	# A message that is not a hand clears the table and offers nothing.
	BlackjackGame._state({"hands": [PackedInt32Array([99, 3])], "bets": PackedInt32Array([4, 4])})
	check(BlackjackGame.hand.is_empty() and not BlackjackGame.playing(), "nonsense is not a hand")
	check(deal.visible and not moves[0].visible, "and the cloth offers a deal again")
	await _close()
	_check_left(view, "blackjack")
	check(_clicked(view, deal) == 0, "a table nobody sits at has no buttons")
	Tokens.clear()


# --- Baccarat ----------------------------------------------------------------------


func _check_baccarat() -> void:
	Tokens._update(40, 40, 0)
	BaccaratGame.phase = BaccaratGame.Phase.OPEN
	var table := await _use("baccarat_table")
	var panel := _prompt("BaccaratPanel") as BaccaratPanel
	var view := _check_seated(table, panel, "baccarat")
	var spots: Array[TableButton] = []
	spots.assign(table.get("_bets") as Array)
	check(spots.size() == Baccarat.SPOTS, "each bet painted on the cloth can be pressed")
	_check_buttons(view, panel, spots, "baccarat")
	var chips: Dictionary = panel.get("_chips")
	var remove := chips.get(BaccaratPanel.REMOVE) as Button
	var screen := get_viewport().get_visible_rect()
	check(remove != null and remove.text == "Remove chips", "the prompt has a Remove choice")
	check(screen.encloses(remove.get_global_rect()), "which fits on screen")
	for amount: int in chips:
		var rect := (chips[amount] as Button).get_global_rect()
		check(screen.encloses(rect) and rect.size.y >= 36.0, "chip %d can be tapped" % amount)
		check(
			(
				amount == BaccaratPanel.REMOVE
				or not rect.grow(-0.5).intersects(remove.get_global_rect())
			),
			"and Remove overlaps no chip"
		)
	# With a chip in hand a tap on a bet asks for it.
	(chips[2] as Button).pressed.emit()
	check((panel.get("_chip") as int) == 2, "a chip is picked in the prompt")
	check(_clicked(view, spots[Baccarat.Spot.BANKER]) == 1, "a tap on BANKER presses it")
	check((panel.get("_asking") as int) == 1, "and asks for the bet")
	BaccaratGame.answered.emit({"ok": true, "spot": Baccarat.Spot.BANKER, "mine": 2})
	var said := (panel.get("_message") as Label).text
	check(said == "2 on Banker.", "the answer is said in the prompt: %s" % said)
	# With Remove chosen it asks for chips back.
	remove.pressed.emit()
	check((panel.get("_chip") as int) == BaccaratPanel.REMOVE, "choosing Remove puts the chip down")
	_click(view.screen_point(spots[Baccarat.Spot.TIE]))
	said = (panel.get("_message") as Label).text
	check(said.contains("nothing on that bet"), "with no chips there, it says so: %s" % said)
	check((panel.get("_asking") as int) == 0, "and asks for nothing")
	# No betting while the cards are dealt.
	BaccaratGame.phase = BaccaratGame.Phase.DEALING
	BaccaratGame.changed.emit()
	check(not spots[0].enabled, "no betting while the cards are dealt")
	check(_clicked(view, spots[0]) == 0, "a tap then does nothing")
	BaccaratGame.phase = BaccaratGame.Phase.OPEN
	BaccaratGame.changed.emit()
	check(spots[0].enabled, "and betting again when the table opens")
	# Another table's prompt takes this one's place, and its view.
	var other := await _use("blackjack_table")
	check(AppUI.find_children("*", "BaccaratPanel", true, false).is_empty(), "one prompt at a time")
	check(not view.is_open() or (other.get("_view") as TableView).is_open(), "and one table")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(not (other.get("_view") as TableView).is_open(), "leaving the casino gets the player up")
	check(get_viewport().get_camera_3d() == _own, "with their own camera back")
	Tokens.clear()


# --- Poker -------------------------------------------------------------------------


## The table as the server describes it: Ann, this player (Dee), a house
## player who has folded, an empty seat, and Bo waiting for the next hand.
func _poker_state() -> Dictionary:
	var none := PackedInt32Array()
	return {
		"seats":
		[
			{"name": "Ann", "chips": 18, "state": 2, "bet": 2, "cards": none},
			{"name": "Dee", "chips": 34, "state": 2, "bet": 4, "cards": none},
			{"name": "House", "chips": 396, "state": 3, "bet": 0, "cards": none, "house": true},
			{"name": "", "chips": 0, "state": 0, "bet": 0, "cards": none},
			{"name": "Bo", "chips": 7, "state": 1, "bet": 0, "cards": none}
		],
		"hand": 3,
		"button": 0,
		"street": Poker.Street.FLOP,
		"board": _cards("As 8s 9h"),
		"pot": 14,
		"turn": 1,
		"over": false,
		"call": 2,
		"raise": 6,
		"left": 21000,
		"you": 1,
		"hole": _cards("Ah Ad")
	}


func _check_poker() -> void:
	Tokens._update(40, 40, 0)
	PokerGame._forget()
	InputMode.set_mode(InputMode.Mode.PLAYING)
	var table := await _use("poker_table")
	var panel := _prompt("PokerPanel") as PokerPanel
	var view := _check_seated(table, panel, "poker")
	var moves: Array[TableButton] = []
	moves.assign(table.get("_moves") as Array)
	var sit := panel.get("_sit") as Button
	var leave := panel.get("_leave") as Button
	var choices: Dictionary = panel.get("_choices")
	var chips := table.get("_chips") as ChipStacks
	check(moves.size() == PokerPanel.MOVES.size(), "a button for each move")
	check(not moves[0].visible, "watching: no moves")
	check(sit.text == "Sit down with 20 chips" and not sit.disabled, "the prompt offers a seat")
	check(not leave.visible, "and nothing to get up from")
	# A new member's first tokens do not buy 20 chips: it offers what they do.
	Tokens._update(10, 10, 0)
	check(sit.text == "Sit down with 10 chips" and not sit.disabled, "one for 10 tokens too")
	Tokens._update(25, 25, 0)
	check(sit.text == "Sit down with 20 chips" and not sit.disabled, "and the usual with more")
	(choices[40] as Button).pressed.emit()
	check(sit.text == "Sit down with 40 chips", "the chips are picked in the prompt")
	Tokens._update(14, 40, 0)
	check(sit.disabled, "but not more than the player has tokens for")
	(choices[10] as Button).pressed.emit()
	check(not sit.disabled, "ten can be afforded")
	Tokens._update(40, 40, 0)
	check(chips.showing() == 0, "an empty table has no chips on it")
	# Seated and to move, with two to call.
	var state := _poker_state()
	PokerGame._state(state)
	check(PokerGame.seated() and PokerGame.my_turn(), "a seat, and a turn")
	check(PokerGame.turn_left() > 20000, "with time to take it")
	check(chips.showing() > 0, "the chips are on the cloth")
	var words: Array[String] = []
	for move in moves:
		check(move.visible and move.enabled, "%s can be pressed" % move.text)
		words.append(move.text)
	check(
		words == ["FOLD", "CALL 2", "RAISE TO 6"], "the buttons say what they do: %s" % str(words)
	)
	_check_buttons(view, panel, moves, "poker")
	check(sit.disabled and sit.text == "Add 10 chips", "no chips are bought during a hand")
	check(leave.visible and not leave.disabled, "the player can get up")
	check(panel.call("gets_up") as bool, "closing the prompt gets them up")
	var was := InputMode.mode
	InputMode.mode = InputMode.Mode.PAUSE
	check(not (panel.call("gets_up") as bool), "pausing does not: the hand is not folded")
	InputMode.mode = was
	var mine := (panel.get("_mine") as Label).text
	check(mine == "Your chips: 34", mine)
	# Nothing to call: a check and a bet. No raise left: only a call.
	state["call"] = 0
	state["raise"] = 2
	PokerGame._state(state)
	check(moves[1].text == "CHECK" and moves[2].text == "BET 2", "a check and a bet")
	state["call"] = 4
	state["raise"] = 0
	PokerGame._state(state)
	check(moves[1].text == "CALL 4" and not moves[2].enabled, "no raise when there is none left")
	check(_clicked(view, moves[Poker.Action.RAISE]) == 0, "and a click on it does nothing")
	check(_clicked(view, moves[Poker.Action.CALL]) == 1, "a click on CALL presses it")
	check(panel.get("_waiting") as bool and not moves[0].enabled, "and asks, once")
	PokerGame.answered.emit({"ok": false, "message": "It is not your turn."})
	var said := (panel.get("_status") as Label).text
	check(said == "It is not your turn.", "a refusal is said in the prompt: %s" % said)
	# Somebody else's turn.
	state["turn"] = 0
	PokerGame._state(state)
	check(moves[0].visible and not moves[0].enabled, "the buttons are dark out of turn")
	said = (panel.get("_status") as Label).text
	check(said == "Ann to move.", said)
	_check_poker_words(panel, table, state)
	# The hand ends: this player's aces win.
	var seats: Array = state.seats
	(seats[0] as Dictionary)["cards"] = _cards("Ks Kh")
	(seats[1] as Dictionary)["cards"] = _cards("Ah Ad")
	state.merge(
		{
			"over": true,
			"turn": -1,
			"street": Poker.Street.SHOWDOWN,
			"board": _cards("As 8s 9h 9d Qc"),
			"results":
			[
				{
					"amount": 14,
					"seats": PackedInt32Array([1]),
					"score": Poker.best(_cards("Ah Ad"), _cards("As 8s 9h 9d Qc"))
				}
			]
		},
		true
	)
	PokerGame._state(state)
	said = (panel.get("_status") as Label).text
	check(said == "You win 14 with a full house.", said)
	check(not moves[0].visible and not sit.disabled, "between hands chips can be bought")
	# A table that is not one is not shown.
	state["board"] = _cards("As 8s")
	PokerGame._state(state)
	check(PokerGame.table.is_empty() and not PokerGame.seated(), "nonsense is not a table")
	check(sit.text.begins_with("Sit down"), "and the prompt offers a seat again")
	await _close()
	_check_left(view, "poker")
	check(not moves[0].visible, "with the buttons gone from the rail")
	# Where a seat is shown: a seated player sees their own in the middle.
	check(PokerTable.place_of(1, 1) == PokerTable.OWN_PLACE, "this player's seat is the middle one")
	check(PokerTable.place_of(2, 1) == 3 and PokerTable.place_of(0, 1) == 1, "the others round it")
	check(PokerTable.place_of(4, 1) == 0 and PokerTable.place_of(3, 1) == 4, "all the way")
	check(PokerTable.place_of(3, -1) == 3, "and someone watching sees the seats as they are")
	var places: Dictionary[int, bool] = {}
	for seat in Poker.SEATS:
		places[PokerTable.place_of(seat, 4)] = true
	check(places.size() == Poker.SEATS, "every seat has a place of its own")
	PokerGame._forget()
	Tokens.clear()


## Names at the table, what a newcomer waits for, and what the table tells a
## player on its own account. It is Ann's turn.
func _check_poker_words(panel: PokerPanel, table: Node3D, state: Dictionary) -> void:
	var status := panel.get("_status") as Label
	var clock := panel.get("_clock") as Label
	var seats: Array = state.seats
	# Anybody can call themselves House, but only the house's player has its
	# name on a plate.
	(seats[0] as Dictionary)["name"] = "House"
	PokerGame._state(state)
	check(status.text == '"House" to move.', status.text)
	var hands: Array[CardRow] = []
	hands.assign(table.get("_hands") as Array)
	for seat in Poker.SEATS:
		var plate := hands[PokerTable.place_of(seat, 1)].get("_plate") as bool
		check(plate == (seat == 2), "seat %d: the house's name is on a plate" % seat)
	(seats[0] as Dictionary)["name"] = "You"
	PokerGame._state(state)
	check(status.text == '"You" to move.', status.text)
	(seats[0] as Dictionary)["name"] = "Ann"
	(seats[1] as Dictionary)["waits"] = true
	PokerGame._state(state)
	check(clock.text == "You are in when the big blind reaches you.", "what they wait for is said")
	(seats[1] as Dictionary)["waits"] = false
	PokerGame._state(state)
	check(clock.text == "", "until they are in")
	# Why somebody was stood up stays up while the others play on, until they
	# do something themselves.
	var why := "You were away from the game, so you were paid for your chips."
	state["you"] = -1
	PokerGame._state(state)
	PokerGame._tell(why)
	check(status.text == why, "why the player was stood up is said: %s" % status.text)
	PokerGame._state(state)
	check(status.text == why, "and still is when the table changes")
	((panel.get("_choices") as Dictionary)[10] as Button).pressed.emit()
	check(status.text == "Ann to move.", "until they pick their chips: %s" % status.text)
	state["you"] = 1
	PokerGame._state(state)
