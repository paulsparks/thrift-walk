"""Shared measurements for the retro mall map.

Everything is in meters, in Godot's coordinate system: +Y is up, and a player
standing at the mall entrance looks down the concourse towards -Z.

build_models.py (Blender) and build_scenes.py (Godot scenes) both read these
values, so the models, the collision shapes and the scene always agree.
"""

from __future__ import annotations

from dataclasses import dataclass

# --- Colors (the five palette colors plus tints/shades of them) -------------

PALETTE = {
    "primary": "#1E222A",  # charcoal: structure, ceilings, frames
    "secondary": "#00A896",  # teal: neon, trims, palms
    "accent": "#FF4B4B",  # coral: neon signs, highlights
    "neutral": "#F4F1DE",  # cream: walls, floors, table tops
    "muted": "#457B9D",  # steel blue: wainscot, carpet, benches
}

Color = tuple[float, float, float]


def rgb(hex_color: str) -> Color:
    value = hex_color.lstrip("#")
    return tuple(int(value[i : i + 2], 16) / 255 for i in (0, 2, 4))


def mix(a: str, b: str, amount: float) -> Color:
    """Palette color `a` blended towards `b` by `amount` (0..1), in sRGB."""
    ca, cb = rgb(PALETTE[a]), rgb(PALETTE[b])
    return tuple(x + (y - x) * amount for x, y in zip(ca, cb, strict=True))


# --- Surface detail -----------------------------------------------------------
# Each detail is a set of tiling grayscale/normal textures drawn by
# build_textures.py. They only add wear, grout, pile and so on: a material's
# color still comes from the palette, and the albedo texture darkens it.


@dataclass(frozen=True)
class Detail:
    extent: float  # meters one repeat of the texture covers
    size: int  # pixels along each edge
    roughness_map: bool = False
    sharp: bool = False  # seen at grazing angles: filter anisotropically


DETAILS = {
    # Two by two floor tiles. Floor UVs count tiles, so the grout always lands
    # on the tile edges; see `tiles` in build_models.py.
    "tile": Detail(1.2, 512, roughness_map=True, sharp=True),
    "plaster": Detail(2.4, 512),
    "carpet": Detail(1.2, 512, sharp=True),
    "ceiling": Detail(1.2, 512, sharp=True),
    "panel": Detail(1.2, 512),
    "grain": Detail(0.6, 256),
}
WATER_EXTENT = 1.5  # meters one repeat of the ripple texture covers


@dataclass(frozen=True)
class Surface:
    color: Color  # sRGB
    roughness: float
    emission: float = 0.0
    two_sided: bool = False
    detail: str | None = None


def _tile(color: Color) -> Surface:
    return Surface(color, 1.0, detail="tile")


_CHARCOAL, _CREAM = rgb(PALETTE["primary"]), rgb(PALETTE["neutral"])
_TEAL, _CORAL, _BLUE = (rgb(PALETTE[k]) for k in ("secondary", "accent", "muted"))
_CHARCOAL_SOFT = mix("primary", "neutral", 0.14)
_CREAM_SHADE = mix("neutral", "primary", 0.12)
_TEAL_DARK = mix("secondary", "primary", 0.45)
_BLUE_DARK = mix("muted", "primary", 0.45)

