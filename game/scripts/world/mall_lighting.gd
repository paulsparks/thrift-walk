class_name MallLighting
extends Node3D
## Runs the mall's lighting: the lights that pulse and flicker, and the cheaper
## look used on LOW graphics quality (no shadows, no glow).
##
## Lights opt in through groups, so the scene decides what each one does:
##   mall_shadow   casts shadows on HIGH quality.
##   mall_pulse    swells and fades slowly (the fountain).
##   mall_flicker  dips now and then like a tired neon tube.

## The Compatibility renderer adds each shadow-casting light in a pass of its
## own, on top of a picture that is already gamma-encoded, so a light counts
## for far more with a shadow than without one. On HIGH the shadow-casting
## lights and the ambient light are turned down by these amounts, measured so
## that both quality levels come out equally bright.
const SHADOW_ENERGY := 0.35
const SHADOW_AMBIENT := 0.6
const PULSE_DEPTH := 0.3
const PULSE_SECONDS := 5.0

var _shadow_lights: Array[Light3D] = []
var _pulse: Array[Light3D] = []
var _flicker: Array[Light3D] = []
## What each light's energy is in the scene, before anything here changes it.
var _energy: Dictionary[Light3D, float] = {}
var _time := 0.0

@onready var _environment := ($Environment as WorldEnvironment).environment
@onready var _ambient := _environment.ambient_light_energy


func _ready() -> void:
	if Server.is_dedicated():
		set_process(false)
		return
	_shadow_lights = _lights("mall_shadow")
	_pulse = _lights("mall_pulse")
	_flicker = _lights("mall_flicker")
	for light: Light3D in _shadow_lights + _pulse + _flicker:
		_energy[light] = light.light_energy
	Graphics.changed.connect(_apply)
	_apply()
	# The scenery is all here by now and never moves: draw it in fewer calls.
	StaticBatcher.batch(self)


func _process(delta: float) -> void:
	_time += delta
	for light: Light3D in _pulse:
		var swell := sin(_time * TAU / PULSE_SECONDS + light.global_position.x)
		light.light_energy = _energy[light] * (1.0 + PULSE_DEPTH * swell)
	for light: Light3D in _flicker:
		light.light_energy = _energy[light] * _flicker_level(light)


## Mostly steady, with a short stutter every few seconds. Each light keeps its
## own rhythm, set by where it stands.
func _flicker_level(light: Light3D) -> float:
	var phase := _time * 0.23 + light.global_position.z * 0.37
	if fposmod(phase, 1.0) > 0.06:
		return 1.0 + 0.04 * sin(_time * 31.0 + phase)
	return 0.55 + 0.45 * absf(sin(_time * 47.0))


func _lights(group: String) -> Array[Light3D]:
	var found: Array[Light3D] = []
	for node: Node in get_tree().get_nodes_in_group(group):
		if node is Light3D and is_ancestor_of(node):
			found.append(node as Light3D)
	return found


func _apply() -> void:
	var high := Graphics.high()
	_environment.glow_enabled = high
	_environment.ambient_light_energy = _ambient * (SHADOW_AMBIENT if high else 1.0)
	for light: Light3D in _shadow_lights:
		light.shadow_enabled = high
		light.light_energy = _energy[light] * (SHADOW_ENERGY if high else 1.0)
