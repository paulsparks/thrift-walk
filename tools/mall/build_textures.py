"""Draws the tiling detail textures for the retro mall and writes them as PNGs.

Run from the repository root (needs numpy, nothing else):

    python3 tools/mall/build_textures.py

Outputs game/resources/textures/mall/<detail>_{albedo,normal,roughness}.png for
every entry of `layout.DETAILS`, plus water_normal.png and slot_symbols.png
(the pictures on the slot machines' reels), each with the Godot import
settings it needs.

Nothing here is a photograph or comes from anywhere else: every texture is
made from filtered random noise and a few measured shapes (grout lines,
grooves, ceiling grid), so there is nothing to license. Albedo textures are
grayscale and only ever darken a material, which keeps every surface a shade
of one of the five palette colors. The slot symbols are flat shapes in the
palette colors themselves.
"""

from __future__ import annotations

import struct
import zlib
from pathlib import Path

import numpy as np

import layout as L

OUT = Path(__file__).resolve().parent.parent.parent / "game/resources/textures/mall"
MM = 0.001

# --- Building blocks ---------------------------------------------------------------


def noise(size: int, low: float, high: float, seed: int, stretch: float = 1.0):
    """Random values that tile seamlessly, with mean 0 and deviation 1.

    Keeps detail between `low` and `high` cycles per texture. `stretch` above 1
    draws the detail out along x, like brushed metal.
    """
    white = np.random.default_rng(seed).standard_normal((size, size))
    cycles = np.fft.fftfreq(size) * size
    fx, fy = np.meshgrid(cycles * stretch, cycles)
    radius = np.hypot(fx, fy)
    keep = np.exp(-((radius / high) ** 2)) * (1 - np.exp(-((radius / low) ** 2)))
    out = np.fft.ifft2(np.fft.fft2(white) * keep).real
    return (out - out.mean()) / out.std()


def smoothstep(edge0: float, edge1: float, value):
    t = np.clip((value - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3 - 2 * t)


def grid(size: int, cells: int):
    """For each pixel: which cell it is in (x, y) and how far it is from the
    nearest cell edge along x and along y, as a fraction of a cell."""
    position = (np.arange(size) + 0.5) / size * cells
    index = np.floor(position).astype(int)
    inside = position - index
    edge = np.minimum(inside, 1 - inside)
    cell_x, cell_y = np.meshgrid(index, index)
    edge_x, edge_y = np.meshgrid(edge, edge)
    return cell_x, cell_y, edge_x, edge_y


def normal_map(height, extent: float):
    """An OpenGL-style (green up) normal map of a height field in meters that
    repeats every `extent` meters."""
    per_pixel = extent / height.shape[0]
    across = (np.roll(height, -1, axis=1) - np.roll(height, 1, axis=1)) / (
        2 * per_pixel
    )
    down = (np.roll(height, -1, axis=0) - np.roll(height, 1, axis=0)) / (2 * per_pixel)
    normal = np.stack([-across, down, np.ones_like(height)], axis=-1)
    normal /= np.linalg.norm(normal, axis=-1, keepdims=True)
    return normal * 0.5 + 0.5


def write_png(path: Path, image) -> None:
    """`image` is height x width (gray) or height x width x 3 (color)
    or x 4 (color and opacity), values 0..1."""
    data = (np.clip(image, 0.0, 1.0) * 255 + 0.5).astype(np.uint8)
    color_type = 0 if data.ndim == 2 else {3: 2, 4: 6}[data.shape[2]]
    rows = data.reshape(data.shape[0], -1)
    raw = np.hstack([np.zeros((rows.shape[0], 1), np.uint8), rows]).tobytes()

    def chunk(kind: bytes, body: bytes) -> bytes:
        return (
            struct.pack(">I", len(body))
            + kind
            + body
            + struct.pack(">I", zlib.crc32(kind + body))
        )

    header = struct.pack(
        ">IIBBBBB", data.shape[1], data.shape[0], 8, color_type, 0, 0, 0
    )
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )
    print(f"wrote {path.name}: {path.stat().st_size // 1024} KiB")


