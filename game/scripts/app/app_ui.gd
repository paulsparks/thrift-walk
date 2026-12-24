extends CanvasLayer
const WELCOME_HEIGHT := 160.0
## Screen a docked game panel takes at the side, beyond its own width.
const DOCK_MARGIN := 72.0
## Room above a docked casino panel, which it leaves clear for the token bar.
const DOCK_TOP := 56.0
var _root: Control
var _panel: PanelContainer
var _content_scroll: ScrollContainer
var _box: VBoxContainer
var _loading_overlay: Control
var _loading_serial := 0
var _menu_height := WELCOME_HEIGHT
var _wishlist_loading := false
var _status: Label
var _hint: Label
var _email: LineEdit
var _password: LineEdit
var _busy := false
var _signing_out := false
var _update_required := false
var _stores: Array = []
var _selected := ""
var _inventory: Array = []
var _inventory_generation := 0
var _store_request := ""
var _store_request_name := ""
var _details: Dictionary = {}
var _wishlist_saved := false
var _wishlist_pending := false
var _wishlist_known := false
var _detail_generation := 0
var _session_check := false
var _next_session_check := 0
# Session checks in a row that could not reach the backend.
var _session_misses := 0
var _scroll := 0
var _inventory_scroll: ScrollContainer
var _error := ""
var _detail_error := ""
var _remove_command: Dictionary = {}
var _remove_serial := 0
# Whether the wait for the removal's answer ran out (the answer is still taken).
var _remove_late := false
var _stall := StallPanel.new()
# How big the menu panel is for the casino game that is open, and whether it
# stands at the side of the screen, clear of the table being watched.
var _casino_size := Vector2(500, 520)
var _casino_docked := false
# The browser build's sign-in form (HTML, so passwords can be autofilled).
var _web_login := WebLogin.new()


func _ready() -> void:
	if Server.is_dedicated():
		return
	layer = 10
	_build_root()
	InputMode.changed.connect(_mode_changed)
	InputMode.store_requested.connect(refresh_inventory)
	Api.session_ended.connect(_expired)
	Api.account_changed.connect(_account_changed)
	Api.client_outdated.connect(_outdated)
	Server.connection_error.connect(_connection_error)
	Server.placement_result.connect(_placement_result)
	Market.refreshed.connect(_world_refreshed)
	Market.preview_changed.connect(func(message: String) -> void: _hint.text = message)
	_web_login.submitted.connect(_attempt_sign_in)
	_check_login.call_deferred()


func _build_root() -> void:
	_root = Control.new()
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root)
	var dim := ColorRect.new()
	dim.color = Color(0.06, 0.1, 0.08, 0.52)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.name = "Dim"
	_root.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(center)
	_panel = PanelContainer.new()
	_panel.custom_minimum_size = Vector2(520, 0)
	_panel.theme = MarketTheme.make()
	center.add_child(_panel)
	_box = VBoxContainer.new()
	_box.add_theme_constant_override("separation", 12)
	_content_scroll = ScrollContainer.new()
	_content_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_content_scroll.custom_minimum_size = Vector2(
		0, minf(_menu_height, get_viewport().get_visible_rect().size.y - 100)
	)
	_panel.add_child(_content_scroll)
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content_scroll.add_child(_box)
	_loading_overlay = Control.new()
	_loading_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_loading_overlay.visible = false
	_panel.add_child(_loading_overlay)
	var wash := ColorRect.new()
	wash.color = Color(0.965, 0.945, 0.902, 0.94)
	wash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	wash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_loading_overlay.add_child(wash)
	_centered_spinner(_loading_overlay)
	_hint = Label.new()
	_hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_hint.custom_minimum_size = Vector2(680, 44)
	_hint.position = Vector2(-340, -88)
	# A long message wraps, and the box grows up from its place near the bottom.
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_hint.theme = _panel.theme
	_hint.add_theme_stylebox_override("normal", MarketTheme.surface(MarketTheme.PAPER, 18, 12))
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_root.add_child(_hint)