MATERIALS: dict[str, Surface] = {
    # Painted and laminated surfaces.
    "charcoal": Surface(_CHARCOAL, 0.7, detail="grain"),
    "charcoal_soft": Surface(_CHARCOAL_SOFT, 0.8, detail="grain"),
    "cream": Surface(_CREAM, 0.6, detail="grain"),
    "cream_shade": Surface(_CREAM_SHADE, 0.6, detail="grain"),
    "teal": Surface(_TEAL, 0.5, detail="grain"),
    "teal_dark": Surface(_TEAL_DARK, 0.6, detail="grain"),
    "coral": Surface(_CORAL, 0.5, detail="grain"),
    "blue": Surface(_BLUE, 0.7, detail="grain"),
    "blue_dark": Surface(_BLUE_DARK, 0.8, detail="grain"),
    # The building itself.
    "wall_cream": Surface(_CREAM, 0.85, detail="plaster"),
    "wall_night": Surface(_BLUE_DARK, 0.85, detail="plaster"),
    "panel_blue": Surface(_BLUE, 0.55, detail="panel"),
    "panel_teal_dark": Surface(_TEAL_DARK, 0.55, detail="panel"),
    "ceiling": Surface(_CHARCOAL_SOFT, 0.95, detail="ceiling"),
    "carpet_blue": Surface(_BLUE, 1.0, detail="carpet"),
    "carpet_blue_dark": Surface(_BLUE_DARK, 1.0, detail="carpet"),
    "carpet_charcoal": Surface(_CHARCOAL_SOFT, 1.0, detail="carpet"),
    "carpet_coral": Surface(_CORAL, 1.0, detail="carpet"),
    "carpet_teal": Surface(_TEAL_DARK, 1.0, detail="carpet"),
    "tile_cream": _tile(_CREAM),
    "tile_cream_shade": _tile(_CREAM_SHADE),
    "tile_blue": _tile(_BLUE),
    "tile_teal": _tile(_TEAL),
    "tile_teal_dark": _tile(_TEAL_DARK),
    "tile_coral": _tile(_CORAL),
    "tile_charcoal": _tile(_CHARCOAL),
    # Things that glow.
    "neon_teal": Surface(_TEAL, 0.4, 1.8),
    "neon_coral": Surface(_CORAL, 0.4, 1.8),
    "light_panel": Surface(_CREAM, 0.4, 1.2),
    "water": Surface(mix("secondary", "neutral", 0.15), 0.08, 0.35),
    "glass_night": Surface(mix("muted", "primary", 0.55), 0.1, 0.25),
    "leaf": Surface(_TEAL, 0.6, two_sided=True),
    # The casino's own carpet: its pattern is drawn by build_textures.py.
    "carpet_casino": Surface(_BLUE_DARK, 1.0),
    # The bulbs that chase round signs and slot machines (bulbs.gdshader).
    "bulbs": Surface(_CREAM, 0.4, 1.0),
    # Lacquer and padded leather, polished enough to catch the lamps.
    "lacquer": Surface(_CHARCOAL, 0.18),
    "rail": Surface(_BLUE, 0.24),
    # The roulette table's cloth.
    "felt": Surface(_TEAL_DARK, 1.0, detail="carpet"),
}

# --- Fixed display surface sizes --------------------------------------------
# These mirror game/scripts/store/market.gd and web/src/lib/market/validation.ts.
# Do not change them here without changing both of those files.

TABLE_SIZE = (3.6, 0.9, 1.4)  # width, top height, depth
BOARD_SIZE = (6.0, 3.0, 0.1)  # width, height, thickness of a picture board

# --- One stall, in its own space ---------------------------------------------
# The stall opening faces +Z and sits on z = 0. The interior runs back to
# z = -STALL_DEPTH and from x = -STALL_HALF_WIDTH to +STALL_HALF_WIDTH.

STALL_HALF_WIDTH = 3.2
STALL_DEPTH = 6.4
STALL_WALL = 0.2
STALL_HEIGHT = 4.6  # interior ceiling height
STALL_ROOF = 0.1  # ceiling slab thickness
STALL_OPENING_HEIGHT = 3.5  # underside of the sign fascia
STALL_FRONT = (-0.15, 0.2)  # z range of the posts and fascia
STALL_POST_WIDTH = 0.4
STALL_PITCH = 2 * (STALL_HALF_WIDTH + STALL_WALL)  # distance between stall centers
STALL_OUTER_DEPTH = STALL_DEPTH + STALL_WALL  # opening line to back of the rear wall
STALL_TOP = STALL_HEIGHT + STALL_ROOF