# Lossless, with mipmaps, and never switched to GPU compression when the editor
# notices the texture in 3D: the web build has to run on phones and desktops
# alike, and no compressed format works on both.
IMPORT = """[remap]

importer="texture"
type="CompressedTexture2D"

[params]

compress/mode=0
compress/normal_map={normal}
mipmaps/generate=true
roughness/mode=0
detect_3d/compress_to=0
"""


def save(name: str, image, normal: bool = False) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / f"{name}.png"
    write_png(path, image)
    settings = path.with_name(path.name + ".import")
    # Godot fills in the rest of the file on its first import; after that the
    # settings are Godot's to keep.
    if not settings.exists():
        settings.write_text(IMPORT.format(normal=2 if normal else 0))


# --- The textures --------------------------------------------------------------------


def tile(detail: L.Detail) -> None:
    """Glazed floor tiles with a beveled edge and a recessed grout line."""
    size, cells = detail.size, round(detail.extent / L.TILE)
    cell_x, cell_y, edge_x, edge_y = grid(size, cells)
    edge = np.minimum(edge_x, edge_y) * L.TILE  # meters from the tile's edge
    grout, bevel = 3.5 * MM, 7 * MM
    face = smoothstep(grout, grout + bevel, edge)  # 0 in the grout, 1 on the tile
    tone = np.random.default_rng(11).uniform(-1, 1, (cells, cells))[cell_y, cell_x]

    height = face * 1.6 * MM + noise(size, 2, 9, 12) * 0.12 * MM * face
    height += noise(size, 40, 160, 13) * 0.015 * MM
    save("tile_normal", normal_map(height, detail.extent), normal=True)

    glaze = 0.96 + 0.02 * tone + 0.007 * noise(size, 2, 10, 14)
    flecks = smoothstep(1.9, 2.6, noise(size, 50, 110, 15)) * 0.08
    save("tile_albedo", 0.56 + (glaze - flecks - 0.56) * face)

    polish = 0.27 + 0.05 * noise(size, 3, 14, 16) + 0.03 * tone
    save("tile_roughness", 1.0 + (polish - 1.0) * face)


def plaster(detail: L.Detail) -> None:
    """Painted plaster: gentle trowel marks under an orange-peel paint skin."""
    size = detail.size
    height = noise(size, 4, 24, 21) * 0.5 * MM + noise(size, 40, 130, 22) * 0.1 * MM
    save("plaster_normal", normal_map(height, detail.extent), normal=True)
    save("plaster_albedo", 0.965 + 0.008 * noise(size, 1.5, 7, 23))


def carpet(detail: L.Detail) -> None:
    """Hard-wearing loop-pile carpet with lighter and darker flecks."""
    size = detail.size
    loops = noise(size, 70, 150, 31)
    height = loops * 0.45 * MM + noise(size, 4, 16, 32) * 0.5 * MM
    save("carpet_normal", normal_map(height, detail.extent), normal=True)
    shade = 0.8 + 0.07 * loops + 0.03 * noise(size, 2, 8, 33)
    shade += smoothstep(1.7, 2.3, noise(size, 60, 120, 34)) * 0.12
    shade -= smoothstep(1.7, 2.3, noise(size, 60, 120, 35)) * 0.2
    save("carpet_albedo", shade)


def ceiling(detail: L.Detail) -> None:
    """Suspended acoustic tiles: a metal grid, pinholes and shallow fissures."""
    size, cells = detail.size, round(detail.extent / L.TILE)
    _, _, edge_x, edge_y = grid(size, cells)
    edge = np.minimum(edge_x, edge_y) * L.TILE
    bar = 1 - smoothstep(11 * MM, 13 * MM, edge)  # 1 on the grid bars
    holes = smoothstep(2.1, 2.5, noise(size, 45, 100, 41))
    fissures = smoothstep(
        0.75, 0.95, np.abs(noise(size, 5, 22, 42, stretch=3.0)) * -1 + 1
    )
    fissures *= smoothstep(0.2, 0.9, noise(size, 2, 6, 43))
    pits = np.clip(holes + 0.6 * fissures, 0, 1) * (1 - bar)

    height = bar * 5 * MM - pits * 1.2 * MM + noise(size, 60, 140, 44) * 0.03 * MM
    save("ceiling_normal", normal_map(height, detail.extent), normal=True)
    board = 0.8 + 0.02 * noise(size, 3, 12, 45) - 0.3 * pits
    save("ceiling_albedo", board + (1.0 - board) * bar)


