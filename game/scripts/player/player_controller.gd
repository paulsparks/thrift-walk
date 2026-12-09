class_name PlayerController
extends CharacterBody3D

## The server owns movement and collision. The owning client predicts its input
## and reconciles against snapshots; other clients interpolate the server state.
const RECONCILIATION_SPEED := 14.0
const HARD_SNAP_DISTANCE := 1.5
# A speech bubble shows at most this much of a message, for this long.
const SPEECH_LENGTH := 90
const SPEECH_MS := 6000

## Set by the server. Only this peer may submit input for this player.
var controlling_peer_id := 0
var display_name := "Visitor"
var hand_ray: Dictionary = {"collider": null, "hold_pos": null}

var _nameplate: Label3D
# What the player last said in chat, shown above the name for a few seconds.
var _speech: Label3D
var _speech_until := 0

# Server-side input state. Input from anyone except the assigned peer is ignored.
var _move_input := Vector2.ZERO
var _wants_jump := false
var _wants_sprint := false
var _wants_crouch := false
var _look_yaw := 0.0
var _look_pitch := 0.0
var _last_received_input_sequence := -1
var _last_input_ms := 0

# Remote clients interpolate this state; the owner rewinds and replays input.
var _server_position := Vector3.ZERO
var _server_velocity := Vector3.ZERO
var _server_yaw := 0.0
var _server_pitch := 0.0
var _server_on_floor := false
var _server_crouched := false
var _has_server_state := false
var _has_unreconciled_server_state := false

# Client-side prediction state. Each saved input is replayed after the server
# acknowledges the input sequence it has simulated.
var _next_input_sequence := 0
var _pending_inputs: Array[PlayerInputFrame] = []

var _movement: PlayerMovement
var _view: PlayerView

var _last_collider: CollisionObject3D = null

@onready var camera: Camera3D = $Camera3D
@onready var ui: Control = $PlayerUI
@onready var playermodel: MeshInstance3D = $Playermodel


func _ready() -> void:
	_nameplate = Label3D.new()
	_nameplate.position = Vector3(0, 1.65, 0)
	_nameplate.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_nameplate.font_size = 36
	_nameplate.pixel_size = 0.005
	_nameplate.outline_size = 8
	_nameplate.modulate = Color("fff8e9")
	_nameplate.text = display_name
	_nameplate.visibility_range_end = 25.0
	add_child(_nameplate)
	_speech = Label3D.new()
	_speech.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_speech.font_size = 32
	_speech.pixel_size = 0.005
	_speech.outline_size = 10
	_speech.modulate = Color("f4f1de")
	_speech.outline_modulate = Color("1e222a")
	_speech.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_speech.width = 420.0
	_speech.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_speech.visibility_range_end = 25.0
	_speech.visible = false
	add_child(_speech)
	_server_position = global_position
	_movement = PlayerMovement.new(self, camera)
	_view = PlayerView.new(camera, ui)
	InputMode.look.connect(_touch_look)
	_update_local_presentation()


func _is_local_controller() -> bool:
	return (
		controlling_peer_id != 0
		and multiplayer.has_multiplayer_peer()
		and multiplayer.get_unique_id() == controlling_peer_id
	)


func _update_local_presentation() -> void:
	var is_local := _is_local_controller()
	_view.set_local_control(is_local)
	# Your own body is never drawn, but it still casts a shadow.
	playermodel.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		if is_local
		else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	)
	_nameplate.visible = not is_local


## Shows a chat message above this player's head for a few seconds. A player
## never sees their own (the camera is inside their head).
func show_speech(text: String) -> void:
	if _is_local_controller():
		return
	_speech.text = text if text.length() <= SPEECH_LENGTH else text.left(SPEECH_LENGTH - 1) + "…"
	_speech.visible = true
	_speech_until = Time.get_ticks_msec() + SPEECH_MS


## Authority-only: clients cannot claim a player for themselves.
@rpc("authority", "call_local", "reliable")
func set_controlling_peer(peer_id: int) -> void:
	controlling_peer_id = peer_id
	_update_local_presentation()


func _unhandled_input(event: InputEvent) -> void:
	if not _is_local_controller():
		return
	if not InputMode.controls_active():
		return
	if event is InputEventMouseMotion and InputMode.accept_mouse_motion():
		var mouse_motion := event as InputEventMouseMotion
		_view.apply_mouse_motion(mouse_motion.relative)
		_look_yaw = _view.get_yaw()
		_look_pitch = _view.get_pitch()


