extends Node
## No backend needed: checks the on-screen touch controls drive the same input
## the keyboard and mouse do, with several fingers at once.
var _failed := false
var _looked := Vector2.ZERO
var _interactions := 0
var _controls: TouchControls


func _ready() -> void:
	await get_tree().process_frame
	_controls = InputMode.find_children("*", "TouchControls", true, false)[0] as TouchControls
	InputMode.look.connect(func(relative: Vector2) -> void: _looked += relative)
	check(not InputMode.touch, "desktop starts with mouse and keyboard")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(not _controls.active(), "no touch controls for mouse and keyboard")
	# Touching a computer's screen does not bring them up.
	var first := InputEventScreenTouch.new()
	first.pressed = true
	first.position = Vector2(900, 300)
	InputMode._input(first)
	first.pressed = false
	InputMode._input(first)
	await get_tree().process_frame
	check(not InputMode.touch, "a touch on a computer keeps mouse and keyboard")
	check(not _controls.visible, "and the touch controls stay hidden")
	# The rest runs as a phone, which is decided when the game starts.
	InputMode.touch = true
	(Chat.get("_hud") as ChatHud).call("_place")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(_controls.active() and _controls.visible, "touch controls show while playing")
	check(InputMode.controls_active(), "play needs no pointer capture by touch")
	check(InputMode.gameplay(), "the player can act")
	_check_stick_and_look()
	_check_buttons()
	await _check_use()
	await _check_menus()
	await _check_store_name()
	_check_held()
	await _check_placing()
	await _check_layout()
	_check_mouse()
	print("TOUCH_SMOKE_PASS" if not _failed else "TOUCH_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("interact"):
		_interactions += 1


func _touch(finger: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = finger
	event.position = at
	event.pressed = pressed
	_controls._input(event)


func _drag(finger: int, at: Vector2, relative: Vector2) -> void:
	var event := InputEventScreenDrag.new()
	event.index = finger
	event.position = at
	event.relative = relative
	_controls._input(event)


func _at(button: String) -> Vector2:
	var buttons: Dictionary = _controls.get("_buttons")
	check(buttons.has(button), button + " button is on screen")
	return (buttons.get(button, {"at": Vector2.ZERO}) as Dictionary).at


func _tap(button: String, finger: int = 5) -> void:
	var at := _at(button)
	_touch(finger, at, true)
	_touch(finger, at, false)


func _walk() -> Vector2:
	return Input.get_vector("left", "right", "forwards", "backwards")


func _check_stick_and_look() -> void:
	var center: Vector2 = _controls.call("_stick_center")
	check(_walk() == Vector2.ZERO, "standing still to begin with")
	_touch(0, center, true)
	check(_walk() == Vector2.ZERO, "a resting thumb does not move the player")
	_drag(0, center + Vector2(0, -90), Vector2(0, -90))
	check(_walk().y < -0.8 and absf(_walk().x) < 0.01, "stick up walks forwards")
	_drag(0, center + Vector2(300, 0), Vector2(300, 90))
	check(_walk().x > 0.9, "stick right, even dragged past its edge")
	_drag(0, center + Vector2(-20, 20), Vector2(-320, 20))
	check(_walk().x < 0.0 and _walk().y > 0.0, "a small push still moves the player")
	# A second finger looks around while the first keeps walking.
	_touch(1, Vector2(800, 300), true)
	_drag(1, Vector2(830, 290), Vector2(30, -10))
	check(_looked == Vector2(30, -10) * TouchControls.LOOK_SPEED, "dragging turns the view")
	check(_walk() != Vector2.ZERO, "walking continues while looking")
	_drag(0, center + Vector2(0, -90), Vector2(20, -110))
	check(
		_looked == Vector2(30, -10) * TouchControls.LOOK_SPEED, "the stick does not turn the view"
	)
	# A third finger jumps.
	var jump := _at("jump")
	_touch(2, jump, true)
	check(Input.is_action_pressed("jump"), "jump while walking and looking")
	_touch(2, jump, false)
	check(not Input.is_action_pressed("jump"), "jump is let go")
	_touch(1, Vector2(830, 290), false)
	_touch(0, center, false)
	check(_walk() == Vector2.ZERO, "letting go of the stick stops the player")


func _check_buttons() -> void:
	var center: Vector2 = _controls.call("_stick_center")
	_touch(0, center, true)
	_drag(0, center + Vector2(0, -90), Vector2(0, -90))
	_tap("run")
	check(Input.is_action_pressed("sprint"), "run stays on")
	_touch(0, center, false)
	check(not Input.is_action_pressed("sprint"), "run ends when the player stops")
	_tap("duck")
	check(Input.is_action_pressed("crouch"), "duck stays on")
	_tap("duck")
	check(not Input.is_action_pressed("crouch"), "duck toggles off")
	# Sliding off a button before lifting calls the tap off.
	_touch(5, _at("bag"), true)
	_touch(5, _at("bag") + Vector2(0, 200), false)
	check(InputMode.mode == InputMode.Mode.PLAYING, "a tap that slides away does nothing")


func _check_use() -> void:
	_controls.call("_layout")
	check(
		not (_controls.get("_buttons") as Dictionary).has("use"),
		"no Use button with nothing in reach"
	)
	var target := StaticBody3D.new()
	add_child(target)
	Context.object = target
	_controls.call("_layout")
	_tap("use")
	await get_tree().process_frame
	check(_interactions == 1, "Use presses the interact action once")
	Context.object = null
	target.queue_free()


func _check_menus() -> void:
	_tap("duck")
	_tap("bag")
	check(InputMode.mode == InputMode.Mode.STORE, "Bag opens the inventory")
	check(not _controls.active(), "controls hide behind menus")
	check(not Input.is_action_pressed("crouch"), "held buttons are let go when a menu opens")
	check(Input.mouse_mode == Input.MOUSE_MODE_VISIBLE, "menus do not capture the pointer")
	# Menus are used through the mouse events Godot makes from the first finger.
	var click := InputEventMouseButton.new()
	click.device = InputEvent.DEVICE_ID_EMULATION
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	check(not InputMode._finger_as_mouse(click), "taps reach menu buttons")
	InputMode.toggle_store()
	check(InputMode.mode == InputMode.Mode.PLAYING, "closing the inventory returns to play")
	check(InputMode._finger_as_mouse(click), "in the mall a finger is not a mouse click")
	await get_tree().process_frame
	_tap("pause")
	check(InputMode.mode == InputMode.Mode.PAUSE, "Pause opens the pause menu")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	_tap("chat")
	check(InputMode.mode == InputMode.Mode.CHAT, "Chat opens the message box")
	var column := (Chat.get("_hud") as ChatHud).get("_column") as Control
	check(column.anchor_top == 0.0 and column.anchor_bottom == 0.0, "chat sits at the top by touch")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame


## In a phone's browser the new store's name is typed in an HTML field, so the
## game's own text box must not take the keyboard focus from it: neither when
## the form opens nor when the box is tapped. Everywhere else it takes both.
func _check_store_name() -> void:
	InputMode.set_mode(InputMode.Mode.STORE)
	var typed := await _new_store_field()
	check(typed.has_focus(), "outside a browser the store name is ready to type")
	typed.release_focus()
	_press(typed, true)
	check(typed.has_focus(), "and a tap on it takes the keyboard")
	_press(typed, false)
	WebPrompt.in_browser = true
	var prompted := await _new_store_field()
	check(not prompted.has_focus(), "a phone's browser leaves the store name unfocused")
	# Only the press, which is what gives focus: lifting the finger opens the
	# HTML field, and there is no page here to put it on.
	_press(prompted, true)
	check(not prompted.has_focus(), "and a tap on it does not take the keyboard")
	# What the page does when the player presses Done.
	WebPrompt._field = prompted
	WebPrompt._answered(["Corner Shop"])
	check(prompted.text == "Corner Shop", "Done puts the typed name in the form")
	WebPrompt.in_browser = false
	_press(prompted, false)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame


func _new_store_field() -> LineEdit:
	AppUI._new_store()
	# The form is laid out over the next frames; a tap needs its place.
	for frame in 3:
		await get_tree().process_frame
	var box := AppUI.get("_box") as Node
	return box.find_children("*", "LineEdit", true, false)[0] as LineEdit


func _press(field: Control, pressed: bool) -> void:
	var click := InputEventMouseButton.new()
	click.device = InputEvent.DEVICE_ID_EMULATION
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = pressed
	click.position = field.get_global_rect().get_center()
	click.global_position = click.position
	get_viewport().push_input(click, true)


## A menu opening lets go of what the touch controls hold, and nothing else:
## the same actions held from a keyboard are not theirs to release.
func _check_held() -> void:
	var held: Array[String] = ["forwards", "jump", "sprint", "crouch"]
	for action in held:
		Input.action_press(action)
	InputMode.set_mode(InputMode.Mode.STORE)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	for action in held:
		check(Input.is_action_pressed(action), action + " held by a key outlasts a menu")
		Input.action_release(action)
	var center: Vector2 = _controls.call("_stick_center")
	var jump := _at("jump")
	_touch(0, center, true)
	_drag(0, center + Vector2(0, -90), Vector2(0, -90))
	_touch(2, jump, true)
	check(_walk().y < -0.8 and Input.is_action_pressed("jump"), "walking and jumping by touch")
	InputMode.set_mode(InputMode.Mode.STORE)
	check(_walk() == Vector2.ZERO, "the stick is let go when a menu opens")
	check(not Input.is_action_pressed("jump"), "and so is jump")
	InputMode.set_mode(InputMode.Mode.PLAYING)


func _check_placing() -> void:
	InputMode.set_mode(InputMode.Mode.PLACING)
	_controls.call("_layout")
	var buttons: Dictionary = _controls.get("_buttons")
	check(buttons.has("place") and buttons.has("cancel"), "placing has Place and Cancel")
	check(not buttons.has("jump"), "placing swaps out the jump button")
	check(not buttons.has("turn_left"), "pictures cannot be turned")
	check(not buttons.has("chat"), "no chat button while placing, where chat cannot open")
	Market.set("_item", {"id": "model", "scanJobId": "scan"})
	_controls.call("_layout")
	check((_controls.get("_buttons") as Dictionary).has("turn_right"), "models get turn buttons")
	check(_walk() == Vector2.ZERO, "the stick still works while placing")
	var center: Vector2 = _controls.call("_stick_center")
	_touch(0, center + Vector2(80, 0), true)
	check(_walk().x > 0.0, "walking while placing")
	_touch(0, center, false)
	_tap("cancel")
	await get_tree().process_frame
	check(InputMode.mode == InputMode.Mode.STORE, "Cancel returns to the inventory")
	check((Market.get("_item") as Dictionary).is_empty(), "and drops the preview")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame


func _check_layout() -> void:
	# Every button is on screen and none overlap, at phone and tablet shapes.
	var target := StaticBody3D.new()
	add_child(target)
	for shape: Vector2 in [Vector2(1152, 648), Vector2(1403, 648), Vector2(864, 648)]:
		_controls.size = shape
		for mode: InputMode.Mode in [InputMode.Mode.PLAYING, InputMode.Mode.PLACING]:
			InputMode.set_mode(mode)
			Market.set("_item", {"id": "model", "scanJobId": "scan"})
			Context.object = target
			_controls.set("_can_fullscreen", true)
			_controls.call("_layout")
			var buttons: Dictionary = _controls.get("_buttons")
			var stick := {
				"at": _controls.call("_stick_center"), "radius": TouchControls.STICK_RADIUS
			}
			var all: Array = buttons.values() + [stick]
			for index in all.size():
				var one: Dictionary = all[index]
				var at := one.at as Vector2
				var radius := one.radius as float
				check(
					Rect2(Vector2.ZERO, shape).grow(-radius).has_point(at),
					"button fits on a %s screen" % shape
				)
				for other_index in range(index + 1, all.size()):
					var other: Dictionary = all[other_index]
					check(
						at.distance_to(other.at as Vector2) >= radius + (other.radius as float),
						"buttons do not overlap on a %s screen" % shape
					)
	check(
		(_controls.get("_buttons") as Dictionary).size() == 7, "all placing buttons were laid out"
	)
	Market.cancel()
	InputMode.set_mode(InputMode.Mode.PLAYING)
	Context.object = target
	_controls.call("_layout")
	check((_controls.get("_buttons") as Dictionary).size() == 8, "all play buttons were laid out")
	Context.object = null
	target.queue_free()
	_controls.size = Vector2(400, 800)
	check(not _controls.active(), "controls wait for the phone to be turned sideways")
	_controls.size = Vector2(1152, 648)
	await get_tree().process_frame


func _check_mouse() -> void:
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	check(not InputMode._finger_as_mouse(click), "a mouse plugged into a phone still clicks")
	check(InputMode.touch and _controls.active(), "and the touch controls stay")


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("TOUCH_SMOKE_FAIL: " + description)
