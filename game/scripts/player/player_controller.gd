class_name PlayerController
extends CharacterBody3D

## The server owns movement and collision. The owning client predicts its input
## and reconciles against snapshots; other clients interpolate the server state.
const RECONCILIATION_SPEED := 14.0
const HARD_SNAP_DISTANCE := 1.5
# A speech bubble shows at most this much of a message, for this long.
const SPEECH_LENGTH := 90
const SPEECH_MS := 6000
# Closer than this to where the server has it, in meters or radians, a body is
# there: much less can be lost to rounding at the far end of the mall.
const SETTLED := 0.00005
# The server leaves a player alone who has been standing still for REST_AFTER
# ticks, and only looks every REST_TICKS whether something moves them after all
# (another player pushing past, say).
const REST_AFTER := 60
const REST_TICKS := 8
# A client with nothing new to say sends its input every IDLE_SEND_TICKS only.
const IDLE_SEND_TICKS := 6

## Set by the server. Only this peer may submit input for this player.
var controlling_peer_id := 0
var display_name := "Visitor"
var hand_ray: Dictionary = {"collider": null, "hold_pos": null}

var _nameplate: Label3D
# What the player last said in chat, shown above the name for a few seconds.
var _speech: Label3D
var _speech_until := 0
# Whether they are placed for a player who crouches.
var _named_low := false

# Server-side input state. Input from anyone except the assigned peer is ignored.
var _move_input := Vector2.ZERO
var _wants_jump := false
var _wants_sprint := false
var _wants_crouch := false
var _look_yaw := 0.0
var _look_pitch := 0.0
var _last_received_input_sequence := -1
var _last_input_ms := 0
var _still_ticks := 0

# Remote clients interpolate this state; the owner rewinds and replays input.
var _server_position := Vector3.ZERO
var _server_velocity := Vector3.ZERO
var _server_yaw := 0.0
var _server_pitch := 0.0
var _server_on_floor := false
var _server_crouched := false
var _has_server_state := false
var _has_unreconciled_server_state := false
# Another player's body stands as the server last described it.
var _settled := false

# Client-side prediction state. Each saved input is replayed after the server
# acknowledges the input sequence it has simulated.
var _next_input_sequence := 0
var _pending_inputs: Array[PlayerInputFrame] = []
# How hard gravity pulled after each of those (it grows during a fall), by
# sequence, and after the last one the server has acknowledged.
var _pending_gravity: Dictionary[int, float] = {}
var _acknowledged_gravity := PlayerMovement.GRAVITY
var _sent_input := PlayerInputFrame.new()

var _movement: PlayerMovement
var _view: PlayerView

var _last_collider: CollisionObject3D = null
# The physics tick at which `hand_ray` was last worked out, or -1.
var _ray_tick := -1

@onready var camera: Camera3D = $Camera3D
@onready var ui: Control = $PlayerUI
@onready var playermodel: PlayerAvatar = $Playermodel


func _ready() -> void:
	_nameplate = Label3D.new()
	_nameplate.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_nameplate.font_size = 36
	_nameplate.pixel_size = 0.005
	_nameplate.outline_size = 8
	_nameplate.modulate = Color("fff8e9")
	_nameplate.text = ChatFilter.tidy(display_name)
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
	_place_name(false)
	_server_position = global_position
	_movement = PlayerMovement.new(self, camera)
	_view = PlayerView.new(camera, ui)
	playermodel.set_shirt(PlayerAvatar.shirt_for(display_name))
	playermodel.set_animating(not Server.is_dedicated())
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
	playermodel.set_first_person(is_local)
	_nameplate.visible = not is_local
	# What runs every frame is for the player's own hands and eyes.
	set_process(is_local)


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
	# accept_mouse_motion() is false unless the controls are active.
	if not event is InputEventMouseMotion or not _is_local_controller():
		return
	if InputMode.accept_mouse_motion():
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
		if _at_rest():
			_turn()
		else:
			_simulate_server(delta)
		Server.sync_player(
			controlling_peer_id,
			global_position,
			velocity,
			rotation.y,
			camera.rotation.x,
			is_on_floor(),
			_movement.crouched,
			_last_received_input_sequence
		)
	else:
		if _is_local_controller():
			_submit_and_predict_local_input(delta)
		else:
			_apply_remote_server_state(delta)
	_update_head_bob(delta)


