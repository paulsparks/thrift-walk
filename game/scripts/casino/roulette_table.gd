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
# The wheel turns steadily; the ball goes the other way round.
const WHEEL_SPEED := 0.9
# How many times the ball goes round before it drops, and how long before
# the end of the spin it leaves the track for a pocket.
const BALL_TURNS := 7.0
const DROP_SECONDS := 2.0
const BALL_SIZE := 0.024
const CHIP_RADIUS := 0.034
const CHIP_HEIGHT := 0.011
# Stacks stop growing at this many chips, however much is bet.
const CHIP_LIMIT := 14

## How far from the wheel's axis the ball runs before it drops, and where it
## lies in a pocket, in meters.
@export var ball_track := 0.66
@export var ball_pocket := 0.47

var _ball: MeshInstance3D
var _chips: MultiMesh
var _turn := 0.0
# What the board last said, so its text is only set when it changes.
var _said := ""

@onready var _body: StaticBody3D = $Body
@onready var _wheel: Node3D = $Wheel
@onready var _spots: Node3D = $Spots
@onready var _signs: Array[Label3D] = [$SignFront, $SignBack]
@onready var _notes: Array[Label3D] = [$NoteFront, $NoteBack]


func _ready() -> void:
	_body.connect("triggered", func() -> void: AppUI.show_roulette())
	if Server.is_dedicated():
		set_process(false)
		return
	_add_ball()
	_add_chips()
	Casino.roulette_changed.connect(_lay_chips)
	_lay_chips()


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
	_ball.visible = false
	add_child(_ball)


## Two stacks for each spot: everyone else's chips, and this player's own.
func _add_chips() -> void:
	var chip := CylinderMesh.new()
	chip.top_radius = CHIP_RADIUS
	chip.bottom_radius = CHIP_RADIUS
	chip.height = CHIP_HEIGHT
	chip.radial_segments = 12
	chip.rings = 1
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 0.5
	chip.material = material
	_chips = MultiMesh.new()
	_chips.transform_format = MultiMesh.TRANSFORM_3D
	_chips.use_colors = true
	_chips.mesh = chip
	_chips.instance_count = Roulette.SPOTS * 2
	var stacks := MultiMeshInstance3D.new()
	stacks.name = "Chips"
	stacks.multimesh = _chips
	stacks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(stacks)


## Stands the chips on the cloth: this player's in cream, the others' in teal.
func _lay_chips() -> void:
	for spot in Roulette.SPOTS:
		var at := (_spots.get_child(spot) as Node3D).position
		var own := Casino.mine[spot]
		var others := maxi(Casino.table[spot] - own, 0)
		_stack(spot * 2, at + Vector3(-0.045, 0, 0), others, TEAL)
		_stack(spot * 2 + 1, at + Vector3(0.045 if others > 0 else 0.0, 0, 0), own, NEUTRAL)


func _stack(index: int, at: Vector3, tokens: int, color: Color) -> void:
	var chips := mini(tokens, CHIP_LIMIT)
	var height := chips * CHIP_HEIGHT
	# A cylinder is centered on its origin: stretch it and lift it by half.
	var basis := Basis.from_scale(Vector3(1.0, float(chips), 1.0) if chips > 0 else Vector3.ZERO)
	_chips.set_instance_transform(index, Transform3D(basis, at + Vector3(0, height / 2.0, 0)))
	_chips.set_instance_color(index, color)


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
