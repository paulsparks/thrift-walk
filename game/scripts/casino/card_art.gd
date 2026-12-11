class_name CardArt
extends RefCounted
## Draws playing cards on anything 2D: a card's face (its rank over its suit,
## both big enough to read across a table) or its back. The panels and the
## cards lying on the tables in the mall are drawn by this.

# Colours from the mall palette.
const PAPER := Color("f4f1de")
const INK := Color("1e222a")
const RED := Color("ff4b4b")
const BACK := Color("457b9d")
## A card is this many times as tall as it is wide.
const TALL := 1.4

static var _heart := PackedVector2Array()


## The size of a card `width` wide.
static func size(width: float) -> Vector2:
	return Vector2(width, width * TALL)


## A card face up in `rect`.
static func face(canvas: CanvasItem, rect: Rect2, card: int, font: Font) -> void:
	_blank(canvas, rect, PAPER)
	var color := RED if Cards.is_red(card) else INK
	var text := Cards.RANK_NAMES[Cards.rank(card)]
	var letters := int(rect.size.x * (0.5 if text.length() == 1 else 0.44))
	var wide := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, letters)
	canvas.draw_string(
		font,
		rect.position + Vector2((rect.size.x - wide.x) / 2.0, rect.size.y * 0.42),
		text,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		letters,
		color
	)
	suit(
		canvas,
		Cards.suit(card),
		rect.position + rect.size * Vector2(0.5, 0.72),
		rect.size.x * 0.4,
		color
	)


## A card face down in `rect`.
static func back(canvas: CanvasItem, rect: Rect2) -> void:
	_blank(canvas, rect, PAPER)
	var inset := rect.size.x * 0.09
	_blank(canvas, rect.grow(-inset), BACK)
	var half := rect.size.x * 0.2
	var middle := rect.get_center()
	canvas.draw_colored_polygon(
		PackedVector2Array(
			[
				middle + Vector2(0, -half * 1.5),
				middle + Vector2(half, 0),
				middle + Vector2(0, half * 1.5),
				middle + Vector2(-half, 0)
			]
		),
		PAPER
	)


## A suit's pip, `across` wide, centered on `center`.
static func suit(
	canvas: CanvasItem, which: Cards.Suit, center: Vector2, across: float, color: Color
) -> void:
	var half := across / 2.0
	match which:
		Cards.Suit.DIAMONDS:
			canvas.draw_colored_polygon(
				PackedVector2Array(
					[
						center + Vector2(0, -half * 1.15),
						center + Vector2(half * 0.85, 0),
						center + Vector2(0, half * 1.15),
						center + Vector2(-half * 0.85, 0)
					]
				),
				color
			)
		Cards.Suit.HEARTS:
			canvas.draw_colored_polygon(_shape(center, half, false), color)
		Cards.Suit.SPADES:
			# A heart upside down, on a stem.
			canvas.draw_colored_polygon(
				_shape(center - Vector2(0, half * 0.12), half * 0.95, true), color
			)
			_stem(canvas, center, half, color)
		Cards.Suit.CLUBS:
			var lobe := half * 0.46
			canvas.draw_circle(center + Vector2(0, -half * 0.52), lobe, color)
			canvas.draw_circle(center + Vector2(-half * 0.5, half * 0.14), lobe, color)
			canvas.draw_circle(center + Vector2(half * 0.5, half * 0.14), lobe, color)
			canvas.draw_circle(center, lobe * 0.6, color)
			_stem(canvas, center, half, color)


static func _stem(canvas: CanvasItem, center: Vector2, half: float, color: Color) -> void:
	canvas.draw_colored_polygon(
		PackedVector2Array(
			[
				center + Vector2(0, half * 0.1),
				center + Vector2(half * 0.42, half * 1.05),
				center + Vector2(-half * 0.42, half * 1.05)
			]
		),
		color
	)


## A heart `half` to each side of `center`, or the same upside down.
static func _shape(center: Vector2, half: float, flipped: bool) -> PackedVector2Array:
	if _heart.is_empty():
		for step in 32:
			var turn := TAU * step / 32.0
			_heart.append(
				(
					Vector2(
						16.0 * pow(sin(turn), 3.0),
						-(
							13.0 * cos(turn)
							- 5.0 * cos(2 * turn)
							- 2.0 * cos(3 * turn)
							- cos(4 * turn)
						)
					)
					/ 16.0
				)
			)
	var points := PackedVector2Array()
	for point in _heart:
		points.append(center + Vector2(point.x, -point.y if flipped else point.y) * half)
	return points


static func _blank(canvas: CanvasItem, rect: Rect2, color: Color) -> void:
	var paper := StyleBoxFlat.new()
	paper.bg_color = color
	paper.set_corner_radius_all(int(rect.size.x * 0.1))
	paper.anti_aliasing = true
	canvas.draw_style_box(paper, rect)