func _centered_spinner(parent: Control) -> LoadingSpinner:
	var spinner := LoadingSpinner.new()
	parent.add_child(spinner)
	spinner.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	return spinner


func _reset(title: String, height: float = 360.0) -> void:
	_clear_loading()
	# Any menu replaces the browser sign-in form.
	_web_login.hide()
	_panel.visible = not _in_world()
	for child in _box.get_children():
		_box.remove_child(child)
		child.queue_free()
	var width := 440.0
	_menu_height = height
	if InputMode.mode == InputMode.Mode.STORE:
		width = 860.0
		_menu_height = 520.0
	elif InputMode.mode == InputMode.Mode.DETAILS:
		width = 760.0
		_menu_height = 420.0
	elif InputMode.mode == InputMode.Mode.STALL:
		width = 520.0
		_menu_height = 320.0
	elif InputMode.mode == InputMode.Mode.CASINO:
		width = _casino_size.x
		_menu_height = _casino_size.y
	if InputMode.mode == InputMode.Mode.PAUSE:
		_menu_height = 350.0
	var docked := InputMode.mode == InputMode.Mode.CASINO and _casino_docked
	var center := _panel.get_parent() as Control
	var screen := get_viewport().get_visible_rect().size
	center.anchor_left = 1.0 if docked else 0.0
	center.offset_left = -minf(width + DOCK_MARGIN, screen.x) if docked else 0.0
	center.offset_top = DOCK_TOP if docked else 0.0
	_panel.custom_minimum_size.x = minf(width, screen.x - 40)
	var room := screen.y - 100 - (DOCK_TOP if docked else 0.0)
	_content_scroll.custom_minimum_size.y = minf(_menu_height, room)
	_content_scroll.scroll_vertical = 0
	var header := HBoxContainer.new()
	_box.add_child(header)
	var heading := label(title, header)
	heading.add_theme_font_size_override("font_size", 28)
	if InputMode.mode in InputMode.PANELS:
		button("Close", func() -> void: InputMode.set_mode(InputMode.Mode.PLAYING), header)
	_status = label("")
	_status.add_theme_color_override("font_color", Color("96502f"))
	_status.visible = false


func _start_loading() -> int:
	_loading_serial += 1
	_loading_overlay.show()
	return _loading_serial


func _finish_loading(serial: int) -> void:
	if serial == _loading_serial:
		_loading_overlay.hide()


func _clear_loading() -> void:
	_loading_serial += 1
	if is_instance_valid(_loading_overlay):
		_loading_overlay.hide()


func label(text: String, parent: Node = null) -> Label:
	var node := Label.new()
	node.text = text
	node.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	(parent if parent else _box).add_child(node)
	return node


func button(
	text: String,
	action: Callable,
	parent: Node = null,
	disabled: bool = false,
	primary: bool = false
) -> Button:
	var node := Button.new()
	node.text = text
	node.disabled = disabled
	node.custom_minimum_size.y = 40
	node.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	node.pressed.connect(action)
	(parent if parent else _box).add_child(node)
	if primary:
		MarketTheme.primary(node)
	return node


func field(placeholder: String, value: String = "") -> LineEdit:
	var node := LineEdit.new()
	node.placeholder_text = placeholder
	node.text = value
	node.max_length = 254
	_box.add_child(node)
	WebPrompt.attach(node, "Done")
	return node


func _mode_changed() -> void:
	_clear_loading()
	_detail_generation += 1
	var mode := InputMode.mode
	if mode != InputMode.Mode.LOGIN:
		_web_login.hide()
	# The casino's panels leave the room bright: the wheel and reels are worth watching.
	_root.get_node("Dim").set("visible", not _in_world() and mode != InputMode.Mode.CASINO)
	_panel.visible = not _in_world()
	_hint.visible = mode == InputMode.Mode.PLACING
	if mode == InputMode.Mode.PAUSE:
		_render_pause()
	elif mode == InputMode.Mode.CONNECTING:
		_reset("Connecting")
		_start_loading()
	elif mode == InputMode.Mode.STORE:
		if _stores.is_empty():
			_reset("My Stores")
		else:
			_render_inventory()
		_start_loading()