BOARD_CENTER_Y = 2.75
SIDES = ("left", "back", "right")  # as seen from the concourse, looking in


@dataclass(frozen=True)
class Placement:
    """Position and rotation about +Y (degrees) of something inside a stall."""

    x: float
    y: float
    z: float
    yaw: float = 0.0


# Picture boards hang on the inner wall faces; their front faces the interior.
STALL_BOARDS = {
    "back": Placement(0.0, BOARD_CENTER_Y, -STALL_DEPTH + BOARD_SIZE[2] / 2),
    "left": Placement(
        -STALL_HALF_WIDTH + BOARD_SIZE[2] / 2, BOARD_CENTER_Y, -STALL_DEPTH / 2, 90.0
    ),
    "right": Placement(
        STALL_HALF_WIDTH - BOARD_SIZE[2] / 2, BOARD_CENTER_Y, -STALL_DEPTH / 2, -90.0
    ),
}

# Three tables in a U: one along the back wall, one along each side wall.
_TABLE_GAP = 0.05  # between a table and the board behind it
_SIDE_TABLE_X = STALL_HALF_WIDTH - BOARD_SIZE[2] - _TABLE_GAP - TABLE_SIZE[2] / 2
_BACK_TABLE_Z = -STALL_DEPTH + BOARD_SIZE[2] + _TABLE_GAP + TABLE_SIZE[2] / 2
_SIDE_TABLE_Z = _BACK_TABLE_Z + TABLE_SIZE[2] / 2 + 0.15 + TABLE_SIZE[0] / 2
STALL_TABLES = {
    "back": Placement(0.0, 0.0, _BACK_TABLE_Z),
    "left": Placement(-_SIDE_TABLE_X, 0.0, _SIDE_TABLE_Z, 90.0),
    "right": Placement(_SIDE_TABLE_X, 0.0, _SIDE_TABLE_Z, -90.0),
}

# The claim sign stands in the concourse, in front of the left post.
STALL_SIGN = Placement(-3.1, 0.0, 0.75)
SIGN_PLAQUE_CENTER = (0.0, 1.22, 0.0)
SIGN_PLAQUE_SIZE = (0.72, 0.5, 0.05)
SIGN_PLAQUE_TILT = 30.0  # degrees the plaque leans back from vertical

STALL_LIGHT = (0.0, 4.0, -3.3)
FASCIA_CENTER_Y = (STALL_OPENING_HEIGHT + STALL_TOP) / 2

# --- The mall ------------------------------------------------------------------

STALL_COUNT = 10
STALL_ROWS = STALL_COUNT // 2

CONCOURSE_HALF_WIDTH = 4.5
MALL_HALF_WIDTH = CONCOURSE_HALF_WIDTH + STALL_OUTER_DEPTH  # 11.1
CEILING = 6.5

LOBBY_FRONT_Z = 10.0  # inner face of the entrance wall
LOBBY_BACK_Z = -8.0  # inner face of the wall the concourse opens through
WALL = 0.2
CONCOURSE_START_Z = LOBBY_BACK_Z - WALL  # -8.2
CONCOURSE_END_Z = CONCOURSE_START_Z - STALL_ROWS * STALL_PITCH  # -42.2
CONCOURSE_OPENING_HEIGHT = STALL_TOP

TILE = 0.6
FOUNTAIN = (0.0, 0.0, 1.0)
# The falls: water spilling from one basin of the fountain into the next, as
# (radius at the lip, radius where it lands, height of the lip, height of the
# water it lands in). The water's ripples spread from where it lands.
FOUNTAIN_FALLS = [(1.42, 1.56, 1.67, 0.42), (0.43, 0.5, 2.55, 1.62)]
FOUNTAIN_SEGMENTS = 48


