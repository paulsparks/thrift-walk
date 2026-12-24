class_name Stall
extends Node3D
## One market stall: three display tables in a U, a picture board on each wall,
## and the sign a player walks up to in order to claim it.
##
## A stall belongs to at most one player at a time, and shows one of that
## player's stores. The backend owns that state (web/src/lib/market); this
## script only names the stall's display surfaces and shows who holds it.

const SIDES: Array[String] = ["left", "back", "right"]
const AVAILABLE := Color("00a896")
const TAKEN := Color("ff4b4b")
const PAPER := Color("f4f1de")
# The fascia fits this many characters at full size; longer names shrink, then clip.
const NAME_FULL_SIZE := 12
const NAME_LIMIT := 28
const NAME_FONT_SIZE := 72

## Which stall this is, counted from 1. Every stall in the map needs its own
## number, and the backend only accepts 1..STALL_COUNT (see validation.ts).
@export_range(1, 99) var number := 1

var stall_id: String:
	get:
		return "stall-%d" % number

@onready var sign_body: StaticBody3D = $Sign
@onready var _interaction: InteractComponent = $Sign/InteractComponent
@onready var _store_name: Label3D = $StoreName
@onready var _number: Label3D = $Number
@onready var _title: Label3D = $Sign/Title
@onready var _status: Label3D = $Sign/Status


func _enter_tree() -> void:
	# Name the surfaces before anything looks them up: saved placements refer
	# to them by these ids, e.g. "stall-3-table-left".
	for side in SIDES:
		_tag(get_node("Tables/" + side.capitalize()), "table", side)
		_tag(get_node("Boards/" + side.capitalize()), "wall", side)


func _tag(surface: Node, kind: String, side: String) -> void:
	surface.set_meta("surface_id", "%s-%s-%s" % [stall_id, kind, side])
	surface.set_meta("stall_id", stall_id)


func _ready() -> void:
	_number.text = "%02d" % number
	_title.text = "STALL %02d" % number
	sign_body.connect("triggered", func() -> void: AppUI.show_stall(stall_id))
	Market.refreshed.connect(refresh)
	refresh()


## The claim on this stall from the latest world snapshot, or {} when it is free.
func claim() -> Dictionary:
	return Market.stalls.get(stall_id, {})


func refresh() -> void:
	var current := claim()
	if current.is_empty():
		_store_name.text = "AVAILABLE"
		_store_name.font_size = NAME_FONT_SIZE
		_store_name.modulate = AVAILABLE
		_status.text = "Available"
		_status.modulate = AVAILABLE
		_interaction.tooltip = "Claim stall %d" % number
	else:
		var store := str(current.get("storeName", ""))
		var short := _clip(store, 40)
		_store_name.text = _clip(store, NAME_LIMIT)
		_store_name.font_size = _name_font_size(_store_name.text)
		_store_name.modulate = TAKEN
		var mine := current.get("mine", false) as bool
		_status.text = "Your stall" if mine else short
		_status.modulate = PAPER
		_interaction.tooltip = "Manage your stall" if mine else "Stall %d · %s" % [number, short]
	if Context.object == sign_body:
		Context.tooltip = _interaction.tooltip


static func _clip(text: String, limit: int) -> String:
	return text if text.length() <= limit else text.left(limit - 1).strip_edges() + "…"


static func _name_font_size(text: String) -> int:
	return int(NAME_FONT_SIZE * minf(1.0, float(NAME_FULL_SIZE) / maxi(text.length(), 1)))
