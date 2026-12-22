class_name TouchControls
extends Control
## On-screen controls for phones and tablets: a thumbstick on the left to walk,
## drag anywhere else to look around, and round buttons for everything the
## keyboard does. Shown while InputMode.touch is on and the player is in the mall.
##
## Every finger is tracked by its own index, so the stick, the view and a
## button can all be used at once. The stick and the hold buttons drive the
## same input actions as the keys ("left", "jump", ...), so the player code
## does not know the difference.
##
## Only a finger's position is trusted, never a drag's `relative`. In a browser
## the engine measures `relative` from the last position of whichever finger
## had the same place in the browser's list of changed touches
## (DisplayServerWeb::_touch_callback in Godot 4.7). That is the same finger
## only while one finger is down: with a thumb on the stick and a finger on
## the view, it is the distance between the two.
##
## Sizes are in the game's own units: the screen is always 648 units tall
## (see the stretch settings in project.godot), whatever the phone's resolution.

# Colours from the mall palette.
const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
const CORAL := Color("ff4b4b")
const STICK_RADIUS := 96.0
const KNOB_RADIUS := 42.0
# The stick ignores the first few units of travel, so a resting thumb is still.
const STICK_SLACK := 0.12
# How far the view turns for a drag, compared with the same mouse movement.
const LOOK_SPEED := 1.6
const MARGIN := 34.0
const PORTRAIT := "Turn your phone sideways to play"
const NO_FULLSCREEN := (
	"This browser cannot go fullscreen from a page. On iPhone, tap Share, then "
	+ "Add to Home Screen, and open ThriftWalk from there."
)

# name -> {"at": Vector2, "radius": float, "label": String, "lit": bool}
var _buttons: Dictionary = {}
# finger index -> the button it went down on.
var _fingers: Dictionary = {}
# finger index -> where that finger was last seen, for the fingers that are
# dragging the view.
var _lookers: Dictionary = {}
var _stick_finger := -1
var _stick := Vector2.ZERO
# Whether the stick, or the jump button, is holding its actions down. Only then
# are they these controls' to release: on a computer the same actions belong
# to keys, and letting go of them would stop a player who is holding W.
var _pushing := false
var _jumping := false
var _running := false
var _ducking := false
var _fullscreen := false
var _can_fullscreen := false
var _next_fullscreen_check := 0
# Whether the controls were taking touches on the last frame.
var _was_active := false
# What the last drawing depended on, besides the fingers (see `_look`).
var _drawn: Array = []


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	InputMode.changed.connect(_reset)


## Whether the controls are on screen and taking touches.
func active() -> bool:
	return (
		InputMode.touch
		and InputMode.mode in [InputMode.Mode.PLAYING, InputMode.Mode.PLACING]
		and not _portrait()
	)


func _portrait() -> bool:
	return InputMode.touch and size.y > size.x


## Lets go of everything, for when a menu opens or the controls go away.
func _reset() -> void:
	_fingers.clear()
	_lookers.clear()
	_stick_finger = -1
	_move(Vector2.ZERO)
	_hold_jump(false)
	if _running:
		Input.action_release("sprint")
	if _ducking:
		Input.action_release("crouch")
	_running = false
	_ducking = false
	queue_redraw()


func _process(_delta: float) -> void:
	visible = InputMode.touch and InputMode.mode != InputMode.Mode.LOGIN
	if not visible:
		return
	if OS.has_feature("web") and Time.get_ticks_msec() >= _next_fullscreen_check:
		_next_fullscreen_check = Time.get_ticks_msec() + 1000
		_fullscreen = JavaScriptBridge.eval("document.fullscreenElement !== null") as bool
		# Hidden when the game was opened from the home screen: it is already
		# fullscreen there.
		_can_fullscreen = not (
			(
				JavaScriptBridge
				. eval(
					"matchMedia('(display-mode: fullscreen), (display-mode: standalone)').matches || navigator.standalone === true"
				)
			)
			as bool
		)
	# Fingers that lift while the controls are away (the phone was turned
	# upright) are never heard of, so nothing is kept for them to let go of.
	var now_active := active()
	if _was_active and not now_active:
		_reset()
	_was_active = now_active
	# Drawing every circle and label again costs a phone real time each frame,
	# so only do it when something on screen has changed.
	var look := _look()
	if look != _drawn:
		_drawn = look
		_layout()
		queue_redraw()


## Everything that decides which buttons are on screen, and where.
func _look() -> Array:
	return [
		size,
		InputMode.mode,
		_portrait(),
		_can_fullscreen,
		_fullscreen,
		_ducking,
		_running,
		is_instance_valid(Context.object),
		Market.preview_rotates()
	]


func _stick_center() -> Vector2:
	return Vector2(MARGIN + STICK_RADIUS + 20, size.y - MARGIN - STICK_RADIUS - 6)


