class_name RoulettePanel
extends VBoxContainer
## What the roulette table shows on screen: how the round stands, the chips
## to bet with, and the betting layout. AppUI puts it in the menu panel
## (RouletteTable opens it).
##
## It only asks: Casino.bet and Casino.take_back send the request and the
## game server decides whether the bet counts. Chips can be taken off again
## until the bets close.

const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
const BLUE := Color("457b9d")
const WARNING := Color("96502f")
## How big AppUI makes the panel for it.
const SIZE := Vector2(720, 470)
# Chosen in place of a chip: taps take this player's chips off the table.
const REMOVE := 0
# One number's box on the layout. Big enough for a fingertip.
const CELL := Vector2(44, 42)
const GAP := 2.0

# The chip in hand, or REMOVE.
var _chip := 1
var _status: Label
var _clock: Label
var _recent: Control
var _message: Label
var _stake: Label
var _chips: Dictionary[int, Button] = {}
var _spots: Array[Button] = []
# Bets sent and not yet answered.
var _asking := 0
var _asked := 0


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	var top := HBoxContainer.new()
	add_child(top)
	_status = AppUI.label("", top)
	_status.add_theme_font_size_override("font_size", 20)
	_clock = Label.new()
	_clock.add_theme_font_size_override("font_size", 20)
	top.add_child(_clock)
	_recent = Control.new()
	_recent.custom_minimum_size = Vector2(0, 26)
	_recent.draw.connect(_draw_recent)
	add_child(_recent)
	var row := HBoxContainer.new()
	add_child(row)
	var caption := Label.new()
	caption.text = "Chip"
	row.add_child(caption)
	for amount in Roulette.CHIPS:
		var choice := AppUI.button(str(amount), _choose.bind(amount), row)
		choice.custom_minimum_size = Vector2(52, 40)
		_chips[amount] = choice
	# No chip in hand: a tap takes chips off the table instead.
	_chips[REMOVE] = AppUI.button("Remove", _choose.bind(REMOVE), row)
	_chips[REMOVE].custom_minimum_size = Vector2(84, 40)
	_stake = AppUI.label("", row)
	_stake.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_add_layout()
	_message = AppUI.label("", self)
	_message.custom_minimum_size.y = 44
	_say(
		(
			(
				"Tap a number or a bet to put the chip on it. Bets are %d to %d tokens. "
				+ "Choose Remove to take chips off again before the bets close."
			)
			% [Roulette.MIN_BET, Roulette.MAX_BET]
		),
		MarketTheme.MUTED
	)
	Casino.roulette_changed.connect(_refresh)
	Casino.roulette_answered.connect(_answered)
	Casino.roulette_settled.connect(_settled)
	Tokens.changed.connect(_refresh)
	_choose(_chip)


## The layout as it is painted on the table: zero at the left, the numbers in
## twelve columns with 3, 6, 9 along the top, the column bets at the right,
## and the dozens and even-money bets below.
func _add_layout() -> void:
	var layout := Control.new()
	var width := 14.0 * CELL.x + 13.0 * GAP
	var low := CELL.y * 0.9
	layout.custom_minimum_size = Vector2(width, 3.0 * CELL.y + 2.0 * low + 4.0 * GAP)
	layout.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	add_child(layout)
	_spots.resize(Roulette.SPOTS)
	var step := CELL + Vector2(GAP, GAP)
	_spot(layout, 0, Rect2(0, 0, CELL.x, 3.0 * CELL.y + 2.0 * GAP), "0", TEAL)
	for value in range(1, Roulette.NUMBERS):
		@warning_ignore("integer_division")
		var column := (value - 1) / 3
		var row := 2 - (value - 1) % 3
		_spot(
			layout,
			value,
			Rect2(Vector2((column + 1) * step.x, row * step.y), CELL),
			str(value),
			CORAL if Roulette.is_red(value) else INK
		)
	for row in 3:
		_spot(
			layout,
			Roulette.Spot.COLUMN_1 + 2 - row,
			Rect2(Vector2(13.0 * step.x, row * step.y), CELL),
			"2:1",
			BLUE
		)
	var y := 3.0 * step.y
	var dozen := 4.0 * CELL.x + 3.0 * GAP
	for index in 3:
		_spot(
			layout,
			Roulette.Spot.DOZEN_1 + index,
			Rect2(step.x + index * (dozen + GAP), y, dozen, low),
			"%s 12" % ["1st", "2nd", "3rd"][index],
			BLUE
		)
	y += low + GAP
	var pair := 2.0 * CELL.x + GAP
	var even: Array[Array] = [
		[Roulette.Spot.LOW, "1-18", BLUE],
		[Roulette.Spot.EVEN, "Even", BLUE],
		[Roulette.Spot.RED, "Red", CORAL],
		[Roulette.Spot.BLACK, "Black", INK],
		[Roulette.Spot.ODD, "Odd", BLUE],
		[Roulette.Spot.HIGH, "19-36", BLUE]
	]
	for index in even.size():
		_spot(
			layout,
			even[index][0] as int,
			Rect2(step.x + index * (pair + GAP), y, pair, low),
			str(even[index][1]),
			even[index][2] as Color
		)