def panel(detail: L.Detail) -> None:
    """Laminate wall panels: a groove every 30 cm and a faint brushed grain."""
    size = detail.size
    _, _, edge_x, _ = grid(size, round(detail.extent / 0.3))
    groove = 1 - smoothstep(2.5 * MM, 6 * MM, edge_x * 0.3)
    grain = noise(size, 30, 200, 51, stretch=12.0)
    height = -groove * 2.2 * MM + grain * 0.02 * MM
    save("panel_normal", normal_map(height, detail.extent), normal=True)
    save("panel_albedo", 0.96 + 0.015 * grain - 0.4 * groove)


def grain(detail: L.Detail) -> None:
    """Satin paint and powder coat: just enough texture to break up highlights."""
    size = detail.size
    height = noise(size, 12, 60, 61) * 0.06 * MM
    save("grain_normal", normal_map(height, detail.extent), normal=True)
    save("grain_albedo", 0.975 + 0.006 * noise(size, 2, 9, 62))


def water() -> None:
    """Ripples. The water shader slides two copies of this across each other."""
    height = noise(256, 2.5, 9, 71) * 9 * MM
    save("water_normal", normal_map(height, L.WATER_EXTENT), normal=True)


# --- The casino's carpet --------------------------------------------------------------


def casino_carpet() -> None:
    """Swirling medallions strung on waving ribbons, woven in the palette's
    colors. Only the pattern: the shader adds the pile (casino_carpet.gdshader)."""
    size, fine = 1024, 3
    span = (np.arange(size * fine) + 0.5) / (size * fine)
    u, v = np.meshgrid(span, span)
    tau = 2 * np.pi
    ground = L.mix("muted", "primary", 0.72)
    shade = L.mix("muted", "primary", 0.55)
    teal, teal_dark = L.mix("secondary", "primary", 0.25), L.mix("secondary", "primary", 0.6)
    coral, coral_dark = L.mix("accent", "primary", 0.15), L.mix("accent", "primary", 0.5)
    cream = L.mix("neutral", "primary", 0.2)

    image = np.empty((*u.shape, 3), np.float32)
    image[:] = ground

    def paint(mask, color) -> None:
        image[mask] = color

    def around(x: float, y: float):
        """Distance and direction from a point, the short way round the tile."""
        dx, dy = (u - x + 0.5) % 1 - 0.5, (v - y + 0.5) % 1 - 0.5
        return np.hypot(dx, dy), np.arctan2(dy, dx)

    # Fine waves in the ground, then two families of ribbons crossing on it.
    wave = (6 * v + 0.35 * np.sin(tau * 2 * u) + 0.5) % 1
    paint(np.abs(wave - 0.5) < 0.09, shade)
    for sign, main, edge in ((1, teal_dark, teal), (-1, coral_dark, coral)):
        run = (v - sign * u + 0.055 * np.sin(tau * (v + sign * u)) + 0.5) % 1 - 0.5
        paint(np.abs(run) < 0.05, main)
        paint(np.abs(np.abs(run) - 0.05) < 0.007, edge)
        paint(np.abs(run) < 0.006, edge)

    def medallion(x, y, radius, arms, twist, light, dark) -> None:
        r, turn = around(x, y)
        r = r / radius
        paint(r < 1.0, ground)
        swirl = np.sin(arms * turn + twist * np.sqrt(r) * tau)
        paint((r < 0.9) & (swirl > 0.0), dark)
        paint((r < 0.9) & (swirl > 0.55), light)
        paint(np.abs(r - 0.95) < 0.045, cream)
        paint(r < 0.34, ground)
        paint(np.abs(r - 0.33) < 0.035, cream)
        petals = 0.2 + 0.07 * np.cos(8 * turn)
        paint(r < petals, coral if light is teal else teal)

    medallion(0.0, 0.0, 0.235, 9, 1.1, teal, teal_dark)
    medallion(0.5, 0.5, 0.2, 7, -1.1, coral, coral_dark)
    # Stars in the gaps, with beads round them.
    for x, y in ((0.5, 0.0), (0.0, 0.5)):
        r, turn = around(x, y)
        paint(r < 0.055 + 0.03 * np.cos(4 * turn), cream)
        paint(r < 0.028, coral)
        for k in range(8):
            angle = tau * (k + 0.5) / 8
            bead, _ = around(x + 0.115 * np.cos(angle), y + 0.115 * np.sin(angle))
            paint(bead < 0.011, teal if k % 2 else coral)

    small = image.reshape(size, fine, size, fine, 3).mean(axis=(1, 3))
    save("casino_carpet", small)


