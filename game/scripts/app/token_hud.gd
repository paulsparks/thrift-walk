class_name TokenHud
extends Control
## The player's tokens in the top corner of the screen while they are in the
## mall, and a short notice when the day's free tokens arrive. Created by the
## Tokens autoload.

# Colours from the mall palette.
const INK := Color("1e222a")
const NEUTRAL := Color("f4f1de")
const TEAL := Color("00a896")
# The notice stays this long, fading out over the last part of it.
const NOTICE_MS := 5000
const FADE_MS := 800
const COIN_SIZE := 22.0

var _column: VBoxContainer
var _count: Label
var _notice: PanelContainer
var _notice_amount: Label
var _notice_until := 0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_column = VBoxContainer.new()
	_column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_column.add_theme_constant_override("separation", 8)
	add_child(_column)
	var row := _panel(Color(INK, 0.72))
	var coin := Control.new()
	coin.custom_minimum_size = Vector2(COIN_SIZE, COIN_SIZE)
	coin.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	coin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	coin.draw.connect(_draw_coin.bind(coin))
	row.add_child(coin)
	_count = _label(row, NEUTRAL, 20)
	_label(row, Color(NEUTRAL, 0.7), 14).text = "tokens"
	# Teal, so it reads as good news against any part of the mall.
	var notice_row := _panel(Color(TEAL, 0.95))
	_notice = notice_row.get_parent() as PanelContainer
	_notice_amount = _label(notice_row, INK, 18)
	_label(notice_row, Color(INK, 0.8), 14).text = "Daily bonus"
	_notice.hide()
	_place()
	Tokens.changed.connect(_refresh)
	Tokens.granted.connect(_granted)
	InputMode.changed.connect(_refresh)
	_refresh()


## A rounded box at the right of the column. Returns the row inside it.
func _panel(color: Color) -> HBoxContainer:
	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.size_flags_horizontal = Control.SIZE_SHRINK_END
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(8)
	style.set_content_margin_all(8)
	style.content_margin_left = 12
	style.content_margin_right = 14
	panel.add_theme_stylebox_override("panel", style)
	_column.add_child(panel)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 8)
	panel.add_child(row)
	return row


func _label(parent: Control, color: Color, font_size: int) -> Label:
	var label := Label.new()
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_size_override("font_size", font_size)
	parent.add_child(label)
	return label


func _draw_coin(coin: Control) -> void:
	var center := coin.size / 2.0
	coin.draw_circle(center, COIN_SIZE / 2.0, TEAL)
	coin.draw_arc(center, COIN_SIZE / 2.0 - 4.5, 0.0, TAU, 32, NEUTRAL, 2.0, true)


## Puts the tokens in the top-right corner. With on-screen touch controls
## that corner holds a row of buttons, so the tokens go just below them.
func _place() -> void:
	_column.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_column.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_column.position = Vector2.ZERO
	var margin := TouchControls.MARGIN if InputMode.touch else 20.0
	_column.offset_left = -margin
	_column.offset_right = -margin
	_column.offset_top = TouchControls.MARGIN + 72.0 if InputMode.touch else 20.0


func _refresh() -> void:
	visible = (
		Tokens.balance != Tokens.UNKNOWN
		and (
			# In the casino as well: a player watches it while they bet.
			InputMode.mode
			in [
				InputMode.Mode.PLAYING,
				InputMode.Mode.PLACING,
				InputMode.Mode.CHAT,
				InputMode.Mode.CASINO
			]
		)
	)
	_count.text = amount_text(Tokens.balance)


func _granted(amount: int) -> void:
	_notice_amount.text = "+%s tokens" % amount_text(amount)
	_notice_until = Time.get_ticks_msec() + NOTICE_MS
	_notice.modulate.a = 1.0
	_notice.show()


func _process(_delta: float) -> void:
	if not _notice.visible:
		return
	var left := _notice_until - Time.get_ticks_msec()
	if left <= 0:
		_notice.hide()
	else:
		_notice.modulate.a = minf(1.0, float(left) / FADE_MS)


## A number of tokens as it is shown: 1234567 is "1,234,567".
static func amount_text(amount: int) -> String:
	var digits := str(maxi(amount, 0))
	var text := ""
	while digits.length() > 3:
		text = "," + digits.right(3) + text
		digits = digits.left(digits.length() - 3)
	return digits + text
