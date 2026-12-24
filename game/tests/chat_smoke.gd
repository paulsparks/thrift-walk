extends Node
## No backend needed: checks chat message cleaning, the word filter, the rate
## limit, the chat box and the mute list.
var _failed := false
var _added: Array[Dictionary] = []


func _ready() -> void:
	await get_tree().process_frame
	_check_cleaning()
	_check_tidy()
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
	var lines := "one" + char(0x2028) + "two" + char(0x2029) + "three"
	check(ChatFilter.clean(lines, 200) == "one two three", "line separators make one line")
	for code: int in [0xad, 0x34f, 0x180e, 0x3164, 0xe0041]:
		var split := "fu" + char(code) + "ck"
		check(ChatFilter.clean(split, 200) == "fuck", "invisible U+%X goes" % code)
	var heart := char(0x2764) + char(0xfe0f)
	check(ChatFilter.clean(heart, 200) == heart, "emoji keep their variation selector")
	var ideograph := char(0x845b) + char(0xe0100)
	check(ChatFilter.clean(ideograph, 200) == ideograph, "and so do Chinese characters")
	# The flags of England, Scotland and Wales are spelled with tag characters.
	var black_flag := char(0x1f3f4)
	var scotland := black_flag
	for letter in "gbsct":
		scotland += char(0xe0000 + letter.unicode_at(0))
	scotland += char(0xe007f)
	check(ChatFilter.clean("Go " + scotland + "!", 200) == "Go " + scotland + "!", "flags stay")
	var unfinished := black_flag + char(0xe0067) + char(0xe0062) + " hi"
	check(ChatFilter.clean(unfinished, 200) == black_flag + " hi", "tags with no end go")
	check(ChatFilter.clean("fu" + scotland.substr(1) + "ck", 200) == "fuck", "tags with no flag go")
	check(ChatFilter.clean("ab" + scotland, 5) == "ab" + black_flag, "a flag cut short is tidied")
	check(ChatFilter.clean(" \n\t ", 200).is_empty(), "blank messages are empty")
	check(ChatFilter.clean("x".repeat(500), 200).length() == 200, "long messages are cut")
	check(ChatFilter.clean("héllo 你好 🙂", 200) == "héllo 你好 🙂", "other alphabets survive")
	check(ChatFilter.clean("ab   cd", 4) == "ab c", "cut after tidying")


## The longest run of accents (combining marks) in `text`.
func _longest_run(text: String) -> int:
	var marks := RegEx.create_from_string("\\p{M}+")
	var most := 0
	for found in marks.search_all(text):
		most = maxi(most, found.get_string().length())
	return most


