class_name SlotReels
extends RefCounted
## Three reels turning and stopping one after another: where each one is at
## any moment. The machines in the mall and the panel on screen both use
## this, so they show the same spin the same way.

# How far a reel still has to turn, in stops, a second before it stops.
const SPEED := 26.0

var _to := PackedInt32Array([0, 0, 0])
var _started := -1


## Stands the reels still at `stops`.
func rest(stops: PackedInt32Array) -> void:
	_to = stops.duplicate()
	_started = -1


## Sets the reels turning, to stop at `stops`.
func start(stops: PackedInt32Array) -> void:
	_to = stops.duplicate()
	_started = Time.get_ticks_msec()


## Whether any reel is still moving.
func turning() -> bool:
	return _started >= 0 and _elapsed() < duration()


## Seconds from the start of a spin until the last reel stops.
static func duration() -> float:
	return Casino.SLOT_FIRST + 2.0 * Casino.SLOT_STEP


## Where each reel is, in stops: a whole number once it has stopped. The
## symbols come down past the window, so the number falls as a reel turns.
func positions() -> PackedFloat32Array:
	var at := PackedFloat32Array([_to[0], _to[1], _to[2]])
	if _started < 0:
		return at
	var elapsed := _elapsed()
	for reel in 3:
		var left := Casino.SLOT_FIRST + reel * Casino.SLOT_STEP - elapsed
		if left > 0.0:
			# Slowing as it comes to rest: fast at first, the last symbols
			# crawl.
			at[reel] += SPEED * left * (0.35 + 0.65 * left)
	return at


func _elapsed() -> float:
	return (Time.get_ticks_msec() - _started) / 1000.0