## Looking around by dragging a finger (see TouchControls).
func _touch_look(relative: Vector2) -> void:
	if _is_local_controller() and InputMode.controls_active():
		_view.apply_mouse_motion(relative)
		_look_yaw = _view.get_yaw()
		_look_pitch = _view.get_pitch()


func _physics_process(delta: float) -> void:
	if not multiplayer.has_multiplayer_peer():
		return
	if multiplayer.is_server():
		_simulate_server(delta)
		(
			Server
			. sync_player(
				controlling_peer_id,
				{
					"position": global_position,
					"velocity": velocity,
					"yaw": rotation.y,
					"pitch": camera.rotation.x,
					"on_floor": is_on_floor(),
					"crouched": _movement.crouched,
					"sequence": _last_received_input_sequence,
				}
			)
		)
	else:
		if _is_local_controller():
			_submit_and_predict_local_input(delta)
		else:
			_apply_remote_server_state(delta)
	_update_head_bob(delta)


func _submit_and_predict_local_input(delta: float) -> void:
	var input_frame := PlayerInputFrame.new()
	input_frame.move = (
		Input.get_vector("left", "right", "forwards", "backwards")
		if InputMode.controls_active()
		else Vector2.ZERO
	)
	input_frame.jump = InputMode.controls_active() and Input.is_action_just_pressed("jump")
	input_frame.sprint = InputMode.controls_active() and Input.is_action_pressed("sprint")
	input_frame.crouch = InputMode.controls_active() and Input.is_action_pressed("crouch")
	input_frame.yaw = _view.get_yaw()
	input_frame.pitch = _view.get_pitch()
	input_frame.delta = delta
	_submit_and_predict(input_frame)


## Sends one frame of input to the server and applies it locally straight away.
func _submit_and_predict(input_frame: PlayerInputFrame) -> void:
	input_frame.sequence = _next_input_sequence
	_next_input_sequence += 1
	_pending_inputs.append(input_frame)
	_submit_input.rpc_id(
		1,
		input_frame.sequence,
		input_frame.move,
		input_frame.jump,
		input_frame.sprint,
		input_frame.yaw,
		input_frame.pitch,
		input_frame.crouch
	)
	_simulate_input(input_frame.delta, input_frame)
	_reconcile_prediction(input_frame.delta)


@rpc("any_peer", "unreliable")
func _submit_input(
	sequence: int,
	input_dir: Vector2,
	jump_pressed: bool,
	sprint_pressed: bool,
	yaw: float,
	pitch: float,
	crouch_pressed: bool
) -> void:
	if not multiplayer.is_server():
		return
	if multiplayer.get_remote_sender_id() != controlling_peer_id:
		return
	Server.heard(controlling_peer_id)
	if sequence <= _last_received_input_sequence:
		return
	if (
		not Server.admitted(controlling_peer_id)
		or not input_dir.is_finite()
		or not is_finite(yaw)
		or not is_finite(pitch)
	):
		return
	_last_input_ms = Time.get_ticks_msec()
	_last_received_input_sequence = sequence
	_move_input = input_dir.limit_length(1.0)
	_wants_jump = _wants_jump or jump_pressed
	_wants_sprint = sprint_pressed
	_wants_crouch = crouch_pressed
	_look_yaw = wrapf(yaw, -PI, PI)
	_look_pitch = clamp(pitch, deg_to_rad(-90.0), deg_to_rad(90.0))


func _simulate_server(delta: float) -> void:
	if Time.get_ticks_msec() - _last_input_ms > 250 or not Server.admitted(controlling_peer_id):
		_move_input = Vector2.ZERO
		_wants_jump = false
		_wants_sprint = false
		_wants_crouch = false
	var input_frame := PlayerInputFrame.new()
	input_frame.move = _move_input
	input_frame.jump = _wants_jump
	input_frame.sprint = _wants_sprint
	input_frame.crouch = _wants_crouch
	input_frame.yaw = _look_yaw
	input_frame.pitch = _look_pitch
	_simulate_input(delta, input_frame)
	_wants_jump = false


func _simulate_input(delta: float, input_frame: PlayerInputFrame) -> void:
	_movement.simulate(input_frame, delta)


