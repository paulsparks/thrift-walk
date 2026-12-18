class_name SlotPanel
extends VBoxContainer
## What a slot machine shows on screen: its reels, the bet buttons, Spin and
## the paytable. AppUI puts it in the menu panel (AppUI.show_game).
##
## It only asks: Casino.spin sends the request and the game server answers
## with where the reels stop and what that pays.

## How big AppUI makes the panel for it.
const SIZE := Vector2(500, 520)
const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
const CELL := 84.0
# How much of the symbols above and below the line shows.
const PEEK := 0.42
const ICON := 22.0

var _machine := 1
var _stake := 1
var _reels := SlotReels.new()
# The answer being shown: its message waits for the reels to stop.
var _result: Dictionary = {}
var _waiting := false
var _asked := 0
var _window: Control
var _message: Label
var _spin: Button
var _stakes: Dictionary[int, Button] = {}
# Whether the reels were turning when last drawn.
var _drawn_turning := false
var _atlas: Texture2D = preload("res://resources/textures/mall/slot_symbols.png")


func _init(machine: int) -> void:
	_machine = machine


func _ready() -> void:
	add_theme_constant_override("separation", 10)
	_window = Control.new()
	_window.custom_minimum_size = Vector2(0, CELL * (1.0 + 2.0 * PEEK) + 12.0)
	_window.clip_contents = true
	_window.draw.connect(_draw_reels)
	add_child(_window)
	_message = AppUI.label("", self)
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.add_theme_font_size_override("font_size", 18)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(row)
	var caption := Label.new()
	caption.text = "Bet"
	row.add_child(caption)
	for amount in Slots.BETS:
		var choice := AppUI.button(str(amount), _choose.bind(amount), row)
		choice.custom_minimum_size = Vector2(56, 44)
		_stakes[amount] = choice
	_spin = AppUI.button("Spin", _pull, self, false, true)
	_spin.custom_minimum_size.y = 48
	_add_paytable()
	_reels.rest(
		PackedInt32Array(
			[_machine * 7 % Slots.STOPS, _machine * 3 % Slots.STOPS, _machine * 11 % Slots.STOPS]
		)
	)
	Casino.slot_answered.connect(_answered)
	Tokens.changed.connect(_refresh)
	_say("Pick a bet and spin.")
	_choose(_stake)


func _add_paytable() -> void:
	var heading := AppUI.label("What the line pays, for each token bet", self)
	heading.add_theme_color_override("font_color", MarketTheme.MUTED)
	heading.add_theme_font_size_override("font_size", 13)
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 28)
	grid.add_theme_constant_override("v_separation", 4)
	add_child(grid)
	for entry in Slots.PAYTABLE:
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", 4)
		grid.add_child(row)
		for symbol: int in entry.line:
			var icon := Control.new()
			icon.custom_minimum_size = Vector2(ICON, ICON)
			icon.draw.connect(_draw_icon.bind(icon, symbol))
			row.add_child(icon)
		var pays := Label.new()
		pays.text = "  %d" % (entry.pays as int)
		pays.add_theme_font_size_override("font_size", 15)
		row.add_child(pays)
		if entry.has("note"):
			var note := Label.new()
			note.text = str(entry.note)
			note.add_theme_font_size_override("font_size", 12)
			note.add_theme_color_override("font_color", MarketTheme.MUTED)
			row.add_child(note)


## The part of the symbol sheet that is one symbol.
func _symbol(symbol: int) -> Rect2:
	var side := float(_atlas.get_width())
	return Rect2(0, symbol * side, side, side)


func _draw_icon(icon: Control, symbol: int) -> void:
	if symbol < 0:
		# Any symbol.
		icon.draw_rect(Rect2(3, 3, ICON - 6, ICON - 6), Color(INK, 0.18))
		return
	icon.draw_texture_rect_region(_atlas, Rect2(Vector2.ZERO, icon.size), _symbol(symbol))


