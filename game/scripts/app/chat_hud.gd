class_name ChatHud
extends Control
## The chat box in the corner of the screen: recent messages, and a field to
## type in while InputMode is CHAT. Created by the Chat autoload.

# Colours from the mall palette.
const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := "00a896"
const BLUE := "7fb0cf"
const CORAL := "ff4b4b"
# A message stays on screen this long unless the player is typing.
const LINGER_MS := 12000
const LINES_IDLE := 6
const LINES_TYPING := 12
const WIDTH := 440.0

var _column: VBoxContainer
var _log_panel: PanelContainer
var _log: RichTextLabel
var _field: LineEdit
var _hint: Label
var _next_refresh := 0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_column = VBoxContainer.new()
	_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_column.add_theme_constant_override("separation", 8)
	add_child(_column)
	_log_panel = PanelContainer.new()
	_log_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_log_panel.add_theme_stylebox_override("panel", _box(Color(INK, 0.72)))
	_column.add_child(_log_panel)
	_log = RichTextLabel.new()
	_log.bbcode_enabled = true
	_log.fit_content = true
	_log.scroll_active = false
	_log.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_log.custom_minimum_size.x = WIDTH
	_log.add_theme_color_override("default_color", NEUTRAL)
	_log.add_theme_font_size_override("normal_font_size", 16)
	_log.add_theme_font_size_override("italics_font_size", 16)
	_log_panel.add_child(_log)
	_field = LineEdit.new()
	_field.max_length = Chat.MAX_LENGTH
	_field.placeholder_text = "Say something, then press Enter"
	_field.custom_minimum_size = Vector2(WIDTH + 24, 40)
	_field.add_theme_stylebox_override("normal", _box(Color(INK, 0.92)))
	var focus := _box(Color(INK, 0.92))
	focus.border_color = Color(TEAL)
	focus.set_border_width_all(2)
	_field.add_theme_stylebox_override("focus", focus)
	_field.add_theme_color_override("font_color", NEUTRAL)
	_field.add_theme_color_override("font_placeholder_color", Color(NEUTRAL, 0.55))
	_field.add_theme_color_override("caret_color", Color(TEAL))
	_field.text_submitted.connect(_submitted)
	_column.add_child(_field)
	_hint = Label.new()
	_hint.text = "Press Enter to chat"
	_hint.add_theme_color_override("font_color", Color(NEUTRAL, 0.7))
	_hint.add_theme_color_override("font_outline_color", INK)
	_hint.add_theme_constant_override("outline_size", 6)
	_hint.add_theme_font_size_override("font_size", 14)
	_column.add_child(_hint)
	_place()
	Chat.message_added.connect(func(_entry: Dictionary) -> void: _refresh())
	Chat.mutes_changed.connect(_refresh)
	InputMode.changed.connect(_mode_changed)
	_mode_changed()


static func _box(color: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(8)
	style.set_content_margin_all(10)
	style.content_margin_left = 12
	style.content_margin_right = 12
	return style


## Puts the chat box in the bottom-left corner, or the top-left one when
## on-screen touch controls need the bottom of the screen.
func _place() -> void:
	var top := InputMode.touch
	_column.set_anchors_preset(Control.PRESET_TOP_LEFT if top else Control.PRESET_BOTTOM_LEFT)
	_column.grow_vertical = Control.GROW_DIRECTION_END if top else Control.GROW_DIRECTION_BEGIN
	_column.position = Vector2.ZERO
	_column.offset_left = 20
	_column.offset_right = 20
	_column.offset_top = 20 if top else -20
	_column.offset_bottom = 20 if top else -20
	_refresh()


func typing() -> bool:
	return InputMode.mode == InputMode.Mode.CHAT


func _mode_changed() -> void:
	visible = (
		InputMode.mode in [InputMode.Mode.PLAYING, InputMode.Mode.PLACING, InputMode.Mode.CHAT]
	)
	# On a phone the message is typed in a real HTML text field instead, which
	# can bring up the on-screen keyboard (see WebPrompt).
	_field.visible = typing() and not WebPrompt.needed()
	if typing() and WebPrompt.needed():
		WebPrompt.open(_field, "Send", _abandon)
	elif typing():
		_field.grab_focus()
	else:
		# The game may leave CHAT on its own (the connection dropped, the
		# session ended): an HTML field still open would sit over the next
		# screen and could send stale text later.
		WebPrompt.close(_field)
		_field.clear()
		_field.release_focus()
	_refresh()


func _abandon() -> void:
	if typing():
		InputMode.set_mode(InputMode.Mode.PLAYING)


func _submitted(text: String) -> void:
	Chat.send(text)
	_field.clear()
	if typing():
		InputMode.set_mode(InputMode.Mode.PLAYING)


func _unhandled_key_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo or not InputMode.gameplay():
		return
	if key.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_T]:
		get_viewport().set_input_as_handled()
		Chat.open_input()


func _process(_delta: float) -> void:
	# Lines disappear on their own once they are LINGER_MS old.
	if visible and Time.get_ticks_msec() >= _next_refresh:
		_refresh()


func _refresh() -> void:
	var now := Time.get_ticks_msec()
	_next_refresh = now + 500
	var lines: Array[String] = []
	var limit := LINES_TYPING if typing() else LINES_IDLE
	for index in range(Chat.messages.size() - 1, -1, -1):
		var entry := Chat.messages[index]
		if lines.size() >= limit or (not typing() and now - (entry.at as int) > LINGER_MS):
			break
		lines.push_front(_line(entry))
	_log.text = "\n".join(lines)
	_log_panel.visible = not lines.is_empty()
	# The hint about the Enter key is only for keyboards.
	_hint.visible = not InputMode.touch and lines.is_empty() and InputMode.gameplay()


static func _line(entry: Dictionary) -> String:
	var text := _plain(str(entry.text))
	if str(entry.chatId).is_empty():
		return "[color=#%s][i]%s[/i][/color]" % [CORAL, text]
	return (
		"[color=#%s]%s[/color]  %s"
		% [BLUE if (entry.mine as bool) else TEAL, _plain(str(entry.name).left(24)), text]
	)


## Text as it was typed: BBCode in it must not be interpreted.
static func _plain(text: String) -> String:
	return text.replace("[", "[lb]")
