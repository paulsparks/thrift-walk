extends Node
## Run against the disposable integration backend; no real credentials are stored.
var _entered := false
var _connection_failure := ""
var _last_result: Dictionary = {}
var _granted := 0


# The test's modes each end the run early.
# gdlint: disable=max-returns
func _ready() -> void:
	await get_tree().process_frame
	reparent(get_tree().root)
	await get_tree().create_timer(2).timeout
	var result := await Api.request(
		"/api/auth/sign-in/email",
		"POST",
		{
			"email":
			(
				OS.get_environment("TEST_EMAIL")
				if not OS.get_environment("TEST_EMAIL").is_empty()
				else "bob@example.test"
			),
			"password": "TestPassword123!"
		}
	)
	check((result.status as int) == 200, "native sign-in")
	check(not Api.cookies.is_empty(), "native memory cookie adapter")
	result = await Api.validate()
	check((result.status as int) == 200 and not Api.user.is_empty(), "native session validation")
	check(
		get_tree().current_scene.find_children("Player_*", "", false, false).is_empty(),
		"no player before admission"
	)
	Server.entered_world.connect(func() -> void: _entered = true)
	Server.connection_error.connect(func(message: String) -> void: _connection_failure = message)
	Server.placement_result.connect(func(reply: Dictionary) -> void: _last_result = reply)
	Tokens.granted.connect(func(amount: int) -> void: _granted += amount)
	Server.connect_game()
	for i in 250:
		if _entered or not _connection_failure.is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	if OS.get_environment("TEST_DUPLICATE") == "1":
		check(
			not _entered and _connection_failure.contains("already in the market"),
			"duplicate account rejected clearly"
		)
		print("DUPLICATE_ACCOUNT_PASS")
		get_tree().quit()
		return
	check(_entered, "authenticated admission and world readiness: " + _connection_failure)
	await get_tree().create_timer(2).timeout
	if OS.get_environment("TEST_HOLD") == "1":
		print("HOLDER_READY")
		await get_tree().create_timer(15).timeout
		get_tree().quit()
		return
	if not OS.get_environment("TEST_TOKENS").is_empty():
		await _tokens(OS.get_environment("TEST_TOKENS"))
		print("TOKENS_PASS")
		get_tree().quit()
		return
	if not OS.get_environment("TEST_CASINO").is_empty():
		await _casino(OS.get_environment("TEST_CASINO"))
		get_tree().quit()
		return
	if OS.get_environment("TEST_ACCOUNT_SWITCH") == "1":
		var original_id := str(Api.user.id)
		AppUI.set("_inventory", [{"id": "stale-inventory"}])
		var switched := await Api.request(
			"/api/auth/sign-in/email",
			"POST",
			{"email": "bob@example.test", "password": "TestPassword123!"}
		)
		check((switched.status as int) == 200, "switch browser-equivalent cookie identity")
		var fresh_stores := await Api.request("/api/market/stores")
		check((fresh_stores.status as int) == 409, "changed-account inventory rejected")
		check(Server.account_id.is_empty(), "old world identity disconnected")
		check(not multiplayer.has_multiplayer_peer(), "old world connection closed")
		check((AppUI.get("_inventory") as Array).is_empty(), "old inventory cleared")
		check(InputMode.mode == InputMode.Mode.LOGIN, "account switch returns to admission")
		var current := await Api.validate()
		check(
			(current.status as int) == 200 and str(Api.user.id) != original_id,
			"new account available for reconnect"
		)
		print("ACCOUNT_SWITCH_PASS")
		get_tree().quit()
		return
	var world := get_tree().current_scene
	check(world.name == "RetroMall", "world loaded")
	var players := world.find_children("Player_*", "", false, false)
	check(not players.is_empty(), "player spawned after readiness")
	var local_player := get_viewport().get_camera_3d().get_parent() as PlayerController
	check(local_player.display_name == str(Api.user.name), "server-authenticated player name")
	await _tokens("")
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	InputMode.set_mode(InputMode.Mode.PAUSE)
	InputMode._input(escape)
	escape.pressed = false
	InputMode._input(escape)
	await get_tree().create_timer(0.5).timeout
	check(InputMode.mode == InputMode.Mode.PLAYING, "Escape resumes without reopening pause")
	var tab := InputEventKey.new()
	tab.keycode = KEY_TAB
	tab.pressed = true
	for mode: InputMode.Mode in [
		InputMode.Mode.PAUSE, InputMode.Mode.STORE, InputMode.Mode.DETAILS
	]:
		InputMode.set_mode(mode)
		InputMode.form_open = true
		InputMode._input(tab)
		check(
			InputMode.mode == InputMode.Mode.PLAYING,
			"Tab closes every game overlay, including forms"
		)
	Market.begin({"id": "preview-regression"})
	var preview_material := Market.get("_preview_material") as StandardMaterial3D
	for i in 50:
		Market._update_preview()
	check(
		(Market.get("_preview_material") as StandardMaterial3D) == preview_material,
		"preview reuses its material"
	)
	InputMode._input(tab)
	check(InputMode.mode == InputMode.Mode.PLAYING, "Tab cancels preview and closes UI")
	var view := local_player.get("_view") as PlayerView
	for next_mode: InputMode.Mode in [InputMode.Mode.PLAYING, InputMode.Mode.PLACING]:
		InputMode.set_mode(InputMode.Mode.PAUSE)
		var yaw := view.get_yaw()
		var pitch := view.get_pitch()
		InputMode.set_mode(next_mode)
		var warp := InputEventMouseMotion.new()
		warp.relative = Vector2(600, -300)
		local_player._unhandled_input(warp)
		check(view.get_yaw() == yaw and view.get_pitch() == pitch, "capture preserves look")
		for frame in 4:
			await get_tree().process_frame
		var motion := InputEventMouseMotion.new()
		motion.relative = Vector2(2, 1)
		local_player._unhandled_input(motion)
		local_player._unhandled_input(motion)
		if DisplayServer.get_name() != "headless":
			check(view.get_yaw() != yaw, "normal mouse look resumes")
	print("CAPTURE_CAMERA_PASS")
	print("INPUT_PREVIEW_NAMEPLATE_PASS")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	if OS.get_environment("TEST_CHAT_LISTEN") == "1":
		await _chat_listen()
		return
	await _chat()
	InputMode.set_mode(InputMode.Mode.STORE)
	check(not InputMode.gameplay(), "overlay suppresses gameplay")
	var inventory := await Api.request("/api/market/stores")
	check((inventory.status as int) == 200, "native inventory authorization")
	if OS.get_environment("TEST_OBSERVER") == "1":
		var saw_frame := false
		for i in 300:
			if not Market.placements.is_empty():
				saw_frame = true
			if saw_frame and Market.placements.is_empty():
				print("OBSERVER_SYNC_PASS")
				get_tree().quit()
				return
			await get_tree().create_timer(0.1).timeout
		check(false, "observer received committed addition and removal")
		return
	var item_id := OS.get_environment("TEST_ITEM_ID")
	var ui_item: Dictionary = {}
	if OS.get_environment("TEST_UI_PLACE") == "1":
		var stores: Array = inventory.data.stores
		check(not stores.is_empty(), "placement fixture has a store")
		var items := await Api.request("/api/market/inventory?storeId=" + str(stores[0].id))
		check(
			(items.status as int) == 200 and not (items.data.items as Array).is_empty(),
			"placement inventory"
		)
		ui_item = items.data.items[0]
		item_id = str(ui_item.id)
	if not item_id.is_empty():
		var store_id := await _store_of(item_id, inventory.data.stores as Array)
		check(not store_id.is_empty(), "placement fixture belongs to one of the player's stores")
		var stall := await _claim_stall(local_player, store_id, inventory.data.stores as Array)
		await _clear_restored(item_id)
		var command := {
			"op": "place",
			"itemId": item_id,
			"requestId": Api.request_id(),
			# Local to the stall's back wall: 0.5 m above its center, on the front face.
			"x": 0.0,
			"y": 0.5,
			"z": 0.06,
			"surfaceId": stall.stall_id + "-wall-back"
		}
		if not ui_item.is_empty():
			# Items of the stall's store can be placed once the stall is claimed.
			AppUI.open_inventory(store_id)
			check(await _menu_button("Place") != null, "inventory offers the stall's items")
			await AppUI._place(ui_item)
			check(InputMode.mode == InputMode.Mode.PLACING, "inventory action starts preview")
			Market.set(
				"_position", Vector3(command.x as float, command.y as float, command.z as float)
			)
			Market.set("_surface_id", command.surfaceId)
			Market.set("_valid", true)
			var click := InputEventMouseButton.new()
			click.button_index = MOUSE_BUTTON_LEFT
			click.pressed = true
			Market._unhandled_input(click)
			command = (Market.get("_last_command") as Dictionary).duplicate(true)
			check(str(command.get("itemId", "")) == item_id, "preview preserves inventory item ID")
		else:
			Server.submit_placement(command)
		for i in 150:
			if not _last_result.is_empty():
				break
			await get_tree().create_timer(0.1).timeout
		check(
			(_last_result.get("status", 0) as int) == 200,
			"authoritative placement: " + Api.message(_last_result)
		)
		var placement: Dictionary = _last_result.data
		_last_result = {}
		Server.submit_placement(command)
		for i in 150:
			if not _last_result.is_empty():
				break
			await get_tree().create_timer(0.1).timeout
		check((_last_result.get("status", 0) as int) == 200, "idempotent placement retry")
		await Market.poll_world()
		check(Market.placements.has(str(placement.id)), "committed frame snapshot")
		if OS.get_environment("TEST_KEEP_STALL") == "1":
			# Leave without releasing: the server frees the stall after its grace period.
			print("STALL_KEPT ", stall.stall_id)
			get_tree().quit()
			return
		await get_tree().create_timer(3).timeout
		_last_result = {}
		Server.submit_placement(
			{
				"op": "remove",
				"itemId": item_id,
				"requestId": Api.request_id(),
				"placementId": placement.id,
				"revision": placement.revision
			}
		)
		for i in 150:
			if not _last_result.is_empty():
				break
			await get_tree().create_timer(0.1).timeout
		check((_last_result.get("status", 0) as int) == 200, "authoritative removal")
		await _release_stall(command, store_id)
		await _reclaim_restores(local_player, stall, command, inventory.data.stores as Array)
	result = await Api.request("/api/auth/sign-out", "POST")
	check((result.status as int) == 200, "native sign-out")
	Server.disconnect_game()
	result = await Api.validate()
	check((result.status as int) == 401, "revoked session rejected: %s" % result)
	print("NATIVE_SMOKE_PASS")
	get_tree().quit()


