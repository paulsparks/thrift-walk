class_name SlotMachine
extends Node3D
## One slot machine in the casino. A player walks up, uses it, and its panel
## opens (SlotPanel); the game server decides the spin (casino.gd).
##
## This script draws the reels in the window on the cabinet's front, and
## turns them whenever anyone spins this machine, so the whole room sees it.

## Which machine this is, counted from 1. Each machine in the map needs its
## own number.
@export_range(1, 99) var number := 1
## Width and height of the glass the reels show through, in meters. The
## Window marker is at its center.
@export var window_size := Vector2(0.6, 0.42)

var _material: ShaderMaterial
var _reels := SlotReels.new()

@onready var _body: StaticBody3D = $Body
@onready var _window: Marker3D = $Window


func _ready() -> void:
	_body.connect("triggered", _open)
	set_process(false)
	if Server.is_dedicated():
		return
	var glass := QuadMesh.new()
	glass.size = window_size
	_material = ShaderMaterial.new()
	_material.shader = preload("res://resources/shaders/slot_reels.gdshader")
	_material.set_shader_parameter("strips", Slots.strips())
	_material.set_shader_parameter("count", float(Slots.STOPS))
	# Each machine starts on a different line, so a row of them looks used.
	_reels.rest(
		PackedInt32Array(
			[number * 7 % Slots.STOPS, number * 3 % Slots.STOPS, number * 11 % Slots.STOPS]
		)
	)
	_show()
	var reels := MeshInstance3D.new()
	reels.name = "Reels"
	reels.mesh = glass
	reels.material_override = _material
	reels.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	reels.transform = _window.transform
	add_child(reels)
	Casino.slot_spun.connect(_spun)


func _spun(machine: int, stops: PackedInt32Array) -> void:
	if machine != number:
		return
	_reels.start(stops)
	set_process(true)


func _process(_delta: float) -> void:
	_show()
	if not _reels.turning():
		set_process(false)


func _show() -> void:
	var at := _reels.positions()
	_material.set_shader_parameter("stops", Vector3(at[0], at[1], at[2]))


func _open() -> void:
	AppUI.show_game("Slot machine %d" % number, SlotPanel.SIZE, SlotPanel.new(number))
