class_name WebPrompt
extends RefCounted
## Typing on a phone or tablet in the browser build.
##
## A text box drawn inside the game cannot bring up the on-screen keyboard, so
## when one is tapped while touch controls are on, this shows a real HTML text
## field across the top of the page instead. What is typed there is handed
## back to the game's own text box.

const SCRIPT := """
(() => {
    if (window.thriftPrompt) return;
    const css = `
    #thrift-prompt { position: fixed; left: 0; right: 0; top: 0; z-index: 11; display: flex; gap: 8px;
        padding: 10px; box-sizing: border-box; background: rgba(30, 34, 42, .96);
        font: 16px/1.3 system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif; }
    #thrift-prompt input { flex: 1; min-width: 0; font: inherit; color: #f4f1de; background: #2b303b;
        border: 2px solid #00a896; border-radius: 8px; padding: 10px 12px; outline: none; }
    #thrift-prompt input::placeholder { color: rgba(244, 241, 222, .55); }
    #thrift-prompt button { font: inherit; border: 0; border-radius: 8px; padding: 10px 16px;
        min-height: 44px; color: #f4f1de; background: #457b9d; }
    #thrift-prompt button[type=submit] { background: #00a896; color: #1e222a; font-weight: 600; }`;
    let root = null;
    window.thriftPrompt = {
        // Calls back with the text, or with null if the player cancelled.
        show(value, placeholder, maxLength, action, callback) {
            this.hide();
            root = document.createElement('form');
            root.id = 'thrift-prompt';
            root.innerHTML = `<style>${css}</style>
                <input type="text" enterkeyhint="send" autocomplete="off" autocapitalize="sentences">
                <button type="submit"></button><button type="button">Cancel</button>`;
            const input = root.querySelector('input');
            input.value = value;
            input.placeholder = placeholder;
            input.maxLength = maxLength;
            root.querySelector('button[type=submit]').textContent = action;
            const finish = (result) => { this.hide(); callback(result); };
            root.addEventListener('submit', (event) => { event.preventDefault(); finish(input.value); });
            root.querySelector('button[type=button]').addEventListener('click', () => finish(null));
            for (const type of ['keydown', 'keyup', 'keypress'])
                root.addEventListener(type, (event) => event.stopPropagation());
            // Touches on the bar are not for the game underneath.
            for (const type of ['touchstart', 'touchmove', 'touchend', 'mousedown', 'mouseup'])
                root.addEventListener(type, (event) => event.stopPropagation());
            document.body.appendChild(root);
            input.focus({ preventScroll: true });
            input.setSelectionRange(input.value.length, input.value.length);
        },
        hide() {
            if (!root) return;
            root.remove();
            root = null;
            const canvas = document.querySelector('canvas');
            if (canvas) canvas.focus({ preventScroll: true });
        },
    };
})();
"""

## Whether the game is running in a browser. Tests on a computer set it.
static var in_browser := OS.has_feature("web")
static var _bridge: JavaScriptObject
# The field being typed into, and the callback the page calls when done.
static var _field: LineEdit
static var _callback: JavaScriptObject
static var _cancelled: Callable


## Whether text boxes need this (touch controls in a browser).
static func needed() -> bool:
	return in_browser and InputMode.touch


## Makes `field` open the HTML text field when it is tapped. `action` labels
## the button that accepts the text; `cancelled` is called if the player
## backs out.
static func attach(field: LineEdit, action: String, cancelled: Callable = Callable()) -> void:
	if needed():
		# The game's own text box must never take the keyboard focus: while it
		# has it, the engine keeps pulling the browser's focus back to itself,
		# away from the HTML field, and what is typed there is lost. A tap gives
		# focus before `gui_input` is sent, so `_tapped` is too late to stop it.
		field.focus_mode = Control.FOCUS_NONE
	field.gui_input.connect(
		func(event: InputEvent) -> void: _tapped(field, event, action, cancelled)
	)
	field.tree_exiting.connect(func() -> void: close(field))


## Puts the keyboard focus in `field` when its form opens, except where it is
## typed in the HTML text field (see `attach`).
static func focus(field: LineEdit) -> void:
	if not needed():
		field.grab_focus()


static func _tapped(
	field: LineEdit, event: InputEvent, action: String, cancelled: Callable
) -> void:
	if not needed() or not event is InputEventMouseButton:
		return
	# The text box itself does nothing with the tap (see `attach`).
	field.accept_event()
	var tap := event as InputEventMouseButton
	# Opened as the finger lifts, the only moment a browser lets a page bring
	# up the on-screen keyboard.
	if not tap.pressed and tap.button_index == MOUSE_BUTTON_LEFT:
		open(field, action, cancelled)


## Shows the HTML text field for `field` straight away (see `attach`).
static func open(field: LineEdit, action: String, cancelled: Callable = Callable()) -> void:
	if not needed():
		return
	if _bridge == null:
		JavaScriptBridge.eval(SCRIPT, true)
		_bridge = JavaScriptBridge.get_interface("thriftPrompt")
		_callback = JavaScriptBridge.create_callback(_answered)
	_field = field
	_cancelled = cancelled
	_bridge.call("show", field.text, field.placeholder_text, field.max_length, action, _callback)


## Takes the HTML text field away if it is open for `field`, without calling
## anything back.
static func close(field: LineEdit) -> void:
	if _field == field:
		_field = null
		_bridge.call("hide")


static func _answered(args: Array) -> void:
	var field := _field
	_field = null
	if not is_instance_valid(field):
		return
	if args[0] == null:
		if _cancelled.is_valid():
			_cancelled.call()
		return
	field.text = str(args[0])
	field.text_changed.emit(field.text)
	field.text_submitted.emit(field.text)