## The store an inventory item belongs to; a stall only takes items from the
## store it was claimed for.
func _store_of(item_id: String, stores: Array) -> String:
	for store: Dictionary in stores:
		if not _inventory_item(await _items(str(store.id)), item_id).is_empty():
			return str(store.id)
	return ""


func _items(store_id: String) -> Array:
	var result := await Api.request("/api/market/inventory?storeId=" + store_id)
	check((result.status as int) == 200, "inventory of store " + store_id)
	return result.data.items as Array


func _inventory_item(items: Array, item_id: String) -> Dictionary:
	for item: Dictionary in items:
		if str(item.id) == item_id:
			return item
	return {}


func _reply(command: Dictionary) -> Dictionary:
	_last_result = {}
	Server.submit_placement(command)
	for i in 150:
		if not _last_result.is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	var reply := _last_result
	_last_result = {}
	return reply


func _status(result: Dictionary) -> int:
	return result.get("status", 0) as int


## Walks from the lobby to a stall, claims it at the entrance, then steps
## inside to where the back wall is in reach.
func _claim_stall(player: PlayerController, store_id: String, stores: Array) -> Stall:
	var stall: Stall = null
	var own := str(Market.my_stall().get("stallId", ""))
	for node: Node in get_tree().get_nodes_in_group("stall"):
		var candidate := node as Stall
		var free := (
			candidate.claim().is_empty() and (stall == null or candidate.number < stall.number)
		)
		if candidate.stall_id == own or (own.is_empty() and free):
			stall = candidate
	check(stall != null, "a stall is free")
	var claim := {
		"op": "claim", "requestId": Api.request_id(), "stallId": stall.stall_id, "storeId": store_id
	}
	check(_status(await _reply(claim)) != 200, "a stall cannot be claimed from the lobby")
	var entrance := stall.global_transform * Vector3(0, 0, 2.5)
	var side := signf(entrance.x)
	# Around the fountain, through the concourse opening, along the stall's side.
	for point: Vector3 in [
		Vector3(side * 3.55, 0, 7.0),
		Vector3(side * 3.55, 0, -6.0),
		Vector3(entrance.x, 0, -8.5),
		entrance
	]:
		check(await _walk_to(player, point), "walk to %s" % point)
	if own.is_empty():
		# The way a player does it: use the sign, then pick a store in the panel.
		stall.sign_body.emit_signal("triggered")
		check(InputMode.mode == InputMode.Mode.STALL, "the sign opens the stall panel")
		var store_name := ""
		for store: Dictionary in stores:
			if str(store.id) == store_id:
				store_name = str(store.name)
		var choice := await _menu_button(store_name)
		check(choice != null, "stall panel offers the player's stores")
		choice.pressed.emit()
	for i in 100:
		if not Market.my_stall().is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	_last_result = {}
	check(not Market.my_stall().is_empty(), "stall claimed: " + _menu_status())
	check(await _menu_button("Give up stall") != null, "panel switches to the player's stall")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	claim.requestId = Api.request_id()
	check(_status(await _reply(claim)) == 200, "claiming the same stall again is harmless")
	check(str(Market.my_stall().get("stallId", "")) == stall.stall_id, "claim reaches the client")
	check(str(Market.my_stall().get("storeId", "")) == store_id, "client knows its stall's store")
	check((stall.get_node("Sign/Status") as Label3D).text == "Your stall", "sign shows the claim")
	# Showing a different store means giving the stall up first.
	for store: Dictionary in stores:
		if str(store.id) != store_id:
			claim = claim.merged({"requestId": Api.request_id(), "storeId": store.id}, true)
			check(_status(await _reply(claim)) == 409, "a held stall keeps its store")
			break
	check(await _walk_to(player, stall.global_transform * Vector3(0, 0, -3.7)), "walk into stall")
	return stall