## Works out which buttons are on screen and where. Buttons come and go with
## what the player is doing: whatever this goes by belongs in `_look`.
func _layout() -> void:
	var corner := Vector2(size.x - MARGIN, size.y - MARGIN)
	var next: Dictionary = {}
	if active():
		var top := MARGIN + 30
		next["pause"] = _button(Vector2(size.x - MARGIN - 30, top), 30, "II")
		next["bag"] = _button(Vector2(size.x - MARGIN - 104, top), 30, "BAG")
		# Chat opens only from play (Chat.open_input), not while placing.
		if InputMode.mode == InputMode.Mode.PLAYING:
			next["chat"] = _button(Vector2(size.x - MARGIN - 178, top), 30, "CHAT")
		if _can_fullscreen:
			next["full"] = _button(
				Vector2(size.x - MARGIN - 252, top), 30, "EXIT" if _fullscreen else "FULL"
			)
		if InputMode.mode == InputMode.Mode.PLACING:
			next["place"] = _button(corner + Vector2(-64, -84), 60, "PLACE", true)
			next["cancel"] = _button(corner + Vector2(-44, -216), 40, "CANCEL")
			if Market.preview_rotates():
				next["turn_left"] = _button(corner + Vector2(-178, -44), 40, "TURN L")
				next["turn_right"] = _button(corner + Vector2(-178, -140), 40, "TURN R")
		else:
			next["jump"] = _button(corner + Vector2(-64, -84), 56, "JUMP")
			next["duck"] = _button(corner + Vector2(-178, -44), 40, "DUCK", _ducking)
			next["run"] = _button(corner + Vector2(-44, -212), 40, "RUN", _running)
			if is_instance_valid(Context.object):
				next["use"] = _button(corner + Vector2(-176, -150), 50, "USE", true)
	# A button that disappeared lets go of the finger on it.
	for finger: int in _fingers.keys():
		if not next.has(_fingers[finger]):
			_fingers.erase(finger)
	_buttons = next


func _button(at: Vector2, radius: float, text: String, lit: bool = false) -> Dictionary:
	return {"at": at, "radius": radius, "label": text, "lit": lit}


func _button_at(point: Vector2) -> String:
	var found := ""
	var nearest := INF
	for id: String in _buttons:
		var button: Dictionary = _buttons[id]
		var distance := point.distance_to(button.at as Vector2)
		# A little slack around each button: thumbs are not precise.
		if distance <= (button.radius as float) + 10.0 and distance < nearest:
			found = id
			nearest = distance
	return found


func _input(event: InputEvent) -> void:
	if not active():
		return
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			_finger_down(touch.index, touch.position)
		else:
			_finger_up(touch.index, touch.position)
		queue_redraw()
		get_viewport().set_input_as_handled()
	elif event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		if drag.index == _stick_finger:
			_move((drag.position - _stick_center()) / STICK_RADIUS)
		elif _lookers.has(drag.index):
			# Not drag.relative: see the note at the top.
			var last: Vector2 = _lookers[drag.index]
			_lookers[drag.index] = drag.position
			InputMode.look.emit((drag.position - last) * LOOK_SPEED)
		get_viewport().set_input_as_handled()


func _finger_down(finger: int, point: Vector2) -> void:
	# A browser may give a new finger the index of one whose lifting was never
	# reported. What that one held is let go, without counting as a tap.
	if _fingers.has(finger):
		_released(str(_fingers[finger]), false)
		_fingers.erase(finger)
	elif finger == _stick_finger or _lookers.has(finger):
		_finger_up(finger, point)
	var button := _button_at(point)
	if not button.is_empty():
		_fingers[finger] = button
		_pressed(button)
	elif (
		_stick_finger == -1
		and point.distance_to(_stick_center()) <= STICK_RADIUS * 1.9
		and point.x < size.x * 0.45
	):
		_stick_finger = finger
		_move((point - _stick_center()) / STICK_RADIUS)
	else:
		_lookers[finger] = point


func _finger_up(finger: int, point: Vector2) -> void:
	if _fingers.has(finger):
		var button := str(_fingers[finger])
		_fingers.erase(finger)
		# Lifting the finger somewhere else calls the tap off.
		_released(button, _button_at(point) == button)
	elif finger == _stick_finger:
		_stick_finger = -1
		_move(Vector2.ZERO)
		# Running lasts until the player stops, as with a held Shift key.
		if _running:
			_running = false
			Input.action_release("sprint")
	else:
		_lookers.erase(finger)


## Buttons that act the moment they are touched.
func _pressed(button: String) -> void:
	match button:
		"jump":
			_hold_jump(true)
		"run":
			_running = not _running
			_hold("sprint", _running)
		"duck":
			_ducking = not _ducking
			_hold("crouch", _ducking)


