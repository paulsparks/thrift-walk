class_name CardRow
extends Control
## A hand of cards in a row with a line of writing over it: "Dealer 17". The
## casino's panels show hands with it, and so do the card tables in the mall
## (CardFelt), so a hand looks the same on screen and on the cloth.

## How wide one card is drawn, in pixels. Everything else follows from it.
var card_width := 58.0:
	set(value):
		card_width = value
		_fit()
## How tall the writing over the hand is, as a part of a card's width.
var lettering := 0.3:
	set(value):
		lettering = value
		_fit()
## The colour of the writing, and of the line under a hand that is marked.
var ink := Color("28352d")

var _caption := ""
var _cards := PackedInt32Array()
var _face_down := 0
var _marked := false
var _plate := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fit()


## Shows `cards` face up, then `face_down` more cards face down, under
## `caption`. `marked` underlines the hand: the one being played. `plate` puts
## the caption on a plate, in dark letters: the house's player, whose name
## anybody could take.
func lay(
	caption: String,
	cards: PackedInt32Array,
	face_down: int = 0,
	marked: bool = false,
	plate: bool = false
) -> void:
	var was := showing()
	_caption = caption
	_cards = cards.duplicate()
	_face_down = face_down
	_marked = marked
	_plate = plate
	if showing() != was:
		queue_redraw()


## Whether there is nothing in the row at all.
func is_empty() -> bool:
	return _caption.is_empty() and _cards.is_empty() and _face_down == 0


## What the row is showing, in a line: for telling whether it has changed.
func showing() -> String:
	return "%s %s %d %s %s" % [_caption, str(_cards), _face_down, _marked, _plate]


func _letters() -> int:
	return int(card_width * lettering)


func _fit() -> void:
	custom_minimum_size = Vector2(
		card_width * 2.4, CardArt.size(card_width).y + _letters() * 1.5 + card_width * 0.12
	)


func _draw() -> void:
	var font := get_theme_default_font()
	var letters := _letters()
	var wide := font.get_string_size(_caption, HORIZONTAL_ALIGNMENT_LEFT, -1, letters).x
	var from := (size.x - wide) / 2.0
	if _plate:
		var edge := letters * 0.4
		draw_rect(Rect2(from - edge, 0, wide + edge * 2.0, letters * 1.3), ink)
	draw_string(
		font,
		Vector2(from, letters),
		_caption,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		letters,
		CardArt.INK if _plate else ink
	)
	var count := _cards.size() + _face_down
	if count == 0:
		return
	var card := CardArt.size(card_width)
	# Side by side with a gap, or overlapping when the row is too narrow.
	var step := card_width * 1.08
	if count > 1:
		step = minf(step, (size.x - card_width) / (count - 1))
	var left := (size.x - (card_width + step * (count - 1))) / 2.0
	var top := letters * 1.5
	for index in count:
		var rect := Rect2(Vector2(left + index * step, top), card)
		# A dark edge, so overlapping cards can be told apart.
		draw_rect(rect.grow(1.0), Color(CardArt.INK, 0.35), false, 1.0)
		if index < _cards.size():
			CardArt.face(self, rect, _cards[index], font)
		else:
			CardArt.back(self, rect)
	if _marked:
		var under := top + card.y + card_width * 0.06
		draw_rect(Rect2(left, under, card_width + step * (count - 1), card_width * 0.06), ink)
