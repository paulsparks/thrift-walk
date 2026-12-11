class_name TableButton
extends Node3D
## A button lying on a card table's cloth: "HIT", "STAND". The player seated
## at the table presses it with the pointer or a finger (TableView finds
## which one). A flat button has no slab of its own: it is a part of the
## cloth that can be pressed, such as a bet painted on it.

signal pressed

# Colours from the mall palette.
const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const BLUE := Color("457b9d")
## How high a button stands on the cloth, in meters.
const THICK := 0.012
# How big one pixel of the lettering is on the cloth, in meters.
const PIXEL := 0.0012

## Its size on the cloth, in meters: across (x) and deep (z).
var area := Vector2(0.3, 0.14)
## What is written on it.
var text := "":
	set(value):
		text = value
		_write()
## Whether it can be pressed. One that cannot is dark.
var enabled := true:
	set(value):
		enabled = value
		_paint_it()
## Whether the pointer is over it.
var hovered := false:
	set(value):
		hovered = value
		_paint_it()

var _flat := false
var _paint := StandardMaterial3D.new()
var _slab := MeshInstance3D.new()
var _label: Label3D


func _init(caption: String, size: Vector2, flat: bool = false) -> void:
	area = size
	_flat = flat
	var shape := BoxMesh.new()
	shape.size = Vector3(size.x, THICK * (0.25 if flat else 1.0), size.y)
	_slab.mesh = shape
	_slab.position.y = shape.size.y / 2.0
	_slab.material_override = _paint
	_slab.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_paint.roughness = 0.6
	if flat:
		# A wash over the painted cloth, there only while pointed at.
		_paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	else:
		_label = Label3D.new()
		_label.pixel_size = PIXEL
		_label.rotation.x = -PI / 2.0
		_label.position.y = THICK + 0.001
		_label.shaded = false
		_label.double_sided = false
		_label.alpha_cut = Label3D.ALPHA_CUT_DISCARD
		_label.outline_size = 0
		_label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_label)
	add_child(_slab)
	text = caption
	_paint_it()


## Whether `point`, in the space the button lies in (its parent's), is on
## the button's top.
func contains(point: Vector3) -> bool:
	var local := transform.affine_inverse() * point
	return visible and absf(local.x) <= area.x / 2.0 and absf(local.z) <= area.y / 2.0


## Presses the button, if it can be pressed. True if it was.
func press() -> bool:
	if not enabled or not visible:
		return false
	pressed.emit()
	return true


func _write() -> void:
	if _label == null:
		return
	_label.text = text
	# As tall as the button allows, and smaller if the words would not fit
	# across it.
	var tall := area.y * 0.42 / PIXEL
	var wide := area.x * 0.9 / PIXEL / maxf(text.length() * 0.62, 1.0)
	_label.font_size = int(minf(tall, wide))


func _paint_it() -> void:
	if _flat:
		_paint.albedo_color = Color(NEUTRAL, 0.28 if hovered and enabled else 0.0)
		_slab.visible = hovered and enabled
		return
	if not enabled:
		_paint.albedo_color = INK
		_label.modulate = BLUE
	elif hovered:
		_paint.albedo_color = TEAL
		_label.modulate = NEUTRAL
	else:
		_paint.albedo_color = NEUTRAL
		_label.modulate = INK
