class_name BaccaratTable
extends Node3D
## The baccarat table in the casino. A player walks up and uses it, and
## plays looking down at the cloth (TableView), pressing the bets painted
## there, with the game's prompt at the side of the screen (BaccaratPanel);
## the game server runs the round (baccarat_game.gd).
##
## This script shows the round to everyone in the room: the cards as they
## are turned over, the chips on the three bets, and the board over the
## table: the game's name, and under it the countdown and the result.

# Colours from the mall palette.
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
# The most piles of other players' chips shown on one bet, ten chips each.
const OTHERS := 3
## Where a seated player's camera is and what it looks at, over the cloth's
## height, in the table's space.
const EYE := Vector3(0, 1.75, 1.5)
const LOOK := Vector3(0, 0, 0.45)

## The patch of cloth the cards lie on, in meters: across (x) and deep (z).
## The Cards marker is at its center.
@export var felt := Vector2(1.5, 0.5)
## How wide a card lies on the cloth, in meters.
@export var card := 0.2
## How big each bet is painted on the cloth, in meters: across (x) and deep
## (z). A Spots marker is where its chips stand, `chips` nearer the players
## than its middle.
@export var spot := Vector2(0.5, 0.34)
@export var chips := 0.1

var _view: TableView
var _bets: Array[TableButton] = []
var _chips: ChipStacks
var _felt: CardFelt
var _hands: Array[CardRow] = []
# What the board last said, so its text is only set when it changes.
var _said := ""

@onready var _body: StaticBody3D = $Body
@onready var _spots: Node3D = $Spots
@onready var _cards: Marker3D = $Cards
@onready var _notes: Array[Label3D] = [$NoteFront, $NoteBack]


func _ready() -> void:
	_body.connect("triggered", _sit)
	if Server.is_dedicated():
		set_process(false)
		return
	var top := _cards.position.y
	_view = TableView.new(EYE + Vector3(0, top, 0), LOOK + Vector3(0, top, 0))
	add_child(_view)
	for index in Baccarat.SPOTS:
		var at := (_spots.get_child(index) as Node3D).position
		_bets.append(_view.add_button("", Vector2(at.x, at.z - chips), spot, true))
	_chips = ChipStacks.new(Baccarat.SPOTS * (OTHERS + 1) * ChipStacks.PILE)
	add_child(_chips)
	_felt = CardFelt.new(felt)
	_felt.position = _cards.position
	add_child(_felt)
	# The Player's hand on the players' left, the Banker's on their right.
	for index in 2:
		_hands.append(
			_felt.add_row(Vector2(felt.x * (0.25 + 0.5 * index), felt.y / 2.0), card, felt.x / 2.0)
		)
	BaccaratGame.changed.connect(_changed)
	_changed()


## Seats this player at the table: the camera looks at the cloth, and the
## prompt opens at the side.
func _sit() -> void:
	if _view == null:
		return
	AppUI.show_game("Baccarat", BaccaratPanel.SIZE, BaccaratPanel.new(_bets), true)
	_view.open(BaccaratPanel.SIZE.x + AppUI.DOCK_MARGIN)


## Stands the chips on the cloth, a chip for each token: everyone else's in
## teal, in up to OTHERS piles side by side, and beside them this player's
## own in cream.
func _lay_chips() -> void:
	var along := Vector3(-ChipStacks.RADIUS * 2.0 - 0.004, 0, 0)
	_chips.clear()
	for spot in Baccarat.SPOTS:
		var at := (_spots.get_child(spot) as Node3D).position
		var own := BaccaratGame.mine[spot]
		var others := maxi(BaccaratGame.table[spot] - own, 0)
		_chips.pile(at + Vector3(-0.1, 0, 0), others, TEAL, along, OTHERS)
		_chips.pile(at + Vector3(0.1 if others > 0 else 0.0, 0, 0), own, NEUTRAL, along)


## The round moved on, or the chips on the table changed.
func _changed() -> void:
	_lay_chips()
	# Only a countdown and cards being turned over change by themselves:
	# the rest of the time nothing here needs doing every frame.
	set_process(BaccaratGame.phase in [BaccaratGame.Phase.BETTING, BaccaratGame.Phase.DEALING])
	_show()


func _process(_delta: float) -> void:
	# (No layers: out of sight behind the casino's walls, see Sightlines.)
	if _felt.layers != 0:
		_show()


## The cards that are face up, and the board over the table.
func _show() -> void:
	var up := BaccaratGame.showing()
	for index in 2:
		var title := "PLAYER" if index == 0 else "BANKER"
		if not up[index].is_empty():
			title += "  %d" % Baccarat.total(up[index])
		_hands[index].lay(title, up[index])
	_felt.refresh()
	_write_board()


## The result, short enough for the board: "Banker wins 7-4".
func _result() -> String:
	var ours := Baccarat.total(BaccaratGame.player)
	var theirs := Baccarat.total(BaccaratGame.banker)
	match Baccarat.winner(BaccaratGame.player, BaccaratGame.banker):
		Baccarat.Spot.PLAYER:
			return "Player wins %d-%d" % [ours, theirs]
		Baccarat.Spot.BANKER:
			return "Banker wins %d-%d" % [theirs, ours]
	return "A tie at %d" % ours


## The board over the table has the game's name on it. Under the name: what
## players should do, how long they have, and how the round came out.
func _write_board() -> void:
	var note := "Place your bets"
	var color := NEUTRAL
	match BaccaratGame.phase:
		BaccaratGame.Phase.BETTING:
			note = "Bets close in %d" % ceili(BaccaratGame.phase_left() / 1000.0)
		BaccaratGame.Phase.CLOSED, BaccaratGame.Phase.DEALING:
			note = "No more bets"
			color = CORAL
		BaccaratGame.Phase.RESULT:
			note = _result()
			color = TEAL
	if note == _said:
		return
	_said = note
	for board in _notes:
		board.text = note
		board.modulate = color