## Buttons that act when the finger lifts. Opening the keyboard or going
## fullscreen is only allowed by browsers at that moment, not on touch-down.
func _released(button: String, on_button: bool) -> void:
	if button == "jump":
		_hold_jump(false)
	if not on_button:
		return
	match button:
		"use":
			for pressed: bool in [true, false]:
				var action := InputEventAction.new()
				action.action = "interact"
				action.pressed = pressed
				Input.parse_input_event(action)
		"pause":
			InputMode.pause()
		"bag":
			InputMode.toggle_store()
		"chat":
			Chat.open_input()
		"full":
			_toggle_fullscreen()
		"place":
			Market.confirm_placement()
		"turn_left":
			Market.rotate_preview(-1.0)
		"turn_right":
			Market.rotate_preview(1.0)
		"cancel":
			# Back to the inventory the item came from.
			InputMode.cancel_placement.emit()
			InputMode.set_mode(InputMode.Mode.STORE)
			InputMode.store_requested.emit()


func _hold_jump(down: bool) -> void:
	if down:
		Input.action_press("jump")
	elif _jumping:
		Input.action_release("jump")
	_jumping = down


func _hold(action: String, down: bool) -> void:
	if down:
		Input.action_press(action)
	else:
		Input.action_release(action)


## Turns the stick's position (-1..1 on each axis, y down) into the movement
## actions. The actions ignore anything under half strength, so a deflection
## past the slack is sent as half strength or more.
func _move(offset: Vector2) -> void:
	_stick = offset.limit_length(1.0)
	queue_redraw()
	var push := Vector2.ZERO
	if _stick.length() > STICK_SLACK:
		push = _stick.normalized() * (0.5 + 0.5 * _stick.length())
	if push == Vector2.ZERO and not _pushing:
		return
	_pushing = push != Vector2.ZERO
	_axis("left", "right", push.x)
	_axis("forwards", "backwards", push.y)


func _axis(negative: String, positive: String, value: float) -> void:
	if value < 0.0:
		Input.action_press(negative, -value)
		Input.action_release(positive)
	elif value > 0.0:
		Input.action_press(positive, value)
		Input.action_release(negative)
	else:
		Input.action_release(negative)
		Input.action_release(positive)


func _toggle_fullscreen() -> void:
	if not OS.has_feature("web"):
		var window := get_window()
		window.mode = (
			Window.MODE_WINDOWED
			if window.mode == Window.MODE_FULLSCREEN
			else Window.MODE_FULLSCREEN
		)
		return
	# The whole page goes fullscreen, not just the game's canvas, so the HTML
	# sign-in form and text prompt stay visible. Then hold the phone sideways.
	var started := (
		(
			JavaScriptBridge
			. eval(
				"""
		(() => {
			const page = document.documentElement;
			if (document.fullscreenElement) { document.exitFullscreen(); return true; }
			const enter = page.requestFullscreen || page.webkitRequestFullscreen;
			if (!enter) return false;
			Promise.resolve(enter.call(page, { navigationUI: 'hide' }))
				.then(() => screen.orientation && screen.orientation.lock && screen.orientation.lock('landscape'))
				.catch(() => {});
			return true;
		})()
		"""
			)
		)
		as bool
	)
	if not started:
		Chat.notice(NO_FULLSCREEN)


func _draw() -> void:
	if _portrait():
		draw_rect(Rect2(Vector2.ZERO, size), INK)
		# Sized from the screen's width: an upright phone shows the game small.
		_text(size / 2.0, PORTRAIT, int(size.x / 18.0), NEUTRAL, size.x - 60)
		return
	if not active():
		return
	var center := _stick_center()
	draw_circle(center, STICK_RADIUS, Color(INK, 0.38))
	draw_arc(center, STICK_RADIUS, 0, TAU, 64, Color(NEUTRAL, 0.55), 3.0, true)
	draw_circle(center + _stick * (STICK_RADIUS - KNOB_RADIUS * 0.5), KNOB_RADIUS, Color(TEAL, 0.9))
	for id: String in _buttons:
		var button: Dictionary = _buttons[id]
		var at := button.at as Vector2
		var radius := button.radius as float
		var down := _fingers.values().has(id)
		var fill := Color(INK, 0.5)
		if down:
			fill = Color(CORAL, 0.9)
		elif button.lit as bool:
			fill = Color(TEAL, 0.85)
		draw_circle(at, radius, fill)
		draw_arc(at, radius, 0, TAU, 48, Color(NEUTRAL, 0.75), 3.0, true)
		_text(at, str(button.label), 17 if radius >= 50 else 13, NEUTRAL, radius * 2.0)


## Draws `text` centred on `at`.
func _text(at: Vector2, text: String, font_size: int, color: Color, width: float) -> void:
	var font := get_theme_default_font()
	var line_size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var lines := maxi(1, ceili(line_size.x / width))
	if lines == 1:
		draw_string(
			font,
			at + Vector2(-line_size.x / 2.0, font_size * 0.36),
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			font_size,
			color
		)
	else:
		draw_multiline_string(
			font,
			at + Vector2(-width / 2.0, -font_size * 0.6 * (lines - 1)),
			text,
			HORIZONTAL_ALIGNMENT_CENTER,
			width,
			font_size,
			-1,
			color
		)
