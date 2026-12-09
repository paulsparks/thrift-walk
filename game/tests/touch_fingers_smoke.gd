extends Node3D
## No backend needed: a thumb on the stick and a finger on the view at the same
## time, reported the way a phone's browser reports them, through the engine's
## own input handling to a real player.
##
## In a browser, Godot (4.7, DisplayServerWeb::_touch_callback) measures how far
## a finger moved from the last position of whichever finger had the same place
## in the browser's list of changed touches, not from that finger's own last
## position. With one finger down the two are the same. With two they are not:
## when the fingers take turns to move, a drag's `relative` is the distance
## between them. `_browser` below makes its events the same way, so these checks
## fail if the controls believe `relative`.
enum { START, END, MOVE }
const PLAYER := preload("res://scenes/objects/player/player.tscn")
# No finger here moves further than this between two events.
const LARGEST_STEP := 40.0
const FORWARDS := Vector2(0, -90)

var _failed := false
var _controls: TouchControls
var _player: PlayerController
# Which browser's numbering is being checked, for the messages.
var _browser_name := ""
# How far the view was told to turn since `_begin`, and the largest single turn.
var _looked := Vector2.ZERO
var _largest := 0.0
# The browser's side: number -> position of each finger on the screen, in the
# order they went down.
var _down: Dictionary = {}
# Chrome gives a new finger the lowest free number. Safari never gives the
# same number twice.
var _reuse_numbers := false
var _next_number := 1073741900
# The engine's side: the last position seen at each place in the list.
var _places: Array[Vector2] = []
# From the game's units, which every position in these checks is in, to the
# pixels of the screen, which the browser reports.
var _to_screen := Transform2D.IDENTITY