def stall_world(number: int) -> Placement:
    """Where stall `number` (1-based) stands in the mall.

    Odd numbers are on the left of the concourse (x < 0), even on the right;
    numbers rise as you walk away from the lobby.
    """
    row = (number - 1) // 2
    z = CONCOURSE_START_Z - STALL_PITCH / 2 - STALL_PITCH * row
    if number % 2 == 1:
        return Placement(-CONCOURSE_HALF_WIDTH, 0.0, z, 90.0)
    return Placement(CONCOURSE_HALF_WIDTH, 0.0, z, -90.0)


def bay_z(row: int) -> tuple[float, float]:
    """The (far, near) z range of concourse bay `row` (0 is next to the lobby)."""
    near = CONCOURSE_START_Z - STALL_PITCH * row
    return near - STALL_PITCH, near


SPAWN_POINTS = [(x, 1.25, z) for z in (8.3, 7.0) for x in (-3.6, -1.8, 0.0, 1.8, 3.6)]

# (x, z, yaw) of lobby and concourse furniture.
LOBBY_PILLARS = [(-6.6, 5.2), (6.6, 5.2), (-6.6, -3.4), (6.6, -3.4)]
# The palms' leaves reach 1.9 m: any closer to the front and back walls and they
# come out on the other side, in the casino and the first stalls.
LOBBY_PALMS = [
    (-9.6, 7.75),
    (9.6, 7.75),
    (-9.6, -5.75),
    (9.6, -5.75),
    (-6.1, 7.75),
    (6.1, 7.75),
]
# Four benches around the fountain, each facing it.
LOBBY_BENCHES = [
    (0.0, 5.7, 180.0),
    (0.0, -3.7, 0.0),
    (-4.7, 1.0, 90.0),
    (4.7, 1.0, -90.0),
]
# The ceiling lights, kept well away from the pillars: a light right beside one
# throws a slab of shadow across half a wall.
LOBBY_LIGHTS = [(-3.4, 5.6), (3.4, 5.6), (0.0, -4.5)]
# Each shows a game of its own (game/scripts/world/arcade_row.gd), in this order.
LOBBY_ARCADES = [(-10.55, 0.4, 90.0), (-10.55, 1.5, 90.0), (-10.55, 2.6, 90.0)]

# An arcade cabinet's screen, in the cabinet's own space: its center, and the
# width and height of the glass.
ARCADE_SCREEN = (0.0, 1.37, 0.125)
ARCADE_SCREEN_SIZE = (0.62, 0.54)

# --- The casino ----------------------------------------------------------------
# A room beyond the lobby's front wall, reached through the entrance doors
# under the EXIT sign. It runs from CASINO_START_Z towards +Z.

DOOR_HALF_WIDTH = 1.6  # the doorway through the lobby's front wall
DOOR_HEIGHT = 3.0
CASINO_HALF_WIDTH = 8.4
CASINO_DEPTH = 13.2
CASINO_START_Z = LOBBY_FRONT_Z + WALL  # 10.2
CASINO_END_Z = CASINO_START_Z + CASINO_DEPTH  # 23.4
CASINO_CEILING = 5.0
CASINO_CARPET_EXTENT = 3.6  # meters one repeat of the carpet's pattern covers
CASINO_NEON = (4.03, 4.22)  # heights of the teal and the coral tube on its walls
# The neon sign on the back wall: its middle (x, y), and half its size.
CASINO_SIGN = (0.0, 2.85, 3.1, 0.8)
SUIT_HEIGHT = 3.0  # middle of the neon card suits, one above each slot machine
BULB_STRIP = 0.04  # width of a strip of chasing bulbs
CASINO_LINING = 0.06  # the casino's own face on the lobby's front wall

# Slot machines stand against the side walls, facing the room: 1-4 on the
# left as you come in from the lobby (x > 0), 5-8 on the right. (x, z, yaw).
SLOT_SIZE = (0.8, 1.95, 0.7)  # width, height, depth; a machine faces +Z
_SLOT_X = CASINO_HALF_WIDTH - 0.42
SLOT_MACHINES = [(_SLOT_X, z, -90.0) for z in (13.0, 15.0, 17.0, 19.0)] + [
    (-_SLOT_X, z, 90.0) for z in (13.0, 15.0, 17.0, 19.0)
]
# The reel window on a machine's front, in the machine's own space: its
# center, and the width and height of the glass. game/scripts/casino draws
# the reels there.
SLOT_WINDOW = (0.0, 1.2, 0.152)
SLOT_WINDOW_SIZE = (0.6, 0.42)