## Drives the local player with the same input frames the keyboard produces.
## The player ends up facing the way it walked.
func _walk_to(player: PlayerController, target: Vector3) -> bool:
	player.set_physics_process(false)
	var reached := false
	for tick in 1200:
		await get_tree().physics_frame
		var offset := target - player.global_position
		offset.y = 0
		if offset.length() < 0.15:
			reached = true
			break
		var frame := PlayerInputFrame.new()
		frame.move = Vector2(0, -1)
		frame.sprint = offset.length() > 2.0
		frame.yaw = atan2(-offset.x, -offset.z)
		frame.delta = 1.0 / Engine.physics_ticks_per_second
		player._submit_and_predict(frame)
	player.set_physics_process(true)
	# Let the server catch up before it is asked to judge the player's position.
	await get_tree().create_timer(0.5).timeout
	return reached


## A button in the open menu panel, once it has been drawn.
func _menu_button(text: String) -> Button:
	for i in 100:
		for node: Node in (AppUI.get("_box") as Node).find_children("*", "Button", true, false):
			var button := node as Button
			if button.text == text and not button.disabled and not button.is_queued_for_deletion():
				return button
		await get_tree().create_timer(0.1).timeout
	return null


func _menu_status() -> String:
	return (AppUI.get("_status") as Label).text