## Whether the player is in the mall with no menu open.
func _in_world() -> bool:
	return InputMode.mode in [InputMode.Mode.PLAYING, InputMode.Mode.PLACING, InputMode.Mode.CHAT]


func _render_pause() -> void:
	_reset("Paused")
	label("The market is still live.")
	var play := InputMode.set_mode.bind(InputMode.Mode.PLAYING)
	button("Resume", play, null, false, true).grab_focus()
	button("Mute players", _render_mutes)
	var high := Graphics.high()
	button(
		"Graphics: High" if high else "Graphics: Low",
		func() -> void:
			Graphics.set_quality(Graphics.Quality.LOW if high else Graphics.Quality.HIGH)
			_render_pause()
	)
	button("Sign out", sign_out)


## The pause menu's list of players heard in chat, each with a mute switch.
## Muting only affects this player's own screen.
func _render_mutes() -> void:
	if InputMode.mode != InputMode.Mode.PAUSE:
		return
	_reset("Mute players")
	var speakers := Chat.speakers()
	if speakers.is_empty():
		label("Nobody has said anything in chat yet.")
	else:
		label("A muted player's messages are hidden on your screen only.")
	for speaker: Dictionary in speakers:
		var row := HBoxContainer.new()
		_box.add_child(row)
		label(str(speaker.name), row)
		var is_muted := speaker.muted as bool
		button(
			"Unmute" if is_muted else "Mute",
			func() -> void:
				Chat.set_muted(str(speaker.chatId), str(speaker.name), not is_muted)
				_render_mutes(),
			row
		)
	button("Back", _render_pause)


func _check_login() -> void:
	InputMode.set_mode(InputMode.Mode.LOGIN)
	_reset("ThriftWalk", WELCOME_HEIGHT)
	if Api.signout_pending:
		_status.text = "Sign-out could not be confirmed. Retry to finish signing out."
		button("Retry sign-out", sign_out)
		return
	var epoch := Api.generation
	var loading := _start_loading()
	var result := await Api.validate()
	_finish_loading(loading)
	if epoch != Api.generation or InputMode.mode != InputMode.Mode.LOGIN:
		return
	if (result.status as int) == 200:
		_reset("Welcome back", WELCOME_HEIGHT)
		var resume := button("Continue as " + str(Api.user.name), _connect_world, null, false, true)
		# A long name is cut short rather than stretching the menu off screen.
		resume.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		resume.grab_focus()
		button("Use another account", sign_out)
	elif (result.status as int) == 401:
		_login_form()
	else:
		_status.text = Api.message(result)
		button("Retry", _check_login)


func _login_form(message: String = "") -> void:
	InputMode.set_mode(InputMode.Mode.LOGIN)
	_reset("Sign in to ThriftWalk")
	if WebLogin.available():
		_panel.hide()
		_web_login.show(message)
		return
	_status.text = message
	label("Email")
	_email = field("you@example.com")
	label("Password")
	_password = field("Password")
	_password.secret = true
	_password.text_submitted.connect(func(_typed: String) -> void: _sign_in())
	button("Sign in", _sign_in, null, false, true)
	var links := HBoxContainer.new()
	_box.add_child(links)
	button("Create account", func() -> void: Api.open_browser("/sign-up"), links)
	button("Forgot password?", func() -> void: Api.open_browser("/forgot-password"), links)
	_email.grab_focus()


func _sign_in() -> void:
	_attempt_sign_in(_email.text, _password.text)


