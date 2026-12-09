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
    "panel_blue": Surface(_BLUE, 0.55, detail="panel"),
    "ceiling": Surface(_CHARCOAL_SOFT, 0.95, detail="ceiling"),
    "carpet_blue": Surface(_BLUE, 1.0, detail="carpet"),
    "carpet_blue_dark": Surface(_BLUE_DARK, 1.0, detail="carpet"),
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
    "screen": Surface(mix("muted", "neutral", 0.25), 0.2, 1.0),
    "water": Surface(mix("secondary", "neutral", 0.15), 0.08, 0.35),
    "glass_night": Surface(mix("muted", "primary", 0.55), 0.1, 0.25),
    "leaf": Surface(_TEAL, 0.6, two_sided=True),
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
LOBBY_PALMS = [
    (-9.6, 8.6),
    (9.6, 8.6),
    (-9.6, -6.6),
    (9.6, -6.6),
    (-5.6, 8.9),
    (5.6, 8.9),
]
# Four benches around the fountain, each facing it.
LOBBY_BENCHES = [
    (0.0, 5.7, 180.0),
    (0.0, -3.7, 0.0),
    (-4.7, 1.0, 90.0),
    (4.7, 1.0, -90.0),
]
LOBBY_ARCADES = [(-10.55, 0.4, 90.0), (-10.55, 1.5, 90.0), (-10.55, 2.6, 90.0)]