# --- Slot machine symbols -----------------------------------------------------------

SYMBOL = 128  # pixels along each edge of one symbol
_FINE = 4  # each pixel is the average of this many samples along each edge


def _canvas():
    """Sample positions across one symbol: x and y from -1 to 1, y up."""
    span = (np.arange(SYMBOL * _FINE) + 0.5) / (SYMBOL * _FINE) * 2 - 1
    return np.meshgrid(span, -span)


def _polygon(x, y, points):
    """Which samples lie inside a polygon (even-odd rule)."""
    inside = np.zeros(x.shape, bool)
    for (ax, ay), (bx, by) in zip(points, points[1:] + points[:1], strict=True):
        if ay == by:
            continue
        crosses = (ay > y) != (by > y)
        at = ax + (y - ay) * (bx - ax) / (by - ay)
        inside ^= crosses & (x < at)
    return inside


def _stroke(x, y, a, b, width):
    """Which samples lie within `width` / 2 of the line from a to b."""
    (ax, ay), (bx, by) = a, b
    along = np.clip(
        ((x - ax) * (bx - ax) + (y - ay) * (by - ay))
        / ((bx - ax) ** 2 + (by - ay) ** 2),
        0,
        1,
    )
    return np.hypot(x - ax - along * (bx - ax), y - ay - along * (by - ay)) < width / 2


def _seven(x, y):
    shape = [
        (-0.58, 0.72), (0.62, 0.72), (0.62, 0.42), (0.02, -0.76),
        (-0.36, -0.76), (0.2, 0.38), (-0.58, 0.38),
    ]  # fmt: skip
    return [(_polygon(x, y, shape), "accent")]


def _coin(x, y):
    """A token, as the counter in the corner of the screen draws it."""
    radius = np.hypot(x, y)
    return [(radius < 0.74, "secondary"), ((radius > 0.4) & (radius < 0.52), "neutral")]


def _star(x, y):
    points = []
    for i in range(10):
        radius, angle = (0.82 if i % 2 == 0 else 0.36), np.pi / 2 + i * np.pi / 5
        points.append((radius * np.cos(angle), radius * np.sin(angle) - 0.04))
    return [(_polygon(x, y, points), "muted")]


def _diamond(x, y):
    return [
        (np.abs(x) / 0.58 + np.abs(y) / 0.8 < 1, "secondary"),
        (np.abs(x + 0.1) / 0.16 + np.abs(y - 0.18) / 0.24 < 1, "neutral"),
    ]


def _bar(x, y):
    layers = []
    for center in (0.46, 0.0, -0.46):
        layers.append(((np.abs(x) < 0.74) & (np.abs(y - center) < 0.17), "primary"))
        layers.append(((np.abs(x) < 0.6) & (np.abs(y - center) < 0.035), "neutral"))
    return layers


def _cherry(x, y):
    stems = _stroke(x, y, (-0.34, -0.2), (0.14, 0.72), 0.1) | _stroke(
        x, y, (0.38, -0.12), (0.14, 0.72), 0.1
    )
    leaf = np.hypot((x - 0.42) / 0.3, (y - 0.62) / 0.13) < 1
    fruit = (np.hypot(x + 0.36, y + 0.38) < 0.34) | (np.hypot(x - 0.4, y + 0.3) < 0.34)
    shine = (np.hypot(x + 0.46, y + 0.26) < 0.08) | (np.hypot(x - 0.3, y + 0.18) < 0.08)
    return [
        (stems | leaf, "secondary"),
        (fruit, "accent"),
        (shine, "neutral"),
    ]


