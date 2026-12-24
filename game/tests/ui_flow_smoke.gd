extends Node
## Checks the menus against a stand-in backend (a small HTTP server run by the
## test itself): late and failed answers, the update notice, and text that
## must fit on screen. Run with THRIFT_API_URL=http://127.0.0.1:1.

var _failed := false
var _stub: Stub


## Answers the game's HTTP requests from `routes`, keyed "METHOD /path" (the
## query left out): {"status": int, "body": Dictionary, "frames": int}, where
## `frames` holds the answer back for that many frames.
class Stub:
	extends Node
	var routes: Dictionary = {}
	var seen: Array[String] = []
	var port := 0
	var _server := TCPServer.new()
	var _open: Array[Dictionary] = []

	func start() -> bool:
		for candidate: int in range(18470, 18490):
			if _server.listen(candidate, "127.0.0.1") == OK:
				port = candidate
				return true
		return false

	func _process(_delta: float) -> void:
		while _server.is_connection_available():
			_open.append({"peer": _server.take_connection(), "data": "", "reply": "", "wait": 0})
		for connection: Dictionary in _open.duplicate():
			var peer := connection.peer as StreamPeerTCP
			peer.poll()
			if (connection.reply as String).is_empty():
				var available := peer.get_available_bytes()
				if available > 0:
					var bytes := peer.get_data(available)[1] as PackedByteArray
					connection.data = (connection.data as String) + bytes.get_string_from_utf8()
				var text := connection.data as String
				if not text.contains("\r\n\r\n"):
					continue
				var line := text.get_slice("\r\n", 0)
				var key := line.get_slice(" ", 0) + " " + line.get_slice(" ", 1).get_slice("?", 0)
				seen.append(key)
				var route: Dictionary = routes.get(key, {"status": 404, "body": {}})
				var body := JSON.stringify(route.get("body", {}))
				connection.wait = route.get("frames", 0) as int
				connection.reply = (
					"HTTP/1.1 %d Stub\r\nContent-Type: application/json\r\n" % (route.status as int)
					+ (
						"Content-Length: %d\r\nConnection: close\r\n\r\n"
						% body.to_utf8_buffer().size()
					)
					+ body
				)
			elif (connection.wait as int) > 0:
				connection.wait = (connection.wait as int) - 1
			else:
				peer.put_data((connection.reply as String).to_utf8_buffer())
				peer.disconnect_from_host()
				_open.erase(connection)