func _spot(layout: Control, spot: int, rect: Rect2, text: String, color: Color) -> void:
	var button := Button.new()
	button.text = text
	button.position = rect.position
	button.size = rect.size
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.tooltip_text = "%s pays %d for 1" % [Roulette.spot_name(spot), Roulette.returns(spot)]
	button.add_theme_font_size_override("font_size", 15)
	for state: String in ["normal", "hover", "pressed", "disabled"]:
		var style := StyleBoxFlat.new()
		style.bg_color = color
		if state == "hover":
			style.bg_color = color.lightened(0.18)
		elif state == "pressed":
			style.bg_color = color.darkened(0.2)
		elif state == "disabled":
			style.bg_color = Color(color, 0.55)
		style.set_corner_radius_all(4)
		button.add_theme_stylebox_override(state, style)
	for state: String in [
		"font_color",
		"font_hover_color",
		"font_pressed_color",
		"font_focus_color",
		"font_disabled_color"
	]:
		button.add_theme_color_override(state, NEUTRAL)
	button.pressed.connect(_place.bind(spot))
	# This player's chips on the spot, drawn over its corner.
	button.draw.connect(_draw_chip.bind(button, spot))
	layout.add_child(button)
	_spots[spot] = button


func _draw_chip(button: Button, spot: int) -> void:
	var own := Casino.mine[spot]
	var others := Casino.table[spot] - own
	if others > 0:
		button.draw_circle(Vector2(9, button.size.y - 9), 5.0, Color(NEUTRAL, 0.55))
	if own <= 0:
		return
	# Tucked into the corner, clear of the number in the middle.
	var center := Vector2(button.size.x - 8, 8)
	button.draw_circle(center, 9.0, NEUTRAL)
	button.draw_arc(center, 9.0, 0, TAU, 24, INK, 1.5, true)
	var font := button.get_theme_default_font()
	var text := str(own)
	var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	button.draw_string(
		font, center + Vector2(-width / 2.0, 4.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, INK
	)


## The latest numbers, newest at the right.
func _draw_recent() -> void:
	var font := _recent.get_theme_default_font()
	_recent.draw_string(
		font, Vector2(0, 18), "Last numbers", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, MarketTheme.MUTED
	)
	var x := 96.0
	for value in Casino.history:
		var color := TEAL if value == 0 else (CORAL if Roulette.is_red(value) else INK)
		_recent.draw_rect(Rect2(x, 2, 28, 22), color)
		var text := str(value)
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		_recent.draw_string(
			font,
			Vector2(x + 14 - width / 2.0, 18),
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			13,
			NEUTRAL
		)
		x += 32.0


func _choose(amount: int) -> void:
	_chip = amount
	_refresh()


func _open() -> bool:
	return Casino.phase == Casino.Phase.OPEN or Casino.phase == Casino.Phase.BETTING


func _refresh() -> void:
	for amount: int in _chips:
		var choice := _chips[amount]
		MarketTheme.chosen(choice, amount == _chip)
	var staked := Casino.my_stake()
	_stake.text = (
		"You have %d on the table" % staked if staked > 0 else "You have nothing on the table"
	)
	for button in _spots:
		button.disabled = not _open()
		button.queue_redraw()
	_recent.queue_redraw()
	_tick()


## The words and the clock at the top, which move on by themselves.
## Runs every frame: the labels are only touched when what they say changes.
func _tick() -> void:
	var seconds := ceili(Casino.phase_left() / 1000.0)
	var status := "Place your bets"
	var status_color := MarketTheme.INK
	var clock := ""
	var clock_color := MarketTheme.INK
	match Casino.phase:
		Casino.Phase.BETTING:
			clock = "Bets close in %d" % seconds
			if seconds <= 5:
				clock_color = WARNING
		Casino.Phase.CLOSED:
			status = "No more bets"
		Casino.Phase.SPINNING:
			status = "No more bets"
			clock = "The wheel is spinning"
		Casino.Phase.RESULT:
			status = "The ball lands on %s" % Roulette.describe(Casino.number)
			clock = "Next round in %d" % seconds
			if Casino.number != 0 and Roulette.is_red(Casino.number):
				status_color = Color("c23a3a")
	MarketTheme.write(_status, status, status_color)
	MarketTheme.write(_clock, clock, clock_color)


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
	if _chip == REMOVE and Casino.mine[spot] <= 0:
		_say("You have nothing on that bet to take back.", WARNING)
		return
	if Tokens.balance != Tokens.UNKNOWN and Tokens.balance < _chip:
		_say("You do not have enough tokens for that chip.", WARNING)
		return
	_asking += 1
	_asked = Time.get_ticks_msec()
	if _chip == REMOVE:
		Casino.take_back(spot)
	else:
		Casino.bet(spot, _chip)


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
					Roulette.spot_name(reply.get("spot", 0) as int),
					reply.get("mine", 0) as int
				]
			)
		)
	elif reply.get("ok", false) as bool:
		var spot := reply.get("spot", 0) as int
		_say(
			(
				"%d on %s. It pays %d for 1 if it wins."
				% [reply.get("mine", 0) as int, Roulette.spot_name(spot), Roulette.returns(spot)]
			)
		)
	else:
		_say(str(reply.get("message", "That bet did not go through.")), WARNING)


func _settled(outcome: Dictionary) -> void:
	var won := (outcome.get("payout", 0) as int) > (outcome.get("staked", 0) as int)
	_say(Casino.outcome_text(outcome).trim_prefix("Roulette: "), Color("41624e") if won else INK)
