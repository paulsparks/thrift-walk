class_name BaccaratPanel
extends VBoxContainer
## The baccarat table's prompt, at the side of the screen while the player
## watches the table: how the round stands, the chip to bet with, what this
## player has on each bet, and the rules. The cards and the chips are on the
## cloth, and the three bets painted there are pressed to bet on them
## (BaccaratTable makes them buttons and hands them to this panel).
##
## It only asks: BaccaratGame.bet and BaccaratGame.take_back send the request
## and the game server decides whether the bet counts. Chips can be taken off
## again until the bets close.

const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
const BLUE := Color("457b9d")
const WARNING := Color("96502f")
# Chosen in place of a chip: taps take this player's chips off the table.
const REMOVE := 0
## How big AppUI makes the panel for it.
const SIZE := Vector2(320, 460)
## The colour each bet is shown in, here and on the table: Baccarat.Spot order.
const COLORS: Array[Color] = [BLUE, CORAL, TEAL]

# The chip in hand, or REMOVE.
var _chip := 1
var _status: Label
var _clock: Label
var _recent: Control
var _message: Label
var _stake: Label
var _chips: Dictionary[int, Button] = {}
# The three bets on the cloth, in Baccarat.Spot order.
var _spots: Array[TableButton] = []
# Bets sent and not yet answered.
var _asking := 0
var _asked := 0


## `spots` are the bets painted on the table, in Baccarat.Spot order.
func _init(spots: Array[TableButton]) -> void:
	_spots = spots


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	_status = AppUI.label("", self)
	_status.add_theme_font_size_override("font_size", 20)
	_clock = AppUI.label("", self)
	_recent = Control.new()
	_recent.custom_minimum_size = Vector2(0, 46)
	_recent.draw.connect(_draw_recent)
	add_child(_recent)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	add_child(row)
	var caption := Label.new()
	caption.text = "Chip"
	row.add_child(caption)
	for amount in Baccarat.CHIPS:
		var choice := AppUI.button(str(amount), _choose.bind(amount), row)
		choice.custom_minimum_size = Vector2(52, 40)
		_chips[amount] = choice
	# No chip in hand: a tap takes chips off the table instead.
	_chips[REMOVE] = AppUI.button("Remove chips", _choose.bind(REMOVE), self)
	_stake = AppUI.label("", self)
	_message = AppUI.label("", self)
	_message.custom_minimum_size.y = 44
	_say("Pick a chip, then tap a bet on the table.", MarketTheme.MUTED)
	var rule := AppUI.label(
		(
			(
				"Nearest to 9 wins. Player and Banker pay 1 to 1; a tie pays %d to 1 and "
				+ "returns the other bets. A Banker win with three cards making 7 only "
				+ "returns the bet. Bets are %d to %d tokens."
			)
			% [Baccarat.TIE_RETURNS - 1, Baccarat.MIN_BET, Baccarat.MAX_BET]
		),
		self
	)
	rule.add_theme_font_size_override("font_size", 13)
	rule.add_theme_color_override("font_color", MarketTheme.MUTED)
	for spot in _spots.size():
		_spots[spot].pressed.connect(_place.bind(spot))
	BaccaratGame.changed.connect(_refresh)
	BaccaratGame.answered.connect(_answered)
	BaccaratGame.settled.connect(_settled)
	Tokens.changed.connect(_refresh)
	_choose(_chip)


## The latest rounds, newest at the right: P, B or T.
func _draw_recent() -> void:
	var font := _recent.get_theme_default_font()
	_recent.draw_string(
		font, Vector2(0, 14), "Last rounds", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, MarketTheme.MUTED
	)
	var x := 0.0
	for won in BaccaratGame.history:
		if won < 0 or won >= Baccarat.SPOTS:
			continue
		_recent.draw_rect(Rect2(x, 22, 21, 22), COLORS[won])
		var text := Baccarat.spot_name(won).left(1)
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		_recent.draw_string(
			font,
			Vector2(x + 10.5 - width / 2.0, 38),
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			13,
			NEUTRAL
		)
		x += 24.0