# In the order game/scripts/casino/slots.gd numbers them.
SLOT_SYMBOLS = [_seven, _coin, _star, _diamond, _bar, _cherry]


def slot_symbols() -> None:
    """The pictures on the slot machines' reels, one above the other on reel
    paper. The game cuts this up and lays out each reel from it."""
    x, y = _canvas()
    paper = np.array(L.rgb(L.PALETTE["neutral"]))
    cells = []
    for draw in SLOT_SYMBOLS:
        cell = np.broadcast_to(paper, (*x.shape, 3)).copy()
        for mask, color in draw(x, y):
            cell[mask] = L.rgb(L.PALETTE[color])
        cell = cell.reshape(SYMBOL, _FINE, SYMBOL, _FINE, 3).mean(axis=(1, 3))
        cells.append(cell)
    save("slot_symbols", np.concatenate(cells, axis=0))


def _oval(x, y, cx, cy, rx, ry):
    return np.hypot((x - cx) / rx, (y - cy) / ry) < 1


def _rect(x, y, x0, y0, x1, y1):
    return (x > x0) & (x < x1) & (y > y0) & (y < y1)


def _teapot(x, y):
    handle = _oval(x, y, 0.62, -0.05, 0.32, 0.38) & ~_oval(x, y, 0.6, -0.05, 0.18, 0.24)
    spout = _stroke(x, y, (-0.5, -0.25), (-0.88, 0.3), 0.2)
    body = _oval(x, y, 0, -0.18, 0.66, 0.54)
    return [
        (handle | spout, "accent"),
        (body, "accent"),
        (body & (np.abs(y + 0.18) < 0.13), "neutral"),
        (_oval(x, y, 0, 0.36, 0.36, 0.12), "neutral"),
        (_oval(x, y, 0, 0.55, 0.11, 0.11), "accent"),
        (_rect(x, y, -0.36, -0.8, 0.36, -0.66), "neutral"),
    ]


def _lamp(x, y):
    shade = _polygon(x, y, [(-0.62, 0.02), (-0.34, 0.86), (0.34, 0.86), (0.62, 0.02)])
    return [
        (_rect(x, y, -0.06, -0.6, 0.06, 0.1), "neutral"),
        (_oval(x, y, 0, -0.42, 0.24, 0.28), "secondary"),
        (_rect(x, y, -0.36, -0.86, 0.36, -0.7), "muted"),
        (shade, "neutral"),
        (shade & (np.abs(y - 0.14) < 0.06), "accent"),
    ]


def _sneaker(x, y):
    upper = _polygon(
        x,
        y,
        [
            (-0.86, -0.4),
            (-0.82, 0.5),
            (-0.3, 0.5),
            (-0.1, 0.16),
            (0.5, -0.04),
            (0.86, -0.24),
            (0.88, -0.4),
        ],
    )
    laces = np.zeros(x.shape, bool)
    for at in (-0.12, 0.06, 0.24):
        laces |= _stroke(x, y, (at - 0.1, 0.0), (at + 0.06, 0.22), 0.06)
    return [
        (upper, "secondary"),
        (upper & (x > 0.52), "neutral"),
        (_polygon(x, y, [(-0.6, -0.3), (-0.42, -0.3), (-0.1, 0.1), (-0.3, 0.1)]), "accent"),
        (laces & upper, "neutral"),
        (_rect(x, y, -0.9, -0.6, 0.92, -0.38), "neutral"),
        (_rect(x, y, -0.9, -0.54, 0.92, -0.48), "accent"),
    ]


def _boombox(x, y):
    layers = [
        (_rect(x, y, -0.6, 0.3, 0.6, 0.66) & ~_rect(x, y, -0.5, 0.3, 0.5, 0.56), "neutral"),
        (_rect(x, y, -0.92, -0.56, 0.92, 0.38), "muted"),
        (_rect(x, y, -0.92, 0.2, 0.92, 0.28), "accent"),
        (_rect(x, y, -0.2, -0.3, 0.2, 0.06), "neutral"),
    ]
    for side in (-0.56, 0.56):
        layers += [
            (_oval(x, y, side, -0.16, 0.3, 0.3), "neutral"),
            (_oval(x, y, side, -0.16, 0.23, 0.23), "primary"),
            (_oval(x, y, side, -0.16, 0.09, 0.09), "secondary"),
        ]
    for reel in (-0.09, 0.09):
        layers.append((_oval(x, y, reel, -0.12, 0.06, 0.06), "primary"))
    return layers