func _submit_and_predict_local_input(delta: float) -> void:
	var input_frame := PlayerInputFrame.new()
	# Asked once: in a browser, each time is a call out to the page.
	var active := InputMode.controls_active()
	input_frame.move = (
		Input.get_vector("left", "right", "forwards", "backwards") if active else Vector2.ZERO
	)
	input_frame.jump = active and Input.is_action_just_pressed("jump")
	input_frame.sprint = active and Input.is_action_pressed("sprint")
	input_frame.crouch = active and Input.is_action_pressed("crouch")
	input_frame.yaw = _view.get_yaw()
	input_frame.pitch = _view.get_pitch()
	input_frame.delta = delta
	_submit_and_predict(input_frame)


## Sends one frame of input to the server and applies it locally straight away.
func _submit_and_predict(input_frame: PlayerInputFrame) -> void:
	input_frame.sequence = _next_input_sequence
	_next_input_sequence += 1
	_pending_inputs.append(input_frame)
	if _worth_sending(input_frame):
		_sent_input = input_frame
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
	_predict_input(input_frame)
	_reconcile_prediction(input_frame.delta)


func _predict_input(input_frame: PlayerInputFrame) -> void:
	_simulate_input(input_frame.delta, input_frame)
	_pending_gravity[input_frame.sequence] = _movement._current_gravity


## Whether the server has to hear of this frame: not of every one in which the
## player stands still and looks the same way. (In the air each one counts: the
## server answers with where a jump has got to by the last frame it was sent.)
func _worth_sending(input_frame: PlayerInputFrame) -> bool:
	return (
		input_frame.move != Vector2.ZERO
		or input_frame.jump
		or input_frame.crouch
		or _sent_input.move != Vector2.ZERO
		or _sent_input.crouch
		or input_frame.yaw != _sent_input.yaw
		or input_frame.pitch != _sent_input.pitch
		or velocity != Vector3.ZERO
		or not is_on_floor()
		or input_frame.sequence - _sent_input.sequence >= IDLE_SEND_TICKS
	)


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


## Server only: whether this tick can be left out for a player standing still.
func _at_rest() -> bool:
	_still_ticks += 1
	if (
		_move_input != Vector2.ZERO
		or _wants_jump
		or _wants_crouch != _movement.crouched
		or not is_on_floor()
		or not velocity.is_zero_approx()
	):
		_still_ticks = 0
	return _still_ticks > REST_AFTER and _still_ticks % REST_TICKS != 0


## Looks where the player looks, and nothing else.
func _turn() -> void:
	if rotation.y != _look_yaw:
		rotation.y = _look_yaw
	if camera.rotation.x != _look_pitch:
		camera.rotation.x = _look_pitch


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
	_settled = false


func _apply_remote_server_state(delta: float) -> void:
	# (Most players stand still most of the time, and moving a body, even to
	# where it is, moves everything on it.)
	if not _has_server_state or _settled:
		return
	var weight := 1.0 - exp(-20.0 * delta)
	global_position = global_position.lerp(_server_position, weight)
	velocity = _server_velocity
	_movement.set_crouched(_server_crouched)
	rotation.y = lerp_angle(rotation.y, _server_yaw, weight)
	camera.rotation.x = lerp(camera.rotation.x, _server_pitch, weight)
	_view.set_server_look(_server_yaw, camera.rotation.x)
	_settled = (
		_server_velocity == Vector3.ZERO
		and global_position.distance_to(_server_position) < SETTLED
		and absf(angle_difference(rotation.y, _server_yaw)) < SETTLED
		and absf(camera.rotation.x - _server_pitch) < SETTLED
	)


