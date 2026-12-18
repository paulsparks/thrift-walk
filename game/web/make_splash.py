"""Draw the game's boot splash: res://resources/branding/boot_splash.png.

The same picture is the loading screen of the web build (Godot copies it to
index.png and web/shell.html shows it while the engine downloads), so the
browser page and the engine's boot splash look the same.

Layout, top to bottom, on the casino navy: the teal circle and coral triangle
from icon.svg, a black sign board with "THRIFT WALK" in coral neon and "MALL"
in teal (SimplyMono Bold, like the sign over the lobby doors), and the denim
zigzag over a cream bar. The bottom fifth stays empty for the web page's
loading bar.

Run from the repository root with the project venv (needs Pillow):
    .devenv/state/venv/bin/python game/web/make_splash.py

The splash then needs a re-import (open the editor, or run
`godot --headless --path game --import`) and a fresh Web export.

shell.html inlines SimplyMono Bold as base64 WOFF2 (about 5 KB), cut down to
printable ASCII with fontTools (also in the venv):
    pyftsubset game/resources/fonts/SimplyMono-Bold.ttf \\
        --unicodes=U+0020-007E --flavor=woff2 --layout-features='' \\
        --no-hinting --desubroutinize --output-file=simplymono-bold.woff2
    base64 -w0 simplymono-bold.woff2
and the result replaces the data: URL in its @font-face rule.
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

GAME = Path(__file__).resolve().parent.parent
FONT = GAME / "resources" / "fonts" / "SimplyMono-Bold.ttf"
OUT = GAME / "resources" / "branding" / "boot_splash.png"

NAVY = (30, 34, 42)
TEAL = (0, 168, 150)
CORAL = (255, 75, 75)
CREAM = (244, 241, 222)
DENIM = (69, 123, 157)
BOARD = (20, 23, 28)  # the sign boards: near-black, as on the website
NEON_CORAL = (255, 107, 107)
NEON_TEAL = (47, 224, 203)

SIZE = 1600  # final square size in pixels
SS = 2  # supersampling factor for smooth edges


def s(v: float) -> int:
    return round(v * SS)


def glow(size: tuple[int, int], draw_fn, radius: float, alpha: float) -> Image.Image:
    """A blurred copy of whatever draw_fn paints, for a neon halo."""
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    draw_fn(ImageDraw.Draw(layer))
    halo = layer.filter(ImageFilter.GaussianBlur(s(radius)))
    r, g, b, a = halo.split()
    a = a.point(lambda p: int(p * alpha))
    return Image.merge("RGBA", (r, g, b, a))


def main() -> None:
    W = H = s(SIZE)
    img = Image.new("RGBA", (W, H), NAVY + (255,))
    d = ImageDraw.Draw(img)
    cx = W // 2

    # Icon shapes (icon.svg: circle at 176,196 r74; triangle 276,270 404,122
    # 404,270), scaled by k and centred as a group.
    k = 2.0
    left, right = 102, 404  # group bounds in icon units
    gx = SIZE / 2 - (left + right) / 2 * k
    gy = 230 - 122 * k

    def ix(x: float) -> int:
        return s(gx + x * k)

    def iy(y: float) -> int:
        return s(gy + y * k)

    r = s(74 * k)
    d.ellipse((ix(176) - r, iy(196) - r, ix(176) + r, iy(196) + r), fill=TEAL)
    d.polygon([(ix(276), iy(270)), (ix(404), iy(122)), (ix(404), iy(270))], fill=CORAL)
    shapes_bottom = gy + 270 * k

    # Sign board.
    title_font = ImageFont.truetype(str(FONT), s(132))
    sub_font = ImageFont.truetype(str(FONT), s(64))
    title = "THRIFT WALK"
    sub = "MALL"
    sub_tracking = s(64 * 0.6)

    tb = d.textbbox((0, 0), title, font=title_font, anchor="ls")
    title_w = tb[2] - tb[0]
    sub_ws = [d.textlength(ch, font=sub_font) for ch in sub]
    sub_w = sum(sub_ws) + sub_tracking * (len(sub) - 1)

    pad_x = s(72)
    board_w = title_w + 2 * pad_x
    board_top = s(shapes_bottom + 70)
    title_base = board_top + s(70) + (-tb[1])
    sub_base = title_base + s(118)
    board_bottom = sub_base + s(66)
    board = (cx - board_w // 2, board_top, cx + board_w // 2, board_bottom)

    # Coral then teal rails around the board, like the walls.
    border = s(10)
    d.rounded_rectangle(
        (board[0] - 2 * border, board[1] - 2 * border, board[2] + 2 * border, board[3] + 2 * border),
        radius=s(26),
        fill=CORAL,
    )
    d.rounded_rectangle(
        (board[0] - border, board[1] - border, board[2] + border, board[3] + border),
        radius=s(20),
        fill=TEAL,
    )
    d.rounded_rectangle(board, radius=s(14), fill=BOARD)

    title_x = cx - title_w // 2 - tb[0]

    def draw_sub(dr: ImageDraw.ImageDraw, fill) -> None:
        x = cx - sub_w / 2
        for ch, w in zip(sub, sub_ws):
            dr.text((x, sub_base), ch, font=sub_font, fill=fill, anchor="ls")
            x += w + sub_tracking

    def draw_title(dr: ImageDraw.ImageDraw, fill) -> None:
        dr.text((title_x, title_base), title, font=title_font, fill=fill, anchor="ls")

    img.alpha_composite(glow(img.size, lambda dr: draw_title(dr, CORAL + (255,)), 18, 1.0))
    img.alpha_composite(glow(img.size, lambda dr: draw_sub(dr, TEAL + (255,)), 10, 0.8))
    d = ImageDraw.Draw(img)
    draw_title(d, NEON_CORAL)
    draw_sub(d, NEON_TEAL)

    # Denim zigzag (icon.svg: peaks 50 apart, stroke 26, round caps).
    zk = 2.0
    steps = 6
    span = 50 * steps * zk
    z_top = (board_bottom / SS) + 2 * 10 + 90
    z0 = SIZE / 2 - span / 2
    pts = [(s(z0 + i * 50 * zk), s(z_top + (50 * zk if i % 2 == 0 else 0))) for i in range(steps + 1)]
    sw = s(26 * zk)
    d.line(pts, fill=DENIM, width=sw, joint="curve")
    for x, y in (pts[0], pts[-1]):
        d.ellipse((x - sw // 2, y - sw // 2, x + sw // 2, y + sw // 2), fill=DENIM)

    # Cream base bar under the zigzag, as in the icon.
    bar_top = z_top + 50 * zk + 32 * zk
    d.rectangle((s(z0), s(bar_top), s(z0 + span), s(bar_top + 22 * zk)), fill=CREAM)

    out = img.resize((SIZE, SIZE), Image.LANCZOS).convert("RGB")
    OUT.parent.mkdir(parents=True, exist_ok=True)
    out.save(OUT, optimize=True)
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes); content ends at y={bar_top + 22 * zk:.0f} of {SIZE}")


if __name__ == "__main__":
    main()
