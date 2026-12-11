class_name BlackjackTable
extends Node3D
## The blackjack table in the casino. A player walks up and uses it, and
## plays looking down at the cloth (TableView), with the game's prompt at the
## side of the screen (BlackjackPanel); the game server deals
## (blackjack_game.gd).
##
## Each player plays their own hand against the dealer, so what lies on the
## cloth is this player's own game: the dealer's cards, theirs, their bet in
## chips in front of each hand, and the buttons for their moves. Everyone
## sees their own.

const NEUTRAL := Color("f4f1de")
## Where a seated player's camera is and what it looks at, over the cloth's
## height, in the table's space.
const EYE := Vector3(0, 1.75, 1.5)
const LOOK := Vector3(0, 0, 0.45)
## The buttons on the cloth, in meters: the moves in two columns either side
## of the cards (Blackjack.Action order), and DEAL in front of the player.
const BUTTON := Vector2(0.36, 0.16)
const MOVES: Array[Vector2] = [
	Vector2(-0.84, 0.2), Vector2(-0.84, 0.4), Vector2(0.84, 0.2), Vector2(0.84, 0.4)
]
const DEAL := Vector2(0, 1.0)

## The patch of cloth the cards lie on, in meters: across (x) and deep (z).
## The Cards marker is at its center.
@export var felt := Vector2(1.4, 1.3)
## How wide a card lies on the cloth, in meters.
@export var card := 0.18

var _view: TableView
var _moves: Array[TableButton] = []
var _deal: TableButton
var _felt: CardFelt
var _chips: ChipStacks
var _dealer: CardRow
# The player's hand when there is one, and the two after a split.
var _single: CardRow
var _pair: Array[CardRow] = []

@onready var _body: StaticBody3D = $Body
@onready var _cards: Marker3D = $Cards


func _ready() -> void:
	_body.connect("triggered", _sit)
	if Server.is_dedicated():
		return
	var top := _cards.position.y
	_view = TableView.new(EYE + Vector3(0, top, 0), LOOK + Vector3(0, top, 0))
	add_child(_view)
	for action in MOVES.size():
		_moves.append(_view.add_button(BlackjackPanel.MOVES[action], MOVES[action], BUTTON))
	_deal = _view.add_button("DEAL", DEAL, Vector2(0.5, 0.16))
	_felt = CardFelt.new(felt)
	_felt.position = _cards.position
	add_child(_felt)
	# The dealer's cards on the far side, the player's on the near one, and
	# between them what is written on the cloth.
	var far := 0.2
	var near := felt.y - 0.35
	_dealer = _felt.add_row(Vector2(felt.x / 2.0, far), card, felt.x)
	_single = _felt.add_row(Vector2(felt.x / 2.0, near), card, felt.x)
	for index in Blackjack.HANDS:
		_pair.append(
			_felt.add_row(Vector2(felt.x * (0.25 + 0.5 * index), near), card, felt.x / 2.0)
		)
	# A doubled bet is two piles.
	_chips = ChipStacks.new(Blackjack.HANDS * 2 * ChipStacks.PILE)
	add_child(_chips)
	BlackjackGame.changed.connect(_lay)
	_lay()


## Seats this player at the table: the camera looks at the cloth, and the
## prompt opens at the side.
func _sit() -> void:
	if _view == null:
		return
	AppUI.show_game("Blackjack", BlackjackPanel.SIZE, BlackjackPanel.new(_moves, _deal), true)
	_view.open(BlackjackPanel.SIZE.x + AppUI.DOCK_MARGIN)


## Lays this player's game on the cloth as the server last described it.
func _lay() -> void:
	var game := BlackjackGame.hand
	var hands: Array = game.get("hands", [])
	var split := game.get("split", false) as bool
	var playing := BlackjackGame.playing()
	var dealer := game.get("dealer", PackedInt32Array()) as PackedInt32Array
	var title := "DEALER"
	if not playing and not dealer.is_empty():
		title += "  " + Blackjack.describe(dealer).to_upper()
	_dealer.lay(title if not game.is_empty() else "", dealer, 1 if playing else 0)
	var none := PackedInt32Array()
	_single.lay("", none)
	for row in _pair:
		row.lay("", none)
	_chips.clear()
	var bets := game.get("bets", PackedInt32Array()) as PackedInt32Array
	for index in hands.size():
		var cards: PackedInt32Array = hands[index]
		var row := _single if hands.size() == 1 else _pair[index]
		if playing:
			# The bet stands by the rail, in front of the hand it rides on.
			var across := 0.0 if hands.size() == 1 else felt.x * (0.5 * index - 0.25)
			var stands := _cards.position + Vector3(across, 0, felt.y / 2.0 - 0.05)
			_chips.pile(stands, bets[index], NEUTRAL, Vector3(ChipStacks.RADIUS * 2.2, 0, 0), 2)
		row.lay(
			Blackjack.describe(cards, split).to_upper(),
			cards,
			0,
			playing and hands.size() > 1 and index == (game.active as int)
		)
	_felt.refresh()
