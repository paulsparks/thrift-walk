extends Node
## No backend needed: checks chat message cleaning, the word filter, the rate
## limit, the chat box and the mute list.
var _failed := false
var _added: Array[Dictionary] = []


func _ready() -> void:
	await get_tree().process_frame
	_check_cleaning()
	_check_filter()
	_check_allowance()
	_check_speaker()
	await _check_box()
	_check_mutes()
	print("CHAT_SMOKE_PASS" if not _failed else "CHAT_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func _check_cleaning() -> void:
	check(ChatFilter.clean("  hello   there \n", 200) == "hello there", "spaces are tidied")
	check(ChatFilter.clean("one\ntwo\tthree\r\nfour", 200) == "one two three four", "one line")
	var hidden := "a" + char(0x200b) + "b" + char(0x202e) + "c" + char(0xfeff) + "d"
	check(ChatFilter.clean(hidden, 200) == "abcd", "invisible characters go")
	check(ChatFilter.clean(" \n\t ", 200).is_empty(), "blank messages are empty")
	check(ChatFilter.clean("x".repeat(500), 200).length() == 200, "long messages are cut")
	check(ChatFilter.clean("héllo 你好 🙂", 200) == "héllo 你好 🙂", "other alphabets survive")
	check(ChatFilter.clean("ab   cd", 4) == "ab c", "cut after tidying")


func _check_filter() -> void:
	check(ChatFilter.mask("nice shirt, how much?") == "nice shirt, how much?", "clean text kept")
	check(ChatFilter.mask("this is shit") == "this is ****", "blocked word masked")
	check(ChatFilter.mask("SHIT! Fucking hell") == "****! ******* hell", "case and endings")
	check(ChatFilter.mask("sh1t and fuuuuck") == "**** and *******", "digits and stretching")
	check(ChatFilter.mask("b1tches") == "*******", "plural with a digit")
	# Whole words only: these merely contain a blocked word.
	for innocent: String in ["Scunthorpe", "class", "shitake", "assassin", "cockpit", "spice"]:
		check(ChatFilter.mask(innocent) == innocent, innocent + " is left alone")
	# Ordinary words that a blocked word plus an ending spells.
	var stall_talk := "Selling spicy noodles, spices and spiced tea. Sp1cy! Spiiicy!"
	check(ChatFilter.mask(stall_talk) == stall_talk, "food words are left alone")
	check(ChatFilter.mask("spics") == "*****", "the slur's own plural is still masked")
	check(ChatFilter.mask("") == "", "empty text")
	check(ChatFilter.mask("…shit…") == "…****…", "punctuation around a word")


func _check_allowance() -> void:
	var sent := 0
	for index in 8:
		if Chat._spend_allowance(7, 1000):
			sent += 1
	check(sent == Chat.BURST, "a burst is allowed, then messages are refused")
	check(not Chat._spend_allowance(7, 1000 + 1500), "still refused before the refill")
	check(Chat._spend_allowance(7, 1000 + 2100), "one more after the refill time")
	check(not Chat._spend_allowance(7, 1000 + 2200), "and only one")
	check(Chat._spend_allowance(8, 1000), "each player has their own allowance")
	var later := 1000 + 600000
	sent = 0
	for index in 8:
		if Chat._spend_allowance(7, later):
			sent += 1
	check(sent == Chat.BURST, "the allowance never grows past a burst")


func _check_speaker() -> void:
	var first := Server.speaker(1)
	check(str(first.name) == "Visitor", "unknown peer has a default name")
	check(str(first.chatId).length() == 16, "chat id is a short code")


func _check_box() -> void:
	Chat.message_added.connect(func(entry: Dictionary) -> void: _added.append(entry))
	var hud := Chat.get("_hud") as ChatHud
	var log := hud.get("_log") as RichTextLabel
	var field := hud.get("_field") as LineEdit
	var panel := hud.get("_log_panel") as Control
	InputMode.set_mode(InputMode.Mode.PLAYING)
	await get_tree().process_frame
	check(hud.visible and not panel.visible, "empty chat box is hidden while playing")
	Chat._message(42, "aaaa", "Alice", "hello [b]there[/b]")
	Chat._notice(Chat.TOO_FAST)
	await get_tree().process_frame
	check(_added.size() == 2 and Chat.messages.size() == 2, "messages are recorded")
	check(panel.visible, "chat box appears with a message")
	check(log.get_parsed_text().contains("Alice  hello [b]there[/b]"), "BBCode shown as typed")
	check(log.get_parsed_text().contains(Chat.TOO_FAST), "notice shown")
	check(not field.visible, "no text field while playing")
	# Typing.
	Chat.open_input()
	await get_tree().process_frame
	check(InputMode.mode == InputMode.Mode.CHAT, "chat mode opens")
	check(field.visible and field.has_focus(), "text field is focused")
	check(not (AppUI.get("_panel") as Control).visible, "no menu panel while typing")
	check(not InputMode.controls_active(), "the player does not move while typing")
	check(field.max_length == Chat.MAX_LENGTH, "typing stops at the limit")
	field.text = "unsent"
	field.text_submitted.emit("unsent")
	await get_tree().process_frame
	check(InputMode.mode == InputMode.Mode.PLAYING, "sending returns to play")
	check(field.text.is_empty() and not field.visible, "field is cleared and hidden")
	check(Chat.messages.size() == 2, "nothing is added without the game server")
	# Escape abandons a message.
	Chat.open_input()
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	Input.parse_input_event(escape)
	await get_tree().process_frame
	await get_tree().process_frame
	check(InputMode.mode != InputMode.Mode.CHAT, "Escape closes the text field")
	# Menus hide the chat box; old lines fade.
	InputMode.set_mode(InputMode.Mode.STORE)
	check(not hud.visible, "chat box is hidden behind menus")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	for entry in Chat.messages:
		entry["at"] = Time.get_ticks_msec() - ChatHud.LINGER_MS - 1
	hud.call("_refresh")
	check(not panel.visible, "old messages fade while playing")
	Chat.open_input()
	check(panel.visible, "and return while typing")
	InputMode.set_mode(InputMode.Mode.PLAYING)
	for index in Chat.HISTORY + 5:
		Chat._message(42, "aaaa", "Alice", "line %d" % index)
	check(Chat.messages.size() == Chat.HISTORY, "history is capped")
	check(log.get_parsed_text().count("\n") == ChatHud.LINES_IDLE - 1, "only recent lines show")


func _check_mutes() -> void:
	Chat.messages.clear()
	Chat._message(42, "aaaa", "Alice", "first")
	Chat._message(43, "bbbb", "Bob", "second")
	Chat._message(42, "aaaa", "Alice", "third")
	Chat._notice("a notice")
	var listed := Chat.speakers()
	check(listed.size() == 2, "each speaker is listed once")
	check(str(listed[0].name) == "Alice" and str(listed[1].name) == "Bob", "most recent first")
	Chat.set_muted("aaaa", "Alice", true)
	check(Chat.messages.size() == 2, "a muted player's lines disappear")
	Chat._message(42, "aaaa", "Alice", "ignored")
	check(Chat.messages.size() == 2, "and new ones are dropped")
	listed = Chat.speakers()
	check(listed.size() == 2 and (listed[1].muted as bool), "muted players stay listed")
	# The pause menu shows the list.
	InputMode.set_mode(InputMode.Mode.PAUSE)
	AppUI.call("_render_mutes")
	var buttons := (AppUI.get("_box") as Control).find_children("*", "Button", true, false)
	var names: Array = buttons.map(func(node: Node) -> String: return (node as Button).text)
	check(names.has("Mute") and names.has("Unmute") and names.has("Back"), "mute list buttons")
	Chat.set_muted("aaaa", "Alice", false)
	Chat._message(42, "aaaa", "Alice", "heard again")
	check(Chat.messages.size() == 3, "unmuting lets messages through")
	Chat.clear()
	check(Chat.messages.is_empty() and Chat.muted.is_empty(), "sign-out forgets everything")


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("CHAT_SMOKE_FAIL: " + description)
