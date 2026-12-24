class_name PokerTable
extends Node3D
## The poker table in the casino. A player walks up and uses it, and watches
## or plays looking down at the cloth (TableView), with the game's prompt at
## the side of the screen (PokerPanel); the game server runs the game
## (poker_game.gd).
##
## This script shows the game to everyone in the room: each player's cards
## (face down until they are shown), their chips in the ring at their place
## and their bet in front of it, the cards for the table, the pot, and the
## dealer button. A player sitting at the table sees their own place at the
## middle of the curve, nearest to them, with their own cards face up and
## the buttons for their moves on the rail in front of it.

# Colours from the mall palette.
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
## Where a seated player's camera is and what it looks at, over the cloth's
## height, in the table's space.
const EYE := Vector3(0, 1.75, 1.5)
const LOOK := Vector3(0, 0, 0.45)
## Along the line from the table's origin to a player's ring of chips: where
## their cards lie, where their bet stands and where the dealer button goes,
## as a part of the way out to the ring.
const CARDS_AT := 0.75
const BET_AT := 0.52
const BUTTON_AT := 0.6
## The place a sitting player sees as their own: the middle of the curve.
const OWN_PLACE := 2
## The most piles of chips shown for a player's chips, a bet and the pot.
const STACK_PILES := 3
const BET_PILES := 2
const POT_PILES := 4
## The buttons for a player's moves, on the rail in front of their place:
## how big each is, how far from the table's origin and how high over the
## cloth, and how far apart round the curve, in degrees. Poker.Action order.
const BUTTON := Vector2(0.3, 0.1)
const RAIL := 1.24
const RAIL_HEIGHT := 0.07
const BUTTON_STEP := 15.0

## The patch of cloth the cards lie on, in meters: across (x) and deep (z).
## The Cards marker is at its center.
@export var felt := Vector2(2.1, 1.3)
## How wide a player's card lies on the cloth, in meters.
@export var card := 0.12

var _view: TableView
var _moves: Array[TableButton] = []
var _felt: CardFelt
var _chips: ChipStacks
var _board: CardRow
# The cards at each place round the curve.
var _hands: Array[CardRow] = []
var _button: MeshInstance3D

@onready var _body: StaticBody3D = $Body
@onready var _cards: Marker3D = $Cards
@onready var _seats: Node3D = $Seats
@onready var _pot: Marker3D = $Pot


func _ready() -> void:
	_body.connect("triggered", _sit)
	if Server.is_dedicated():
		return
	var top := _cards.position.y
	_view = TableView.new(EYE + Vector3(0, top, 0), LOOK + Vector3(0, top, 0))
	add_child(_view)
	for action in PokerPanel.MOVES.size():
		# Fold on the player's left, raise on their right.
		var angle := deg_to_rad(90.0 + BUTTON_STEP * (1 - action))
		var at := Vector2(cos(angle), sin(angle)) * RAIL
		var move := _view.add_button(PokerPanel.MOVES[action], at, BUTTON)
		move.position.y = RAIL_HEIGHT
		move.rotation.y = PI / 2.0 - angle
		_moves.append(move)
	_felt = CardFelt.new(felt)
	_felt.position = _cards.position
	add_child(_felt)
	var corner := Vector2(_cards.position.x, _cards.position.z) - felt / 2.0
	# The cards for the table lie beyond the pot, and each player's between
	# the middle and their chips.
	_board = _felt.add_row(Vector2(felt.x / 2.0, 0.22), card * 1.15, felt.x * 0.8)
	for place in Poker.SEATS:
		var ring := (_seats.get_child(place) as Node3D).position
		var at := Vector2(ring.x, ring.z) * CARDS_AT - corner
		_hands.append(_felt.add_row(at, card, 0.6))
	_chips = ChipStacks.new((Poker.SEATS * (STACK_PILES + BET_PILES) + POT_PILES) * ChipStacks.PILE)
	add_child(_chips)
	_add_button()
	PokerGame.changed.connect(_lay)
	_lay()