## Signs in with what was typed, in the game's own form or the browser's.
func _attempt_sign_in(email: String, password: String) -> void:
	if _busy:
		return
	if not email.contains("@") or password.is_empty():
		_login_status("Enter a valid email and your password.")
		return
	_busy = true
	_set_buttons_disabled(true)
	_login_status("")
	_web_login.set_busy(true)
	var loading := -1 if _web_login.is_shown() else _start_loading()
	var result := await Api.request(
		"/api/auth/sign-in/email", "POST", {"email": email.strip_edges(), "password": password}
	)
	var accepted := (result.status as int) == 200
	# The form stays locked until the session is checked too, so it cannot be sent twice.
	if accepted:
		result = await Api.validate()
	if is_instance_valid(_password):
		_password.text = ""
	_busy = false
	_finish_loading(loading)
	if InputMode.mode != InputMode.Mode.LOGIN:
		return
	_set_buttons_disabled(false)
	_web_login.set_busy(false)
	if accepted:
		if (result.status as int) == 200:
			# Leaving this screen removes the browser form, so the browser offers to save it.
			_connect_world()
		else:
			_login_status(Api.message(result))
	elif (result.status as int) in [400, 401, 403]:
		_login_status("Invalid email or password.")
	elif (result.status as int) == 429:
		# After many wrong passwords the wait is minutes, and the backend's own words say so.
		var wrong := str((result.data as Dictionary).get("code", "")) == "TOO_MANY_WRONG_PASSWORDS"
		var wait := "Too many sign-in attempts. Wait a few seconds, then try again."
		_login_status(Api.message(result) if wrong else wait)
	else:
		_login_status("Connection failed. Please retry signing in.")


func _login_status(message: String) -> void:
	if _web_login.is_shown():
		_web_login.set_error(message)
	elif is_instance_valid(_status):
		_status.text = message


func _set_buttons_disabled(value: bool) -> void:
	for child in _box.find_children("*", "Button", true, false):
		(child as Button).disabled = value


func _connect_world() -> void:
	Server.connect_game()


func _connection_error(message: String) -> void:
	if InputMode.mode == InputMode.Mode.LOGIN or _update_required:
		return
	Server.disconnect_game()
	Market.cancel()
	InputMode.set_mode(InputMode.Mode.CONNECTING)
	_reset("Connection interrupted")
	_status.text = message
	button("Retry", _connect_world)
	button(
		"Return to login",
		func() -> void:
			Server.disconnect_game()
			Market.clear()
			get_tree().change_scene_to_file("res://scenes/app/login.tscn")
			_check_login()
	)


func _outdated(message: String) -> void:
	_update_required = true
	Server.disconnect_game()
	Market.cancel()
	InputMode.set_mode(InputMode.Mode.CONNECTING)
	_reset("Update required")
	_status.text = message
	if OS.has_feature("web"):
		button("Reload", func() -> void: JavaScriptBridge.eval("window.location.reload()"))
	else:
		_status.text = "The game was updated. Install the latest version to keep playing."


func _account_changed() -> void:
	Server.disconnect_game()
	_clear_private()
	InputMode.set_mode(InputMode.Mode.LOGIN)
	get_tree().change_scene_to_file("res://scenes/app/login.tscn")
	_check_login.call_deferred()


func _expired() -> void:
	if InputMode.mode == InputMode.Mode.LOGIN:
		return
	Server.disconnect_game()
	Api.clear()
	_clear_private()
	get_tree().change_scene_to_file("res://scenes/app/login.tscn")
	_login_form("Your session ended. Sign in again.")


func _clear_private() -> void:
	_busy = false
	Market.clear()
	_stores.clear()
	_inventory.clear()
	_selected = ""
	_details.clear()
	_inventory_generation += 1
	_remove_command.clear()
	_remove_serial += 1
	_stall.clear()
	_store_request_name = ""
	_store_request = ""
	_error = ""


func sign_out() -> void:
	if _signing_out:
		return
	_signing_out = true
	_busy = true
	Api.signout_pending = true
	Server.disconnect_game()
	_clear_private()
	InputMode.set_mode(InputMode.Mode.LOGIN)
	_reset("Signing out")
	_start_loading()
	var result := await Api.request("/api/auth/sign-out", "POST")
	_busy = false
	_signing_out = false
	get_tree().change_scene_to_file("res://scenes/app/login.tscn")
	if (result.status as int) == 200:
		Api.signout_pending = false
		Api.clear()
		_login_form()
	else:
		_reset("Sign-out not confirmed")
		_status.text = "The server session may still be active. Retry to finish signing out."
		button("Retry sign-out", sign_out)


