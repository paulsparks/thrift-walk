class_name WebLogin
extends RefCounted
## The sign-in form for the browser build, made of real HTML fields laid over
## the game.
##
## Browsers and password managers can only fill in, and offer to save, fields
## that exist in the page; text boxes drawn inside the game's canvas are
## invisible to them. So in a browser AppUI shows this form instead of its own.
## It looks like the game's menu panel, hands what was typed to `submitted`,
## and is removed once sign-in succeeds, which is what tells the browser the
## password was right and may be saved.

signal submitted(email: String, password: String)

const SCRIPT := """
(() => {
    if (window.thriftLogin) return;
    const css = `
    #thrift-login { position: fixed; inset: 0; display: flex; align-items: center;
        justify-content: center; z-index: 10; padding: 20px; box-sizing: border-box;
        font: 16px/1.35 system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif; color: #28352d; }
    #thrift-login form { width: 100%; max-width: 440px; max-height: 100%; overflow: auto;
        box-sizing: border-box; background: #f6f1e6; border-radius: 18px;
        padding: 24px 28px; box-shadow: 0 0 16px rgba(0, 0, 0, .2);
        display: flex; flex-direction: column; gap: 12px; }
    #thrift-login h1 { font-size: 28px; font-weight: 400; margin: 0; }
    #thrift-login p { margin: 0; color: #96502f; min-height: 0; }
    #thrift-login p:empty { display: none; }
    #thrift-login label { display: flex; flex-direction: column; gap: 6px; }
    #thrift-login input { font: inherit; color: inherit; background: #fffdf8; border: 2px solid transparent;
        border-radius: 10px; padding: 10px 14px; outline: none; min-height: 44px; box-sizing: border-box; }
    #thrift-login input:focus { border-color: #41624e; }
    #thrift-login input::placeholder { color: #626c60; }
    #thrift-login button, #thrift-login a { font: inherit; color: #28352d; background: #e9e6da; border: 0;
        border-radius: 10px; padding: 10px 16px; min-height: 44px; box-sizing: border-box; cursor: pointer;
        text-decoration: none; text-align: center; }
    #thrift-login button:hover, #thrift-login a:hover { background: #dedfce; }
    #thrift-login button:focus-visible, #thrift-login a:focus-visible { outline: 2px solid #41624e; }
    #thrift-login button[type=submit] { background: #41624e; color: #fffdf8; }
    #thrift-login button[type=submit]:hover { background: #52775d; }
    #thrift-login button:disabled { color: #626c60; background: #eeeade; cursor: default; }
    #thrift-login .links { display: flex; gap: 12px; flex-wrap: wrap; }
    #thrift-login .links a { flex: 1; white-space: nowrap; }`;
    let root = null;
    let onSubmit = null;
    window.thriftLogin = {
        show(message, callback) {
            this.hide();
            onSubmit = callback;
            root = document.createElement('div');
            root.id = 'thrift-login';
            root.innerHTML = `<style>${css}</style>
                <form autocomplete="on" novalidate>
                    <h1>Sign in to ThriftWalk</h1>
                    <p role="alert"></p>
                    <label>Email
                        <input name="email" type="email" autocomplete="username" inputmode="email"
                            autocapitalize="none" spellcheck="false" maxlength="254"
                            placeholder="you@example.com" required>
                    </label>
                    <label>Password
                        <input name="password" type="password" autocomplete="current-password"
                            maxlength="254" placeholder="Password" required>
                    </label>
                    <button type="submit">Sign in</button>
                    <div class="links">
                        <a href="/sign-up" target="_blank" rel="noopener">Create account</a>
                        <a href="/forgot-password" target="_blank" rel="noopener">Forgot password?</a>
                    </div>
                </form>`;
            const form = root.querySelector('form');
            form.querySelector('p').textContent = message;
            form.addEventListener('submit', (event) => {
                event.preventDefault();
                if (form.elements.email.disabled) return;
                onSubmit(form.elements.email.value, form.elements.password.value);
            });
            // Keys typed in the form are not for the game underneath.
            for (const type of ['keydown', 'keyup', 'keypress'])
                root.addEventListener(type, (event) => event.stopPropagation());
            document.body.appendChild(root);
            form.elements.email.focus({ preventScroll: true });
        },
        // While a sign-in is being checked the form cannot be changed or re-sent.
        setBusy(busy) {
            if (!root) return;
            for (const element of root.querySelectorAll('input, button')) element.disabled = busy;
            root.querySelector('button[type=submit]').textContent = busy ? 'Signing in…' : 'Sign in';
        },
        // A refused sign-in: say why and let the player retype the password.
        setError(message) {
            if (!root) return;
            root.querySelector('p').textContent = message;
            if (message) {
                const password = root.querySelector('input[type=password]');
                password.value = '';
                if (!password.disabled) password.focus({ preventScroll: true });
            }
        },
        hide() {
            if (!root) return;
            root.remove();
            root = null;
            onSubmit = null;
            // Give the keyboard back to the game.
            const canvas = document.querySelector('canvas');
            if (canvas) canvas.focus({ preventScroll: true });
        },
        visible() { return root !== null; },
    };
})();
"""

var _bridge: JavaScriptObject
# Kept so the callback is not freed while the form can still call it.
var _callback: JavaScriptObject
var _shown := false


## Whether the game runs where this form works (a browser).
static func available() -> bool:
	return OS.has_feature("web")


func show(message: String) -> void:
	if _bridge == null:
		JavaScriptBridge.eval(SCRIPT, true)
		_bridge = JavaScriptBridge.get_interface("thriftLogin")
		_callback = JavaScriptBridge.create_callback(_on_submit)
	_bridge.call("show", message, _callback)
	_shown = true


func hide() -> void:
	if _shown:
		_shown = false
		_bridge.call("hide")


func is_shown() -> bool:
	return _shown


func set_busy(busy: bool) -> void:
	if _shown:
		_bridge.call("setBusy", busy)


func set_error(message: String) -> void:
	if _shown:
		_bridge.call("setError", message)


func _on_submit(args: Array) -> void:
	submitted.emit(str(args[0]), str(args[1]))