## Giving up a stall sends the items in it back to the inventory.
func _release_stall(command: Dictionary, store_id: String) -> void:
	var item_id := str(command.itemId)
	command.requestId = Api.request_id()
	var placed := await _reply(command)
	check(_status(placed) == 200, "place again: " + Api.message(placed))
	check(
		_inventory_item(await _items(store_id), item_id).get("placementId") != null,
		"inventory shows the item as placed"
	)
	AppUI.show_stall(str(Market.my_stall().stallId))
	var give_up := await _menu_button("Give up stall")
	check(give_up != null, "own stall can be given up at its sign")
	give_up.pressed.emit()
	check(not Market.my_stall().is_empty(), "giving up a stall asks first")
	(await _menu_button("Give up stall")).pressed.emit()
	for i in 100:
		if Market.my_stall().is_empty() and not Market.placements.has(str(placed.data.id)):
			break
		await get_tree().create_timer(0.1).timeout
	_last_result = {}
	check(Market.my_stall().is_empty(), "stall released: " + _menu_status())
	InputMode.set_mode(InputMode.Mode.PLAYING)
	check(not Market.placements.has(str(placed.data.id)), "released stall is emptied")
	check(
		_inventory_item(await _items(store_id), item_id).get("placementId", "") == null,
		"item is back in the inventory"
	)
	command.requestId = Api.request_id()
	check(_status(await _reply(command)) != 200, "nothing can be placed without a stall")


