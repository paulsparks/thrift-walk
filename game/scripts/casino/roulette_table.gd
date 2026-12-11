class_name RouletteTable
extends Node3D
## The roulette table in the casino. A player walks up, uses it, and its
## panel opens (RoulettePanel); the game server runs the round (casino.gd).
##
## This script shows the round to everyone in the room: the wheel and the
## ball, the chips on the cloth, and the board over the table with the
## countdown and the result.

# Colours from the mall palette.
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
# The most piles of other players' chips shown on one bet, ten chips each.
const OTHERS := 3
# The wheel turns steadily; the ball goes the other way round.
const WHEEL_SPEED := 0.9
# How many times the ball goes round before it drops, and how long before
# the end of the spin it leaves the track for a pocket.
const BALL_TURNS := 7.0
const DROP_SECONDS := 2.0
const BALL_SIZE := 0.024

## How far from the wheel's axis the ball runs before it drops, and where it
## lies in a pocket, in meters.
@export var ball_track := 0.66
@export var ball_pocket := 0.47

var _ball: MeshInstance3D
var _chips: ChipStacks
var _turn := 0.0
# What the board last said, so its text is only set when it changes.
var _said := ""

@onready var _body: StaticBody3D = $Body
@onready var _wheel: Node3D = $Wheel
@onready var _spots: Node3D = $Spots
@onready var _signs: Array[Label3D] = [$SignFront, $SignBack]
@onready var _notes: Array[Label3D] = [$NoteFront, $NoteBack]


func _ready() -> void:
	_body.connect(
		"triggered",
		func() -> void: AppUI.show_game("Roulette", RoulettePanel.SIZE, RoulettePanel.new())
	)
	if Server.is_dedicated():
		set_process(false)
		return
	# The board hangs right under the room's shadow light: it would put a
	# dark bar across the cloth. (Before the mall's models are merged, which
	# leaves a mesh that casts no shadow as it is.)
	($Model/RouletteBoard as MeshInstance3D).cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	# The wheel never stops turning, and when anything that casts a shadow
	# moves under a light, that light's shadows are all drawn again: here the
	# whole room's, every frame. The wheel's own shadow falls inside its bowl,
	# where it cannot be told from none, so it and the ball cast none and the
	# room's shadows are drawn once.
	# (Once the mall has merged its models, which leaves a mesh that casts
	# no shadow as it is: the wheel's materials are worth merging.)
	_still_shadows.call_deferred()
	_add_ball()
	_chips = ChipStacks.new(Roulette.SPOTS * (OTHERS + 1) * ChipStacks.PILE)
	add_child(_chips)
	Casino.roulette_changed.connect(_lay_chips)
	_lay_chips()


func _still_shadows() -> void:
	for part: MeshInstance3D in _wheel.find_children("*", "MeshInstance3D", true, false):
		part.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _add_ball() -> void:
	var shape := SphereMesh.new()
	shape.radius = BALL_SIZE
	shape.height = BALL_SIZE * 2.0
	shape.radial_segments = 12
	shape.rings = 6
	var material := StandardMaterial3D.new()
	material.albedo_color = NEUTRAL
	material.roughness = 0.25
	_ball = MeshInstance3D.new()
	_ball.name = "Ball"
	_ball.mesh = shape
	_ball.material_override = material
	_ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ball.visible = false
	add_child(_ball)


## Stands the chips on the cloth, a chip for each token: everyone else's in
## teal, in up to OTHERS piles along the spot, and beside them this player's
## own in cream.
func _lay_chips() -> void:
	var along := Vector3(0, 0, ChipStacks.RADIUS * 2.0)
	_chips.clear()
	for spot in Roulette.SPOTS:
		var at := (_spots.get_child(spot) as Node3D).position
		var own := Casino.mine[spot]
		var others := maxi(Casino.table[spot] - own, 0)
		_chips.pile(at + Vector3(-0.045, 0, 0), others, TEAL, along, OTHERS)
		_chips.pile(at + Vector3(0.045 if others > 0 else 0.0, 0, 0), own, NEUTRAL, along)


func _process(delta: float) -> void:
	_turn = wrapf(_turn + WHEEL_SPEED * delta, 0.0, TAU)
	_wheel.rotation.y = _turn
	_place_ball()
	_write_board()


## Where the ball is. It lies in the pocket of the last result, runs round
## the track while the wheel is spinning, and drops into the new pocket just
## as the spin ends.
func _place_ball() -> void:
	var pocket := Roulette.POCKETS.find(Casino.number)
	if pocket < 0 and not Casino.history.is_empty():
		pocket = Roulette.POCKETS.find(Casino.history[Casino.history.size() - 1])
	_ball.visible = pocket >= 0
	if pocket < 0:
		return
	# The pocket's angle in the table's space: the wheel carries it round.
	var home := TAU * pocket / Roulette.NUMBERS - _turn
	var angle := home
	var radius := ball_pocket
	var height := 0.062
	var left := Casino.phase_left() / 1000.0
	if Casino.phase == Casino.Phase.SPINNING and left > 0.0:
		var length := maxf((Casino.phase_ends - Casino.phase_began) / 1000.0, 0.1)
		# Against the wheel, slowing all the way, to meet the pocket as the
		# spin ends.
		angle = home - WHEEL_SPEED * left - BALL_TURNS * TAU * pow(left / length, 2.0)
		var drop := clampf(left / DROP_SECONDS, 0.0, 1.0)
		radius = lerpf(ball_pocket, ball_track, smoothstep(0.0, 1.0, drop))
		height = lerpf(0.062, 0.055, drop) + 0.03 * sin(drop * PI) * absf(sin(left * 9.0))
	_ball.position = _wheel.position + Vector3(cos(angle) * radius, height, sin(angle) * radius)


## The board over the table: what players should do, and how long they have.
func _write_board() -> void:
	var title := "PLACE YOUR BETS"
	var note := "Bets of %d to %d tokens" % [Roulette.MIN_BET, Roulette.MAX_BET]
	var color := NEUTRAL
	match Casino.phase:
		Casino.Phase.BETTING:
			note = "Bets close in %d" % ceili(Casino.phase_left() / 1000.0)
		Casino.Phase.CLOSED, Casino.Phase.SPINNING:
			title = "NO MORE BETS"
			note = "The wheel is spinning" if Casino.phase == Casino.Phase.SPINNING else ""
			color = CORAL
		Casino.Phase.RESULT:
			title = Roulette.describe(Casino.number).to_upper()
			note = "Next round in %d" % ceili(Casino.phase_left() / 1000.0)
			color = result_color(Casino.number)
	var text := title + "\n" + note
	if text == _said:
		return
	_said = text
	for board in _signs:
		board.text = title
		board.modulate = color
	for board in _notes:
		board.text = note


## The colour a number is shown in: coral for red, cream for black, teal for 0.
static func result_color(number: int) -> Color:
	if number == 0:
		return TEAL
	return CORAL if Roulette.is_red(number) else NEUTRAL