@rpc("authority", "call_remote", "unreliable_ordered")
func _sync_state(
	server_position: Vector3,
	server_velocity: Vector3,
	server_yaw: float,
	server_pitch: float,
	server_on_floor: bool,
	acknowledged_input_sequence: int,
	server_crouched: bool
) -> void:
	_server_position = server_position
	_server_velocity = server_velocity
	_server_yaw = server_yaw
	_server_pitch = server_pitch
	_server_on_floor = server_on_floor
	_server_crouched = server_crouched
	_last_received_input_sequence = acknowledged_input_sequence
	_has_server_state = true
	_has_unreconciled_server_state = true


func _apply_remote_server_state(delta: float) -> void:
	if not _has_server_state:
		return
	var weight := 1.0 - exp(-20.0 * delta)
	global_position = global_position.lerp(_server_position, weight)
	velocity = _server_velocity
	_movement.set_crouched(_server_crouched)
	rotation.y = lerp_angle(rotation.y, _server_yaw, weight)
	camera.rotation.x = lerp(camera.rotation.x, _server_pitch, weight)
	_view.set_server_look(_server_yaw, camera.rotation.x)


func _reconcile_prediction(delta: float) -> void:
	if not _has_unreconciled_server_state:
		return
	_has_unreconciled_server_state = false
	while (
		not _pending_inputs.is_empty()
		and _pending_inputs[0].sequence <= _last_received_input_sequence
	):
		_pending_inputs.pop_front()

	# Rewind to the server's collision-checked state, then replay only input the
	# server has not seen yet. Each recorded frame uses its own delta instead of
	# reusing the current frame time, which is especially important for jumping.
	var predicted_position := global_position
	var predicted_velocity := velocity
	var predicted_crouched := _movement.crouched
	global_position = _server_position
	velocity = _server_velocity
	_movement.set_crouched(_server_crouched)
	rotation.y = _server_yaw
	_view.set_server_look(_server_yaw, _server_pitch)
	for input_frame in _pending_inputs:
		_simulate_input(input_frame.delta, input_frame)
	if not _pending_inputs.is_empty():
		var latest_input: PlayerInputFrame = _pending_inputs[_pending_inputs.size() - 1]
		_view.set_server_look(latest_input.yaw, latest_input.pitch)

	var replayed_position := global_position
	var replayed_velocity := velocity
	var error_distance := predicted_position.distance_to(replayed_position)
	if error_distance > HARD_SNAP_DISTANCE or predicted_crouched != _movement.crouched:
		return

	# Small corrections are blended instead of snapping the camera every server
	# snapshot. Large errors still snap so a bad collision state cannot persist.
	var correction_weight := 1.0 - exp(-RECONCILIATION_SPEED * delta)
	global_position = predicted_position.lerp(replayed_position, correction_weight)
	velocity = predicted_velocity.lerp(replayed_velocity, correction_weight)


func _update_head_bob(delta: float) -> void:
	var grounded := (
		is_on_floor() if multiplayer.is_server() or _is_local_controller() else _server_on_floor
	)
	_view.update_head_bob(delta, velocity, grounded, _movement.crouched)
	# Match the remaining 1.4-unit collider while keeping the feet at y=-1.2.
	playermodel.scale.y = 1.4 / 2.2 if _movement.crouched else 1.0
	playermodel.position.y = -0.5 if _movement.crouched else -0.1
	_nameplate.position.y = 0.85 if _movement.crouched else 1.65
	_speech.position.y = _nameplate.position.y + 0.14
	if _speech.visible and Time.get_ticks_msec() >= _speech_until:
		_speech.visible = false


func _input(event: InputEvent) -> void:
	if not _is_local_controller() or not InputMode.gameplay():
		return
	if event.is_action_pressed("interact") and not event.is_echo():
		var collider := hand_ray.get("collider") as CollisionObject3D
		if is_instance_valid(collider) and collider.has_user_signal("triggered"):
			collider.emit_signal("triggered")


func _process(_delta: float) -> void:
	if not _is_local_controller():
		ui.visible = false
		return
	ui.visible = InputMode.gameplay()
	hand_ray = (
		_view.get_raycast(get_world_3d(), get_viewport(), [get_rid()])
		if InputMode.gameplay()
		else {"collider": null}
	)
	_update_gaze_target()


func _update_gaze_target() -> void:
	var collider := hand_ray.get("collider") as CollisionObject3D
	if collider == _last_collider:
		return

	if is_instance_valid(_last_collider) and _last_collider.has_user_signal("looked_away"):
		_last_collider.emit_signal("looked_away")

	if collider and collider.has_user_signal("looked_at"):
		collider.emit_signal("looked_at")

	_last_collider = collider