## Claiming a stall again for the same store puts its saved layout back.
func _reclaim_restores(
	player: PlayerController, stall: Stall, command: Dictionary, stores: Array
) -> void:
	var item_id := str(command.itemId)
	var store_id := await _store_of(item_id, stores)
	check(await _walk_to(player, stall.global_transform * Vector3(0, 0, 2.5)), "walk to the sign")
	stall.sign_body.emit_signal("triggered")
	for store: Dictionary in stores:
		if str(store.id) == store_id:
			(await _menu_button(str(store.name))).pressed.emit()
	for i in 100:
		if not Market.my_stall().is_empty() and not _placement_of(item_id).is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	_last_result = {}
	var restored := _placement_of(item_id)
	check(not restored.is_empty(), "saved layout is put back on claiming: " + _menu_status())
	check(
		(
			str(restored.surfaceId) == str(command.surfaceId)
			and is_equal_approx(restored.x as float, command.x as float)
			and is_equal_approx(restored.y as float, command.y as float)
		),
		"restored item is where it was"
	)
	var said := false
	for node: Node in (AppUI.get("_box") as Node).find_children("*", "Label", true, false):
		said = said or (node as Label).text.begins_with("Your saved layout is back on display: 1 ")
	check(said, "the stall panel says the layout was restored")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	check(
		_inventory_item(await _items(store_id), item_id).get("placementId") != null,
		"inventory shows the restored item as placed"
	)
	# Leave an empty layout behind, so the next run starts with a bare stall.
	await _clear_restored(item_id)
	check(_status(await _reply({"op": "release", "requestId": Api.request_id()})) == 200, "release")
	for i in 100:
		if Market.my_stall().is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	check(Market.my_stall().is_empty(), "stall released after the layout check")
	print("LAYOUT_RESTORE_PASS")


## The world's placement of an item, or {} if it is not on display.
func _placement_of(item_id: String) -> Dictionary:
	for placement: Dictionary in Market.placements.values():
		if str(placement.get("itemId", "")) == item_id:
			return placement
	return {}


## Takes the test item down if the store's saved layout put it on display
## (after a run that left the stall without clearing it).
func _clear_restored(item_id: String) -> void:
	await Market.poll_world()
	var restored := _placement_of(item_id)
	if restored.is_empty():
		return
	var removal := {
		"op": "remove",
		"itemId": item_id,
		"requestId": Api.request_id(),
		"placementId": restored.id,
		"revision": restored.revision
	}
	check(_status(await _reply(removal)) == 200, "restored item can be taken down")
	await Market.poll_world()
	print("LAYOUT_RESTORED_ITEM_CLEARED")


## Lines of chat heard so far that match `text`, said by this player or not.
func _heard(text: String, mine: bool) -> Array:
	return Chat.messages.filter(
		func(entry: Dictionary) -> bool:
			return str(entry.text) == text and (entry.mine as bool) == mine
	)


func _wait_heard(text: String, mine: bool, seconds: float = 10.0) -> bool:
	for i in int(seconds * 10.0):
		if not _heard(text, mine).is_empty():
			return true
		await get_tree().create_timer(0.1).timeout
	return false


## Chat goes through the game server: it comes back cleaned and filtered, and
## too many messages at once are refused.
## The game server says what the player holds once they are in the mall.
## `expect` is "grant" when this is the account's first join of the day (in US
## Eastern time) and "held" when it has already had today's tokens.
func _tokens(expect: String) -> void:
	for i in 100:
		if Tokens.balance != Tokens.UNKNOWN:
			break
		await get_tree().create_timer(0.1).timeout
	check(Tokens.balance != Tokens.UNKNOWN, "the game server reports the player's tokens")
	check(Tokens.lifetime_earned >= 10, "everyone in the mall has had a daily grant")
	var hud := Tokens.get("_hud") as TokenHud
	var count := hud.get("_count") as Label
	check(
		hud.visible and count.text == TokenHud.amount_text(Tokens.balance),
		"the token counter is on screen"
	)
	if expect == "grant":
		check(_granted == 10 and Tokens.balance >= 10, "today's 10 tokens arrived on joining")
		check((hud.get("_notice") as Control).visible, "with a notice")
	elif expect == "held":
		check(_granted == 0, "joining again the same day grants nothing more")
		check(not (hud.get("_notice") as Control).visible, "and shows no notice")
	print(
		(
			"TOKENS balance=%d lifetime=%d granted=%d"
			% [Tokens.balance, Tokens.lifetime_earned, _granted]
		)
	)