## The dealer button: a disc that lies by the cards of the player who has it.
func _add_button() -> void:
	var disc := CylinderMesh.new()
	disc.top_radius = 0.035
	disc.bottom_radius = 0.035
	disc.height = 0.012
	disc.radial_segments = 16
	disc.rings = 1
	var paint := StandardMaterial3D.new()
	paint.albedo_color = NEUTRAL
	paint.roughness = 0.5
	_button = MeshInstance3D.new()
	_button.mesh = disc
	_button.material_override = paint
	_button.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var letter := Label3D.new()
	letter.text = "D"
	letter.font_size = 40
	letter.pixel_size = 0.001
	letter.modulate = Color("1e222a")
	letter.outline_size = 0
	letter.shaded = false
	letter.double_sided = false
	letter.alpha_cut = Label3D.ALPHA_CUT_DISCARD
	letter.rotation.x = -PI / 2.0
	letter.position.y = disc.height / 2.0 + 0.001
	_button.add_child(letter)
	add_child(_button)


## Seats this player at the table to watch: the camera looks at the cloth,
## and the prompt opens at the side. They sit down to play from the prompt.
func _sit() -> void:
	if _view == null:
		return
	AppUI.show_game("Poker", PokerPanel.SIZE, PokerPanel.new(_moves), true)
	_view.open(PokerPanel.SIZE.x + AppUI.DOCK_MARGIN)


## Which place round the curve a seat is shown at. A player sitting at the
## table sees the table turned so that their own seat is at OWN_PLACE; the
## others keep their order round it.
static func place_of(seat: int, own: int) -> int:
	return seat if own < 0 else posmod(seat - own + OWN_PLACE, Poker.SEATS)


## Lays the game on the cloth as the server last described it.
func _lay() -> void:
	var state := PokerGame.table
	var seats: Array = state.get("seats", [])
	var own := PokerGame.seat
	var turn := state.get("turn", -1) as int
	var over := state.get("over", false) as bool
	var none := PackedInt32Array()
	_chips.clear()
	for row in _hands:
		row.lay("", none)
	var pot := state.get("pot", 0) as int
	for seat in seats.size():
		var entry: Dictionary = seats[seat]
		var sitting := entry.state as int
		if sitting == PokerGame.SeatState.EMPTY:
			continue
		var place := place_of(seat, own)
		var ring := (_seats.get_child(place) as Node3D).position
		var shown: PackedInt32Array = entry.cards
		if seat == own and sitting == PokerGame.SeatState.PLAYING:
			shown = PokerGame.hole
		var hidden := 0
		if sitting == PokerGame.SeatState.PLAYING and shown.is_empty():
			hidden = Poker.HOLE
		var title := "%s  %d" % [str(entry.name).to_upper(), entry.chips as int]
		if sitting == PokerGame.SeatState.FOLDED:
			title += "  FOLDED"
		_hands[place].lay(title, shown, hidden, seat == turn, entry.house as bool)
		var color := NEUTRAL if seat == own else TEAL
		# Round the ring, so the piles do not hide the cards.
		var along := Vector3(-ring.z, 0, ring.x).normalized() * (ChipStacks.RADIUS * 2.1)
		_chips.pile(ring, entry.chips as int, color, along, STACK_PILES)
		var bet := entry.bet as int
		pot -= bet
		_chips.pile(Vector3(ring.x * BET_AT, ring.y, ring.z * BET_AT), bet, color, along, BET_PILES)
	# What was bet in earlier rounds is in the middle. Once the hand is over
	# it has gone to whoever won it.
	if not over:
		_chips.pile(_pot.position, pot, CORAL, Vector3(ChipStacks.RADIUS * 2.1, 0, 0), POT_PILES)
	var board := state.get("board", none) as PackedInt32Array
	var title := ""
	if over:
		title = PokerGame.result_text(state, own).to_upper()
	elif (state.get("button", -1) as int) >= 0:
		title = "POT  %d" % (state.get("pot", 0) as int)
	_board.lay(title, board)
	var button := state.get("button", -1) as int
	_button.visible = button >= 0
	if button >= 0:
		var ring := (_seats.get_child(place_of(button, own)) as Node3D).position
		# Beside the cards, on the side the play comes from.
		var beside := Vector3(ring.z, 0, -ring.x).normalized() * 0.2
		_button.position = Vector3(ring.x * BUTTON_AT, ring.y + 0.006, ring.z * BUTTON_AT) + beside
	_felt.refresh()