func _choose(amount: int) -> void:
	_chip = amount
	_refresh()


func _open() -> bool:
	return (
		BaccaratGame.phase == BaccaratGame.Phase.OPEN
		or BaccaratGame.phase == BaccaratGame.Phase.BETTING
	)


func _refresh() -> void:
	for amount: int in _chips:
		MarketTheme.chosen(_chips[amount], amount == _chip)
	var mine := BaccaratGame.mine
	if BaccaratGame.my_stake() > 0:
		_stake.text = (
			"Your bets: Player %d, Banker %d, Tie %d"
			% [mine[Baccarat.Spot.PLAYER], mine[Baccarat.Spot.BANKER], mine[Baccarat.Spot.TIE]]
		)
	else:
		_stake.text = "You have nothing on the table"
	for button in _spots:
		button.enabled = _open()
	_recent.queue_redraw()
	_tick()


## The words and the clock, which move on by themselves.
func _tick() -> void:
	var seconds := ceili(BaccaratGame.phase_left() / 1000.0)
	var clock := ""
	var urgent := false
	match BaccaratGame.phase:
		BaccaratGame.Phase.OPEN:
			_status.text = "Place your bets"
		BaccaratGame.Phase.BETTING:
			_status.text = "Place your bets"
			clock = "Bets close in %d" % seconds
			urgent = seconds <= 5
		BaccaratGame.Phase.CLOSED:
			_status.text = "No more bets"
		BaccaratGame.Phase.DEALING:
			_status.text = "No more bets"
			clock = "The cards are dealt"
		BaccaratGame.Phase.RESULT:
			_status.text = Baccarat.describe(BaccaratGame.player, BaccaratGame.banker)
			clock = "Next round in %d" % seconds
	MarketTheme.write(_clock, clock, WARNING if urgent else MarketTheme.INK)


func _process(_delta: float) -> void:
	_tick()
	if _asking > 0 and Time.get_ticks_msec() - _asked > 20000:
		# No answer yet. Nothing is lost: an unanswered bet is returned, and a
		# late answer is still shown.
		_asking = 0
		_say("The table is slow to answer. If your bets went through, they show here.", WARNING)


func _say(text: String, color: Color = MarketTheme.INK) -> void:
	_message.text = text
	_message.add_theme_color_override("font_color", color)


func _place(spot: int) -> void:
	if not _open():
		return
	if _chip == REMOVE and BaccaratGame.mine[spot] <= 0:
		_say("You have nothing on that bet to take back.", WARNING)
		return
	if Tokens.balance != Tokens.UNKNOWN and Tokens.balance < _chip:
		_say("You do not have enough tokens for that chip.", WARNING)
		return
	_asking += 1
	_asked = Time.get_ticks_msec()
	if _chip == REMOVE:
		BaccaratGame.take_back(spot)
	else:
		BaccaratGame.bet(spot, _chip)


func _answered(reply: Dictionary) -> void:
	_asking = maxi(_asking - 1, 0)
	if (reply.get("ok", false) as bool) and reply.has("back"):
		_say(
			(
				(
					"%d coming back from %s once the bank answers. %d left there."
					if (reply.get("coming", false) as bool)
					else "%d back from %s. %d left there."
				)
				% [
					reply.back as int,
					Baccarat.spot_name(reply.get("spot", 0) as int),
					reply.get("mine", 0) as int
				]
			)
		)
	elif reply.get("ok", false) as bool:
		_say(
			(
				"%d on %s."
				% [reply.get("mine", 0) as int, Baccarat.spot_name(reply.get("spot", 0) as int)]
			)
		)
	else:
		_say(str(reply.get("message", "That bet did not go through.")), WARNING)


func _settled(outcome: Dictionary) -> void:
	var won := (outcome.get("payout", 0) as int) > (outcome.get("staked", 0) as int)
	_say(
		BaccaratGame.outcome_text(outcome).trim_prefix("Baccarat: "),
		Color("41624e") if won else INK
	)