## Plays in the casino as a player would: walks in through the lobby doors,
## spins a slot machine and bets at the roulette table through their panels.
## `mode` is "play" (a spin and a whole round of roulette, then back out to
## the lobby) or "bet" (bets on red and on black, then leaves at once, with
## the round still to be played: the test's script checks what became of it).
func _casino(mode: String) -> void:
	for i in 100:
		if Tokens.balance != Tokens.UNKNOWN:
			break
		await get_tree().create_timer(0.1).timeout
	check(Tokens.balance >= 5, "the player has tokens to play with: %d" % Tokens.balance)
	var player := get_viewport().get_camera_3d().get_parent() as PlayerController
	var slot_replies: Array[Dictionary] = []
	var bet_replies: Array[Dictionary] = []
	var outcomes: Array[Dictionary] = []
	Casino.slot_answered.connect(func(reply: Dictionary) -> void: slot_replies.append(reply))
	Casino.roulette_answered.connect(func(reply: Dictionary) -> void: bet_replies.append(reply))
	Casino.roulette_settled.connect(func(outcome: Dictionary) -> void: outcomes.append(outcome))
	var started := Tokens.balance
	# From the lobby the casino's games are out of reach.
	Casino.spin(1, 1)
	Casino.bet(Roulette.Spot.RED, 1)
	check(
		await _answers(func() -> bool: return slot_replies.size() == 1 and bet_replies.size() == 1),
		"requests from the lobby are answered"
	)
	check(
		(
			not (slot_replies[0].ok as bool)
			and str(slot_replies[0].message).contains("Walk up")
			and not (bet_replies[0].ok as bool)
			and str(bet_replies[0].message).contains("Walk up")
		),
		"nobody plays from the lobby"
	)
	check(Tokens.balance == started, "and it costs nothing to try")
	# In through the entrance doors.
	check(await _walk_to(player, Vector3(0, 0, 9.0)), "the player walks to the entrance doors")
	check(await _walk_to(player, Vector3(0, 0, 12.5)), "and through them into the casino")
	if mode == "play":
		await _casino_slots(player, slot_replies)
	var table := get_tree().get_first_node_in_group("roulette_table") as RouletteTable
	# Side by side at the table, so that two of these can play at once.
	var place := Vector3(1.5 if mode == "bet" else -0.6, 0, 15.3)
	check(await _walk_to(player, place), "the player walks up to the roulette table")
	table.get_node("Body").emit_signal("triggered")
	await get_tree().process_frame
	await get_tree().process_frame
	var panels := AppUI.find_children("*", "RoulettePanel", true, false)
	check(panels.size() == 1, "using the table opens its panel")
	var panel := panels[0] as RoulettePanel
	var spots: Array = panel.get("_spots")
	var chips: Dictionary = panel.get("_chips")
	check(
		Casino.phase == Casino.Phase.OPEN or Casino.phase == Casino.Phase.BETTING,
		"the table is taking bets"
	)
	var before := Tokens.balance
	var round_was := Casino.round_number
	# Red and black, 2 tokens each, with the 2 chip: one of them wins unless
	# the ball lands on zero.
	bet_replies.clear()
	(chips[2] as Button).pressed.emit()
	(spots[Roulette.Spot.RED] as Button).pressed.emit()
	(spots[Roulette.Spot.BLACK] as Button).pressed.emit()
	check(await _answers(func() -> bool: return bet_replies.size() == 2), "both bets are answered")
	check((bet_replies[0].ok as bool) and (bet_replies[1].ok as bool), "and taken")
	check(
		Casino.mine[Roulette.Spot.RED] == 2 and Casino.mine[Roulette.Spot.BLACK] == 2,
		"the player's chips are on the table"
	)
	check(
		Casino.table[Roulette.Spot.RED] >= 2 and Casino.table[Roulette.Spot.BLACK] >= 2,
		"for everyone to see"
	)
	check(await _answers(func() -> bool: return Tokens.balance == before - 4), "4 tokens are taken")
	check(Casino.phase == Casino.Phase.BETTING, "the countdown is running")
	check(
		Casino.phase_left() > 0 and Casino.phase_left() <= 25000,
		"with at most 25 seconds to go: %d ms" % Casino.phase_left()
	)
	if mode == "bet":
		# Leaves with the round still open.
		print("CASINO_BET_PLACED balance=%d round=%d" % [Tokens.balance, Casino.round_number])
		return
	# What the server refuses. (Sent directly: the panel would not offer these.)
	bet_replies.clear()
	Casino.bet(Roulette.Spot.RED, 9)
	Casino.bet(49, 1)
	Casino.bet(17, 0)
	Casino.bet(17, 11)
	Casino._roulette_bet.rpc_id(1, "17", 2.5)
	Casino._roulette_bet.rpc_id(1)
	check(await _answers(func() -> bool: return bet_replies.size() == 6), "bad bets are answered")
	check(
		bet_replies.all(func(reply: Dictionary) -> bool: return not (reply.ok as bool)),
		"and every one is refused"
	)
	check(
		str(bet_replies[0].message).contains("At most 10"),
		"10 tokens at most on a spot: %s" % str(bet_replies[0].message)
	)
	await get_tree().create_timer(1.0).timeout
	check(Tokens.balance == before - 4, "refused bets take nothing")
	# No more bets, the wheel, the result.
	check(
		await _answers(func() -> bool: return Casino.phase == Casino.Phase.CLOSED, 30.0),
		"the betting window closes"
	)
	bet_replies.clear()
	Casino.bet(Roulette.Spot.RED, 1)
	check(await _answers(func() -> bool: return bet_replies.size() == 1), "a late bet is answered")
	check(
		not (bet_replies[0].ok as bool) and str(bet_replies[0].message).contains("No more bets"),
		"no bets after the window closes"
	)
	check(
		await _answers(func() -> bool: return Casino.phase == Casino.Phase.SPINNING, 10.0),
		"the wheel spins"
	)
	check(Casino.number >= 0 and Casino.number <= 36, "the ball has somewhere to land")
	check(outcomes.is_empty() and Tokens.balance == before - 4, "nothing is paid while it spins")
	check(await _answers(func() -> bool: return outcomes.size() == 1, 15.0), "the result arrives")
	check(Casino.phase == Casino.Phase.RESULT, "when the ball lands")
	var result := outcomes[0].number as int
	check(result == Casino.number, "it is the number on the board")
	var due := 0 if result == 0 else 4
	check(
		(outcomes[0].staked as int) == 4 and (outcomes[0].payout as int) == due,
		"red and black: %d back on %s" % [due, Roulette.describe(result)]
	)
	check(
		await _answers(func() -> bool: return Tokens.balance == before - 4 + due),
		"the winnings are paid: %d, was %d" % [Tokens.balance, before]
	)
	check(
		await _answers(func() -> bool: return Casino.phase == Casino.Phase.OPEN, 10.0),
		"the next round opens"
	)
	check(Casino.round_number == round_was + 1 and Casino.my_stake() == 0, "with a clear table")
	check(Casino.history[Casino.history.size() - 1] == result, "the result is in the history")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	# And back out to the mall.
	check(await _walk_to(player, Vector3(0, 0, 12.5)), "the player walks back to the doors")
	check(await _walk_to(player, Vector3(0, 0, 7.5)), "and out into the lobby")
	print("CASINO_PASS balance=%d started=%d result=%d" % [Tokens.balance, started, result])


