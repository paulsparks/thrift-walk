extends Node
signal changed
signal store_requested
signal cancel_placement
## A finger dragged across the view, by this many pixels, to look around.
signal look(relative: Vector2)
enum Mode { LOGIN, CONNECTING, PLAYING, PAUSE, STORE, PLACING, DETAILS, STALL, CHAT, CASINO }
## The menus opened from the mall. Each has a Close button, and while the
## pointer is locked a drawn cursor (MenuCursor) stands in for the real one.
const PANELS: Array[Mode] = [Mode.STORE, Mode.DETAILS, Mode.STALL, Mode.CASINO]
## Godot's web backend treats chorded-button pointermove events as mouse motion.
## Filter those before the engine consumes potentially stale Firefox deltas.
## https://github.com/godotengine/godot/issues/118908
const WEB_MOUSE_MOTION_FILTER := """
(() => {
    if (window.thriftMouseMotionFilterInstalled) return;
    window.thriftMouseMotionFilterInstalled = true;
    window.addEventListener('pointermove', (event) => {
        if (document.pointerLockElement && event.pointerType === 'mouse' && event.button >= 0) {
            event.stopImmediatePropagation();
        }
    }, true);
})();
"""
## Godot's web backend never sends the application focus notifications, so the
## page reports them itself. A tab switch can fire both blur and
## visibilitychange, and a phone may fire only the second.
const WEB_FOCUS_WATCH := """
(() => {
    window.thriftFocus = {watch: (callback) => {
        let blurred = false;
        const report = () => callback(!blurred && !document.hidden);
        window.addEventListener('blur', () => { blurred = true; report(); });
        window.addEventListener('focus', () => { blurred = false; report(); });
        document.addEventListener('visibilitychange', () => {
            if (!document.hidden && document.hasFocus()) blurred = false;
            report();
        });
    }};
})();
"""
var mode: Mode = Mode.LOGIN
var form_open := false
## Whether the game is being played by touch. A touchscreen has no pointer to
## capture, so everything that waits for pointer lock is skipped, and
## TouchControls draws a thumbstick and buttons instead. Only phones and
## tablets play this way: a computer keeps mouse and keyboard even if its
## screen can be touched. Decided once, when the game starts.
var touch := false
var _captured_once := false
var _resume_on_release := false
var _look_after_frame := 0
var _discard_capture_motion := true
var _cursor: MenuCursor
var _cursor_position := Vector2.ZERO
var _recapture_click := false
var _discard_menu_motion := false
var _routing_pointer := false
var _focused_unlock_frame := -1
## Whether the browser page is in the background. Always false on the desktop.
var _page_away := false
## Kept so that the browser can go on calling it.
var _page_focus_callback: JavaScriptObject


func _ready() -> void:
	if OS.has_feature("web"):
		JavaScriptBridge.eval(WEB_MOUSE_MOTION_FILTER, true)
		JavaScriptBridge.eval(WEB_FOCUS_WATCH, true)
		_page_focus_callback = JavaScriptBridge.create_callback(_page_focus_reported)
		JavaScriptBridge.get_interface("thriftFocus").call("watch", _page_focus_callback)
	var layer := CanvasLayer.new()
	layer.layer = 100
	add_child(layer)
	_cursor = MenuCursor.new()
	_cursor.hide()
	layer.add_child(_cursor)
	if Server.is_dedicated():
		return
	touch = handheld() or OS.get_environment("THRIFT_TOUCH") == "1"
	var controls := CanvasLayer.new()
	controls.layer = 6
	add_child(controls)
	controls.add_child(TouchControls.new())


## Whether this is a phone or tablet browser, which has no mouse to fall back to.
func handheld() -> bool:
	if OS.has_feature("web_android") or OS.has_feature("web_ios"):
		return true
	# An iPad's browser says it is a Mac. Its main pointer is still a finger,
	# where a touchscreen laptop's is its mouse or trackpad.
	if not OS.has_feature("web"):
		return false
	return JavaScriptBridge.eval("window.matchMedia('(pointer: coarse)').matches") as bool


func menu_cursor_active() -> bool:
	return mode in PANELS