## ChatFilter.tidy makes texts other people typed safe to draw, without
## freezing on a tower of accents and without changing ordinary text.
func _check_tidy() -> void:
	var piled := "Z" + char(0x301).repeat(4999)
	var started := Time.get_ticks_msec()
	var calm := ChatFilter.tidy(piled)
	check(Time.get_ticks_msec() - started < 500, "a tower of accents is cut down quickly")
	check(_longest_run(calm) <= ChatFilter.MAX_ACCENTS, "to at most MAX_ACCENTS in a row")
	check(calm.begins_with("Z") and calm.length() < 20, "keeping the letter and a few marks")
	var hidden := "Bob\n\t" + char(0x202e) + "evil" + char(0x200b)
	var fixed := ChatFilter.tidy(hidden)
	check(
		not fixed.contains("\n") and not fixed.contains(char(0x202e)),
		"a name loses breaks and bidi"
	)
	check(fixed.contains("Bob") and fixed.contains("evil"), "but keeps its letters")
	check(ChatFilter.tidy("Alice’s Store") == "Alice’s Store", "ordinary text is left alone")
	var family := "👨" + char(0x200d) + "👩" + char(0x200d) + "👧"
	check(ChatFilter.tidy(family) == family, "a family emoji is kept whole")
	var prose := ChatFilter.tidy("Line one\nLine two\ttabbed", true)
	check(prose == "Line one\nLine two\ttabbed", "a description keeps its breaks and tabs")
	var prose_marks := ChatFilter.tidy("A\nZ" + char(0x301).repeat(400), true)
	check(
		prose_marks.contains("\n") and _longest_run(prose_marks) <= ChatFilter.MAX_ACCENTS,
		"and still caps accents"
	)
	var entry := ChatFilter.tidy_entry(
		{"name": "N\nN", "storeName": "S\tS", "details": "D\nD", "other": "o\no"}
	)
	check(
		str(entry.name) == "N N" and str(entry.storeName) == "S S", "names on a sign are one line"
	)
	check(str(entry.details) == "D\nD", "a description's break stays")
	check(str(entry.other) == "o\no", "fields that are not shown are left alone")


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
	# A mark or variation selector between letters does not hide a word.
	for code: int in [0x301, 0xfe0f, 0xe0100]:
		var marked := "fu" + char(code) + "ck you"
		check(ChatFilter.mask(marked) == "***** you", "U+%X inside a word" % code)
	var accented := "cafe" + char(0x301) + " " + char(0x2764) + char(0xfe0f)
	check(ChatFilter.mask(accented) == accented, "accents and emoji are left alone")
	var wales := char(0x1f3f4)
	for letter in "gbwls":
		wales += char(0xe0000 + letter.unicode_at(0))
	wales += char(0xe007f)
	check(ChatFilter.mask("Croeso " + wales) == "Croeso " + wales, "flags are left alone")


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
	# Kept by account: connecting again does not start a player afresh.
	var start := later + 600000
	Server._identities[20] = {"userId": "talker"}
	sent = 0
	for index in 8:
		if Chat._spend_allowance(20, start):
			sent += 1
	Server._identities.erase(20)
	Server._identities[21] = {"userId": "talker"}
	check(not Chat._spend_allowance(21, start + 100), "a new connection has the same allowance")
	Server._identities.erase(21)
	check(Casino.allowed(30, start), "the casino keeps one too")
	# Allowances that have filled up again are forgotten.
	var allowance: RefCounted = Chat.get("_allowance")
	Chat._spend_allowance(9, start + 600000)
	var kept := allowance.call("size") as int
	check(kept == 1, "full allowances are not kept: %d" % kept)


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
	Chat.clear()
	Chat._message(42, "aaaa", "Alice", "first")
	Chat._message(43, "bbbb", "Bob", "second")
	Chat._message(42, "aaaa", "Alice", "third")
	Chat._notice("a notice")
	var listed := Chat.speakers()
	check(listed.size() == 2, "each speaker is listed once")
	check(str(listed[0].name) == "Alice" and str(listed[1].name) == "Bob", "most recent first")
	# Lines scroll out of the chat box's history, but not out of the list.
	for index in Chat.HISTORY:
		Chat._notice("notice %d" % index)
	listed = Chat.speakers()
	check(listed.size() == 2 and str(listed[1].name) == "Bob", "earlier speakers stay listed")
	Chat.messages.clear()
	Chat._message(42, "aaaa", "Alice", "first")
	Chat._message(43, "bbbb", "Bob", "second")
	Chat._message(42, "aaaa", "Alice", "third")
	Chat._notice("a notice")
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
	Chat.set_muted("bbbb", "Bob", true)
	# "Return to login" after a dropped connection: the same player may carry on.
	InputMode.set_mode(InputMode.Mode.LOGIN)
	check(Chat.messages.is_empty(), "the sign-in screen ends the chat")
	check(Chat.muted.has("bbbb"), "but keeps the mutes")
	# Signing out, or a session that ended.
	Api.clear()
	check(
		Chat.messages.is_empty() and Chat.muted.is_empty() and Chat.speakers().is_empty(),
		"sign-out forgets everything"
	)
	InputMode.set_mode(InputMode.Mode.PLAYING)


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("CHAT_SMOKE_FAIL: " + description)