# The roulette table stands in the middle of the room, its long side along X.
# In its own space the wheel is at the -X end and the betting layout runs
# towards +X, to be read from the +Z side; the map turns the table half way
# round so that side faces the door. (x, y, z, yaw).
ROULETTE_TABLE = (0.0, 0.0, 17.2, 180.0)
ROULETTE_TOP = 0.92  # height of the felt
ROULETTE_HALF = (2.5, 0.95)  # half length (x) and half width (z) of the top
ROULETTE_RAIL = 0.12  # width of the padded rail around the top
ROULETTE_WHEEL = (-1.58, 0.0)  # wheel center on the table (x, z)
ROULETTE_WHEEL_RADIUS = 0.6  # of the spinning part
ROULETTE_BALL_RADIUS = 0.47  # where the ball rests in a pocket
ROULETTE_BALL_TRACK = 0.66  # where it runs before it drops
# Pockets clockwise as seen from above, the way a European wheel is numbered.
# game/scripts/casino/roulette.gd has the same list.
ROULETTE_POCKETS = [
    0, 32, 15, 19, 4, 21, 2, 25, 17, 34, 6, 27, 13, 36, 11, 30, 8, 23, 10,
    5, 24, 16, 33, 1, 20, 14, 31, 9, 22, 18, 29, 7, 28, 12, 35, 3, 26,
]  # fmt: skip
ROULETTE_REDS = {1, 3, 5, 7, 9, 12, 14, 16, 18, 19, 21, 23, 25, 27, 30, 32, 34, 36}

# The betting layout painted on the felt, in the table's own space. Numbers
# run 1-36 in twelve columns of three along +X; a player standing at the +Z
# side reads 1, 2, 3 going away from them. Zero sits at the wheel end.
ROULETTE_CELL = (0.22, 0.26)  # a number's box: along x, along z
ROULETTE_GRID_X = -0.56  # where the first column starts
ROULETTE_GRID_Z = 0.19  # the near edge of the number grid (numbers go to -Z)
ROULETTE_OUTSIDE = 0.2  # depth (z) of each row of outside bets


def roulette_spots() -> list[tuple[str, float, float, float, float]]:
    """Every place a bet can go: (name, center x, center z, size x, size z) in
    the table's space, in the order the game numbers them: the numbers 0-36,
    then red, black, odd, even, low, high, the three dozens and the three
    columns (see game/scripts/casino/roulette.gd)."""
    cw, cd = ROULETTE_CELL
    gx, gz = ROULETTE_GRID_X, ROULETTE_GRID_Z
    spots = [("0", gx - cw / 2, gz - 1.5 * cd, cw, 3 * cd)]
    for number in range(1, 37):
        column, row = (number - 1) // 3, (number - 1) % 3
        spots.append(
            (str(number), gx + (column + 0.5) * cw, gz - (row + 0.5) * cd, cw, cd)
        )
    out = ROULETTE_OUTSIDE
    # Even-money bets in the row nearest the player, dozens between them and
    # the numbers.
    even_z, dozen_z = gz + 1.5 * out, gz + 0.5 * out
    order = {"low": 0, "even": 1, "red": 2, "black": 3, "odd": 4, "high": 5}
    for name in ("red", "black", "odd", "even", "low", "high"):
        spots.append((name, gx + (order[name] + 0.5) * 2 * cw, even_z, 2 * cw, out))
    for dozen in range(3):
        spots.append(
            (f"dozen{dozen + 1}", gx + (dozen + 0.5) * 4 * cw, dozen_z, 4 * cw, out)
        )
    # Column bets at the far end of each row of numbers.
    for row in range(3):
        spots.append(
            (f"column{row + 1}", gx + 12.5 * cw, gz - (row + 0.5) * cd, cw, cd)
        )
    return spots


