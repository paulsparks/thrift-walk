class_name StallPanel
extends RefCounted
## The panel a stall's sign opens: claim the stall with one of your stores,
## give it up, or see who has it. It draws inside AppUI's menu panel.
##
## Claims go through the game server (Server.submit_placement), which checks
## the player is standing at the sign and asks the backend; the backend decides.

## How long a claim or release waits for the game server before the panel
## stops waiting (a late answer is still taken).
var answer_seconds := 15.0
var _stall_id := ""
var _stores: Array = []
var _stores_loading := false
# Whether the list above has been fetched since the sign was opened. Until it
# has, an empty list does not mean the player has no store.
var _stores_known := false
var _stores_failed := false
var _load_serial := 0
var _command: Dictionary = {}
# The stall whose sign `_command` was sent from. A release does not name it.
var _command_stall := ""
var _serial := 0
var _busy := false
var _confirm := false
var _error := ""
# How many items the store's saved layout put back when this stall was claimed.
var _restored := 0


func open(stall_id: String) -> void:
	_stall_id = stall_id
	_confirm = false
	_error = ""
	_restored = 0
	# Drop any store list still loading for a previously opened sign.
	_load_serial += 1
	_stores_loading = false
	_stores_known = false
	_stores_failed = false
	InputMode.set_mode(InputMode.Mode.STALL)
	# Fetches the store list first if the stall is free to claim.
	_render()


## Forgets everything, for sign-out or an account change.
func clear() -> void:
	_stall_id = ""
	_stores.clear()
	_load_serial += 1
	_stores_loading = false
	_stores_known = false
	_stores_failed = false
	_command.clear()
	_command_stall = ""
	_serial += 1
	_busy = false
	_confirm = false
	_error = ""
	_restored = 0


func world_refreshed() -> void:
	if _showing() and not _busy and not _stores_loading:
		_render()


## Takes the game server's answer if it is for this panel's command.
func handle_result(result: Dictionary) -> bool:
	if _command.is_empty() or result.get("requestId") != _command.get("requestId"):
		return false
	var claiming := str(_command.get("op", "")) == "claim"
	# A late answer can come once another sign is open: its refusal is not about that stall.
	var here := _command_stall == _stall_id
	_serial += 1
	_busy = false
	_command.clear()
	_command_stall = ""
	_confirm = false
	_restored = 0
	if (result.status as int) == 200:
		# An answer that came after the wait ran out replaces its notice.
		if here:
			_error = ""
		# Show the change now; the next snapshot confirms it for everyone.
		Market.set_my_stall(result.data as Dictionary if claiming else {})
		if claiming:
			_restored = (result.data as Dictionary).get("restored", 0) as int
	elif here:
		# For example, someone else claimed the stall first.
		_error = Api.message(result)
	Market.poll_world()
	if _showing():
		_render()
	return true


func _showing() -> bool:
	return InputMode.mode == InputMode.Mode.STALL and not _stall_id.is_empty()


func _number(stall_id: String) -> String:
	return stall_id.get_slice("-", 1)


func _render() -> void:
	var claim: Dictionary = Market.stalls.get(_stall_id, {})
	var mine := claim.get("mine", false) as bool
	if not claim.is_empty() and not mine:
		AppUI.open_panel("Stall " + _number(_stall_id))
		AppUI.label("%s has set up shop here." % str(claim.get("storeName", "Another store")))
		return
	if _needs_stores(claim):
		# The stall can be free without the list having been asked for: the
		# player just gave it up, or its owner left while the sign was open.
		_load_stores()
		return
	var status := AppUI.open_panel(
		str(claim.get("storeName", "Your stall")) if mine else "Claim stall " + _number(_stall_id)
	)
	status.text = _error
	if mine:
		_render_own(claim)
	else:
		_render_free()
	if _busy or _stores_loading:
		AppUI.show_loading()


## Whether the panel is about to offer the stall without knowing the player's
## stores. One failed fetch is enough: after that the player asks again.
func _needs_stores(claim: Dictionary) -> bool:
	return (
		claim.is_empty()
		and Market.my_stall().is_empty()
		and not _stores_known
		and not _stores_loading
		and not _stores_failed
	)