func _draw_reels() -> void:
	var at := _reels.positions()
	var height := _window.size.y
	var left := (_window.size.x - 3.0 * CELL - 16.0) / 2.0
	_window.draw_rect(Rect2(left - 10, 0, 3.0 * CELL + 36, height), INK)
	for reel in 3:
		var x := left + reel * (CELL + 8.0)
		_window.draw_rect(Rect2(x, 6, CELL, height - 12), NEUTRAL)
		# The symbol on the line, the ones either side of it, and one more
		# for the part of a turn in between.
		var line := floori(at[reel])
		var slip := at[reel] - line
		for offset in range(-2, 3):
			var stop := posmod(line + offset, Slots.STOPS)
			var y := height / 2.0 - CELL / 2.0 + (offset - slip) * CELL
			var visible := Rect2(x, y, CELL, CELL).intersection(Rect2(x, 6, CELL, height - 12))
			if visible.size.y <= 0.0:
				continue
			var source := _symbol(Slots.REELS[reel][stop] as int)
			var scale := source.size.y / CELL
			source.position.y += (visible.position.y - y) * scale
			source.size.y = visible.size.y * scale
			_window.draw_texture_rect_region(_atlas, visible, source)
	# The line that pays.
	var middle := height / 2.0
	for x: float in [left - 10, left + 3.0 * CELL + 16]:
		_window.draw_colored_polygon(
			PackedVector2Array(
				(
					[Vector2(x, middle - 9), Vector2(x + 10, middle), Vector2(x, middle + 9)]
					if x < left
					else [
						Vector2(x + 10, middle - 9), Vector2(x, middle), Vector2(x + 10, middle + 9)
					]
				)
			),
			CORAL
		)


func _choose(amount: int) -> void:
	_stake = amount
	_refresh()


func _refresh() -> void:
	var busy := _waiting or _reels.turning()
	for amount: int in _stakes:
		var choice := _stakes[amount]
		choice.disabled = busy
		MarketTheme.chosen(choice, amount == _stake)
	_spin.text = "Spin for %d token%s" % [_stake, "" if _stake == 1 else "s"]
	_spin.disabled = busy or (Tokens.balance != Tokens.UNKNOWN and Tokens.balance < _stake)
	if _spin.disabled and not busy and _result.is_empty():
		_say("You do not have enough tokens for that bet.")


func _say(text: String, color: Color = MarketTheme.INK) -> void:
	_message.text = text
	_message.add_theme_color_override("font_color", color)


func _pull() -> void:
	if _waiting or _reels.turning():
		return
	_waiting = true
	_asked = Time.get_ticks_msec()
	_result = {}
	_say("Spinning...")
	_refresh()
	Casino.spin(_machine, _stake)


func _answered(reply: Dictionary) -> void:
	if (reply.get("machine", _machine) as int) != _machine:
		return
	var ok := reply.get("ok", false) as bool
	# A spin that went through after the panel stopped waiting is still shown:
	# the bet was taken and the server pays it.
	if not _waiting and (not ok or _reels.turning()):
		return
	_waiting = false
	# Refreshed before the message is set, so that "not enough tokens" does
	# not replace it.
	if not ok:
		_refresh()
		_say(str(reply.get("message", "That spin did not go through.")), Color("96502f"))
		return
	var stops := reply.get("stops", PackedInt32Array()) as PackedInt32Array
	if not Slots.valid(stops):
		_refresh()
		_say("That spin did not go through.", Color("96502f"))
		return
	_result = reply
	_reels.start(stops)
	_refresh()


func _process(_delta: float) -> void:
	# The reels are drawn again while they turn, and once more as they stop.
	var turning := _reels.turning()
	if turning or _drawn_turning:
		_window.queue_redraw()
	_drawn_turning = turning
	if _waiting and Time.get_ticks_msec() - _asked > 20000:
		# No answer yet. The server may still play the spin (it then shows
		# here, see _answered); if it does not, nothing is lost.
		_waiting = false
		_refresh()
		_say(
			"The machine is slow to answer. If your spin goes through, it shows here.",
			Color("96502f")
		)
	if _result.is_empty() or _reels.turning():
		return
	var payout := _result.get("payout", 0) as int
	var stake := _result.get("bet", 0) as int
	_result = {}
	# Refreshed first: a win is paid a moment after the reels stop, so until
	# then Spin may be off for want of tokens, and that must not replace the
	# result.
	_refresh()
	if payout > stake:
		_say("You win %s tokens!" % TokenHud.amount_text(payout), Color("41624e"))
	elif payout > 0:
		_say("Your bet comes back.")
	elif _spin.disabled:
		_say("No win this time. You do not have enough tokens for that bet.")
	else:
		_say("No win this time.")