## One spin of slot machine 1, through its panel.
func _casino_slots(player: PlayerController, replies: Array[Dictionary]) -> void:
	var machine: SlotMachine = null
	for node: Node in get_tree().get_nodes_in_group("slot_machine"):
		if (node as SlotMachine).number == 1:
			machine = node as SlotMachine
	check(machine != null, "the casino has a slot machine 1")
	var stand := machine.global_transform * Vector3(0, 0, 1.6)
	check(await _walk_to(player, Vector3(stand.x, 0, stand.z)), "the player walks up to it")
	machine.get_node("Body").emit_signal("triggered")
	var spin := await _menu_button("Spin for 1 token")
	check(spin != null, "using the machine opens its panel")
	var before := Tokens.balance
	replies.clear()
	spin.pressed.emit()
	check(await _answers(func() -> bool: return replies.size() == 1), "the spin is answered")
	check(replies[0].ok as bool, "and taken: %s" % str(replies[0].get("message", "")))
	var stops: PackedInt32Array = replies[0].stops
	var payout := replies[0].payout as int
	check(Slots.valid(stops), "the reels stop where reels can stop")
	check(payout == Slots.payout(stops, 1), "and pay what the paytable says")
	# A second spin while the reels turn is refused by the server.
	Casino.spin(1, 1)
	check(await _answers(func() -> bool: return replies.size() == 2), "a second spin is answered")
	check(not (replies[1].ok as bool), "and refused while the reels turn")
	check(
		await _answers(func() -> bool: return Tokens.balance == before - 1 + payout, 10.0),
		"the balance is the bet less, the win more: %d, was %d" % [Tokens.balance, before]
	)
	# What the server refuses. (Sent directly: the panel would not offer these.)
	await get_tree().create_timer(3.0).timeout
	replies.clear()
	Casino.spin(1, 3)
	Casino.spin(1, 0)
	Casino.spin(1, -5)
	Casino.spin(99, 1)
	Casino._slot_spin.rpc_id(1, 1.5, "1")
	Casino._slot_spin.rpc_id(1)
	check(await _answers(func() -> bool: return replies.size() == 6), "bad spins are answered")
	check(
		replies.all(func(reply: Dictionary) -> bool: return not (reply.ok as bool)),
		"and every one is refused"
	)
	await get_tree().create_timer(1.0).timeout
	check(Tokens.balance == before - 1 + payout, "refused spins take nothing")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	print("CASINO_SLOT stops=%s payout=%d" % [str(stops), payout])