func refresh_inventory() -> void:
	if InputMode.mode != InputMode.Mode.STORE:
		return
	_inventory_generation += 1
	var version := _inventory_generation
	var epoch := Api.generation
	if is_instance_valid(_inventory_scroll):
		_scroll = _inventory_scroll.scroll_vertical
	_start_loading()
	_set_buttons_disabled(true)
	var result := await Api.request("/api/market/stores")
	if (
		version != _inventory_generation
		or epoch != Api.generation
		or InputMode.mode != InputMode.Mode.STORE
	):
		return
	if (result.status as int) != 200:
		_error = Api.message(result)
		_render_inventory(true)
		return
	_stores = ChatFilter.tidy_entries(result.data.stores as Array)
	if not _stores.any(func(store: Dictionary) -> bool: return str(store.id) == _selected):
		_selected = "" if _stores.is_empty() else str(_stores[0].id)
	if not _selected.is_empty():
		result = await Api.request("/api/market/inventory?storeId=" + _selected.uri_encode())
		if (
			version != _inventory_generation
			or epoch != Api.generation
			or InputMode.mode != InputMode.Mode.STORE
		):
			return
		if (result.status as int) != 200:
			_error = Api.message(result)
			_render_inventory(true)
			return
		_inventory = ChatFilter.tidy_entries(result.data.items as Array)
	_render_inventory()


func _render_inventory(stale: bool = false) -> void:
	InputMode.form_open = false
	_reset("My Stores")
	if not _error.is_empty():
		_status.text = _error
		button(
			"Dismiss message",
			func() -> void:
				_error = ""
				_render_inventory(stale)
		)
	if _stores.is_empty():
		label("Make a little corner of the market yours").add_theme_font_size_override(
			"font_size", 22
		)
		label("Create your store, add your finds, and give them a place in the neighborhood.")
		button("New store", _new_store, null, stale)
		button("Refresh", refresh_inventory)
		return
	var toolbar := HBoxContainer.new()
	_box.add_child(toolbar)
	var selector := HBoxContainer.new()
	selector.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	toolbar.add_child(selector)
	for store: Dictionary in _stores:
		var store_id := str(store.id)
		var choice := button(str(store.name), _choose_store.bind(store_id), selector, _busy)
		choice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		choice.clip_text = true
		choice.tooltip_text = str(store.name)
		if store_id == _selected:
			MarketTheme.primary(choice)
	button("Refresh", refresh_inventory, toolbar)
	var full := _stores.size() >= 3
	button("3 of 3 stores" if full else "New store", _new_store, toolbar, stale or full)
	var stall := Market.my_stall()
	var can_place := not stall.is_empty() and str(stall.get("storeId", "")) == _selected
	if stall.is_empty():
		_stall_notice("Claim a stall to display items: walk up to a stall's sign and interact.")
	elif not can_place:
		var shown := str(stall.get("storeName", "another store"))
		_stall_notice("Your stall is showing %s. Only items from that store can go there." % shown)
	var placed := (
		_inventory
		. filter(func(item: Dictionary) -> bool: return item.get("placementId") != null)
		. size()
	)
	var summary := (
		"%s · %s items · %s on display" % [Api.user.get("name", ""), _inventory.size(), placed]
	)
	if stale:
		summary += " · May be out of date"
	label(summary).add_theme_color_override("font_color", MarketTheme.MUTED)
	_inventory_scroll = ScrollContainer.new()
	_inventory_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_inventory_scroll.custom_minimum_size = Vector2(
		0, clampf(get_viewport().get_visible_rect().size.y - 340, 140, 340)
	)
	_box.add_child(_inventory_scroll)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_inventory_scroll.add_child(list)
	if _inventory.is_empty():
		label(
			"Your next great find belongs here.\nAdd an item in the browser to get started.", list
		)
	for item: Dictionary in _inventory:
		var tag := PanelContainer.new()
		var style := MarketTheme.surface(Color("fffdf8"), 16, 12)
		style.border_color = Color("ded8ca")
		style.set_border_width_all(1)
		tag.add_theme_stylebox_override("panel", style)
		list.add_child(tag)
		var row := HBoxContainer.new()
		tag.add_child(row)
		if item.get("scanJobId") != null:
			_thumbnail(str(item.scanJobId), row, false, true)
		else:
			_thumbnail(str(item.get("imageAssetId", "")), row)
		var info := VBoxContainer.new()
		info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		info.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(info)
		label(str(item.name), info).add_theme_font_size_override("font_size", 19)
		var is_placed: bool = item.get("placementId") != null
		label("On display" if is_placed else "Available to display", info).add_theme_color_override(
			"font_color", MarketTheme.MUTED
		)
		var action: Button
		if is_placed:
			action = button("Remove item", func() -> void: _remove(item), row, stale or _busy)
		elif (
			(item.get("imageAssetId") == null and item.get("scanJobId") == null)
			or item.get("externalUrl") == null
			or item.get("_image_unavailable", false)
		):
			action = button("Finish setup ↗", _open_store_page, row)
		else:
			action = button(
				"Place", func() -> void: _place(item), row, stale or not can_place, true
			)
		action.custom_minimum_size.x = 112
		action.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	var footer := HBoxContainer.new()
	_box.add_child(footer)
	label("Manage your items on the website.", footer).add_theme_color_override(
		"font_color", MarketTheme.MUTED
	)
	button("Add items in browser", _open_store_page, footer, false, true)
	_inventory_scroll.set_deferred("scroll_vertical", _scroll)


