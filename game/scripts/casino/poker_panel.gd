class_name PokerPanel
extends VBoxContainer
## The poker table's prompt, at the side of the screen while the player
## watches the table: whose turn it is and how the last hand went, the chips
## to sit down with, and the rules. The cards and the chips are on the cloth,
## and the buttons for a player's moves on the rail in front of them
## (PokerTable makes them and hands them to this panel, which says when each
## can be pressed and what a press does).
##
## It only asks: PokerGame.sit, add_chips, act and leave send the request,
## and the game server runs the game. Closing the prompt gets the player up
## from the table.

const INK := Color("1e222a")
const WARNING := Color("96502f")
const WON := Color("41624e")
## How big AppUI makes the panel for it.
const SIZE := Vector2(300, 500)
## What is written on the table's buttons: Poker.Action order.
const MOVES: Array[String] = ["FOLD", "CALL", "RAISE"]

var _buy_in := Poker.BUY_INS[1]
# Whether the player has settled on that themselves.
var _chosen := false
var _status: Label
var _clock: Label
var _mine: Label
var _choices: Dictionary[int, Button] = {}
var _sit: Button
var _leave: Button
# The buttons on the rail: one for each move.
var _moves: Array[TableButton] = []
# A request sent and not yet answered, and when.
var _waiting := false
var _asked := 0
# What the server last refused, shown until something changes.
var _notice := ""
# What the table last told this player, such as why they were stood up: shown
# until they next do something here.
var _news := ""


## `moves` are the table's buttons for the moves, in Poker.Action order.
func _init(moves: Array[TableButton]) -> void:
	_moves = moves


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	_status = AppUI.label("", self)
	_status.custom_minimum_size.y = 52
	_status.add_theme_font_size_override("font_size", 18)
	_clock = AppUI.label("", self)
	_clock.add_theme_color_override("font_color", MarketTheme.MUTED)
	_mine = AppUI.label("", self)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	add_child(row)
	var caption := Label.new()
	caption.text = "Chips"
	row.add_child(caption)
	for amount in Poker.BUY_INS:
		var choice := AppUI.button(str(amount), _choose.bind(amount), row)
		choice.custom_minimum_size = Vector2(56, 40)
		_choices[amount] = choice
	_sit = AppUI.button("Sit down", _buy, self, false, true)
	_leave = AppUI.button("Stand up", _stand, self)
	var rule := AppUI.label(
		(
			(
				"Limit Texas hold'em. Blinds are %d and %d; a bet is %d, and %d from the "
				+ "fourth card, up to %d in a round. The best five cards from your two and "
				+ "the table's five take the pot. The house keeps 1 chip in %d of a pot "
				+ "that saw the flop. On your own you play the house."
			)
			% [
				Poker.SMALL_BLIND,
				Poker.BIG_BLIND,
				Poker.SMALL_BET,
				Poker.BIG_BET,
				Poker.MAX_BETS,
				Poker.RAKE_PER
			]
		),
		self
	)
	rule.add_theme_font_size_override("font_size", 13)
	rule.add_theme_color_override("font_color", MarketTheme.MUTED)
	for action in _moves.size():
		_moves[action].pressed.connect(_move.bind(action))
	PokerGame.changed.connect(_changed)
	PokerGame.answered.connect(_answered)
	PokerGame.told.connect(_told)
	Tokens.changed.connect(_refresh)
	_refresh()


## Closing the prompt gets the player up: they cannot play without it.
func _exit_tree() -> void:
	for move in _moves:
		move.visible = false
	if gets_up():
		PokerGame.leave()


## Whether the player gets up as the prompt closes. Also when a seat was
## asked for and not yet given: the server lets go of it as soon as it is.
## Not for the pause menu (Escape, or a browser letting go of the pointer),
## which would fold a hand at a key press: the seat is kept, a turn missed
## meanwhile is checked or folded as for anyone who does not move, and the
## player is stood up if they stay away (`PokerGame.idle_limit`), walk off,
## or leave.
func gets_up() -> bool:
	return (PokerGame.seated() or _waiting) and InputMode.mode != InputMode.Mode.PAUSE


func _choose(amount: int) -> void:
	_buy_in = amount
	_chosen = true
	_news = ""
	_refresh()


func _changed() -> void:
	_notice = ""
	_refresh()


func _affords(amount: int) -> bool:
	return Tokens.balance == Tokens.UNKNOWN or Tokens.balance >= amount


## This player's seat as the table has it, or nothing if they are not
## sitting.
func _place() -> Dictionary:
	var seats: Array = PokerGame.table.get("seats", [])
	return seats[PokerGame.seat] if PokerGame.seated() and PokerGame.seat < seats.size() else {}