func _ready() -> void:
	_places.resize(32)
	await get_tree().process_frame
	_to_screen = get_window().get_final_transform()
	_controls = InputMode.find_children("*", "TouchControls", true, false)[0] as TouchControls
	_player = PLAYER.instantiate() as PlayerController
	add_child(_player)
	_player.set_physics_process(false)
	_player.set_process(false)
	_player.controlling_peer_id = multiplayer.get_unique_id()
	InputMode.look.connect(_on_look)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	_check_computer()
	# The rest runs as a phone, which is decided when the game starts.
	InputMode.touch = true
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(_controls.active() and InputMode.controls_active(), "touch controls are up")
	check(_player._is_local_controller(), "the player is this client's own")
	for reuse: bool in [false, true]:
		_reuse_numbers = reuse
		_browser_name = "Chrome" if reuse else "Safari"
		_check_taking_turns()
		_check_same_event()
		_check_cancelled()
		_check_button_finger()
		_check_one_frame()
		_check_number_comes_back()
		await _check_turned_upright()
	print("TOUCH_FINGERS_SMOKE_PASS" if not _failed else "TOUCH_FINGERS_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func _on_look(relative: Vector2) -> void:
	_looked += relative
	_largest = maxf(_largest, relative.length())


## One touchstart, touchend or touchmove from the browser, for the fingers
## numbered in `changed`, turned into input events the way the engine's browser
## build does it.
func _browser(type: int, changed: Array[int]) -> void:
	for place in changed.size():
		var at := _to_screen * (_down[changed[place]] as Vector2)
		if type == MOVE:
			var drag := InputEventScreenDrag.new()
			drag.index = changed[place]
			drag.position = at
			drag.relative = at - _places[place]
			drag.screen_relative = drag.relative
			_places[place] = at
			Input.parse_input_event(drag)
		else:
			var touch := InputEventScreenTouch.new()
			touch.index = changed[place]
			touch.position = at
			touch.pressed = type == START
			_places[place] = at
			Input.parse_input_event(touch)
			Input.flush_buffered_events()


## A finger goes down. Returns the number the browser gave it.
func _press(at: Vector2) -> int:
	var finger := _next_number
	if _reuse_numbers:
		finger = 0
		while _down.has(finger):
			finger += 1
	else:
		_next_number += 1
	_down[finger] = at
	_browser(START, [finger])
	return finger


## One touchmove: `to` is finger -> where it went. The browser lists only the
## fingers that moved, in the order they went down. The engine hands on what
## it has collected at the end of each frame.
func _slide(to: Dictionary, frame_ends: bool = true) -> void:
	var moved: Array[int] = []
	for finger: int in _down:
		if to.has(finger):
			_down[finger] = to[finger]
			moved.append(finger)
	_browser(MOVE, moved)
	if frame_ends:
		Input.flush_buffered_events()


## One touchend. A touchcancel (a call comes in, the phone takes the gesture
## for itself) reaches the game as exactly the same thing.
func _lift(fingers: Array[int]) -> void:
	_browser(END, fingers)
	for finger in fingers:
		_down.erase(finger)


func _walk() -> Vector2:
	return Input.get_vector("left", "right", "forwards", "backwards")


func _stick() -> Vector2:
	return _controls.call("_stick_center")


func _begin() -> void:
	_looked = Vector2.ZERO
	_largest = 0.0
	_player._view.set_server_look(0.0, 0.0)


## The view, and the player's camera, turned as far as a finger travelling
## `travel` should turn them, and smoothly.
func _turned(travel: Vector2, what: String) -> void:
	var turn := travel * TouchControls.LOOK_SPEED
	check(
		_looked.distance_to(turn) < 0.01,
		"%s: the view follows the finger (turned %s, not %s)" % [what, _looked, turn]
	)
	check(
		_largest <= LARGEST_STEP * TouchControls.LOOK_SPEED,
		"%s: the view never jumps (largest turn %s)" % [what, _largest]
	)
	check(
		(
			absf(_player._view.get_yaw() + turn.x * PlayerView.SENSITIVITY) < 0.0001
			and absf(_player._view.get_pitch() + turn.y * PlayerView.SENSITIVITY) < 0.0001
		),
		what + ": the player's camera follows"
	)


## One tick of the player, on the input PlayerController reads each tick.
## Returns how fast the player is going along the ground, and which way.
func _tick() -> Vector2:
	var frame := PlayerInputFrame.new()
	frame.move = _walk()
	frame.yaw = _player._view.get_yaw()
	frame.pitch = _player._view.get_pitch()
	_player._simulate_input(1.0 / 60, frame)
	return Vector2(_player.velocity.x, _player.velocity.z)


## With every finger off the screen the player stands still, and the stick and
## the view both answer the next fingers.
func _nothing_stuck(what: String) -> void:
	check(_down.is_empty(), what + ": the check lifted its fingers")
	check(_walk() == Vector2.ZERO, what + ": the player stands still with no finger down")
	check(_tick().length() < 0.01, what + ": and is not moving")
	for action: String in ["jump", "sprint", "crouch"]:
		check(not Input.is_action_pressed(action), "%s: %s is not held" % [what, action])
	_begin()
	var stick := _press(_stick() + FORWARDS)
	check(_walk().y < -0.8, what + ": the stick answers the next thumb")
	var view := _press(Vector2(640, 300))
	_slide({view: Vector2(660, 290)})
	_slide({stick: _stick() + Vector2(90, 0)})
	_slide({view: Vector2(680, 280)})
	_turned(Vector2(40, -20), what + ", the next finger on the view")
	check(_walk().x > 0.8, what + ": the stick steers")
	_lift([view])
	_lift([stick])
	check(_walk() == Vector2.ZERO, what + ": lifting the next thumb stops the player")


## A computer with a touchscreen keeps its mouse and keyboard: fingers do not
## walk the player or turn the view.
func _check_computer() -> void:
	_browser_name = "computer"
	check(not InputMode.touch, "a computer starts with mouse and keyboard")
	_begin()
	var stick := _press(_stick() + FORWARDS)
	var view := _press(Vector2(800, 300))
	_slide({view: Vector2(830, 290)})
	_slide({stick: _stick() + Vector2(90, 0)})
	_slide({view: Vector2(860, 280)})
	check(_walk() == Vector2.ZERO, "fingers on a computer's screen do not walk the player")
	check(_looked == Vector2.ZERO, "or turn the view")
	check(_player._view.get_yaw() == 0.0 and _player._view.get_pitch() == 0.0, "or the camera")
	_lift([stick])
	_lift([view])
	Input.action_press("forwards")
	check(_tick().distance_to(Vector2(0, -PlayerMovement.WALK_SPEED)) < 0.01, "the W key walks")
	Input.action_release("forwards")
	check(_tick().length() < 0.01, "and letting go of it stops")


## The usual way to play: left thumb on the stick, then the right on the view,
## each one's movement arriving in its own browser event.
func _check_taking_turns() -> void:
	var what := "taking turns"
	_begin()
	var stick := _press(_stick())
	_slide({stick: _stick() + FORWARDS})
	check(_walk().y < -0.8 and absf(_walk().x) < 0.01, what + ": stick up walks forwards")
	var view_at := Vector2(800, 300)
	var view := _press(view_at)
	var walking := true
	for turn in 12:
		view_at += Vector2(10, -3)
		_slide({view: view_at})
		# A thumb held on the stick is never quite still.
		_slide({stick: _stick() + FORWARDS + Vector2(4 * (turn % 3 - 1), 0)})
		walking = walking and _walk().y < -0.8
	check(walking, what + ": walking carries on while looking")
	_turned(Vector2(120, -36), what)
	# The player walks the way the camera now faces.
	var yaw := -120 * TouchControls.LOOK_SPEED * PlayerView.SENSITIVITY
	var ahead := Basis(Vector3.UP, yaw) * Vector3.FORWARD * PlayerMovement.WALK_SPEED
	_slide({stick: _stick() + FORWARDS})
	check(
		_tick().distance_to(Vector2(ahead.x, ahead.z)) < 0.01,
		what + ": the player walks where the camera faces"
	)
	check(
		(
			absf(_player.camera.rotation.x - 36 * TouchControls.LOOK_SPEED * PlayerView.SENSITIVITY)
			< 0.0001
		),
		what + ": and looks up as far as the finger went"
	)
	# The view finger lifts while the stick keeps moving.
	_lift([view])
	_slide({stick: _stick() + Vector2(90, 0)})
	check(_walk().x > 0.8, what + ": the stick steers after the view finger lifts")
	_turned(Vector2(120, -36), what + ", view finger lifted")
	# It comes back somewhere else.
	view = _press(Vector2(760, 340))
	_slide({stick: _stick() + FORWARDS})
	_slide({view: Vector2(740, 350)})
	_turned(Vector2(100, -26), what + ", view finger back")
	# The stick thumb lifts while the view finger keeps moving.
	_lift([stick])
	check(_walk() == Vector2.ZERO, what + ": lifting the stick thumb stops the player")
	_slide({view: Vector2(700, 350)})
	_turned(Vector2(60, -26), what + ", stick thumb lifted")
	_lift([view])
	_nothing_stuck(what)


## The other order: looking first, then the stick, with both fingers' movement
## sometimes arriving in the same browser event.
func _check_same_event() -> void:
	var what := "same event"
	_begin()
	var view_at := Vector2(700, 250)
	var view := _press(view_at)
	view_at += Vector2(20, 10)
	_slide({view: view_at})
	var stick := _press(_stick() + FORWARDS)
	check(_walk().y < -0.8, what + ": the stick walks at once")
	var walking := true
	for turn in 8:
		view_at += Vector2(-12, 5)
		_slide({view: view_at, stick: _stick() + FORWARDS + Vector2(3 * (turn % 2), 0)})
		view_at += Vector2(-6, 2)
		_slide({view: view_at})
		walking = walking and _walk().y < -0.8
	check(walking, what + ": walking carries on while looking")
	_turned(Vector2(-124, 66), what)
	# The stick thumb lifts first, and another takes its place.
	_lift([stick])
	check(_walk() == Vector2.ZERO, what + ": lifting the stick thumb stops the player")
	view_at += Vector2(15, 0)
	_slide({view: view_at})
	stick = _press(_stick() + Vector2(-90, 0))
	check(_walk().x < -0.8, what + ": the next thumb on the stick walks")
	view_at += Vector2(15, 0)
	_slide({view: view_at})
	_turned(Vector2(-94, 66), what + ", stick thumb changed")
	# Both lift together.
	_lift([view, stick])
	_nothing_stuck(what)


## The browser cancels touches rather than ending them.
func _check_cancelled() -> void:
	var what := "cancelled"
	_begin()
	var stick := _press(_stick() + FORWARDS)
	var view_at := Vector2(800, 300)
	var view := _press(view_at)
	view_at += Vector2(10, 0)
	_slide({view: view_at})
	_slide({stick: _stick() + FORWARDS + Vector2(5, 0)})
	view_at += Vector2(10, 0)
	_slide({view: view_at})
	_lift([stick])
	check(_walk() == Vector2.ZERO, what + ": a cancelled stick touch stops the player")
	view_at += Vector2(10, 0)
	_slide({view: view_at})
	_turned(Vector2(30, 0), what + ", stick touch cancelled")
	stick = _press(_stick() - FORWARDS)
	check(_walk().y > 0.8, what + ": the stick works again")
	var jump := _press(_jump_button())
	check(Input.is_action_pressed("jump"), what + ": jump is held")
	view_at += Vector2(10, 0)
	_slide({view: view_at})
	# Every touch is cancelled at once.
	_lift([stick, view, jump])
	check(not Input.is_action_pressed("jump"), what + ": a cancelled jump is let go")
	_turned(Vector2(40, 0), what + ", everything cancelled")
	_nothing_stuck(what)


func _jump_button() -> Vector2:
	var buttons: Dictionary = _controls.get("_buttons")
	check(buttons.has("jump"), "the jump button is on screen")
	return (buttons.get("jump", {"at": Vector2.ZERO}) as Dictionary).at


## A third finger holds a button and wobbles on it.
func _check_button_finger() -> void:
	var what := "button finger"
	_begin()
	var stick := _press(_stick() + FORWARDS)
	var view_at := Vector2(700, 300)
	var view := _press(view_at)
	var jump := _press(_jump_button())
	check(Input.is_action_pressed("jump") and _walk().y < -0.8, what + ": jumping while walking")
	for turn in 6:
		_slide({jump: _jump_button() + Vector2(2 * (turn % 2), 0)})
		view_at += Vector2(8, 0)
		_slide({view: view_at})
		_slide({stick: _stick() + FORWARDS + Vector2(3 * (turn % 2), 0)})
	_turned(Vector2(48, 0), what)
	check(Input.is_action_pressed("jump") and _walk().y < -0.8, what + ": still jumping, walking")
	_lift([jump])
	check(not Input.is_action_pressed("jump"), what + ": jump is let go")
	view_at += Vector2(8, 0)
	_slide({view: view_at})
	_turned(Vector2(56, 0), what + ", button finger lifted")
	_lift([stick])
	_lift([view])
	_nothing_stuck(what)


## Several browser events arrive before the engine hands any of them on.
func _check_one_frame() -> void:
	var what := "one frame"
	_begin()
	var stick := _press(_stick() + FORWARDS)
	var view_at := Vector2(800, 300)
	var view := _press(view_at)
	for turn in 5:
		view_at += Vector2(7, -2)
		_slide({view: view_at}, false)
		_slide({stick: _stick() + FORWARDS + Vector2(3 * (turn % 2), 0)}, false)
	for turn in 2:
		view_at += Vector2(7, -2)
		_slide({view: view_at}, false)
	Input.flush_buffered_events()
	_turned(Vector2(49, -14), what)
	check(_walk().y < -0.8, what + ": walking carries on")
	_lift([view])
	_lift([stick])
	_nothing_stuck(what)


## A finger's number turns up on a new finger without the old one ever being
## reported as lifted.
func _check_number_comes_back() -> void:
	var what := "number comes back"
	_begin()
	var stick := _press(_stick() + FORWARDS)
	check(_walk().y < -0.8, what + ": walking")
	# The same number goes down again, this time on the view.
	_down[stick] = Vector2(800, 300)
	_browser(START, [stick])
	check(_walk() == Vector2.ZERO, what + ": the stick is let go")
	_slide({stick: Vector2(830, 290)})
	check(_walk() == Vector2.ZERO, what + ": the finger on the view does not push the stick")
	_turned(Vector2(30, -10), what)
	_lift([stick])
	_nothing_stuck(what)


## The phone is turned upright with both fingers down, the fingers lift while
## the controls are away, and it is turned back.
func _check_turned_upright() -> void:
	var what := "turned upright"
	var shape := _controls.size
	_begin()
	var stick := _press(_stick() + FORWARDS)
	var view := _press(Vector2(800, 300))
	check(_walk().y < -0.8, what + ": walking")
	_controls.size = Vector2(400, 800)
	await get_tree().process_frame
	check(not _controls.active(), what + ": the controls go away")
	check(_walk() == Vector2.ZERO, what + ": the player stops")
	_lift([stick])
	_lift([view])
	_controls.size = shape
	await get_tree().process_frame
	check(_controls.active(), what + ": the controls come back")
	_nothing_stuck(what)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("TOUCH_FINGERS_SMOKE_FAIL: [%s] %s" % [_browser_name, description])