func _choose_store(store_id: String) -> void:
	_selected = store_id
	_inventory.clear()
	_scroll = 0
	refresh_inventory()


func _stall_notice(text: String) -> void:
	var notice := label(text)
	notice.add_theme_stylebox_override("normal", MarketTheme.surface(Color("e9e6da"), 14))


func _open_store_page() -> void:
	Api.open_browser("/my-store?store=" + _selected.uri_encode())


func _thumbnail(id: String, parent: Node, large: bool = false, scan: bool = false) -> void:
	var rect := TextureRect.new()
	rect.custom_minimum_size = Vector2(240, 220) if large else Vector2(84, 84)
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	parent.add_child(rect)
	var spinner := _centered_spinner(rect)
	var loaded := await Market.texture(id, not large, scan)
	if is_instance_valid(rect):
		spinner.queue_free()
		rect.texture = loaded
		if loaded == null:
			var placeholder := Label.new()
			placeholder.text = "Image unavailable" if large else "No image"
			placeholder.add_theme_font_size_override("font_size", 12)
			rect.add_child(placeholder)


func _new_store() -> void:
	InputMode.form_open = true
	_inventory_generation += 1
	_reset("New store")
	label("Store name")
	var name_field := field("Store name", str(Api.user.get("name", "My")) + "’s Store")
	name_field.max_length = 120
	button("Create store", func() -> void: _create_store(name_field.text), null, false, true)
	button("Back", refresh_inventory)
	WebPrompt.focus(name_field)


func _create_store(store_name: String) -> void:
	if _busy:
		return
	if store_name.strip_edges().is_empty():
		_status.text = "Enter a store name."
		return
	if _store_request_name != store_name:
		_store_request_name = store_name
		_store_request = Api.request_id()
	_busy = true
	_set_buttons_disabled(true)
	var loading := _start_loading()
	var version := _inventory_generation
	var result := await Api.request(
		"/api/market/stores", "POST", {"name": store_name, "requestId": _store_request}
	)
	_busy = false
	_finish_loading(loading)
	var created := (result.status as int) == 200
	if created:
		_selected = str(result.data.id)
		_store_request_name = ""
	if InputMode.mode != InputMode.Mode.STORE:
		return
	# If the inventory was opened again, update the list, but never over a new form.
	var same_form := version == _inventory_generation
	if same_form and not created:
		_set_buttons_disabled(false)
		_status.text = Api.message(result)
	elif same_form or not InputMode.form_open:
		refresh_inventory()