## Waits until `done` says so; false if it takes longer than `seconds`.
func _answers(done: Callable, seconds: float = 8.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not (done.call() as bool):
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().create_timer(0.05).timeout
	return true


func _chat() -> void:
	var greeting := "hello from %s" % str(Api.user.name)
	Chat.open_input()
	check(InputMode.mode == InputMode.Mode.CHAT, "chat opens while playing")
	var field := (Chat.get("_hud") as ChatHud).get("_field") as LineEdit
	field.text = "  " + greeting + "  "
	field.text_submitted.emit(field.text)
	check(InputMode.mode == InputMode.Mode.PLAYING, "sending a message returns to play")
	check(await _wait_heard(greeting, true), "own message comes back from the server")
	var line: Dictionary = _heard(greeting, true)[0]
	check(str(line.name) == str(Api.user.name), "message carries the account's name")
	check(str(line.chatId).length() == 16, "message carries a mute code")
	Chat.send("well shit, [b]nice[/b] stall")
	check(await _wait_heard("well ****, [b]nice[/b] stall", true), "server masks blocked words")
	Chat.send("x".repeat(500))
	check(await _wait_heard("x".repeat(Chat.MAX_LENGTH), true), "server cuts long messages")
	if OS.get_environment("TEST_CHAT_PARTNER") == "1":
		check(await _wait_heard("heard you", false, 60.0), "another player's reply arrives")
		print("CHAT_PARTNER_PASS")
	for index in Chat.BURST + 3:
		Chat.send("flood %d" % index)
	check(await _wait_heard(Chat.TOO_FAST, false), "flooding is refused with a notice")
	check(_heard("flood %d" % (Chat.BURST + 2), true).is_empty(), "refused messages are not sent")
	print("CHAT_PASS")


## Run as a second player: waits for the first one to speak, then answers.
func _chat_listen() -> void:
	var heard: Dictionary = {}
	for i in 600:
		for entry in Chat.messages:
			if not (entry.mine as bool) and str(entry.text).begins_with("hello from "):
				heard = entry
		if not heard.is_empty():
			break
		await get_tree().create_timer(0.1).timeout
	check(not heard.is_empty(), "another player's message arrives")
	var bubble := false
	for node: Node in get_tree().current_scene.find_children("Player_*", "", false, false):
		var speech := (node as PlayerController).get("_speech") as Label3D
		bubble = bubble or (speech.visible and speech.text == str(heard.text))
	check(bubble, "the speaker has a speech bubble")
	Chat.send("heard you")
	check(await _wait_heard("heard you", true), "reply is sent")
	# Muting hides what they said and anything they say next.
	Chat.set_muted(str(heard.chatId), str(heard.name), true)
	check(_heard(str(heard.text), false).is_empty(), "muting hides earlier messages")
	var before := Chat.messages.size()
	await get_tree().create_timer(8).timeout
	check(
		Chat.messages.slice(before).all(func(entry: Dictionary) -> bool: return entry.mine as bool),
		"a muted player is not heard"
	)
	print("CHAT_LISTEN_PASS")
	get_tree().quit()


func check(condition: bool, description: String) -> void:
	if not condition:
		push_error("NATIVE_SMOKE_FAIL: " + description)
		get_tree().quit(1)
		assert(condition, description)