func _ready() -> void:
	await get_tree().process_frame
	# Drops the sign-in check AppUI starts with, which went to the dead address.
	Api.generation += 1
	_stub = Stub.new()
	add_child(_stub)
	if not _stub.start():
		check(false, "the stand-in backend starts")
		get_tree().quit(1)
		return
	Api.base_url = "http://127.0.0.1:%d" % _stub.port
	_hold_session_checks()
	await _check_rate_limited_sign_in()
	await _check_sign_in()
	await _check_long_name()
	await _check_long_host()
	await _check_details_message()
	await _check_store_form()
	await _check_late_removal()
	await _check_stall_wait()
	await _check_hint()
	# Last: once the update notice is up it stays for the rest of the run.
	await _check_update_notice()
	print("UI_FLOW_SMOKE_PASS" if not _failed else "UI_FLOW_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("UI_FLOW_SMOKE_FAIL: " + description)


func _hold_session_checks() -> void:
	AppUI.set("_next_session_check", Time.get_ticks_msec() + 3_600_000)


func _route(key: String, status: int, body: Dictionary = {}, frames: int = 0) -> void:
	_stub.routes[key] = {"status": status, "body": body, "frames": frames}


## Waits until `done` says so; false if it takes longer than `limit` seconds.
func _until(done: Callable, limit: float = 5.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(limit * 1000.0)
	while not (done.call() as bool):
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true


func _settle() -> void:
	for frame in 5:
		await get_tree().process_frame


func _box() -> Node:
	return AppUI.get("_box") as Node


func _title() -> String:
	var header := _box().get_child(0)
	return (header.get_child(0) as Label).text


func _status() -> String:
	return (AppUI.get("_status") as Label).text


func _button(text: String) -> Button:
	for node: Node in _box().find_children("*", "Button", true, false):
		if (node as Button).text == text:
			return node as Button
	return null


func _enabled(text: String) -> bool:
	var found := _button(text)
	return found != null and not found.disabled


## Too many sign-in attempts in a row (the backend answers 429) says to wait,
## not that the connection failed.
func _check_rate_limited_sign_in() -> void:
	_route("POST /api/auth/sign-in/email", 429, {"message": "Too many requests."})
	AppUI._login_form()
	(AppUI.get("_email") as LineEdit).text = "ann@example.test"
	(AppUI.get("_password") as LineEdit).text = "secret"
	AppUI._sign_in()
	await _until(func() -> bool: return not _status().is_empty())
	check(_status().begins_with("Too many sign-in attempts"), "a 429 says to wait: " + _status())
	check(not (AppUI.get("_busy") as bool), "and the form can be sent again")
	var words := "Too many wrong passwords. Wait 15 minutes, then try again."
	var refusal := {"code": "TOO_MANY_WRONG_PASSWORDS", "message": words}
	_route("POST /api/auth/sign-in/email", 429, refusal)
	(AppUI.get("_password") as LineEdit).text = "secret"
	AppUI._sign_in()
	check(await _until(func() -> bool: return _status() == words), "a long wait says how long")


## Enter in the password field signs in, and the form stays locked until the
## session has been checked, so a second press cannot send it again.
func _check_sign_in() -> void:
	_route("POST /api/auth/sign-in/email", 200)
	_route("GET /api/market/session", 200, {"user": {"id": "user-1", "name": "Ann"}}, 30)
	_route("POST /api/market/ticket", 503, {"message": "Market closed."})
	AppUI._login_form()
	(AppUI.get("_email") as LineEdit).text = "ann@example.test"
	var password := AppUI.get("_password") as LineEdit
	password.text = "secret"
	password.text_submitted.emit(password.text)
	check(
		await _until(func() -> bool: return "GET /api/market/session" in _stub.seen),
		"Enter in the password field signs in"
	)
	check(AppUI.get("_busy") as bool, "the form stays locked while the session is checked")
	check(
		await _until(func() -> bool: return InputMode.mode == InputMode.Mode.CONNECTING),
		"a checked sign-in goes on to the mall"
	)
	await _until(func() -> bool: return _title() == "Connection interrupted")
	_hold_session_checks()


## A very long display name does not push the welcome menu off the screen.
func _check_long_name() -> void:
	var long_name := "W".repeat(120)
	_route("GET /api/market/session", 200, {"user": {"id": "user-1", "name": long_name}})
	await AppUI._check_login()
	await _settle()
	var panel := AppUI.get("_panel") as Control
	var screen := get_viewport().get_visible_rect().size
	check(_button("Continue as " + long_name) != null, "the welcome menu offers to continue")
	check(
		panel.get_global_rect().position.x >= 0.0 and panel.get_global_rect().end.x <= screen.x,
		"a long name stays inside the screen"
	)
	_hold_session_checks()


## A listing whose web address has a very long host does not stretch the item
## panel off the screen, so its Close button stays reachable.
func _check_long_host() -> void:
	_route("GET /api/market/wishlist", 200, {"saved": false})
	get_viewport().get_window().size = Vector2i(1152, 648)
	var host := "a".repeat(300) + ".example.com"
	var item := {
		"id": "p",
		"itemId": "i",
		"name": "A lamp",
		"details": "Nice",
		"storeName": "Shop",
		"externalUrl": "https://" + host + "/x",
		"imageAssetId": "",
		"scanJobId": null,
	}
	Market.placements = {"p": item}
	AppUI.show_details(item)
	check(await _until(func() -> bool: return _button("Close") != null), "the item panel opens")
	await _settle()
	var panel := AppUI.get("_panel") as Control
	var screen := get_viewport().get_visible_rect().size
	var close := _button("Close")
	check(
		close != null and Rect2(Vector2.ZERO, screen).encloses(close.get_global_rect()),
		"a long listing host keeps Close on screen"
	)
	check(panel.get_global_rect().end.x <= screen.x, "and the panel fits the screen")
	var listing: Button = null
	for found: Node in (AppUI.get("_box") as Node).find_children("*", "Button", true, false):
		if (found as Button).text.begins_with("View listing on"):
			listing = found as Button
	check(listing != null and listing.text.length() < 80, "the listing button shows a short host")
	Market.placements = {}
	InputMode.set_mode(InputMode.Mode.PLAYING)
	_hold_session_checks()


## The item panel's wishlist message is its own: it neither shows the
## inventory's message nor leaves its own behind for the inventory or the next item.
func _check_details_message() -> void:
	Market.placements = {
		"place-1": {"id": "place-1", "itemId": "item-1", "name": "Lamp"},
		"place-2": {"id": "place-2", "itemId": "item-2", "name": "Chair"}
	}
	AppUI.set("_error", "Inventory message.")
	AppUI.set("_wishlist_saved", true)
	_route("GET /api/market/wishlist", 503, {"message": "Wishlist unavailable."}, 10)
	var first := Market.placements["place-1"] as Dictionary
	AppUI.show_details(first)
	await get_tree().process_frame
	check(_status().is_empty(), "the item panel does not show the inventory's message")
	check(_button("Remove from wishlist") == null, "a new item does not show the last one as saved")
	await _until(func() -> bool: return _status() == "Wishlist unavailable.")
	check(_status() == "Wishlist unavailable.", "a failed wishlist says so")
	check(str(AppUI.get("_error")) == "Inventory message.", "the inventory keeps its own message")
	_route("GET /api/market/wishlist", 200, {"saved": false})
	var second := Market.placements["place-2"] as Dictionary
	AppUI.show_details(second)
	await _until(func() -> bool: return _enabled("Add to wishlist"))
	check(_status().is_empty(), "the next item does not show the last item's message")
	AppUI.set("_error", "")
	Market.placements = {}
	InputMode.set_mode(InputMode.Mode.PLAYING)


## A store that could not be created, answered after the inventory was opened
## again, leaves the list as it should be: nothing enabled that must not be.
func _check_store_form() -> void:
	var stores := [
		{"id": "store-1", "name": "One"},
		{"id": "store-2", "name": "Two"},
		{"id": "store-3", "name": "Three"}
	]
	_route("GET /api/market/stores", 200, {"stores": stores})
	_route("GET /api/market/inventory", 200, {"items": []})
	_route("POST /api/market/stores", 422, {"message": "Name taken."}, 40)
	InputMode.set_mode(InputMode.Mode.STORE)
	AppUI._new_store()
	_stub.seen.clear()
	AppUI._create_store("Four")
	await _until(func() -> bool: return "POST /api/market/stores" in _stub.seen)
	# The player closes the menu and opens the inventory again.
	InputMode.set_mode(InputMode.Mode.PLAYING)
	InputMode.toggle_store()
	await _until(func() -> bool: return _button("3 of 3 stores") != null)
	await _until(func() -> bool: return not (AppUI.get("_busy") as bool))
	await _until(func() -> bool: return _enabled("One"))
	check(
		_button("3 of 3 stores") != null and not _enabled("3 of 3 stores"),
		"a full store list keeps New store disabled"
	)
	check(_enabled("One"), "the stores can be chosen once nothing is pending")
	check(_status() != "Name taken.", "the old form's message is not put on the list")
	InputMode.set_mode(InputMode.Mode.PLAYING)


## A removal's answer that comes after the wait ran out is still taken, but
## does not end another action or close a form the player has open.
func _check_late_removal() -> void:
	InputMode.set_mode(InputMode.Mode.STORE)
	AppUI._new_store()
	AppUI.set("_remove_command", {"requestId": "removal-1"})
	AppUI.set("_remove_serial", 5)
	AppUI.set("_busy", true)
	AppUI._removal_timeout(5, "removal-1")
	await _settle()
	check(
		str(AppUI.get("_error")).begins_with("No answer yet. The item may still be removed"),
		"a removal with no answer says it may still happen"
	)
	check(InputMode.form_open and _enabled("Create store"), "the wait running out keeps the form")
	# Another action starts, then the removal's late answer arrives.
	AppUI.set("_busy", true)
	Server.placement_result.emit({"requestId": "removal-1", "status": 200, "data": {}})
	await _settle()
	check(AppUI.get("_busy") as bool, "a late removal answer does not end another action")
	check(InputMode.form_open and _button("Create store") != null, "nor close the open form")
	check(str(AppUI.get("_error")).is_empty(), "and it replaces the no-answer notice")
	check((AppUI.get("_remove_command") as Dictionary).is_empty(), "the removal is done")
	AppUI.set("_busy", false)
	InputMode.set_mode(InputMode.Mode.PLAYING)


## A stall claim with no answer says it may still go through, and a late
## answer is still shown.
func _check_stall_wait() -> void:
	_route("GET /api/market/stores", 200, {"stores": [{"id": "store-1", "name": "One"}]})
	Market.stalls = {}
	var panel := AppUI.get("_stall") as StallPanel
	panel.answer_seconds = 0.2
	AppUI.show_stall("stall-3")
	await _until(func() -> bool: return _button("One") != null)
	panel._claim("store-1")
	var command := (panel.get("_command") as Dictionary).duplicate()
	await _until(func() -> bool: return not (panel.get("_busy") as bool))
	check(
		_status().begins_with("No answer yet. Your claim may still go through"),
		"a claim with no answer says it may still go through: " + _status()
	)
	Server.placement_result.emit(
		{
			"requestId": command.get("requestId"),
			"status": 200,
			"data": {"stallId": "stall-3", "storeId": "store-1", "storeName": "One"}
		}
	)
	await _settle()
	check(str(Market.my_stall().get("stallId", "")) == "stall-3", "the late claim is taken")
	check(_title() == "One" and _status().is_empty(), "the panel shows the stall as the player's")
	# A late refusal for one stall, when the player has another sign open.
	Market.stalls = {}
	AppUI.show_stall("stall-4")
	await _until(func() -> bool: return _button("One") != null)
	panel._claim("store-1")
	command = (panel.get("_command") as Dictionary).duplicate()
	await _until(func() -> bool: return not (panel.get("_busy") as bool))
	AppUI.show_stall("stall-5")
	await _until(func() -> bool: return _button("One") != null)
	Server.placement_result.emit(
		{"requestId": command.get("requestId"), "status": 409, "data": {"message": "Taken."}}
	)
	await _settle()
	check(_title() == "Claim stall 5", "the sign that is open stays up")
	check(_status().is_empty(), "another stall's refusal is not shown on it")
	# The same for giving up a stall, which does not name the stall it sends.
	Market.stalls = {
		"stall-6": {"stallId": "stall-6", "storeName": "One", "mine": true, "storeId": "store-1"}
	}
	AppUI.show_stall("stall-6")
	await _until(func() -> bool: return _title() == "One")
	panel.set("_confirm", true)
	panel._release()
	command = (panel.get("_command") as Dictionary).duplicate()
	await _until(func() -> bool: return not (panel.get("_busy") as bool))
	AppUI.show_stall("stall-7")
	await _until(func() -> bool: return _title() == "Claim stall 7")
	Server.placement_result.emit(
		{"requestId": command.get("requestId"), "status": 409, "data": {"message": "Not now."}}
	)
	await _settle()
	check(_title() == "Claim stall 7", "the other sign stays up")
	check(_status().is_empty(), "a refused release is not shown on another stall's sign")
	panel.answer_seconds = 15.0
	Market.stalls = {}
	InputMode.set_mode(InputMode.Mode.PLAYING)


## A long message under the crosshair wraps and stays on screen.
func _check_hint() -> void:
	InputMode.set_mode(InputMode.Mode.PLACING)
	var hint := AppUI.get("_hint") as Label
	Market.preview_changed.emit("That spot cannot be used right now. ".repeat(8).strip_edges())
	await _settle()
	var screen := get_viewport().get_visible_rect().size
	var rect := hint.get_global_rect()
	check(hint.visible, "the hint shows while placing")
	check(
		rect.position.x >= 0.0 and rect.end.x <= screen.x and rect.end.y <= screen.y,
		"a long hint stays on screen"
	)
	InputMode.set_mode(InputMode.Mode.PLAYING)


## Once the backend says the game is out of date, that notice stays: a later
## session check, sign-in check or connection error does not replace it.
func _check_update_notice() -> void:
	var outdated := {"message": "Update ThriftWalk to keep playing."}
	_route("GET /api/market/session", 426, outdated)
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await AppUI._validate_session()
	await _settle()
	check(_title() == "Update required", "an outdated game says so: " + _title())
	check(_status().begins_with("The game was updated"), "with what to do: " + _status())
	Server.connection_error.emit("Could not connect to the market. Retry or return to login.")
	check(_title() == "Update required", "a connection error does not replace the notice")
	await AppUI._check_login()
	check(_title() == "Update required", "nor does checking the sign-in again")
	check(_button("Retry") == null, "and it offers no retry that cannot help")
	check(_status().begins_with("The game was updated"), "the notice keeps its words")
	AppUI._login_form()
	await AppUI._attempt_sign_in("ann@example.test", "secret")
	check(_title() == "Update required", "nor does signing in")
	check(_status().begins_with("The game was updated"), "the sign-in leaves the notice's words")