func _uses_pointer_lock(next: Mode) -> bool:
	# Typing a chat message keeps the pointer captured, so play resumes without
	# another click when the message is sent.
	return (
		next
		in [
			Mode.PLAYING, Mode.PLACING, Mode.STORE, Mode.DETAILS, Mode.STALL, Mode.CHAT, Mode.CASINO
		]
	)


func _route_menu_pointer(event: InputEvent) -> bool:
	if (
		_routing_pointer
		or not menu_cursor_active()
		or not pointer_captured()
		or not event is InputEventMouse
	):
		return false
	if event is InputEventMouseMotion and _discard_menu_motion:
		_discard_menu_motion = false
		get_viewport().set_input_as_handled()
		return true
	if event is InputEventMouseMotion:
		_cursor_position += (event as InputEventMouseMotion).relative
	_cursor_position = _cursor_position.clamp(
		Vector2.ZERO, get_viewport().get_visible_rect().size - Vector2.ONE
	)
	_cursor.position = _cursor_position
	var mouse := event.duplicate() as InputEventMouse
	mouse.position = _cursor_position
	mouse.global_position = _cursor_position
	# Hover tracking runs before _input. Redispatch once with the software
	# coordinates so the GUI uses the same position for hover, clicks and drags.
	_routing_pointer = true
	get_viewport().push_input(mouse, true)
	_routing_pointer = false
	get_viewport().set_input_as_handled()
	return true


func set_mode(next: Mode, capture: bool = true) -> void:
	var had_lock := pointer_captured()
	var was_menu := menu_cursor_active()
	mode = next
	_focused_unlock_frame = -1
	form_open = false
	_captured_once = had_lock and _uses_pointer_lock(next)
	_recapture_click = false
	_resume_on_release = false
	if _uses_pointer_lock(next) and capture and not touch:
		_capture_pointer()
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if is_instance_valid(_cursor):
		if menu_cursor_active() and not was_menu:
			_cursor_position = get_viewport().get_visible_rect().size * 0.5
		_cursor.position = _cursor_position
		_cursor.visible = menu_cursor_active() and pointer_captured()
	if is_instance_valid(Context.object):
		Context.object.emit_signal("looked_away")
	Context.object = null
	Context.tooltip = ""
	changed.emit()


func _capture_pointer() -> void:
	if pointer_captured():
		return
	_discard_capture_motion = true
	_look_after_frame = Engine.get_process_frames() + 2
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func accept_mouse_motion() -> bool:
	if not controls_active() or not _captured_once:
		return false
	# Cursor recentering and queued UI motion must not rotate the camera.
	if _discard_capture_motion:
		_discard_capture_motion = false
		return false
	return Engine.get_process_frames() > _look_after_frame


func pointer_captured() -> bool:
	if OS.has_feature("web"):
		return JavaScriptBridge.eval("document.pointerLockElement !== null") as bool
	return Input.mouse_mode == Input.MOUSE_MODE_CAPTURED


## Whether input is reaching the game: the pointer is captured, or the game is
## played by touch.
func engaged() -> bool:
	return touch or pointer_captured()


func controls_active() -> bool:
	return mode in [Mode.PLAYING, Mode.PLACING] and engaged() and _has_focus()


func gameplay() -> bool:
	return mode == Mode.PLAYING and controls_active()


