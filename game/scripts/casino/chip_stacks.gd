class_name ChipStacks
extends MultiMeshInstance3D
## Piles of chips standing on a table's cloth, all drawn at once: a chip for
## each token, so that a bet can be counted by looking at it. The tables show
## what is bet on them with it.
##
## The chip is resources/models/mall/chip.glb (tools/mall/build_models.py).
## Its body takes the color a pile is given; its stripes stay dark.

const MODEL := preload("res://resources/models/mall/chip.glb")
## The chip's size, as the model has it (CHIP_RADIUS and CHIP_HEIGHT in
## tools/mall/layout.py).
const RADIUS := 0.034
const HEIGHT := 0.011
## The most chips in one pile: more tokens than that start another beside it.
const PILE := 10
# The model's material for the part of a chip that takes a pile's color.
const BODY := "cream"

static var _chip: ArrayMesh

var _used := 0


## Room for `chips` chips in all, none of them showing yet.
func _init(chips: int) -> void:
	name = "Chips"
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = chip_mesh()
	multimesh.instance_count = chips
	multimesh.visible_instance_count = 0
	visible = false
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## The chip's mesh, with a body that takes each chip's own color.
static func chip_mesh() -> ArrayMesh:
	if _chip != null:
		return _chip
	var scene := MODEL.instantiate()
	var source := (
		(scene.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D).mesh
	)
	_chip = source.duplicate() as ArrayMesh
	scene.free()
	var body := StandardMaterial3D.new()
	body.vertex_color_use_as_albedo = true
	body.roughness = 0.5
	for surface in _chip.get_surface_count():
		if _chip.surface_get_material(surface).resource_name == BODY:
			_chip.surface_set_material(surface, body)
	return _chip


## Takes every pile away, to lay them afresh.
func clear() -> void:
	_used = 0
	multimesh.visible_instance_count = 0
	visible = false


## Stands `tokens` chips in `color` on the cloth at `at`, PILE to a pile, each
## further pile `next` on from the first (see `place`). At most `piles`
## piles: tokens beyond them are not shown.
func pile(at: Vector3, tokens: int, color: Color, next: Vector3, piles: int = 1) -> void:
	for chip in mini(tokens, piles * PILE):
		if _used >= multimesh.instance_count:
			break
		# Each chip lies a little askew and turned, as chips put down by hand
		# do: always the same way, so a pile does not shimmer as bets change.
		var turn := chip * 2.399963 + at.x * 37.0 + at.z * 53.0
		var askew := Vector3(sin(turn * 1.7), 0, cos(turn * 2.3)) * 0.0012
		var stands := Transform3D(Basis(Vector3.UP, turn), place(at, chip, next) + askew)
		multimesh.set_instance_transform(_used, stands)
		multimesh.set_instance_color(_used, color)
		_used += 1
	multimesh.visible_instance_count = _used
	visible = _used > 0


## How many chips are showing.
func showing() -> int:
	return _used


## Where chip number `chip` (counted from 0) of the chips piled at `at`
## stands: PILE to a pile, one on another; the second pile `next` on from the
## first, the third as far the other way, and so on outwards.
static func place(at: Vector3, chip: int, next: Vector3) -> Vector3:
	@warning_ignore("integer_division")
	var which := chip / PILE
	@warning_ignore("integer_division")
	var steps := (which + 1) / 2 * (1 if which % 2 == 1 else -1)
	return at + next * steps + Vector3(0, (chip % PILE) * HEIGHT, 0)
