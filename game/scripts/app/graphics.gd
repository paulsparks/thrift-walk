extends Node
## The player's graphics quality choice, kept between visits.
##
## HIGH adds shadows, floor reflections, glow and smoother edges. LOW drops
## them and draws the 3D view at a lower resolution (except where that is
## slower, see low_scale_pays), which is what phones need:
## they start on LOW, everything else starts on HIGH. Maps listen to `changed`
## and switch their own costly lighting; see MallLighting.

signal changed

enum Quality { LOW, HIGH }

const SETTINGS := "user://settings.cfg"
## How much of the full resolution LOW draws the 3D view at.
const LOW_SCALE := 0.75

var quality := Quality.HIGH


func _ready() -> void:
	if Server.is_dedicated():
		return
	var saved := ConfigFile.new()
	saved.load(SETTINGS)
	var fallback := Quality.LOW if InputMode.handheld() else Quality.HIGH
	var stored := saved.get_value("graphics", "quality", fallback) as int
	quality = Quality.LOW if stored == Quality.LOW else Quality.HIGH
	_apply()


func high() -> bool:
	return quality == Quality.HIGH


func set_quality(value: Quality) -> void:
	if quality == value:
		return
	quality = value
	var saved := ConfigFile.new()
	saved.load(SETTINGS)
	saved.set_value("graphics", "quality", quality)
	saved.save(SETTINGS)
	_apply()
	changed.emit()


## Whether drawing the 3D view smaller makes it faster here. In a browser on
## Windows it does the opposite: stretching the small picture back up goes
## through the processor there, at a fixed cost of several milliseconds a
## frame (measured in Chrome: 5.8 ms a frame scaled, 2.0 ms at full size).
func low_scale_pays() -> bool:
	return not OS.has_feature("web_windows")


func _apply() -> void:
	var viewport := get_viewport()
	viewport.msaa_3d = Viewport.MSAA_2X if high() else Viewport.MSAA_DISABLED
	viewport.scaling_3d_scale = LOW_SCALE if not high() and low_scale_pays() else 1.0