func _restore_pointer(event: InputEvent) -> bool:
	# The first click after returning only restores capture. It must not
	# activate a menu button or place the item underneath the real cursor.
	if event is InputEventMouse and _uses_pointer_lock(mode) and not touch:
		if _recapture_click and event is InputEventMouseButton:
			if (
				(event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT
				and not (event as InputEventMouseButton).pressed
			):
				_recapture_click = false
			get_viewport().set_input_as_handled()
			return true
		if not pointer_captured():
			if event is InputEventMouseButton:
				if (
					(event as InputEventMouseButton).pressed
					and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT
				):
					_recapture_click = true
					_discard_menu_motion = true
					_capture_pointer()
			get_viewport().set_input_as_handled()
			return true
	return false


func _input(event: InputEvent) -> void:
	if _finger_as_mouse(event) or _restore_pointer(event) or _route_menu_pointer(event):
		return
	if not event is InputEventKey:
		return
	var key := event as InputEventKey
	if key.keycode not in [KEY_ESCAPE, KEY_TAB] or key.echo:
		return
	if mode in [Mode.LOGIN, Mode.CONNECTING]:
		return
	if not key.pressed:
		if _resume_on_release:
			set_mode(Mode.PLAYING)
		get_viewport().set_input_as_handled()
		return
	if key.keycode == KEY_TAB:
		toggle_store()
	elif mode == Mode.CHAT:
		# Escape abandons the message. (In a browser Escape also releases the
		# pointer, which then opens the pause menu as it does while playing.)
		set_mode(Mode.PLAYING)
	elif mode != Mode.PAUSE:
		pause()
	else:
		# Escape itself is the browser's unlock gesture. Keep pause visible
		# until that gesture finishes instead of showing an uncaptured game.
		_resume_on_release = true
	get_viewport().set_input_as_handled()


## Godot also reports the first finger as a mouse so that menus work by touch.
## In the mall that finger is on the thumbstick or looking around, and must not
## count as a click (which would, say, place an item). Returns true if the
## event must go no further.
func _finger_as_mouse(event: InputEvent) -> bool:
	if (
		touch
		and event is InputEventMouse
		and event.device == InputEvent.DEVICE_ID_EMULATION
		and mode in [Mode.PLAYING, Mode.PLACING]
	):
		get_viewport().set_input_as_handled()
		return true
	return false


## Opens the inventory, or closes whatever menu is open (the Tab key).
func toggle_store() -> void:
	if mode in [Mode.LOGIN, Mode.CONNECTING]:
		return
	if mode == Mode.PLAYING:
		set_mode(Mode.STORE)
		store_requested.emit()
	else:
		if mode == Mode.PLACING:
			cancel_placement.emit()
		set_mode(Mode.PLAYING)


## Opens the pause menu (the Escape key).
func pause() -> void:
	if mode in [Mode.LOGIN, Mode.CONNECTING, Mode.PAUSE]:
		return
	if mode == Mode.PLACING:
		cancel_placement.emit()
	set_mode(Mode.PAUSE)


## Godot's own answer is always yes in a browser.
func _has_focus() -> bool:
	return not _page_away and get_window().has_focus()


## Called by the browser page (see WEB_FOCUS_WATCH) with whether it has the
## focus. Repeats are dropped, so one tab switch counts once and a focus only
## counts after a blur. The scene tree releases the held keys and passes the
## notification on to every node, as it does on the desktop.
func _page_focus_reported(args: Array) -> void:
	var away := not (args[0] as bool)
	if away == _page_away:
		return
	_page_away = away
	get_tree().notification(
		NOTIFICATION_APPLICATION_FOCUS_OUT if away else NOTIFICATION_APPLICATION_FOCUS_IN
	)


func _notification(what: int) -> void:
	if what != NOTIFICATION_APPLICATION_FOCUS_OUT:
		return
	release_for_focus_change()


func release_for_focus_change() -> void:
	_resume_on_release = false
	_recapture_click = false
	_focused_unlock_frame = -1
	if _uses_pointer_lock(mode):
		_captured_once = false
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _process(_delta: float) -> void:
	if touch:
		# Nothing to capture, and nothing to notice being released.
		return
	var captured := pointer_captured()
	_cursor.visible = menu_cursor_active() and captured
	if not _uses_pointer_lock(mode):
		if captured:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return
	if captured:
		_focused_unlock_frame = -1
		if not _captured_once:
			_look_after_frame = Engine.get_process_frames() + 2
		_captured_once = true
	else:
		# Browsers may consume Escape to unlock without forwarding the key.
		# Give queued focus notifications one frame to arrive, without a
		# visible timed gap between cursor release and the pause menu.
		if _captured_once:
			_focused_unlock_frame = Engine.get_process_frames()
		_captured_once = false
		if _focused_unlock_frame >= 0 and Engine.get_process_frames() > _focused_unlock_frame:
			_focused_unlock_frame = -1
			if _has_focus():
				if mode == Mode.PLACING:
					cancel_placement.emit()
				set_mode(Mode.PAUSE)
