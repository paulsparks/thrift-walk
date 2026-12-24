extends Node
## Text chat between everyone in the mall.
##
## A client sends what it typed to the game server (`send`). The server checks
## who is speaking, cleans and filters the text, limits how fast one player can
## talk, and passes the message to every player in the mall. Nothing is stored:
## a player sees only what is said while they are there.
##
## Muting is local. Each speaker comes with a `chat_id`, a stable code for
## their account that reveals nothing about it; messages from a muted code are
## dropped on this client only.

## A message was added to `messages` (see `_add` for its fields).
signal message_added(entry: Dictionary)
## The mute list changed, so lines already shown may need to be hidden.
signal mutes_changed

const Allowance := preload("res://scripts/server/allowance.gd")
const MAX_LENGTH := 200
# Messages kept on the client for the chat box.
const HISTORY := 50
# A player may send BURST messages at once, then one every REFILL_SECONDS.
const BURST := 5
const REFILL_SECONDS := 2.0
const TOO_FAST := "You are sending messages too quickly. Wait a moment and try again."

## What this client has heard since it entered the mall, oldest first.
var messages: Array[Dictionary] = []
## chat_id -> the name they had when muted.
var muted: Dictionary = {}
# chat_id -> the name they last spoke under, for everyone heard since entering
# the mall, least recent first. Kept apart from `messages`, which only holds
# the last HISTORY lines, so the mute list can offer anyone who spoke.
var _heard: Dictionary = {}

# Server only: how fast each player may talk, by account, so connecting again
# does not start anyone afresh.
var _allowance := Allowance.new(BURST, REFILL_SECONDS)
var _hud: ChatHud


func _ready() -> void:
	if Server.is_dedicated():
		return
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)
	_hud = ChatHud.new()
	layer.add_child(_hud)
	# Chat starts empty each time the player enters the mall.
	Server.entered_world.connect(
		func() -> void:
			messages.clear()
			_heard.clear()
	)
	# Signing out, a session that ended, or another account: forget the mutes too.
	Api.account_changed.connect(clear)
	Api.cleared.connect(clear)
	# Back at the sign-in screen, the chat is over. The same player may carry
	# on ("Return to login" after a dropped connection), so their mutes stay.
	InputMode.changed.connect(
		func() -> void:
			if InputMode.mode == InputMode.Mode.LOGIN:
				messages.clear()
				_heard.clear()
	)


## Forgets everything, for sign-out or an account change.
func clear() -> void:
	messages.clear()
	_heard.clear()
	muted.clear()
	mutes_changed.emit()


## Opens the box to type a message (also bound to Enter and T while playing).
func open_input() -> void:
	if InputMode.mode == InputMode.Mode.PLAYING:
		InputMode.set_mode(InputMode.Mode.CHAT)


func send(text: String) -> void:
	var line := ChatFilter.clean(text, MAX_LENGTH)
	if line.is_empty() or not multiplayer.has_multiplayer_peer() or multiplayer.is_server():
		return
	_say.rpc_id(1, line)


@rpc("any_peer", "reliable")
func _say(text: String) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if not Server.in_world(id):
		return
	var line := ChatFilter.mask(ChatFilter.clean(text, MAX_LENGTH))
	if line.is_empty():
		return
	if not _spend_allowance(id):
		_notice.rpc_id(id, TOO_FAST)
		return
	var speaker := Server.speaker(id)
	for peer in Server.ready_peers():
		_message.rpc_id(peer, id, str(speaker.chatId), str(speaker.name), line)


## Takes one message from this player's allowance; false if none is left.
func _spend_allowance(id: int, now: int = Time.get_ticks_msec()) -> bool:
	return _allowance.spend(id, now)


@rpc("authority", "reliable")
func _message(peer_id: int, chat_id: String, speaker: String, text: String) -> void:
	if muted.has(chat_id):
		return
	speaker = ChatFilter.tidy(speaker)
	var mine := multiplayer.has_multiplayer_peer() and peer_id == multiplayer.get_unique_id()
	if not mine:
		_heard.erase(chat_id)
		_heard[chat_id] = speaker
	_add({"chatId": chat_id, "name": speaker, "text": text, "mine": mine})
	var world := Server.current_world()
	if world == null:
		return
	var player := (
		world.get_node_or_null(NodePath("%s%s" % [Server.PLAYER_NODE_PREFIX, peer_id]))
		as PlayerController
	)
	if player != null:
		player.show_speech(text)


## A line from the game itself, shown only to this player.
@rpc("authority", "reliable")
func _notice(text: String) -> void:
	notice(text)


## Server only. Shows the player on connection `id` a line from the game.
func tell(id: int, text: String) -> void:
	if Server.in_world(id):
		_notice.rpc_id(id, text)


## Shows this player a line from the game in the chat box.
func notice(text: String) -> void:
	_add({"chatId": "", "name": "", "text": text, "mine": false})


## Adds a line to the chat box. Fields: chatId ("" for a notice from the game),
## name, text, mine (this player said it) and at (ticks in ms when it arrived).
func _add(entry: Dictionary) -> void:
	entry["at"] = Time.get_ticks_msec()
	messages.append(entry)
	if messages.size() > HISTORY:
		messages.pop_front()
	message_added.emit(entry)


## Everyone heard from so far (most recent first) plus anyone muted, for the
## mute list: [{"chatId", "name", "muted"}]. This player is left out.
func speakers() -> Array[Dictionary]:
	var listed: Array[Dictionary] = []
	var heard := _heard.keys()
	for index in range(heard.size() - 1, -1, -1):
		var chat_id := str(heard[index])
		if not muted.has(chat_id):
			listed.append({"chatId": chat_id, "name": _heard[chat_id], "muted": false})
	for chat_id: String in muted:
		listed.append({"chatId": chat_id, "name": muted[chat_id], "muted": true})
	return listed


func set_muted(chat_id: String, speaker: String, value: bool) -> void:
	if value:
		muted[chat_id] = speaker
		# What they already said disappears from the chat box too.
		messages.assign(
			messages.filter(func(entry: Dictionary) -> bool: return str(entry.chatId) != chat_id)
		)
	else:
		muted.erase(chat_id)
	mutes_changed.emit()
