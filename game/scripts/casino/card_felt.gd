class_name CardFelt
extends MeshInstance3D
## Cards lying on a card table in the mall, for everyone standing at it.
##
## It is a picture laid flat on the cloth. The hands in it are CardRows, the
## same that the panels show, drawn into a small viewport of its own which is
## only drawn again when a hand changes (`refresh`). Where there is no card
## the cloth shows through.

## Pixels of the picture for each meter of cloth.
const PIXELS := 512.0

## Where the hands go: add CardRows to it, placed in pixels. Its top edge is
## the far side of the picture as the players see it.
var canvas := Control.new()

var _view := SubViewport.new()
var _shown := ""


## A picture `area` meters across (x) and deep (z). The table's players stand
## on its +Z side.
func _init(area: Vector2) -> void:
	_view.size = Vector2i(area * PIXELS)
	_view.transparent_bg = true
	_view.disable_3d = true
	_view.gui_disable_input = true
	_view.render_target_update_mode = SubViewport.UPDATE_ONCE
	canvas.size = Vector2(_view.size)
	_view.add_child(canvas)
	add_child(_view)
	var plane := PlaneMesh.new()
	plane.size = area
	mesh = plane
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _ready() -> void:
	var paint := StandardMaterial3D.new()
	paint.albedo_texture = _view.get_texture()
	paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	paint.alpha_scissor_threshold = 0.5
	paint.roughness = 0.9
	material_override = paint


## A hand in the picture: `card_width` in meters, with its middle `at` meters
## from the picture's left and far edges.
func add_row(at: Vector2, card_width: float, across: float) -> CardRow:
	var row := CardRow.new()
	row.card_width = card_width * PIXELS
	# Bigger writing than a panel's: it is read from across the table.
	row.lettering = 0.42
	row.ink = CardArt.PAPER
	canvas.add_child(row)
	row.size = Vector2(across * PIXELS, row.custom_minimum_size.y)
	row.position = at * PIXELS - row.size / 2.0
	return row


## Draws the picture again if any hand in it has changed.
func refresh() -> void:
	var showing := ""
	var empty := true
	for row: Node in canvas.get_children():
		showing += (row as CardRow).showing() + "|"
		empty = empty and (row as CardRow).is_empty()
	# With nothing on it there is nothing to draw: the cloth is the table's.
	visible = not empty
	if showing != _shown:
		_shown = showing
		_view.render_target_update_mode = SubViewport.UPDATE_ONCE
