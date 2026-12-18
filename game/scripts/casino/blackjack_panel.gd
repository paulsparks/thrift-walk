class_name BlackjackPanel
extends VBoxContainer
## The blackjack table's prompt, at the side of the screen while the player
## watches the table: how the hand stands, the bet for the next one, and the
## rules. The cards are on the cloth, and so are the buttons for the moves
## (BlackjackTable makes them and hands them to this panel, which says when
## each can be pressed and what a press does).
##
## It only asks: BlackjackGame.deal and BlackjackGame.act send the request,
## and the game server deals every card.

const INK := Color("1e222a")
const WARNING := Color("96502f")
const WON := Color("41624e")
## How big AppUI makes the panel for it.
const SIZE := Vector2(300, 340)
## What is written on the table's buttons: Blackjack.Action order.
const MOVES: Array[String] = ["HIT", "STAND", "DOUBLE", "SPLIT"]

var _stake := Blackjack.BETS[0]
var _message: Label
var _clock: Label
# The buttons on the cloth: one for each move, and one to deal.
var _moves: Array[TableButton] = []
var _deal_again: TableButton
var _stakes: Dictionary[int, Button] = {}
var _deal: Button
# A request sent and not yet answered, and when.
var _waiting := false
var _asked := 0
# What the server last refused, shown until something changes.
var _refusal := ""


## `moves` are the table's buttons for the moves, in Blackjack.Action order,
## and `deal` its button that deals the next hand.
func _init(moves: Array[TableButton], deal: TableButton) -> void:
	_moves = moves
	_deal_again = deal


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	_message = AppUI.label("", self)
	_message.custom_minimum_size.y = 52
	_message.add_theme_font_size_override("font_size", 18)
	_clock = AppUI.label("", self)
	_clock.add_theme_color_override("font_color", MarketTheme.MUTED)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	add_child(row)
	var caption := Label.new()
	caption.text = "Bet"
	row.add_child(caption)
	for amount in Blackjack.BETS:
		var choice := AppUI.button(str(amount), _choose.bind(amount), row)
		choice.custom_minimum_size = Vector2(52, 40)
		_stakes[amount] = choice
	_deal = AppUI.button("Deal", _start, self, false, true)
	var rule := AppUI.label(
		(
			"Nearest to 21 wins. Blackjack pays 3 to 2. The dealer stands on 17. "
			+ "Double on your first two cards; split two that count the same, once."
		),
		self
	)
	rule.add_theme_font_size_override("font_size", 13)
	rule.add_theme_color_override("font_color", MarketTheme.MUTED)
	for action in _moves.size():
		_moves[action].pressed.connect(_move.bind(action))
	_deal_again.pressed.connect(_start)
	BlackjackGame.changed.connect(_changed)
	BlackjackGame.answered.connect(_answered)
	Tokens.changed.connect(_refresh)
	_refresh()


func _choose(amount: int) -> void:
	_stake = amount
	_refresh()


func _changed() -> void:
	_refusal = ""
	_refresh()


## Whether this player can pay for another bet of `amount`.
func _affords(amount: int) -> bool:
	return Tokens.balance == Tokens.UNKNOWN or Tokens.balance >= amount


func _refresh() -> void:
	var game := BlackjackGame.hand
	var playing := BlackjackGame.playing()
	var over := not game.is_empty() and (game.over as bool)
	# What a double or a split would cost: as much again as the hand's bet.
	var stake := (game.bets as PackedInt32Array)[game.active as int] if playing else 0
	var open := playing and not _waiting
	var can: Array[bool] = [
		open,
		open,
		open and (game.double as bool) and _affords(stake),
		open and (game.can_split as bool) and _affords(stake)
	]
	for action in _moves.size():
		_moves[action].visible = playing
		_moves[action].enabled = can[action]
	for amount: int in _stakes:
		var choice := _stakes[amount]
		choice.disabled = playing or _waiting
		MarketTheme.chosen(choice, amount == _stake)
	var ready := not playing and not _waiting and _affords(_stake)
	_deal.text = "Deal for %d tokens" % _stake
	_deal.disabled = not ready
	_deal_again.text = "DEAL %d" % _stake
	_deal_again.visible = not playing
	_deal_again.enabled = ready
	_tell(game, playing, over)


## The line at the top: what was refused, how the hand came out, or what to
## do next.
func _tell(game: Dictionary, playing: bool, over: bool) -> void:
	if not _refusal.is_empty():
		_say(_refusal, WARNING)
	elif over:
		var won := (game.payout as int) > (game.staked as int)
		_say(_result(game), WON if won else INK)
	elif playing:
		var hands: Array = game.hands
		_say("Your move." if hands.size() == 1 else "Your move on the marked hand.")
	elif not _affords(_stake):
		_say("You do not have enough tokens for that bet.", WARNING)
	else:
		_say("Pick a bet and deal.", MarketTheme.MUTED)


func _result(game: Dictionary) -> String:
	var payout := game.payout as int
	var staked := game.staked as int
	if payout > staked:
		return "You win! %s tokens come back." % TokenHud.amount_text(payout)
	if payout == staked:
		return "A push: your bet comes back."
	if payout > 0:
		return "%s of your %s tokens come back." % [TokenHud.amount_text(payout), staked]
	return "The dealer wins this one."


func _say(text: String, color: Color = MarketTheme.INK) -> void:
	_message.text = text
	_message.add_theme_color_override("font_color", color)


func _ask() -> void:
	_waiting = true
	_asked = Time.get_ticks_msec()
	_refusal = ""
	_refresh()


func _start() -> void:
	if _waiting or BlackjackGame.playing():
		return
	_ask()
	BlackjackGame.deal(_stake)


func _move(action: int) -> void:
	if _waiting or not BlackjackGame.playing():
		return
	_ask()
	BlackjackGame.act(action)


func _answered(reply: Dictionary) -> void:
	_waiting = false
	if not (reply.get("ok", false) as bool):
		_refusal = str(reply.get("message", "That did not go through."))
	_refresh()


func _process(_delta: float) -> void:
	var left := ceili(BlackjackGame.turn_left() / 1000.0)
	_clock.text = "You stand in %d" % left if BlackjackGame.playing() and left > 0 else ""
	if _waiting and Time.get_ticks_msec() - _asked > 20000:
		# No answer yet. Nothing is lost: an unanswered bet is returned, and a
		# late answer is still shown (the hand arrives as `changed`).
		_waiting = false
		_refusal = "The table is slow to answer. If that went through, it shows here."
		_refresh()