func _place(item: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	var loading := _start_loading()
	var epoch := Api.generation
	var checked := await Api.validate()
	if epoch != Api.generation or InputMode.mode != InputMode.Mode.STORE:
		_busy = false
		_finish_loading(loading)
		return
	if (checked.status as int) == 200:
		var available := false
		if item.get("scanJobId") != null:
			var loaded := await Market.model(str(item.scanJobId))
			available = loaded != null
			if loaded != null:
				loaded.free()
		else:
			available = await Market.texture(str(item.get("imageAssetId", "")), true) != null
		_busy = false
		_finish_loading(loading)
		if epoch != Api.generation or InputMode.mode != InputMode.Mode.STORE:
			return
		if not available:
			item["_image_unavailable"] = true
			_error = "Item media unavailable. Finish setup in browser, or Refresh to retry."
			_render_inventory()
			return
		Market.begin(item)
	else:
		_busy = false
		_finish_loading(loading)
		_error = Api.message(checked)
		_render_inventory(true)


func _remove(item: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	_remove_late = false
	_remove_serial += 1
	var serial := _remove_serial
	_set_buttons_disabled(true)
	_start_loading()
	if str(_remove_command.get("placementId", "")) != str(item.placementId):
		_remove_command = {
			"op": "remove",
			"requestId": Api.request_id(),
			"itemId": item.id,
			"placementId": item.placementId,
			"revision": item.placementRevision
		}
	Server.submit_placement(_remove_command)
	var request_id := str(_remove_command.requestId)
	await get_tree().create_timer(15).timeout
	_removal_timeout(serial, request_id)


func _removal_timeout(serial: int, request_id: String) -> void:
	if not _busy or serial != _remove_serial or _remove_command.get("requestId") != request_id:
		return
	_remove_serial += 1
	_busy = false
	# The command is kept, so a late answer is still taken (_placement_result).
	_remove_late = true
	_error = "No answer yet. The item may still be removed, and the list will show it if it is."
	if not InputMode.form_open:
		refresh_inventory()


func _placement_result(result: Dictionary) -> void:
	if _stall.handle_result(result):
		return
	if _remove_command.is_empty() or result.get("requestId") != _remove_command.get("requestId"):
		return
	_remove_serial += 1
	# A late answer replaces the notice; another action may be keeping _busy by now.
	if _remove_late:
		_error = ""
	else:
		_busy = false
	_remove_late = false
	if (result.status as int) == 200:
		_remove_command.clear()
		Market.poll_world()
	else:
		_error = Api.message(result)
	if not InputMode.form_open:
		refresh_inventory()


## Opens the panel for a stall's sign: claim it, manage it, or see who has it.
func show_stall(stall_id: String) -> void:
	_stall.open(stall_id)


## Opens a casino game's panel in the menu, which is made `size` big for it;
## `docked`, at the right of the screen, clear of the table (TableView).
func show_game(title: String, size: Vector2, panel: Control, docked: bool = false) -> void:
	_casino_size = size
	_casino_docked = docked
	InputMode.set_mode(InputMode.Mode.CASINO)
	_reset(title)
	_box.add_child(panel)
	# Closing the menu only hides it: the game's panel goes, so that it stops
	# running and can tell its game the player has left.
	InputMode.changed.connect(panel.queue_free, CONNECT_ONE_SHOT)


## Opens the inventory on one store (used by the stall panel).
func open_inventory(store_id: String) -> void:
	if not store_id.is_empty():
		_selected = store_id
	InputMode.set_mode(InputMode.Mode.STORE)
	refresh_inventory()


## Starts a fresh menu panel with this title; returns its status line.
func open_panel(title: String) -> Label:
	_reset(title)
	return _status


func show_loading() -> void:
	_start_loading()


func show_details(data: Dictionary) -> void:
	_details = data
	_detail_error = ""
	_wishlist_saved = false
	_wishlist_known = false
	_wishlist_loading = true
	_wishlist_pending = false
	InputMode.set_mode(InputMode.Mode.DETAILS)
	_render_details()
	var version := _detail_generation
	var result := await Api.request("/api/market/wishlist?itemId=" + str(data.itemId).uri_encode())
	if version != _detail_generation or InputMode.mode != InputMode.Mode.DETAILS:
		return
	_wishlist_loading = false
	if (result.status as int) == 200:
		_wishlist_saved = (result.data.saved as bool)
		_wishlist_known = true
	else:
		_detail_error = Api.message(result)
	_render_details()


func _render_details() -> void:
	_reset(str(_details.get("name", "Item unavailable")))
	if not Market.placements.has(str(_details.get("id", ""))):
		label("This item is no longer on display.")
		return
	var content := HBoxContainer.new()
	_box.add_child(content)
	if _details.get("scanJobId") != null:
		_thumbnail(str(_details.scanJobId), content, true, true)
	else:
		_thumbnail(str(_details.get("imageAssetId", "")), content, true)
	var copy := VBoxContainer.new()
	copy.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_child(copy)
	label(str(_details.get("storeName", "")), copy).add_theme_color_override(
		"font_color", MarketTheme.MUTED
	)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 180)
	copy.add_child(scroll)
	label(str(_details.get("details", "")), scroll)
	if not _detail_error.is_empty():
		_status.text = _detail_error
	var url := str(_details.get("externalUrl", ""))
	var site := url.get_slice("/", 2)
	if url.begins_with("https://") and not site.contains("@"):
		# All of a long one would stretch the menu off screen. Its end says whose site it is.
		site = site if site.length() <= 40 else "…" + site.right(40)
		button("View listing on " + site, Api.open_browser.bind(url), null, false, true)
	button(
		"Remove from wishlist" if _wishlist_saved else "Add to wishlist",
		_toggle_wishlist,
		null,
		_wishlist_pending or not _wishlist_known
	)
	if not _wishlist_known and not _wishlist_loading:
		button("Retry wishlist", func() -> void: show_details(_details))
	if _wishlist_loading or _wishlist_pending:
		_start_loading()


func _toggle_wishlist() -> void:
	if _wishlist_pending:
		return
	_wishlist_pending = true
	_render_details()
	var version := _detail_generation
	var result := await Api.request(
		"/api/market/wishlist",
		"POST",
		{"itemId": _details.itemId, "saved": not _wishlist_saved, "requestId": Api.request_id()}
	)
	if version != _detail_generation:
		return
	_wishlist_pending = false
	if (result.status as int) == 200:
		_wishlist_saved = (result.data.saved as bool)
		_detail_error = ""
	else:
		_detail_error = Api.message(result)
	_render_details()


func _world_refreshed() -> void:
	_stall.world_refreshed()
	if InputMode.mode != InputMode.Mode.DETAILS:
		return
	var next: Dictionary = Market.placements.get(str(_details.get("id", "")), {})
	if next != _details:
		if not next.is_empty():
			_details = next
		_render_details()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_IN and is_instance_valid(_root):
		_next_session_check = 0
		if InputMode.mode == InputMode.Mode.STORE and not InputMode.form_open:
			refresh_inventory()


func _process(_delta: float) -> void:
	if is_instance_valid(_content_scroll) and _panel.visible:
		_status.visible = not _status.text.is_empty()
		_content_scroll.custom_minimum_size.y = minf(
			_menu_height, get_viewport().get_visible_rect().size.y - 100
		)
	if (
		Server.is_dedicated()
		or Api.user.is_empty()
		or _session_check
		or InputMode.mode == InputMode.Mode.LOGIN
	):
		return
	if Time.get_ticks_msec() >= _next_session_check:
		_validate_session()


func _validate_session() -> void:
	_session_check = true
	_next_session_check = Time.get_ticks_msec() + 25000
	var result := await Api.validate()
	_session_check = false
	var status := result.status as int
	if status in [200, 401] or InputMode.mode == InputMode.Mode.LOGIN:
		_session_misses = 0
		return
	# The backend restarting is not a reason to leave the mall: look again soon,
	# and give up only when it stays away. The game server keeps its own watch.
	if Api.is_outage(status) and _session_misses < 2:
		_session_misses += 1
		_next_session_check = Time.get_ticks_msec() + 5000
		return
	_session_misses = 0
	_connection_error("Session validation unavailable. Reconnect to retry.")