func _reconcile_prediction(delta: float) -> void:
	if not _has_unreconciled_server_state:
		return
	_has_unreconciled_server_state = false
	while (
		not _pending_inputs.is_empty()
		and _pending_inputs[0].sequence <= _last_received_input_sequence
	):
		var sequence: int = _pending_inputs.pop_front().sequence
		_acknowledged_gravity = _pending_gravity.get(sequence, PlayerMovement.GRAVITY)
		_pending_gravity.erase(sequence)
	if _stands_as_server_says():
		return

	# Rewind to the server's collision-checked state, then replay only input the
	# server has not seen yet. Each recorded frame uses its own delta instead of
	# reusing the current frame time, which is especially important for jumping.
	var predicted_position := global_position
	var predicted_velocity := velocity
	var predicted_crouched := _movement.crouched
	_movement.set_crouched(_server_crouched)
	_rewind_floor()
	global_position = _server_position
	velocity = _server_velocity
	_movement._current_gravity = _acknowledged_gravity
	rotation.y = _server_yaw
	_view.set_server_look(_server_yaw, _server_pitch)
	for input_frame in _pending_inputs:
		_predict_input(input_frame)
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


## Makes is_on_floor() say what it said on the server. It still tells of the
## frame predicted last, and a replayed jump only leaves from a floor. May move
## the body and change its velocity.
func _rewind_floor() -> void:
	if _server_on_floor == is_on_floor():
		return
	global_position = _server_position
	if _server_on_floor:
		apply_floor_snap()
		return
	# Only a move clears it: one that goes nowhere, in the mode without floors.
	velocity = Vector3.ZERO
	motion_mode = MOTION_MODE_FLOATING
	move_and_slide()
	motion_mode = MOTION_MODE_GROUNDED


## Whether replaying the inputs the server has not seen would change nothing:
## the player stands still, where the server has them, and none of those
## inputs moves them. Each replayed input is a whole step of moving and
## colliding, and most of the time a player is standing and looking.
func _stands_as_server_says() -> bool:
	if (
		_pending_inputs.is_empty()
		or velocity != Vector3.ZERO
		or _server_velocity != Vector3.ZERO
		or not is_on_floor()
		or not _server_on_floor
		or _server_crouched != _movement.crouched
		or global_position.distance_to(_server_position) >= SETTLED
	):
		return false
	for input_frame in _pending_inputs:
		if (
			input_frame.move != Vector2.ZERO
			or input_frame.jump
			or input_frame.crouch != _movement.crouched
		):
			return false
	return true


func _update_head_bob(delta: float) -> void:
	# Nobody looks through another player's eyes. (The server does: it checks
	# what a player can see from them.)
	if multiplayer.is_server() or _is_local_controller():
		_view.update_head_bob(delta, velocity, is_on_floor(), _movement.crouched)
	if playermodel.is_animating():
		# The body turns with the yaw, so its animation wants the velocity in
		# the player's own frame (walking backwards plays the walk in reverse).
		playermodel.update_motion(delta, basis.inverse() * velocity, _movement.crouched)
	if _named_low != _movement.crouched:
		_place_name(_movement.crouched)
	if _speech.visible and Time.get_ticks_msec() >= _speech_until:
		_speech.visible = false


## Puts the name and what the player says over their head.
func _place_name(low: bool) -> void:
	_named_low = low
	_nameplate.position.y = 0.85 if low else 1.65
	_speech.position.y = _nameplate.position.y + 0.14


func _input(event: InputEvent) -> void:
	if not event.is_action_pressed("interact") or event.is_echo():
		return
	if _is_local_controller() and InputMode.gameplay():
		var collider := hand_ray.get("collider") as CollisionObject3D
		if is_instance_valid(collider) and collider.has_user_signal("triggered"):
			collider.emit_signal("triggered")


func _process(_delta: float) -> void:
	if not _is_local_controller():
		ui.visible = false
		return
	var playing := InputMode.gameplay()
	ui.visible = playing
	if not playing:
		_ray_tick = -1
		hand_ray = {"collider": null}
	elif _ray_tick == Engine.get_physics_frames():
		# The view and the mall only move in physics ticks: on a screen faster
		# than those the player is still looking at the same thing.
		return
	else:
		_ray_tick = Engine.get_physics_frames()
		hand_ray = _view.get_raycast(get_world_3d(), get_viewport(), [get_rid()])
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
