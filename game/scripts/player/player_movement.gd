class_name PlayerMovement
extends RefCounted

const WALK_SPEED := 4.5
const SPRINT_SPEED := 7.5
const CROUCH_SPEED := 2.5
const JUMP_VELOCITY := 7.0
const GRAVITY := 25.0
const TERMINAL_VELOCITY := 35.0

var crouched := false

var _body: CharacterBody3D
var _camera: Camera3D
var _current_gravity := GRAVITY
var _upper_shapes: Array[CollisionShape3D] = []


func _init(body: CharacterBody3D, camera: Camera3D) -> void:
	_body = body
	_camera = camera
	_upper_shapes.assign([body.get_node("UpperCollision"), body.get_node("TorsoCollision")])


## Shared by authoritative simulation, local prediction and snapshot replay.
func set_crouched(value: bool) -> void:
	crouched = value
	for shape in _upper_shapes:
		shape.disabled = value


func can_stand() -> bool:
	# Test both restored volumes. Unlike enter/exit counters, this remains correct
	# with multiple ceilings, moving obstacles, and prediction rewinds.
	for collision in _upper_shapes:
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = collision.shape
		query.transform = collision.global_transform
		query.collision_mask = _body.collision_mask
		query.exclude = [_body.get_rid()]
		query.margin = _body.safe_margin
		if not _body.get_world_3d().direct_space_state.intersect_shape(query, 1).is_empty():
			return false
	return true


func simulate(input_frame: PlayerInputFrame, delta: float) -> void:
	_body.rotation.y = input_frame.yaw
	_camera.rotation.x = input_frame.pitch
	if input_frame.crouch:
		set_crouched(true)
	elif crouched and can_stand():
		set_crouched(false)
	if _body.is_on_floor():
		_current_gravity = GRAVITY
	else:
		_current_gravity = clamp(pow(_current_gravity, 1.01), GRAVITY, TERMINAL_VELOCITY)
		_body.velocity += Vector3.DOWN * _current_gravity * delta
	if input_frame.jump and _body.is_on_floor():
		_body.velocity.y = JUMP_VELOCITY

	var direction := (
		Basis(Vector3.UP, input_frame.yaw) * Vector3(input_frame.move.x, 0.0, input_frame.move.y)
	)
	direction = direction.normalized()
	var is_sprinting := input_frame.sprint and input_frame.move.y < 0.0
	var speed := SPRINT_SPEED if is_sprinting else WALK_SPEED
	if crouched:
		speed = CROUCH_SPEED
	_body.velocity.x = direction.x * speed
	_body.velocity.z = direction.z * speed
	_body.move_and_slide()