func _render_free() -> void:
	var own := Market.my_stall()
	if not own.is_empty():
		(
			AppUI
			. label(
				(
					"You already run stall %s (%s). Give that one up at its sign before claiming another."
					% [_number(str(own.stallId)), str(own.get("storeName", ""))]
				)
			)
		)
	elif _stores_loading:
		pass
	elif not _stores_known:
		AppUI.label("Your stores could not be loaded.")
		AppUI.button("Try again", _load_stores, null, _busy, true)
	elif _stores.is_empty():
		AppUI.label("You need a store before you can claim a stall. Create one on the website.")
		AppUI.button(
			"Create a store in browser",
			func() -> void: Api.open_browser("/my-store"),
			null,
			false,
			true
		)
		AppUI.button("Refresh", _load_stores)
	else:
		AppUI.label(
			(
				"Choose which of your stores to open here. "
				+ "Only items from that store can be displayed in this stall."
			)
		)
		for store: Dictionary in _stores:
			var store_id := str(store.id)
			var choice := AppUI.button(
				str(store.name), func() -> void: _claim(store_id), null, _busy, true
			)
			choice.clip_text = true
			choice.tooltip_text = str(store.name)


func _render_own(claim: Dictionary) -> void:
	if _confirm:
		AppUI.label(
			(
				(
					"Give up stall %s? Everything you placed in it goes back to your inventory. "
					+ "The layout is saved and returns the next time you open this store."
				)
				% _number(_stall_id)
			)
		)
		AppUI.button("Give up stall", _release, null, _busy, true)
		AppUI.button("Keep stall", func() -> void: _set_confirm(false), null, _busy)
		return
	if _restored > 0:
		AppUI.label(
			(
				"Your saved layout is back on display: %d item%s."
				% [_restored, "" if _restored == 1 else "s"]
			)
		)
	AppUI.label(
		(
			(
				"This is your stall. Open your inventory (%s) to place items from this store "
				+ "on its tables and walls.\nIt stays yours until you leave the mall, "
				+ "and its layout is saved for next time."
			)
			% ("the Bag button" if InputMode.touch else "Tab")
		)
	)
	AppUI.button(
		"Open inventory",
		func() -> void: AppUI.open_inventory(str(claim.get("storeId", ""))),
		null,
		_busy,
		true
	)
	AppUI.button("Give up stall", func() -> void: _set_confirm(true), null, _busy)


func _set_confirm(value: bool) -> void:
	_confirm = value
	_render()


func _load_stores() -> void:
	_load_serial += 1
	var serial := _load_serial
	_stores_loading = true
	_stores_failed = false
	_error = ""
	_render()
	var result := await Api.request("/api/market/stores")
	if serial != _load_serial:
		return
	_stores_loading = false
	if (result.status as int) == 200:
		_stores = ChatFilter.tidy_entries(result.data.stores as Array)
		_stores_known = true
	else:
		_stores_failed = true
		_error = Api.message(result)
	if _showing():
		_render()


func _claim(store_id: String) -> void:
	_send({"op": "claim", "requestId": Api.request_id(), "stallId": _stall_id, "storeId": store_id})


func _release() -> void:
	_send({"op": "release", "requestId": Api.request_id()})


func _send(command: Dictionary) -> void:
	if _busy:
		return
	_busy = true
	_error = ""
	_command = command
	_command_stall = _stall_id
	_serial += 1
	var serial := _serial
	_render()
	Server.submit_placement(command)
	await AppUI.get_tree().create_timer(answer_seconds).timeout
	if not _busy or serial != _serial:
		return
	# No answer yet. The request may still go through: the command is kept, so
	# a late answer is still shown (handle_result), and the world is asked now.
	_serial += 1
	_busy = false
	_error = (
		"No answer yet. %s may still go through, and this panel will show it if it does."
		% ("Your claim" if str(command.get("op", "")) == "claim" else "Giving up the stall")
	)
	Market.poll_world()
	if _showing():
		_render()