func _refresh() -> void:
	if not _chosen:
		# Chips they have the tokens for: the first day's 10 do not buy 20.
		_buy_in = Poker.BUY_INS[1] if _affords(Poker.BUY_INS[1]) else Poker.BUY_INS[0]
	var state := PokerGame.table
	var place := _place()
	var seated := not place.is_empty()
	var dealt_in := (
		seated
		and not (state.get("over", false) as bool)
		and (place.state as int) != PokerGame.SeatState.WAITING
	)
	var turn := PokerGame.my_turn() and not _waiting
	var call := state.get("call", 0) as int
	var raise := state.get("raise", 0) as int
	var words: Array[String] = [
		"FOLD",
		"CALL %d" % call if call > 0 else "CHECK",
		("RAISE TO %d" if call > 0 else "BET %d") % raise if raise > 0 else "RAISE"
	]
	var can: Array[bool] = [turn, turn, turn and raise > 0]
	for action in _moves.size():
		_moves[action].visible = dealt_in
		_moves[action].text = words[action]
		_moves[action].enabled = can[action]
	for amount: int in _choices:
		MarketTheme.chosen(_choices[amount], amount == _buy_in)
		_choices[amount].disabled = _waiting
	_sit.text = ("Add %d chips" if seated else "Sit down with %d chips") % _buy_in
	_sit.disabled = (
		_waiting
		or not _affords(_buy_in)
		or dealt_in
		or (seated and (place.chips as int) >= (Poker.BUY_INS.max() as int))
	)
	_leave.visible = seated
	_leave.disabled = _waiting
	_mine.text = "Your chips: %d" % (place.chips as int) if seated else "A chip is a token."
	_tell(state, seated)
	_tick()


## The line at the top: what the server last said, how the hand came out,
## whose turn it is, or what to do next.
func _tell(state: Dictionary, seated: bool) -> void:
	var seats: Array = state.get("seats", [])
	var turn := state.get("turn", -1) as int
	if not _notice.is_empty() or not _news.is_empty():
		_say(_news if _notice.is_empty() else _notice, WARNING)
	elif state.get("over", false) as bool:
		var mine := false
		for result: Dictionary in state.get("results", []) as Array:
			mine = mine or PokerGame.seat in (result.seats as PackedInt32Array)
		_say(PokerGame.result_text(state, PokerGame.seat), WON if mine else INK)
	elif PokerGame.my_turn():
		_say("Your move.")
	elif turn >= 0 and turn < seats.size():
		_say("%s to move." % PokerGame.called(seats, turn, PokerGame.seat), MarketTheme.MUTED)
	elif seated:
		_say("You are in from the next hand.", MarketTheme.MUTED)
	elif not _affords(_buy_in):
		_say("You do not have enough tokens for those chips.", WARNING)
	else:
		_say("Pick your chips and sit down to play.", MarketTheme.MUTED)


func _say(text: String, color: Color = MarketTheme.INK) -> void:
	_status.text = text
	_status.add_theme_color_override("font_color", color)


## The clock, which moves on by itself, or what a newcomer is waiting for.
func _tick() -> void:
	var left := ceili(PokerGame.turn_left() / 1000.0)
	var clock := ""
	if PokerGame.my_turn() and left > 0:
		var free := (PokerGame.table.get("call", 0) as int) == 0
		clock = "You %s in %d" % ["check" if free else "fold", left]
	elif _place().get("waits", false) as bool:
		clock = "You are in when the big blind reaches you."
	if clock != _clock.text:
		_clock.text = clock


func _ask() -> void:
	_waiting = true
	_asked = Time.get_ticks_msec()
	_notice = ""
	_news = ""
	_refresh()


func _buy() -> void:
	if _waiting:
		return
	_chosen = true
	_ask()
	if PokerGame.seated():
		PokerGame.add_chips(_buy_in)
	else:
		PokerGame.sit(_buy_in)


func _stand() -> void:
	if _waiting or not PokerGame.seated():
		return
	_ask()
	PokerGame.leave()


func _move(action: int) -> void:
	if _waiting or not PokerGame.my_turn():
		return
	_ask()
	PokerGame.act(action)


func _answered(reply: Dictionary) -> void:
	_waiting = false
	if not (reply.get("ok", false) as bool):
		_notice = str(reply.get("message", "That did not go through."))
	_refresh()


func _told(message: String) -> void:
	_news = message
	_refresh()


func _process(_delta: float) -> void:
	_tick()
	if _waiting and Time.get_ticks_msec() - _asked > 20000:
		# No answer yet. Nothing is lost: tokens taken for chips that were
		# never given are returned, and a late answer is still shown (the
		# table arrives as `changed`).
		_waiting = false
		_notice = "The table is slow to answer. If that went through, it shows here."
		_refresh()