def _vase(x, y):
    stems = _stroke(x, y, (0, 0), (-0.3, 0.6), 0.06) | _stroke(x, y, (0, 0), (0.3, 0.5), 0.06)
    body = _oval(x, y, 0, -0.45, 0.42, 0.42) | _rect(x, y, -0.18, -0.2, 0.18, 0.1)
    layers = [
        (stems, "secondary"),
        (body, "muted"),
        (body & (np.abs(y + 0.45 + 0.08 * np.sign(np.sin(x * 22))) < 0.05), "neutral"),
        (_rect(x, y, -0.25, 0.06, 0.25, 0.15), "neutral"),
    ]
    for fx, fy, color in ((-0.3, 0.62, "accent"), (0.3, 0.52, "neutral")):
        reach = 0.2 + 0.07 * np.cos(5 * np.arctan2(y - fy, x - fx))
        layers.append((np.hypot(x - fx, y - fy) < reach, color))
        layers.append((_oval(x, y, fx, fy, 0.08, 0.08), "primary"))
    return layers


def _teddy(x, y):
    fur = _oval(x, y, 0, 0.32, 0.44, 0.4) | _oval(x, y, 0, -0.4, 0.46, 0.46)
    ears, inner = np.zeros(x.shape, bool), np.zeros(x.shape, bool)
    limbs = np.zeros(x.shape, bool)
    for side in (-1, 1):
        ears |= _oval(x, y, side * 0.36, 0.66, 0.19, 0.19)
        inner |= _oval(x, y, side * 0.36, 0.66, 0.1, 0.1)
        limbs |= _oval(x, y, side * 0.5, -0.2, 0.2, 0.2)
        limbs |= _oval(x, y, side * 0.42, -0.72, 0.24, 0.2)
    eyes = _oval(x, y, -0.16, 0.4, 0.055, 0.055) | _oval(x, y, 0.16, 0.4, 0.055, 0.055)
    return [
        (ears | limbs | fur, "accent"),
        (inner | _oval(x, y, 0, -0.42, 0.28, 0.3), "neutral"),
        (_oval(x, y, 0, 0.2, 0.2, 0.15), "neutral"),
        (eyes | _oval(x, y, 0, 0.25, 0.07, 0.05), "primary"),
        (_oval(x, y, -0.14, -0.06, 0.14, 0.09), "secondary"),
        (_oval(x, y, 0.14, -0.06, 0.14, 0.09), "secondary"),
    ]


ARCADE_ITEMS = [_teapot, _lamp, _sneaker, _boombox, _vase, _teddy]


def arcade_items() -> None:
    """Things from a thrift store, one above the other on nothing: what the
    arcade screens show where no player's item does."""
    x, y = _canvas()
    cells = []
    for draw in ARCADE_ITEMS:
        cell = np.zeros((*x.shape, 4), np.float32)
        for mask, color in draw(x, y):
            cell[mask] = (*L.rgb(L.PALETTE[color]), 1.0)
        cell = cell.reshape(SYMBOL, _FINE, SYMBOL, _FINE, 4).mean(axis=(1, 3))
        # The color of what is there, not mixed with the nothing beside it.
        cell[..., :3] /= np.maximum(cell[..., 3:], 1e-6)
        cells.append(cell)
    save("arcade_items", np.concatenate(cells, axis=0))


def main() -> None:
    draw = {
        "tile": tile,
        "plaster": plaster,
        "carpet": carpet,
        "ceiling": ceiling,
        "panel": panel,
        "grain": grain,
    }
    for name, detail in L.DETAILS.items():
        draw[name](detail)
    water()
    casino_carpet()
    slot_symbols()
    arcade_items()


if __name__ == "__main__":
    main()
