class_name Sightlines
extends Node
## Leaves out what walls hide from the camera. The renderer only leaves out
## what is outside the picture: it would draw every item in every stall down
## the concourse, several times over on HIGH (once more for each light with a
## shadow that reaches it).
##
## A stall is open at the front only, the lobby opens on the concourse and on
## the casino, and all three openings are upright and flat. So something is
## hidden if the line to it from the camera misses the opening. Only the
## camera's place matters, not where it looks. `sight_smoke` compares this with
## the walls themselves.

## Items on display in stall 3 are in the group ITEMS + "3".
const ITEMS := "stall_items_"
## Half the width of a stall's opening, and how far back the stall goes.
const STALL_HALF := 3.2
const STALL_DEPTH := 6.6
## Openings between the areas: where along z, and half their width.
const CONCOURSE_Z := -8.1
const CONCOURSE_HALF := 4.5
const CASINO_Z := 10.1
const CASINO_HALF := 1.6
## Added to every opening: half an item, and what the camera may have moved
## since something was last worked out.
const MARGIN := 0.75
## Worked out again once the camera has moved this far, a few at a time.
const STEP := 0.2
const STALLS_AT_ONCE := 2
const PROPS_AT_ONCE := 20
const NOWHERE := Vector3(INF, INF, INF)

var _stalls: Array[Stall] = []
# Where the camera was when each stall was last worked out.
var _stall_eyes: Array[Vector3] = []
var _next_stall := 0
# Everything in the casino.
var _props: Array[GeometryInstance3D] = []
var _prop_eye := NOWHERE
var _next_prop := 0


func _init(mall: Node3D) -> void:
	for node: Node in mall.find_children("*", "Stall", true, false):
		_stalls.append(node as Stall)
		_stall_eyes.append(NOWHERE)
	for room: String in ["Casino", "CasinoShell", "CasinoLights"]:
		for node: Node in mall.get_node(room).find_children("*", "GeometryInstance3D", true, false):
			_props.append(node as GeometryInstance3D)


func _process(_delta: float) -> void:
	var camera := get_viewport().get_camera_3d()
	if camera == null or MallWarmup.running:
		return
	var eye := camera.global_position
	_look_into_stalls(eye)
	_look_into_casino(eye)


func _look_into_stalls(eye: Vector3) -> void:
	# One stall is looked at in any case, as items come and go.
	var left := STALLS_AT_ONCE
	for turn in _stalls.size():
		var index := (_next_stall + turn) % _stalls.size()
		if turn > 0 and _stall_eyes[index].distance_squared_to(eye) < STEP * STEP:
			continue
		_stall_eyes[index] = eye
		var stall := _stalls[index]
		for node: Node in get_tree().get_nodes_in_group(ITEMS + str(stall.number)):
			var item := node as ProductFrame
			item.set_seen(shows(eye, item.global_position, stall.global_transform))
		left -= 1
		if left == 0:
			break
	_next_stall = (_next_stall + 1) % maxi(_stalls.size(), 1)


func _look_into_casino(eye: Vector3) -> void:
	if _next_prop == 0:
		if _prop_eye.distance_squared_to(eye) < STEP * STEP:
			return
		_prop_eye = eye
	var end := mini(_next_prop + PROPS_AT_ONCE, _props.size())
	for index in range(_next_prop, end):
		if not is_instance_valid(_props[index]):
			continue
		var prop := _props[index]
		# (Worked out afresh: a sign's size changes with what it says.)
		var box := prop.global_transform * prop.get_aabb()
		var layer := 1 if shows_casino(eye, box) else 0
		if prop.layers != layer:
			prop.layers = layer
	_next_prop = end if end < _props.size() else 0


## Whether something at `spot` in the stall that stands at `stall` may be seen
## from `eye`.
static func shows(eye: Vector3, spot: Vector3, stall: Transform3D) -> bool:
	if eye.z > CONCOURSE_Z and not _through(eye, spot, CONCOURSE_Z, CONCOURSE_HALF):
		return false
	if eye.z > CASINO_Z and not _through(eye, spot, CASINO_Z, CASINO_HALF):
		return false
	# In the stall's own space: open at z = 0, and it goes back along -z.
	var from := stall.affine_inverse() * eye
	if from.z < MARGIN and from.z > -STALL_DEPTH - MARGIN:
		if absf(from.x) < STALL_HALF + MARGIN:
			return true
	if from.z < -STEP:
		return false
	# Close to the shopfronts one step to the side shows much more of the stalls
	# further along, so this counts as if the camera had taken it already.
	from.z = maxf(from.z, 0.0) + STEP
	return _through(from, stall.affine_inverse() * spot, 0.0, STALL_HALF)


## Whether any of `box`, in the casino, may be seen from `eye`.
static func shows_casino(eye: Vector3, box: AABB) -> bool:
	if eye.z > CASINO_Z - MARGIN:
		return true
	# From the concourse the lobby's opening is in the way as well, but it is
	# far wider than the door.
	var low := INF
	var high := -INF
	for corner in 8:
		var spot := box.get_endpoint(corner)
		# (The casino's side of the lobby's wall is a little nearer.)
		var along := (CASINO_Z - eye.z) / maxf(spot.z - eye.z, CASINO_Z - eye.z)
		var x := eye.x + (spot.x - eye.x) * along
		low = minf(low, x)
		high = maxf(high, x)
	return low < CASINO_HALF + MARGIN and high > -CASINO_HALF - MARGIN


## Whether the line from `eye` to `spot` goes through an opening `half` wide to
## either side of x = 0, at `z`. `eye` is in front of it, `spot` behind it.
static func _through(eye: Vector3, spot: Vector3, z: float, half: float) -> bool:
	var along := (eye.z - z) / maxf(eye.z - spot.z, eye.z - z + 0.001)
	return absf(eye.x + (spot.x - eye.x) * along) < half + MARGIN