# The board hanging over the table that says how the round stands: its
# center and size (width, height, thickness), in the table's space.
ROULETTE_SIGN = (0.4, 2.75, 0.0)
ROULETTE_SIGN_SIZE = (2.6, 0.62, 0.08)

# The card tables stand beyond the roulette table: baccarat on the right as
# you come in from the lobby (x < 0), blackjack on the left and poker between
# them. All three are the same half-round table. In its own space the origin
# is the center of the curve; the players stand round the curve on the +Z
# side and the dealer's straight edge is CARD_TABLE_BACK behind the origin.
# The map turns them half way round, so the players' side faces the door.
# (x, y, z, yaw).
BACCARAT_TABLE = (-4.2, 0.0, 21.5, 180.0)
BLACKJACK_TABLE = (4.2, 0.0, 21.5, 180.0)
POKER_TABLE = (0.0, 0.0, 21.5, 180.0)  # between the two, under the neon sign
CARD_TABLE_RADIUS = 1.3
CARD_TABLE_BACK = 0.35
CARD_TABLE_TOP = ROULETTE_TOP
CARD_TABLE_RAIL = 0.12  # width of the padded rail round the curve
# The board hanging over a card table: its center and size (width, height,
# thickness), in the table's space.
CARD_SIGN = (0.0, 2.75, 0.1)
CARD_SIGN_SIZE = (2.3, 0.62, 0.08)
# Where the game lays cards on each table, in the table's space: the center
# (x, z) of the patch of cloth and its size across (x) and deep (z), then how
# wide one card lies. game/scripts/casino draws the cards there.
BACCARAT_CARDS = (0.0, 0.05, 1.5, 0.5, 0.2)
BLACKJACK_CARDS = (0.0, 0.42, 1.4, 1.3, 0.18)
POKER_CARDS = (0.0, 0.42, 2.1, 1.3, 0.12)
# The places round the poker table's curve, in the order the play goes: the
# direction of each from the table's origin, in degrees from +X round
# towards the players' side, and how far out the ring is where that player's
# chips stand. The game lays each player's cards and bets between their ring
# and the middle (game/scripts/casino/poker_table.gd).
POKER_SEATS = (18.0, 54.0, 90.0, 126.0, 162.0)
POKER_SEAT_RADIUS = 1.04
# The ring in the middle of the cloth where the pot stands: (x, z).
POKER_POT = (0.0, 0.3)
# The poker table stands under the neon sign on the back wall, so in place of
# a hanging board it has a placard standing on the cloth at the dealer's
# right: where its middle is (x, z), and its size (width, height, thickness).
POKER_PLACARD = (-0.88, -0.2)
POKER_PLACARD_SIZE = (0.62, 0.32, 0.03)
# The three bets painted on the baccarat table, in the order the game numbers
# them (game/scripts/casino/baccarat.gd): (name, center x, center z, size x,
# size z). Each has its name in the half further from the players, and the
# chips stand in the nearer half, BACCARAT_CHIPS towards them from its center.
BACCARAT_SPOTS = [
    ("player", -0.56, 0.66, 0.5, 0.34),
    ("banker", 0.56, 0.66, 0.5, 0.34),
    ("tie", 0.0, 0.92, 0.5, 0.34),
]
BACCARAT_CHIPS = 0.1
# A betting chip: the game piles them on the tables, one for each token bet
# (game/scripts/casino/chip_stacks.gd, whose RADIUS and HEIGHT must match).
CHIP_RADIUS = 0.034
CHIP_HEIGHT = 0.011

# Furniture: (x, z) of the palms in the corners by the back wall.
CASINO_PALMS = [(-7.5, 22.5), (7.5, 22.5)]
CASINO_LIGHT = (0.0, 4.4, 17.3)  # the one light that casts shadows
