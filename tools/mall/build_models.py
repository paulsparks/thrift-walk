"""Builds every retro mall model in Blender and exports each one as a .glb.

Run from the repository root:

    blender -b --factory-startup -P tools/mall/build_models.py

Outputs:
    game/resources/models/mall/*.glb   the models the game loads
    tools/mall/mall_kit.blend          every model in one file, for editing by hand
    tools/mall/colliders.json          collision boxes, read by build_scenes.py

All geometry below is written in Godot's coordinate system (+Y up, meters);
`Part.to_object` converts to Blender's Z-up space, and the glTF exporter
converts back, so numbers here match numbers in the Godot editor.
"""

from __future__ import annotations

import json
import math
import sys
from contextlib import contextmanager
from pathlib import Path

import bpy
from mathutils import Matrix, Vector

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import layout as L  # noqa: E402

OUT = HERE.parent.parent / "game" / "resources" / "models" / "mall"

Vec = tuple[float, float, float]
UV = tuple[float, float]

# --- Materials -----------------------------------------------------------------


def _linear(channel: float) -> float:
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def material(name: str) -> bpy.types.Material:
    """The plain-color version of a material from layout.MATERIALS. The game
    swaps in the textured version of every material that has a detail; see
    build_scenes.py."""
    existing = bpy.data.materials.get(name)
    if existing:
        return existing
    surface = L.MATERIALS[name]
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    mat.use_backface_culling = not surface.two_sided
    shader = mat.node_tree.nodes["Principled BSDF"]
    rgba = (*(_linear(c) for c in surface.color), 1.0)
    # Fully glowing materials (neon, light panels) get a black base, so room
    # lighting adds nothing and the glow keeps the palette color's hue.
    glowing = surface.emission >= 1.0
    shader.inputs["Base Color"].default_value = (
        (0.0, 0.0, 0.0, 1.0) if glowing else rgba
    )
    shader.inputs["Roughness"].default_value = surface.roughness
    shader.inputs["Metallic"].default_value = 0.0
    if surface.emission > 0:
        shader.inputs["Emission Color"].default_value = rgba
        shader.inputs["Emission Strength"].default_value = surface.emission
    mat.diffuse_color = rgba
    return mat


# --- Geometry helpers -----------------------------------------------------------


class Part:
    """Collects faces for one mesh object. Faces wind counter-clockwise when
    seen from outside, so normals point out of the surface.

    Texture coordinates are in meters, so a texture covers the same area on
    every surface; each material sets how many meters one repeat spans."""

    def __init__(self, name: str) -> None:
        self.name = name
        self.verts: list[Vec] = []
        self.faces: list[list[int]] = []
        self.face_materials: list[str] = []
        self.face_smooth: list[bool] = []
        self.face_uvs: list[list[UV]] = []
        self._local: list[Vec] = []  # each vertex before `at` moved it
        self._stack: list[Matrix] = [Matrix.Identity(4)]

    @contextmanager
    def at(self, x=0.0, y=0.0, z=0.0, yaw=0.0, pitch=0.0, roll=0.0):
        """Everything added inside is moved to (x, y, z) and rotated (degrees):
        yaw about +Y, then pitch about +X, then roll about +Z."""
        local = (
            Matrix.Translation((x, y, z))
            @ Matrix.Rotation(math.radians(yaw), 4, "Y")
            @ Matrix.Rotation(math.radians(pitch), 4, "X")
            @ Matrix.Rotation(math.radians(roll), 4, "Z")
        )
        self._stack.append(self._stack[-1] @ local)
        try:
            yield self
        finally:
            self._stack.pop()

    def _vert(self, point: Vec) -> int:
        world = self._stack[-1] @ Vector(point)
        self.verts.append((world.x, world.y, world.z))
        self._local.append(point)
        return len(self.verts) - 1

    def poly(
        self,
        points: list[Vec],
        mat: str,
        smooth: bool = False,
        uvs: list[UV] | None = None,
    ) -> None:
        self._face([self._vert(p) for p in points], mat, smooth, uvs)

    def _face(
        self,
        indices: list[int],
        mat: str,
        smooth: bool = False,
        uvs: list[UV] | None = None,
    ) -> None:
        self.faces.append(indices)
        self.face_materials.append(mat)
        self.face_smooth.append(smooth)
        self.face_uvs.append(uvs or self._flat_uvs(indices))

    def _flat_uvs(self, indices: list[int]) -> list[UV]:
        """Looks at the face along whichever axis it mostly points down, and
        uses the other two coordinates."""
        points = [self._local[i] for i in indices]
        nx = ny = nz = 0.0
        for (ax, ay, az), (bx, by, bz) in zip(
            points, points[1:] + points[:1], strict=True
        ):
            nx += (ay - by) * (az + bz)
            ny += (az - bz) * (ax + bx)
            nz += (ax - bx) * (ay + by)
        if abs(ny) >= abs(nx) and abs(ny) >= abs(nz):
            return [(x, z) for x, _, z in points]
        if abs(nx) >= abs(nz):
            return [(z, y) for _, y, z in points]
        return [(x, y) for x, y, _ in points]

    def box(self, lo: Vec, hi: Vec, mat: str, skip: str = "") -> None:
        """An axis-aligned box. `skip` lists faces to leave out, e.g. "-y +z"."""
        (x0, y0, z0), (x1, y1, z1) = lo, hi
        if x1 <= x0 or y1 <= y0 or z1 <= z0:
            raise ValueError(f"{self.name}: empty box {lo} {hi}")
        faces = {
            "+x": [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)],
            "-x": [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)],
            "+y": [(x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0)],
            "-y": [(x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)],
            "+z": [(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)],
            "-z": [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)],
        }
        skipped = set(skip.split())
        for side, points in faces.items():
            if side not in skipped:
                self.poly(points, mat)

    def cylinder(
        self,
        base: Vec,
        radius: float,
        height: float,
        mat: str,
        segments: int = 16,
        top_radius: float | None = None,
        caps: str = "tb",
        cap_mat: str | None = None,
        smooth: bool = True,
    ) -> None:
        """A vertical cylinder or cone frustum standing on `base`."""
        top_radius = radius if top_radius is None else top_radius
        bx, by, bz = base
        bottom, top = [], []
        for i in range(segments):
            angle = math.tau * i / segments
            c, s = math.cos(angle), math.sin(angle)
            bottom.append(self._vert((bx + radius * c, by, bz - radius * s)))
            top.append(
                self._vert((bx + top_radius * c, by + height, bz - top_radius * s))
            )
        around = math.tau * max(radius, top_radius) / segments
        for i in range(segments):
            j = (i + 1) % segments
            u0, u1, v0, v1 = around * i, around * (i + 1), by, by + height
            self._face(
                [bottom[i], bottom[j], top[j], top[i]],
                mat,
                smooth,
                [(u0, v0), (u1, v0), (u1, v1), (u0, v1)],
            )
        if "t" in caps:
            self._face(list(top), cap_mat or mat)
        if "b" in caps:
            self._face(list(reversed(bottom)), cap_mat or mat)

    def ring(
        self,
        center: Vec,
        inner: float,
        outer: float,
        height: float,
        mat: str,
        segments: int = 24,
        top_mat: str | None = None,
        cap: str = "top",
    ) -> None:
        """A circular wall: outer face, inner face, and a flat cap on the
        "top" or the "bottom"."""
        cx, cy, cz = center
        points = []
        for i in range(segments):
            angle = math.tau * i / segments
            points.append((math.cos(angle), -math.sin(angle)))
        for i in range(segments):
            (c0, s0), (c1, s1) = points[i], points[(i + 1) % segments]
            o0 = (cx + outer * c0, cz + outer * s0)
            o1 = (cx + outer * c1, cz + outer * s1)
            i0 = (cx + inner * c0, cz + inner * s0)
            i1 = (cx + inner * c1, cz + inner * s1)
            y0, y1 = cy, cy + height
            u0, u1 = (math.tau * outer / segments * k for k in (i, i + 1))
            self.poly(
                [
                    (o0[0], y0, o0[1]),
                    (o1[0], y0, o1[1]),
                    (o1[0], y1, o1[1]),
                    (o0[0], y1, o0[1]),
                ],
                mat,
                True,
                [(u0, y0), (u1, y0), (u1, y1), (u0, y1)],
            )
            self.poly(
                [
                    (i1[0], y0, i1[1]),
                    (i0[0], y0, i0[1]),
                    (i0[0], y1, i0[1]),
                    (i1[0], y1, i1[1]),
                ],
                mat,
                True,
                [(u1, y0), (u0, y0), (u0, y1), (u1, y1)],
            )
            if cap == "top":
                self.poly(
                    [
                        (o0[0], y1, o0[1]),
                        (o1[0], y1, o1[1]),
                        (i1[0], y1, i1[1]),
                        (i0[0], y1, i0[1]),
                    ],
                    top_mat or mat,
                )
            else:
                self.poly(
                    [
                        (i0[0], y0, i0[1]),
                        (i1[0], y0, i1[1]),
                        (o1[0], y0, o1[1]),
                        (o0[0], y0, o0[1]),
                    ],
                    top_mat or mat,
                )

    def disc(
        self, center: Vec, radius: float, mat: str, segments: int = 24, up: bool = True
    ):
        cx, cy, cz = center
        points = [
            (
                cx + radius * math.cos(math.tau * i / segments),
                cy,
                cz - radius * math.sin(math.tau * i / segments),
            )
            for i in range(segments)
        ]
        self.poly(points if up else list(reversed(points)), mat)

    def sphere(
        self, center: Vec, radius: float, mat: str, segments: int = 12, rings: int = 8
    ):
        cx, cy, cz = center
        rows = []
        for r in range(1, rings):
            polar = math.pi * r / rings
            row = []
            for i in range(segments):
                angle = math.tau * i / segments
                row.append(
                    self._vert(
                        (
                            cx + radius * math.sin(polar) * math.cos(angle),
                            cy + radius * math.cos(polar),
                            cz - radius * math.sin(polar) * math.sin(angle),
                        )
                    )
                )
            rows.append(row)
        top = self._vert((cx, cy + radius, cz))
        bottom = self._vert((cx, cy - radius, cz))
        for i in range(segments):
            j = (i + 1) % segments
            self._face([top, rows[0][i], rows[0][j]], mat, True)
            self._face([bottom, rows[-1][j], rows[-1][i]], mat, True)
            for r in range(len(rows) - 1):
                self._face(
                    [rows[r][i], rows[r + 1][i], rows[r + 1][j], rows[r][j]], mat, True
                )

    def extrude(
        self, outline: list[tuple[float, float]], depth: float, mat: str
    ) -> None:
        """A flat shape in the local XY plane, facing +Z, `depth` thick.
        `outline` must be counter-clockwise and convex (or nearly so)."""
        front = [self._vert((x, y, depth)) for x, y in outline]
        back = [self._vert((x, y, 0.0)) for x, y in outline]
        self._face(front, mat)
        count = len(outline)
        for i in range(count):
            j = (i + 1) % count
            self._face([back[i], back[j], front[j], front[i]], mat)

    def to_object(self) -> bpy.types.Object:
        mesh = bpy.data.meshes.new(self.name)
        names = sorted(set(self.face_materials))
        for name in names:
            mesh.materials.append(material(name))
        # Godot (x, y, z) -> Blender (x, -z, y); the exporter turns it back.
        mesh.from_pydata([(x, -z, y) for x, y, z in self.verts], [], self.faces)
        mesh.polygons.foreach_set(
            "material_index", [names.index(m) for m in self.face_materials]
        )
        mesh.polygons.foreach_set("use_smooth", self.face_smooth)
        # The exporter flips v; flipping it here first leaves v in meters.
        mesh.uv_layers.new(name="UVMap").data.foreach_set(
            "uv", [c for uvs in self.face_uvs for u, v in uvs for c in (u, 1.0 - v)]
        )
        mesh.set_sharp_from_angle(angle=math.radians(40))
        if mesh.validate():
            raise RuntimeError(f"{self.name}: Blender had to repair invalid geometry")
        mesh.update()
        obj = bpy.data.objects.new(self.name, mesh)
        return obj


# --- Collision bookkeeping --------------------------------------------------------

COLLIDERS: dict[str, list[dict]] = {}


def col_box(model: str, lo: Vec, hi: Vec) -> None:
    center = [round((a + b) / 2, 4) for a, b in zip(lo, hi, strict=True)]
    size = [round(b - a, 4) for a, b in zip(lo, hi, strict=True)]
    COLLIDERS.setdefault(model, []).append(
        {"type": "box", "center": center, "size": size}
    )


def col_cylinder(model: str, base: Vec, radius: float, height: float) -> None:
    COLLIDERS.setdefault(model, []).append(
        {
            "type": "cylinder",
            "center": [base[0], round(base[1] + height / 2, 4), base[2]],
            "radius": radius,
            "height": height,
        }
    )


# --- Shared decoration ------------------------------------------------------------

# Height bands painted on every public wall, so the lobby and concourse line up.
WALL_BANDS = [
    # (bottom, top, how far it stands out from the wall, material)
    (0.0, 0.3, 0.05, "charcoal"),
    (0.3, 1.3, 0.02, "panel_blue"),
    (1.3, 1.42, 0.035, "teal"),
]
UPPER_BANDS = [
    (4.82, 4.98, 0.03, "teal"),
    (5.1, 5.17, 0.03, "coral"),
]


def wall(
    part: Part,
    lo: Vec,
    hi: Vec,
    inner: str,
    bands: list | None = None,
    mat: str = "wall_cream",
) -> None:
    """A plastered wall box with colored bands on its `inner` face ("+x", "-x",
    "+z" or "-z")."""
    part.box(lo, hi, mat)
    (x0, y0, z0), (x1, y1, z1) = lo, hi
    for bottom, top, proud, mat in (
        bands if bands is not None else WALL_BANDS + UPPER_BANDS
    ):
        bottom, top = max(bottom, y0), min(top, y1)
        if top <= bottom:
            continue
        if inner == "+x":
            part.box((x1, bottom, z0), (x1 + proud, top, z1), mat, "-x")
        elif inner == "-x":
            part.box((x0 - proud, bottom, z0), (x0, top, z1), mat, "+x")
        elif inner == "+z":
            part.box((x0, bottom, z1), (x1, top, z1 + proud), mat, "-z")
        else:
            part.box((x0, bottom, z0 - proud), (x1, top, z0), mat, "+z")


def circle_outline(radius: float, segments: int = 20) -> list[tuple[float, float]]:
    return [
        (
            radius * math.cos(math.tau * i / segments),
            radius * math.sin(math.tau * i / segments),
        )
        for i in range(segments)
    ]


def squiggle(
    part: Part, length: float, mat: str, waves: int = 4, width: float = 0.12
) -> None:
    """A zigzag line in the local XY plane, centered on the origin."""
    step = length / (waves * 2)
    amplitude = step * 0.9
    points = [
        (-length / 2 + step * i, amplitude / 2 if i % 2 else -amplitude / 2)
        for i in range(waves * 2 + 1)
    ]
    for (ax, ay), (bx, by) in zip(points, points[1:], strict=False):
        dx, dy = bx - ax, by - ay
        norm = math.hypot(dx, dy)
        nx, ny = -dy / norm * width / 2, dx / norm * width / 2
        # Extend each stroke a little so the joints overlap cleanly.
        ex, ey = dx / norm * width / 2, dy / norm * width / 2
        part.extrude(
            [
                (ax - ex - nx, ay - ey - ny),
                (bx + ex - nx, by + ey - ny),
                (bx + ex + nx, by + ey + ny),
                (ax - ex + nx, ay - ey + ny),
            ],
            0.03,
            mat,
        )


def memphis_cluster(part: Part, flip: bool = False) -> None:
    """A handful of 80s wall shapes around the local origin, facing +Z."""
    side = -1.0 if flip else 1.0
    with part.at(-1.5 * side, 0.5, 0.0):
        part.extrude(circle_outline(0.55), 0.03, "teal")
    with part.at(-0.2 * side, -0.3, 0.0, roll=18 * side):
        part.extrude([(-0.6, -0.5), (0.6, -0.5), (0.0, 0.6)], 0.03, "coral")
    with part.at(1.5 * side, 0.55, 0.0, roll=-12 * side):
        squiggle(part, 1.8, "blue")
    with part.at(1.2 * side, -0.55, 0.0):
        part.extrude(
            [(-0.3, -0.3), (0.3, -0.3), (0.3, 0.3), (-0.3, 0.3)], 0.03, "charcoal"
        )
    with part.at(-1.3 * side, -0.75, 0.0, roll=8 * side):
        squiggle(part, 1.2, "coral", waves=3, width=0.09)
    with part.at(0.3 * side, 0.95, 0.0):
        part.extrude(circle_outline(0.18, 12), 0.03, "coral")


def tiles(part: Part, x0: float, z0: float, columns: int, rows: int, choose) -> None:
    """Floor tiles, one quad each. `choose(ix, iz, cx, cz)` returns a color
    name, or None to leave the tile out. Texture coordinates count from the
    first tile, so the grout in the tile texture lands on the tile edges."""
    for iz in range(rows):
        for ix in range(columns):
            ax, az = x0 + ix * L.TILE, z0 + iz * L.TILE
            color = choose(ix, iz, ax + L.TILE / 2, az + L.TILE / 2)
            if color:
                bx, bz = ax + L.TILE, az + L.TILE
                u0, v0, u1, v1 = (k * L.TILE for k in (ix, iz, ix + 1, iz + 1))
                part.poly(
                    [(ax, 0, bz), (bx, 0, bz), (bx, 0, az), (ax, 0, az)],
                    f"tile_{color}",
                    uvs=[(u0, v1), (u1, v1), (u1, v0), (u0, v0)],
                )


def text(
    part: Part, body: str, size: float, depth: float, mat: str, flat: bool = False
) -> None:
    """Extruded lettering centered on the local origin, facing +Z. `flat`
    lettering is only its front face, `depth` proud of the surface: for
    things painted on, which are never seen from the side."""
    curve = bpy.data.curves.new("lettering", "FONT")
    curve.body = body
    curve.size = size
    curve.extrude = depth / 2
    curve.resolution_u = 3
    curve.align_x = "CENTER"
    curve.align_y = "CENTER"
    obj = bpy.data.objects.new("lettering", curve)
    bpy.context.scene.collection.objects.link(obj)
    evaluated = obj.evaluated_get(bpy.context.evaluated_depsgraph_get())
    mesh = evaluated.to_mesh()
    for polygon in mesh.polygons:
        if flat and polygon.normal.z < 0.5:
            continue
        points = [mesh.vertices[i].co for i in polygon.vertices]
        part.poly([(p.x, p.y, p.z + depth / 2) for p in points], mat)
    evaluated.to_mesh_clear()
    bpy.data.objects.remove(obj)
    bpy.data.curves.remove(curve)


# --- Models -----------------------------------------------------------------------


def build_table() -> list[Part]:
    """A display table. Origin at the middle of its base; the top is at y = 0.9."""
    width, top, depth = L.TABLE_SIZE
    hx, hz = width / 2, depth / 2
    part = Part("DisplayTable")
    part.box((-hx, top - 0.04, -hz), (hx, top, hz), "cream")
    part.box((-hx, top - 0.1, -hz), (hx, top - 0.04, hz), "teal", "+y")
    inset = 0.1
    for sx in (-1, 1):
        for sz in (-1, 1):
            x, z = sx * (hx - inset - 0.04), sz * (hz - inset - 0.04)
            part.box(
                (x - 0.04, 0.0, z - 0.04),
                (x + 0.04, top - 0.1, z + 0.04),
                "charcoal",
                "+y",
            )
    # Apron panels between the legs, and a low stretcher frame.
    ax, az = hx - inset - 0.04, hz - inset - 0.04
    for sz in (-1, 1):
        z = sz * az
        part.box((-ax, 0.52, z - 0.015), (ax, top - 0.1, z + 0.015), "blue", "+y")
        part.box((-ax, 0.14, z - 0.02), (ax, 0.2, z + 0.02), "charcoal")
        part.box((-ax, 0.44, z - 0.02), (ax, 0.52, z + 0.02), "coral")
    for sx in (-1, 1):
        x = sx * ax
        part.box((x - 0.015, 0.52, -az), (x + 0.015, top - 0.1, az), "blue", "+y")
        part.box((x - 0.02, 0.14, -az), (x + 0.02, 0.2, az), "charcoal")
        part.box((x - 0.02, 0.44, -az), (x + 0.02, 0.52, az), "coral")
    return [part]


def build_board() -> list[Part]:
    """A picture board. Origin at its center; the front face is at z = +0.05."""
    width, height, thickness = L.BOARD_SIZE
    hx, hy, hz = width / 2, height / 2, thickness / 2
    part = Part("DisplayBoard")
    part.box((-hx, -hy, -hz), (hx, hy, hz - 0.012), "cream", "-z")
    frame = 0.09
    part.box((-hx, hy - frame, hz - 0.012), (hx, hy, hz), "teal", "-z")
    part.box((-hx, -hy, hz - 0.012), (hx, -hy + frame, hz), "teal", "-z")
    part.box(
        (-hx, -hy + frame, hz - 0.012), (-hx + frame, hy - frame, hz), "teal", "-z"
    )
    part.box((hx - frame, -hy + frame, hz - 0.012), (hx, hy - frame, hz), "teal", "-z")
    # Slat grooves, like a shop slatwall.
    rows = 9
    for i in range(1, rows):
        y = -hy + frame + (height - 2 * frame) * i / rows
        part.box(
            (-hx + frame, y - 0.008, hz - 0.012),
            (hx - frame, y + 0.008, hz - 0.008),
            "cream_shade",
            "-z",
        )
    return [part]


def build_stall_sign() -> list[Part]:
    """The pedestal a player walks up to in order to claim a stall. Faces +Z."""
    part = Part("StallSign")
    part.box((-0.3, 0.0, -0.2), (0.3, 0.06, 0.2), "charcoal")
    part.box((-0.05, 0.06, -0.05), (0.05, 1.05, 0.05), "charcoal")
    part.box((-0.09, 0.5, -0.09), (0.09, 0.56, 0.09), "teal")
    cx, cy, cz = L.SIGN_PLAQUE_CENTER
    w, h, t = L.SIGN_PLAQUE_SIZE
    with part.at(cx, cy, cz, pitch=-L.SIGN_PLAQUE_TILT):
        part.box((-w / 2, -h / 2, -t / 2), (w / 2, h / 2, t / 2 - 0.01), "teal")
        part.box(
            (-w / 2 + 0.03, -h / 2 + 0.03, t / 2 - 0.01),
            (w / 2 - 0.03, h / 2 - 0.03, t / 2),
            "charcoal",
            "-z",
        )
        part.box((-w / 2, h / 2, -t / 2), (w / 2, h / 2 + 0.035, t / 2), "neon_coral")
    col_box("stall_sign", (-0.36, 0.0, -0.22), (0.36, 1.5, 0.22))
    return [part]


def build_stall() -> list[Part]:
    """One stall shell: floor, three walls, ceiling and the sign fascia.
    The opening faces +Z on z = 0; see layout.py for the measurements."""
    hw, depth, t = L.STALL_HALF_WIDTH, L.STALL_DEPTH, L.STALL_WALL
    height, top = L.STALL_HEIGHT, L.STALL_TOP
    front0, front1 = L.STALL_FRONT
    structure = Part("StallStructure")

    # Carpet with a threshold strip at the opening.
    structure.poly(
        [(-hw, 0, front0), (hw, 0, front0), (hw, 0, -depth), (-hw, 0, -depth)],
        "carpet_blue",
    )
    structure.box((-hw + 0.2, 0.0, front0), (hw - 0.2, 0.012, front1), "teal", "-y")
    border = 0.25
    for lo, hi in (
        ((-hw, 0.0, -depth), (hw, 0.006, -depth + border)),
        ((-hw, 0.0, -depth + border), (-hw + border, 0.006, front0)),
        ((hw - border, 0.0, -depth + border), (hw, 0.006, front0)),
    ):
        structure.box(lo, hi, "carpet_blue_dark", "-y")

    stall_bands = [
        (0.0, 0.15, 0.03, "charcoal"),
        (0.15, 1.0, 0.012, "panel_blue"),
        (1.0, 1.08, 0.02, "coral"),
    ]
    wall(
        structure,
        (-hw - t, 0.0, -depth - t),
        (hw + t, height, -depth),
        "+z",
        stall_bands,
    )
    wall(structure, (-hw - t, 0.0, -depth), (-hw, height, front0), "+x", stall_bands)
    wall(structure, (hw, 0.0, -depth), (hw + t, height, front0), "-x", stall_bands)
    col_box("stall", (-hw - t, 0.0, -depth - t), (hw + t, top, -depth))
    col_box("stall", (-hw - t, 0.0, -depth), (-hw, top, front0))
    col_box("stall", (hw, 0.0, -depth), (hw + t, top, front0))

    # Ceiling slab with a light panel.
    structure.box((-hw - t, height, -depth - t), (hw + t, top, front0), "ceiling")
    structure.box((-1.3, height - 0.05, -4.5), (1.3, height, -2.1), "light_panel", "+y")
    structure.box(
        (-1.38, height - 0.07, -4.58), (1.38, height - 0.045, -4.5), "charcoal_soft"
    )
    structure.box(
        (-1.38, height - 0.07, -2.1), (1.38, height - 0.045, -2.02), "charcoal_soft"
    )
    structure.box(
        (-1.38, height - 0.07, -4.5), (-1.3, height - 0.045, -2.1), "charcoal_soft"
    )
    structure.box(
        (1.3, height - 0.07, -4.5), (1.38, height - 0.045, -2.1), "charcoal_soft"
    )

    # Posts and the fascia that carries the store name.
    post = L.STALL_POST_WIDTH
    opening = L.STALL_OPENING_HEIGHT
    for sx in (-1, 1):
        x0, x1 = sorted((sx * (hw + t), sx * (hw + t - post)))
        structure.box((x0, 0.0, front0), (x1, opening, front1), "charcoal")
        strip = (x1 if sx < 0 else x0) + sx * 0.09
        structure.box(
            (strip - 0.025, 0.3, front1),
            (strip + 0.025, opening - 0.2, front1 + 0.04),
            "neon_teal",
            "-z",
        )
        col_box("stall", (x0, 0.0, front0), (x1, opening, front1))
    structure.box((-hw - t, opening, front0), (hw + t, top, front1), "charcoal")
    col_box("stall", (-hw - t, opening, front0), (hw + t, top, front1))
    structure.box(
        (-hw - t, opening, front1), (hw + t, opening + 0.06, front1 + 0.05), "neon_teal"
    )
    structure.box(
        (-hw - t, top - 0.06, front1), (hw + t, top, front1 + 0.05), "neon_coral"
    )
    # Number plate at the left end of the fascia.
    plate_y = L.FASCIA_CENTER_Y
    structure.box(
        (-hw - t + 0.12, plate_y - 0.34, front1),
        (-hw - t + 0.8, plate_y + 0.34, front1 + 0.03),
        "coral",
        "-z",
    )

    decor = Part("StallDecor")
    # Back-right corner: a stack of stock crates.
    crates = [
        ((2.25, 0.0, -5.95), 0.62, "blue_dark", 8.0),
        ((2.72, 0.0, -5.3), 0.5, "cream_shade", -14.0),
        ((2.3, 0.62, -5.9), 0.5, "coral", -20.0),
    ]
    for (x, y, z), size, mat, yaw in crates:
        with decor.at(x, y, z, yaw=yaw):
            half = size / 2
            decor.box((-half, 0.0, -half), (half, size, half), mat)
            decor.box(
                (-half - 0.005, size * 0.42, -half - 0.005),
                (half + 0.005, size * 0.58, half + 0.005),
                "charcoal",
            )
    col_box("stall", (1.9, 0.0, -6.3), (3.05, 1.15, -4.95))
    # Back-left corner: a neon floor lamp.
    lamp_x, lamp_z = -2.5, -5.6
    decor.cylinder((lamp_x, 0.0, lamp_z), 0.22, 0.05, "charcoal", 12)
    decor.cylinder((lamp_x, 0.05, lamp_z), 0.03, 0.35, "charcoal", 8, caps="")
    decor.cylinder((lamp_x, 0.4, lamp_z), 0.045, 1.7, "neon_coral", 10)
    decor.cylinder((lamp_x, 2.1, lamp_z), 0.07, 0.05, "charcoal", 10)
    col_box(
        "stall", (lamp_x - 0.2, 0.0, lamp_z - 0.2), (lamp_x + 0.2, 2.15, lamp_z + 0.2)
    )
    return [structure, decor]


def build_fountain() -> list[Part]:
    part = Part("Fountain")
    around = L.FOUNTAIN_SEGMENTS
    part.ring((0, 0, 0), 2.25, 2.6, 0.55, "cream", around)
    part.ring((0, 0.55, 0), 2.18, 2.67, 0.08, "charcoal", around)
    part.ring((0, 0.2, 0), 2.6, 2.625, 0.12, "coral", around)
    # A lit strip under the lip, just above the water.
    part.ring((0, 0.5, 0), 2.2, 2.25, 0.04, "neon_teal", around, cap="bottom")
    part.disc((0, 0.42, 0), 2.25, "water", around)
    part.cylinder((0, 0, 0), 0.55, 1.25, "charcoal", 32)
    part.cylinder((0, 1.25, 0), 0.55, 0.35, "cream", 40, top_radius=1.35, caps="")
    part.ring((0, 1.6, 0), 1.2, 1.4, 0.07, "charcoal", 40)
    part.disc((0, 1.62, 0), 1.2, "water", 40)
    part.cylinder((0, 1.6, 0), 0.16, 0.75, "charcoal", 16)
    part.cylinder((0, 2.35, 0), 0.16, 0.2, "teal", 24, top_radius=0.42, caps="")
    part.disc((0, 2.55, 0), 0.42, "water", 24)
    part.sphere((0, 2.85, 0), 0.26, "neon_coral", 24, 14)
    col_cylinder("fountain", (0, 0, 0), 2.67, 0.63)
    col_cylinder("fountain", (0, 0, 0), 1.4, 3.1)
    return [part]


def build_palm() -> list[Part]:
    part = Part("PalmPlanter")
    part.box((-0.5, 0.0, -0.5), (0.5, 0.62, 0.5), "blue")
    part.box((-0.53, 0.2, -0.53), (0.53, 0.3, 0.53), "cream")
    part.box((-0.55, 0.62, -0.55), (0.55, 0.7, 0.55), "charcoal")
    part.box((-0.44, 0.7, -0.44), (0.44, 0.705, 0.44), "charcoal_soft", "-y")
    # Trunk: stacked, slightly tapered segments.
    segments = 7
    trunk_height = 2.6
    for i in range(segments):
        y = 0.7 + trunk_height * i / segments
        r0 = 0.15 - 0.07 * i / segments
        part.cylinder(
            (0, y, 0),
            r0 + 0.025,
            trunk_height / segments,
            "cream_shade" if i % 2 == 0 else "charcoal_soft",
            8,
            top_radius=r0,
            caps="t",
        )
    crown = 0.7 + trunk_height
    fronds = 9
    for f in range(fronds):
        yaw = 360.0 * f / fronds + (12 if f % 2 else 0)
        length = 1.9 if f % 2 == 0 else 1.55
        lift = 0.55 if f % 2 == 0 else 0.95
        with part.at(0, crown, 0, yaw=yaw):
            steps = 6
            sections = []
            for s in range(steps + 1):
                u = s / steps
                out = length * u
                up = lift * math.sin(math.pi * min(u * 1.15, 1.0)) - 1.1 * u * u
                half = 0.03 + 0.26 * math.sin(math.pi * (0.12 + 0.88 * u)) * (
                    1 - u * 0.35
                )
                sections.append((out, up, half))
            for (o0, u0, h0), (o1, u1, h1) in zip(sections, sections[1:], strict=False):
                ridge = 0.06
                part.poly(
                    [
                        (o0, u0, h0),
                        (o1, u1, h1),
                        (o1, u1 + ridge, 0),
                        (o0, u0 + ridge, 0),
                    ],
                    "leaf",
                )
                part.poly(
                    [
                        (o0, u0 + ridge, 0),
                        (o1, u1 + ridge, 0),
                        (o1, u1, -h1),
                        (o0, u0, -h0),
                    ],
                    "leaf",
                )
    part.sphere((0, crown, 0), 0.16, "teal_dark", 8, 6)
    col_box("palm_planter", (-0.55, 0.0, -0.55), (0.55, 0.7, 0.55))
    col_cylinder("palm_planter", (0, 0.7, 0), 0.18, trunk_height)
    return [part]


def build_bench() -> list[Part]:
    """A slatted bench, 2.2 m long, facing +Z."""
    part = Part("Bench")
    for sx in (-1, 1):
        x = sx * 0.9
        part.box((x - 0.04, 0.0, -0.26), (x + 0.04, 0.44, 0.24), "charcoal")
        part.box((x - 0.04, 0.44, -0.3), (x + 0.04, 1.0, -0.22), "charcoal")
        part.box((x - 0.06, 0.62, -0.28), (x + 0.06, 0.68, 0.26), "coral")
    for i in range(5):
        z = -0.2 + i * 0.105
        part.box((-1.1, 0.44, z - 0.04), (1.1, 0.48, z + 0.04), "blue")
    for y in (0.62, 0.78, 0.94):
        part.box((-1.1, y - 0.05, -0.22), (1.1, y + 0.05, -0.18), "blue")
    col_box("bench", (-1.1, 0.0, -0.3), (1.1, 0.48, 0.26))
    col_box("bench", (-1.1, 0.48, -0.3), (1.1, 1.0, -0.18))
    return [part]


def build_arcade() -> list[Part]:
    """An arcade cabinet facing +Z."""
    part = Part("ArcadeCabinet")
    part.box((-0.4, 0.0, -0.45), (0.4, 0.95, 0.3), "charcoal")
    part.box((-0.4, 0.95, -0.45), (0.4, 1.03, 0.46), "cream")
    part.box((-0.4, 1.03, -0.45), (0.4, 1.72, 0.12), "charcoal")
    # The screen itself is in the scene (see arcade_cabinet in build_scenes.py):
    # a shader draws it. This is the frame round it.
    (x, y, z), (w, h) = L.ARCADE_SCREEN, L.ARCADE_SCREEN_SIZE
    for x0, y0, x1, y1 in (
        (x - w / 2 - 0.03, y - h / 2 - 0.03, x + w / 2 + 0.03, y - h / 2),
        (x - w / 2 - 0.03, y + h / 2, x + w / 2 + 0.03, y + h / 2 + 0.03),
        (x - w / 2 - 0.03, y - h / 2, x - w / 2, y + h / 2),
        (x + w / 2, y - h / 2, x + w / 2 + 0.03, y + h / 2),
    ):
        part.box((x0, y0, 0.12), (x1, y1, z + 0.015), "charcoal_soft", "-z")
    part.box((-0.4, 1.72, -0.45), (0.4, 1.98, 0.22), "charcoal")
    part.box((-0.36, 1.76, 0.22), (0.36, 1.94, 0.235), "neon_coral", "-z")
    part.box((-0.3, 0.12, 0.3), (0.3, 0.3, 0.31), "teal", "-z")
    part.box((-0.12, 0.42, 0.3), (0.12, 0.62, 0.31), "cream_shade", "-z")
    # Joystick and buttons.
    part.cylinder((-0.2, 1.03, 0.22), 0.018, 0.09, "charcoal", 6, caps="")
    part.sphere((-0.2, 1.14, 0.22), 0.035, "coral", 8, 6)
    for i, mat in enumerate(("teal", "coral", "blue")):
        part.cylinder(
            (0.02 + i * 0.11, 1.03, 0.24 - (i % 2) * 0.05), 0.032, 0.02, mat, 8
        )
    # Side art.
    for sx in (-1, 1):
        x0, x1 = sorted((sx * 0.4, sx * 0.408))
        part.box((x0, 0.25, -0.4), (x1, 0.4, 0.25), "teal")
        part.box((x0, 0.45, -0.4), (x1, 0.52, 0.25), "coral")
        part.box((x0, 1.2, -0.4), (x1, 1.55, 0.05), "blue")
    col_box("arcade_cabinet", (-0.41, 0.0, -0.45), (0.41, 1.98, 0.46))
    return [part]


def build_neon_sign() -> list[Part]:
    """The mall's name in neon, on a dark backing board. Origin at the center
    of the board's back face; faces +Z."""
    part = Part("NeonSign")
    hw, hh = 3.5, 0.72
    part.box((-hw, -hh, 0.0), (hw, hh, 0.06), "charcoal", "-z")
    tube = 0.05
    part.box((-hw, hh - tube, 0.06), (hw, hh, 0.06 + tube), "neon_teal", "-z")
    part.box((-hw, -hh, 0.06), (hw, -hh + tube, 0.06 + tube), "neon_teal", "-z")
    part.box(
        (-hw, -hh + tube, 0.06), (-hw + tube, hh - tube, 0.06 + tube), "neon_teal", "-z"
    )
    part.box(
        (hw - tube, -hh + tube, 0.06), (hw, hh - tube, 0.06 + tube), "neon_teal", "-z"
    )
    with part.at(0.0, 0.2, 0.06):
        text(part, "THRIFT WALK", 0.82, 0.06, "neon_coral")
    with part.at(0.0, -0.42, 0.06):
        text(part, "M  A  L  L", 0.3, 0.05, "neon_teal")
    with part.at(-2.45, -0.42, 0.06):
        squiggle(part, 1.3, "cream", waves=4, width=0.05)
    with part.at(2.45, -0.42, 0.06):
        squiggle(part, 1.3, "cream", waves=4, width=0.05)
    return [part]


# --- The building ---------------------------------------------------------------


def lobby_tile(ix: int, iz: int, cx: float, cz: float) -> str:
    fx, fz = cx - L.FOUNTAIN[0], cz - L.FOUNTAIN[2]
    distance = math.hypot(fx, fz)
    edge = min(L.MALL_HALF_WIDTH - abs(cx), L.LOBBY_FRONT_Z - cz, cz - L.LOBBY_BACK_Z)
    checker = (ix + iz) % 2 == 0
    in_doorway = (abs(cx) < L.CONCOURSE_HALF_WIDTH and cz < 0) or (
        abs(cx) < L.DOOR_HALF_WIDTH and cz > 0
    )
    if edge < L.TILE and not in_doorway:
        return "charcoal"
    if edge < 3 * L.TILE and not in_doorway:
        return "blue" if checker else "cream"
    if 3.3 <= distance < 3.9:
        return "teal"
    if 3.9 <= distance < 4.5:
        return "charcoal"
    if 4.5 <= distance < 8.4 and abs(abs(fx) - abs(fz)) < L.TILE * 0.5:
        return "coral"
    return "cream" if checker else "cream_shade"


def concourse_tile(ix: int, iz: int, _cx: float, _cz: float) -> str:
    checker = (ix + iz) % 2 == 0
    if ix in (0, 14):
        return "charcoal"
    if ix in (4, 10):
        return "teal_dark"
    if 5 <= ix <= 9:
        return "blue" if checker else "cream"
    return "cream" if checker else "cream_shade"


def build_shell() -> list[Part]:
    """Floors, walls and ceilings of the lobby and concourse. Split into one
    object per area so no single mesh is lit by more lights than the
    Compatibility renderer allows (8)."""
    half, wall_t, ceiling = L.MALL_HALF_WIDTH, L.WALL, L.CEILING
    front, back = L.LOBBY_FRONT_Z, L.LOBBY_BACK_Z
    half_c = L.CONCOURSE_HALF_WIDTH
    opening = L.CONCOURSE_OPENING_HEIGHT
    parts: list[Part] = []

    # --- Lobby ---
    floor = Part("LobbyFloor")
    columns = round(2 * half / L.TILE)
    rows = round((front - back) / L.TILE)
    tiles(floor, -half, back, columns, rows, lobby_tile)
    parts.append(floor)

    walls = Part("LobbyWalls")
    wall(
        walls,
        (-half - wall_t, 0.0, back - wall_t),
        (-half, ceiling, front + wall_t),
        "+x",
    )
    wall(
        walls,
        (half, 0.0, back - wall_t),
        (half + wall_t, ceiling, front + wall_t),
        "-x",
    )
    # The front wall, with the doorway to the casino in the middle of it.
    door, door_top = L.DOOR_HALF_WIDTH, L.DOOR_HEIGHT
    front_wall = [
        ((-half, 0.0, front), (-door, ceiling, front + wall_t)),
        ((door, 0.0, front), (half, ceiling, front + wall_t)),
        ((-door, door_top, front), (door, ceiling, front + wall_t)),
    ]
    for lo, hi in front_wall:
        wall(walls, lo, hi, "-z")
        col_box("mall_shell", lo, hi)
    wall(walls, (-half, 0.0, back - wall_t), (-half_c, ceiling, back), "+z")
    wall(walls, (half_c, 0.0, back - wall_t), (half, ceiling, back), "+z")
    # The beam over the concourse opening carries the neon sign, so no bands.
    wall(walls, (-half_c, opening, back - wall_t), (half_c, ceiling, back), "+z", [])
    col_box(
        "mall_shell",
        (-half - wall_t, 0.0, back - wall_t),
        (-half, ceiling, front + wall_t),
    )
    col_box(
        "mall_shell",
        (half, 0.0, back - wall_t),
        (half + wall_t, ceiling, front + wall_t),
    )
    col_box("mall_shell", (-half, 0.0, back - wall_t), (-half_c, ceiling, back))
    col_box("mall_shell", (half_c, 0.0, back - wall_t), (half, ceiling, back))
    col_box("mall_shell", (-half_c, opening, back - wall_t), (half_c, ceiling, back))
    # Doorway trim around the concourse opening.
    for sx in (-1, 1):
        x0, x1 = sorted((sx * half_c, sx * (half_c + 0.35)))
        walls.box((x0, 0.0, back), (x1, opening + 0.25, back + 0.08), "charcoal", "-z")
        tx0, tx1 = sorted((sx * (half_c + 0.12), sx * (half_c + 0.2)))
        walls.box(
            (tx0, 0.35, back + 0.08), (tx1, opening, back + 0.13), "neon_coral", "-z"
        )
    walls.box(
        (-half_c, opening, back),
        (half_c, opening + 0.25, back + 0.08),
        "charcoal",
        "-z",
    )

    # The entrance doors on the front wall, which faces -Z: a frame with a
    # fixed pane each side of the doorway. The doors themselves stand open
    # inside the casino (see build_casino_shell).
    with walls.at(0.0, 0.0, front, yaw=180.0):
        for sx in (-1, 1):
            x0, x1 = sorted((sx * door, sx * 3.4))
            walls.box((x0, 0.0, 0.0), (x1, 3.5, 0.1), "charcoal", "-z")
            g0, g1 = sorted((sx * (door + 0.06), sx * (door + 1.54)))
            walls.box((g0, 0.12, 0.1), (g1, 3.0, 0.115), "glass_night", "-z")
        walls.box((-door, door_top, 0.0), (door, 3.5, 0.1), "charcoal", "-z")
        walls.box((-0.9, 3.08, 0.1), (0.9, 3.42, 0.12), "charcoal_soft", "-z")
        with walls.at(0.0, 3.25, 0.12):
            text(walls, "EXIT", 0.3, 0.04, "neon_coral")
        # What is through the doors, in neon above them.
        walls.box((-1.45, 3.64, 0.0), (1.45, 4.3, 0.05), "charcoal_soft", "-z")
        with walls.at(0.0, 3.97, 0.05):
            text(walls, "CASINO", 0.44, 0.04, "neon_teal")
    # The frame lines the doorway through the thickness of the wall.
    liner = 0.08
    for sx in (-1, 1):
        x0, x1 = sorted((sx * door, sx * (door - liner)))
        walls.box((x0, 0.0, front - 0.1), (x1, door_top, front + wall_t), "charcoal")
    walls.box(
        (-door + liner, door_top - liner, front - 0.1),
        (door - liner, door_top, front + wall_t),
        "charcoal",
    )
    for x, flip in ((-7.2, False), (7.2, True)):
        with walls.at(x, 2.9, front, yaw=180.0):
            memphis_cluster(walls, flip)
    # Shapes on the side walls and beside the concourse opening.
    for z, flip in ((6.0, False), (-3.6, True)):
        with walls.at(-half, 3.0, z, yaw=90.0):
            memphis_cluster(walls, flip)
        with walls.at(half, 3.0, z, yaw=-90.0):
            memphis_cluster(walls, not flip)
    for x, flip in ((-7.8, True), (7.8, False)):
        with walls.at(x, 3.0, back):
            memphis_cluster(walls, flip)
    parts.append(walls)

    ceiling_part = Part("LobbyCeiling")
    ceiling_part.poly(
        [
            (-half, ceiling, back),
            (half, ceiling, back),
            (half, ceiling, front),
            (-half, ceiling, front),
        ],
        "ceiling",
    )
    # A round skylight over the fountain, and a grid of light panels.
    fx, _, fz = L.FOUNTAIN
    ceiling_part.disc((fx, ceiling - 0.02, fz), 3.2, "light_panel", 48, up=False)
    ceiling_part.ring(
        (fx, ceiling - 0.14, fz), 3.2, 3.45, 0.14, "charcoal_soft", 48, cap="bottom"
    )
    ceiling_part.ring(
        (fx, ceiling - 0.2, fz), 3.45, 3.52, 0.2, "neon_teal", 48, cap="bottom"
    )
    for yaw in (0.0, 45.0, 90.0, 135.0):
        with ceiling_part.at(fx, ceiling, fz, yaw=yaw):
            ceiling_part.box(
                (-3.2, -0.1, -0.04), (3.2, -0.02, 0.04), "charcoal_soft", "+y"
            )
    for px in (-8.2, -4.9, 4.9, 8.2):
        for pz in (-5.6, -2.3, 1.0, 4.3, 7.6):
            if math.hypot(px - fx, pz - fz) < 4.4:
                continue
            ceiling_part.box(
                (px - 0.75, ceiling - 0.05, pz - 0.75),
                (px + 0.75, ceiling, pz + 0.75),
                "light_panel",
                "+y",
            )
            ceiling_part.box(
                (px - 0.82, ceiling - 0.07, pz - 0.82),
                (px + 0.82, ceiling - 0.045, pz - 0.75),
                "charcoal_soft",
            )
            ceiling_part.box(
                (px - 0.82, ceiling - 0.07, pz + 0.75),
                (px + 0.82, ceiling - 0.045, pz + 0.82),
                "charcoal_soft",
            )
            ceiling_part.box(
                (px - 0.82, ceiling - 0.07, pz - 0.75),
                (px - 0.75, ceiling - 0.045, pz + 0.75),
                "charcoal_soft",
            )
            ceiling_part.box(
                (px + 0.75, ceiling - 0.07, pz - 0.75),
                (px + 0.82, ceiling - 0.045, pz + 0.75),
                "charcoal_soft",
            )
    parts.append(ceiling_part)

    pillars = Part("LobbyPillars")
    for x, z in L.LOBBY_PILLARS:
        pillars.box((x - 0.55, 0.0, z - 0.55), (x + 0.55, 0.35, z + 0.55), "charcoal")
        pillars.cylinder((x, 0.35, z), 0.38, ceiling - 0.7, "cream", 24, caps="")
        pillars.cylinder((x, 1.3, z), 0.41, 0.12, "teal", 24)
        pillars.cylinder((x, 4.82, z), 0.41, 0.16, "neon_teal", 24)
        pillars.cylinder((x, 5.1, z), 0.41, 0.07, "coral", 24)
        pillars.box(
            (x - 0.55, ceiling - 0.35, z - 0.55),
            (x + 0.55, ceiling, z + 0.55),
            "charcoal",
        )
        col_cylinder("mall_shell", (x, 0.0, z), 0.45, ceiling)
    parts.append(pillars)

    # --- Concourse, one object per bay ---
    total_rows = round((back - L.CONCOURSE_END_Z) / L.TILE)
    for row in range(L.STALL_ROWS):
        far, near = L.bay_z(row)
        if row == 0:
            near = back  # include the threshold under the lobby wall
        bay = Part(f"ConcourseBay{row + 1}")

        def choose(ix, iz, cx, cz, far=far, near=near):
            return concourse_tile(ix, iz, cx, cz) if far <= cz < near else None

        tiles(bay, -half_c, L.CONCOURSE_END_Z, 15, total_rows, choose)
        far, near = L.bay_z(row)
        for sx in (-1, 1):
            x0, x1 = sorted((sx * half_c, sx * (half_c + wall_t)))
            wall(bay, (x0, opening, far), (x1, ceiling, near), "-x" if sx > 0 else "+x")
        bay.poly(
            [
                (-half_c, ceiling, far),
                (half_c, ceiling, far),
                (half_c, ceiling, near),
                (-half_c, ceiling, near),
            ],
            "ceiling",
        )
        # Skylight strip with mullions, and neon tubes along the ceiling edges.
        s0, s1 = far + 0.7, near - 0.7
        bay.box((-1.6, ceiling - 0.04, s0), (1.6, ceiling, s1), "light_panel", "+y")
        bay.box(
            (-1.72, ceiling - 0.1, s0 - 0.12),
            (1.72, ceiling - 0.03, s0),
            "charcoal_soft",
        )
        bay.box(
            (-1.72, ceiling - 0.1, s1),
            (1.72, ceiling - 0.03, s1 + 0.12),
            "charcoal_soft",
        )
        bay.box((-1.72, ceiling - 0.1, s0), (-1.6, ceiling - 0.03, s1), "charcoal_soft")
        bay.box((1.6, ceiling - 0.1, s0), (1.72, ceiling - 0.03, s1), "charcoal_soft")
        bay.box(
            (-0.04, ceiling - 0.09, s0), (0.04, ceiling - 0.035, s1), "charcoal_soft"
        )
        for k in range(1, 4):
            z = s0 + (s1 - s0) * k / 4
            bay.box(
                (-1.6, ceiling - 0.09, z - 0.04),
                (1.6, ceiling - 0.035, z + 0.04),
                "charcoal_soft",
            )
        for sx in (-1, 1):
            x0, x1 = sorted((sx * 3.55, sx * 3.62))
            bay.box((x0, ceiling - 0.1, far), (x1, ceiling - 0.03, near), "neon_teal")
            x0, x1 = sorted((sx * 3.85, sx * 3.9))
            bay.box((x0, ceiling - 0.08, far), (x1, ceiling - 0.03, near), "neon_coral")
        parts.append(bay)

    end = Part("ConcourseEnd")
    end_z = L.CONCOURSE_END_Z
    wall(
        end,
        (-half_c - wall_t, 0.0, end_z - wall_t),
        (half_c + wall_t, ceiling, end_z),
        "+z",
    )
    col_box(
        "mall_shell",
        (-half_c - wall_t, 0.0, end_z - wall_t),
        (half_c + wall_t, ceiling, end_z),
    )
    # A striped 80s sunset with two peaks in front of it.
    sun_radius, sun_y = 1.75, 3.2
    with end.at(0.0, sun_y, end_z):
        stripes = [(-0.95, -0.82), (-0.68, -0.5), (-0.36, -0.12), (0.0, 1.0)]
        for lo, hi in stripes:
            steps = 10 if hi - lo > 0.5 else 2
            left, right = [], []
            for k in range(steps + 1):
                y = (lo + (hi - lo) * k / steps) * sun_radius
                half_chord = math.sqrt(max(sun_radius**2 - y**2, 0.0))
                left.append((-half_chord, y))
                right.append((half_chord, y))
            outline = right + list(reversed(left))
            if hi >= 1.0:
                outline = right[:-1] + list(reversed(left))
            end.extrude(outline, 0.045, "neon_coral")
    with end.at(0.0, 1.55, end_z):
        end.extrude([(-3.6, 0.0), (-1.2, 0.0), (-2.4, 1.25)], 0.05, "teal")
        end.extrude([(-2.3, 0.0), (0.6, 0.0), (-0.85, 1.75)], 0.07, "blue")
        end.extrude([(0.9, 0.0), (3.7, 0.0), (2.3, 1.45)], 0.05, "teal")
        end.extrude(
            [(-4.2, -0.07), (4.2, -0.07), (4.2, 0.0), (-4.2, 0.0)], 0.06, "neon_teal"
        )
    parts.append(end)

    col_box(
        "mall_shell",
        (-half - 1.0, -1.0, L.CONCOURSE_END_Z - 1.0),
        (half + 1.0, 0.0, front + 1.0),
    )
    return parts


# --- The casino -------------------------------------------------------------------

CASINO_BANDS = [
    (0.0, 0.3, 0.05, "charcoal"),
    (0.3, 1.3, 0.02, "panel_teal_dark"),
    (1.3, 1.42, 0.035, "coral"),
    (4.0, 4.07, 0.03, "neon_teal"),
    (4.2, 4.25, 0.03, "neon_coral"),
]


def diamond(size: float) -> list[tuple[float, float]]:
    return [(0.0, -size), (size * 0.62, 0.0), (0.0, size), (-size * 0.62, 0.0)]


def _normals(points: list[UV], closed: bool) -> list[UV]:
    """The direction to the left of a path at each of its points."""
    count, out = len(points), []
    for i in range(count):
        before = points[i - 1] if closed or i > 0 else points[i]
        after = points[(i + 1) % count] if closed or i < count - 1 else points[i]
        dx, dy = after[0] - before[0], after[1] - before[1]
        size = math.hypot(dx, dy)
        out.append((-dy / size, dx / size))
    return out


def neon_line(
    part: Part, points: list[UV], mat: str, closed=True, width=0.045, depth=0.05
) -> None:
    """A neon tube bent along `points`, in the local XY plane, facing +Z."""
    half = width / 2
    left = [
        ((x + nx * half, y + ny * half), (x - nx * half, y - ny * half))
        for (x, y), (nx, ny) in zip(points, _normals(points, closed), strict=True)
    ]
    for i in range(len(points) if closed else len(points) - 1):
        (l0, r0), (l1, r1) = left[i], left[(i + 1) % len(points)]
        part.poly([(*r0, depth), (*r1, depth), (*l1, depth), (*l0, depth)], mat)
        part.poly([(*r0, 0.0), (*r1, 0.0), (*r1, depth), (*r0, depth)], mat)
        part.poly([(*l1, 0.0), (*l0, 0.0), (*l0, depth), (*l1, depth)], mat)


def bulb_strip(part: Part, points: list[UV], closed: bool = False) -> None:
    """A strip of bulbs along `points`, in the local XY plane, facing +Z. Its
    texture runs along the strip in meters, which is how bulbs.gdshader knows
    where each bulb is."""
    width = L.BULB_STRIP
    sides = [
        ((x + nx * width / 2, y + ny * width / 2), (x - nx * width / 2, y - ny * width / 2))
        for (x, y), (nx, ny) in zip(points, _normals(points, closed), strict=True)
    ]
    along = 0.0
    for i in range(len(points) if closed else len(points) - 1):
        j = (i + 1) % len(points)
        (l0, r0), (l1, r1) = sides[i], sides[j]
        end = along + math.dist(points[i], points[j])
        part.poly(
            [(*r0, 0.0), (*r1, 0.0), (*l1, 0.0), (*l0, 0.0)],
            "bulbs",
            uvs=[(along, 0.0), (end, 0.0), (end, width), (along, width)],
        )
        along = end


def card_suit(part: Part, suit: str, size: float) -> None:
    """A playing card's suit in neon tube, `size` from its middle to its top."""
    mat = "neon_coral" if suit in ("heart", "diamond") else "neon_teal"
    if suit == "diamond":
        neon_line(part, [(x * size, y * size) for x, y in ((0, -1), (0.72, 0), (0, 1), (-0.72, 0))], mat)
        return
    if suit == "club":
        for x, y in ((-0.46, -0.12), (0.46, -0.12), (0.0, 0.56)):
            neon_line(
                part,
                [((x + 0.4 * u) * size, (y + 0.4 * v) * size) for u, v in circle_outline(1.0, 18)],
                mat,
            )
    else:
        # A heart; a spade is one upside down.
        outline = []
        for i in range(32):
            t = math.tau * (i + 0.5) / 32
            y = 13 * math.cos(t) - 5 * math.cos(2 * t) - 2 * math.cos(3 * t) - math.cos(4 * t)
            outline.append((-16 * math.sin(t) ** 3 / 17 * size, (y + 2.5) / 15 * size))
        if suit == "spade":
            outline = [(-x, 0.12 * size - y) for x, y in outline]
        neon_line(part, outline, mat)
    if suit in ("club", "spade"):
        stem = [(0.0, -0.45), (-0.28, -1.0), (0.28, -1.0)]
        neon_line(part, [(x * size, y * size) for x, y in stem], mat)


def build_casino_shell() -> list[Part]:
    """The casino: carpet, walls, ceiling and the open entrance doors. It is a
    model of its own, at the map's origin like the mall shell."""
    half, ceiling = L.CASINO_HALF_WIDTH, L.CASINO_CEILING
    z0, z1, wall_t = L.CASINO_START_Z, L.CASINO_END_Z, L.WALL
    door, door_top, lining = L.DOOR_HALF_WIDTH, L.DOOR_HEIGHT, L.CASINO_LINING
    model = "casino_shell"

    floor = Part("CasinoFloor")
    # The pattern is one big texture, so the floor needs no tiles. Its middle
    # runs down the middle of the room.
    floor.poly(
        [(-half, 0, z1), (half, 0, z1), (half, 0, z0), (-half, 0, z0)], "carpet_casino"
    )
    # The threshold under the doorway, between the lobby's tiles and the carpet.
    floor.box(
        (-door, -0.02, L.LOBBY_FRONT_Z), (door, 0.012, z0 + 0.1), "teal", "-y"
    )
    col_box(model, (-half - 1.0, -1.0, L.LOBBY_FRONT_Z), (half + 1.0, 0.0, z1 + 1.0))

    walls = Part("CasinoWalls")
    sides = [
        ((-half - wall_t, 0.0, z0), (-half, ceiling, z1 + wall_t), "+x"),
        ((half, 0.0, z0), (half + wall_t, ceiling, z1 + wall_t), "-x"),
        ((-half, 0.0, z1), (half, ceiling, z1 + wall_t), "-z"),
    ]
    for lo, hi, inner in sides:
        wall(walls, lo, hi, inner, CASINO_BANDS, "wall_night")
        col_box(model, lo, hi)
    # The lobby's front wall is plain plaster on this side: line it.
    for lo, hi in (
        ((-half, 0.0, z0), (-door, ceiling, z0 + lining)),
        ((door, 0.0, z0), (half, ceiling, z0 + lining)),
        ((-door, door_top, z0), (door, ceiling, z0 + lining)),
    ):
        wall(walls, lo, hi, "+z", CASINO_BANDS, "wall_night")
    face = z0 + lining
    # Door frame, and a sign for the way back.
    for sx in (-1, 1):
        x0, x1 = sorted((sx * door, sx * (door + 0.25)))
        walls.box((x0, 0.0, face), (x1, door_top + 0.25, face + 0.06), "charcoal")
        t0, t1 = sorted((sx * (door + 0.09), sx * (door + 0.16)))
        walls.box(
            (t0, 0.35, face + 0.06), (t1, door_top, face + 0.1), "neon_teal", "-z"
        )
    walls.box(
        (-door, door_top, face), (door, door_top + 0.25, face + 0.06), "charcoal"
    )
    walls.box((-0.8, 3.42, face), (0.8, 3.86, face + 0.03), "charcoal_soft", "-z")
    with walls.at(0.0, 3.64, face + 0.03):
        text(walls, "MALL", 0.3, 0.04, "neon_teal")
    # The entrance doors, standing open against the wall on either side.
    for sx in (-1, 1):
        x0, x1 = sorted((sx * (door + 0.02), sx * (door + 0.08)))
        d0, d1 = face + 0.02, face + 1.5
        walls.box((x0, 0.02, d0), (x1, 0.12, d1), "charcoal")
        walls.box((x0, 2.9, d0), (x1, door_top, d1), "charcoal")
        walls.box((x0, 0.12, d0), (x1, 2.9, d0 + 0.06), "charcoal")
        walls.box((x0, 0.12, d1 - 0.06), (x1, 2.9, d1), "charcoal")
        g0, g1 = sorted((sx * (door + 0.04), sx * (door + 0.06)))
        walls.box((g0, 0.12, d0 + 0.06), (g1, 2.9, d1 - 0.06), "glass_night")
        h0, h1 = sorted((sx * (door - 0.03), sx * (door + 0.02)))
        walls.box((h0, 1.2, d1 - 0.2), (h1, 1.9, d1 - 0.14), "cream")
        col_box(model, (x0 - 0.02, 0.0, face), (x1 + 0.02, door_top, d1))
    # The name in neon on the back wall, which faces -Z.
    with walls.at(0.0, 2.85, z1, yaw=180.0):
        hw, hh, tube = 3.1, 0.8, 0.05
        walls.box((-hw, -hh, 0.0), (hw, hh, 0.06), "charcoal", "-z")
        walls.box((-hw, hh - tube, 0.06), (hw, hh, 0.06 + tube), "neon_teal", "-z")
        walls.box((-hw, -hh, 0.06), (hw, -hh + tube, 0.06 + tube), "neon_teal", "-z")
        walls.box(
            (-hw, -hh + tube, 0.06),
            (-hw + tube, hh - tube, 0.06 + tube),
            "neon_teal",
            "-z",
        )
        walls.box(
            (hw - tube, -hh + tube, 0.06),
            (hw, hh - tube, 0.06 + tube),
            "neon_teal",
            "-z",
        )
        with walls.at(0.0, 0.14, 0.06):
            text(walls, "CASINO", 0.9, 0.06, "neon_coral")
        with walls.at(0.0, -0.5, 0.06):
            text(
                walls,
                "S L O T S    R O U L E T T E    C A R D S",
                0.2,
                0.04,
                "neon_teal",
            )
        for sx in (-1, 1):
            with walls.at(sx * 2.6, 0.12, 0.06):
                walls.extrude(diamond(0.34), 0.04, "cream")
    # A card suit in neon above every slot machine.
    suits = ("heart", "spade", "diamond", "club")
    for index, (x, z, yaw) in enumerate(L.SLOT_MACHINES):
        side = math.copysign(half, x)
        with walls.at(side, L.SUIT_HEIGHT, z, yaw=yaw):
            card_suit(walls, suits[index % 4], 0.46)

    top = Part("CasinoCeiling")
    top.poly(
        [(-half, ceiling, z0), (half, ceiling, z0), (half, ceiling, z1), (-half, ceiling, z1)],
        "ceiling",
    )
    tx, _, tz, _ = L.ROULETTE_TABLE
    # A round lamp over the roulette table, and small downlights round it.
    top.disc((tx, ceiling - 0.02, tz), 1.5, "light_panel", 40, up=False)
    top.ring((tx, ceiling - 0.12, tz), 1.5, 1.7, 0.12, "charcoal_soft", 40, cap="bottom")
    top.ring((tx, ceiling - 0.17, tz), 1.7, 1.76, 0.17, "neon_coral", 40, cap="bottom")
    for px in (-7.1, -5.0, 5.0, 7.1):
        for pz in (12.0, 14.0, 16.0, 18.0, 20.0, 22.0):
            top.disc((px, ceiling - 0.012, pz), 0.14, "light_panel", 16, up=False)
            top.ring(
                (px, ceiling - 0.05, pz), 0.14, 0.19, 0.05, "charcoal_soft", 16, cap="bottom"
            )
    for sx in (-1, 1):
        x0, x1 = sorted((sx * 3.2, sx * 3.27))
        top.box((x0, ceiling - 0.09, z0 + 0.4), (x1, ceiling - 0.03, z1 - 0.4), "neon_teal")
    return [floor, walls, top]


def build_slot_machine() -> list[Part]:
    """A slot machine's cabinet, facing +Z. The reels are drawn by the game in
    the window on its front (layout.SLOT_WINDOW); slot_panel is the part that
    lights up when a player looks at it."""
    w, h, d = L.SLOT_SIZE
    hx, back = w / 2, -d / 2
    wx, wy, wz = L.SLOT_WINDOW
    ww, wh = L.SLOT_WINDOW_SIZE
    glass = wz - 0.012  # the face the window is set in
    part = Part("SlotCabinet")
    part.box((-hx, 0.0, back), (hx, 0.78, 0.3), "charcoal")
    part.box((-hx, 0.78, back), (hx, 0.86, 0.44), "cream")
    part.box((-hx, 0.86, back), (hx, 1.56, glass), "charcoal")
    part.box((-hx, 1.56, back), (hx, h - 0.05, 0.24), "charcoal")
    part.box((-hx + 0.03, h - 0.05, back + 0.03), (hx - 0.03, h, 0.2), "teal_dark")
    # Behind the reels, in case one is slow to load.
    part.box(
        (wx - ww / 2, wy - wh / 2, glass),
        (wx + ww / 2, wy + wh / 2, glass + 0.004),
        "charcoal_soft",
        "-z",
    )
    # The marquee, lit from behind.
    part.box((-0.34, 1.62, 0.24), (0.34, 1.86, 0.255), "neon_coral", "-z")
    with part.at(0.0, 1.74, 0.255):
        text(part, "SLOTS", 0.17, 0.012, "charcoal", flat=True)
    # Payout tray and kick plate.
    part.box((-0.26, 0.3, 0.3), (0.26, 0.34, 0.42), "cream_shade")
    part.box((-0.26, 0.34, 0.4), (0.26, 0.4, 0.42), "cream_shade")
    part.box((-0.3, 0.08, 0.3), (0.3, 0.2, 0.31), "teal", "-z")
    part.box((-0.3, 0.5, 0.3), (0.3, 0.7, 0.31), "blue", "-z")
    with part.at(0.0, 0.6, 0.31):
        part.extrude(diamond(0.08), 0.006, "coral")
    # A lit topper with three sevens, and neon down both front edges.
    arch = [(0.4 * math.cos(math.pi * i / 16), 0.3 * math.sin(math.pi * i / 16)) for i in range(17)]
    with part.at(0.0, h - 0.05, back + 0.05):
        part.extrude(arch, 0.24 - back - 0.05, "charcoal")
        with part.at(0.0, 0.115, 0.24 - back - 0.05):
            text(part, "777", 0.17, 0.02, "neon_teal")
    for sx in (-1, 1):
        x0, x1 = sorted((sx * hx, sx * (hx - 0.025)))
        part.box((x0, 0.06, 0.3), (x1, 0.76, 0.318), "neon_teal", "-z")
    part.box((-hx, 0.775, 0.44), (hx, 0.8, 0.452), "neon_coral", "-z")
    # Bet buttons along the deck.
    for i, mat in enumerate(("teal", "cream_shade", "blue")):
        part.cylinder((-0.26 + i * 0.12, 0.86, 0.33), 0.035, 0.02, mat, 8)
    # Side art.
    for sx in (-1, 1):
        x0, x1 = sorted((sx * hx, sx * (hx + 0.008)))
        part.box((x0, 0.25, back + 0.05), (x1, 0.4, 0.25), "teal")
        part.box((x0, 0.45, back + 0.05), (x1, 0.52, 0.25), "coral")
        part.box((x0, 1.1, back + 0.05), (x1, 1.45, 0.08), "blue")
    col_box("slot_machine", (-hx - 0.01, 0.0, back), (hx + 0.01, h, 0.44))
    return [part]


def build_slot_lights() -> list[Part]:
    """The bulbs on a slot machine: over the topper and down to the reels, and
    beside the reels. A model of its own, because a shader draws them."""
    part = Part("SlotLights")
    top = L.SLOT_SIZE[1] - 0.05
    arch = [
        (0.375 * math.cos(math.pi * i / 16), top + 0.275 * math.sin(math.pi * i / 16))
        for i in range(17)
    ]
    with part.at(0.0, 0.0, 0.246):
        bulb_strip(part, [(0.375, 1.58), *arch, (-0.375, 1.58)])
    with part.at(0.0, 0.0, L.SLOT_WINDOW[2] - 0.008):
        bulb_strip(part, [(0.368, 0.88), (0.368, 1.55)])
        bulb_strip(part, [(-0.368, 1.55), (-0.368, 0.88)])
    return [part]


def build_casino_lights() -> list[Part]:
    """The bulbs round the casino's neon sign. At the map's origin."""
    part = Part("CasinoLights")
    x, y, w, h = L.CASINO_SIGN
    w, h = w + 0.05, h + 0.05
    with part.at(x, y, L.CASINO_END_Z - 0.03, yaw=180.0):
        bulb_strip(part, [(-w, -h), (w, -h), (w, h), (-w, h)], closed=True)
    return [part]


def build_slot_panel() -> list[Part]:
    """What a player uses on a slot machine: the frame around the reels, the
    spin button and the lever. Two materials, so it costs two draw calls."""
    wx, wy, wz = L.SLOT_WINDOW
    ww, wh = L.SLOT_WINDOW_SIZE
    z0, z1 = wz - 0.012, wz + 0.02
    left, right = wx - ww / 2, wx + ww / 2
    bottom, top = wy - wh / 2, wy + wh / 2
    rim = 0.035
    part = Part("SlotPanel")
    part.box((left - rim, top, z0), (right + rim, top + rim, z1), "teal", "-z")
    part.box((left - rim, bottom - rim, z0), (right + rim, bottom, z1), "teal", "-z")
    part.box((left - rim, bottom, z0), (left, top, z1), "teal", "-z")
    part.box((right, bottom, z0), (right + rim, top, z1), "teal", "-z")
    # Bars between the three reels.
    for i in (1, 2):
        x = left + ww * i / 3
        part.box((x - 0.008, bottom, z0), (x + 0.008, top, z1 - 0.008), "teal", "-z")
    # Marks at each end of the line that pays.
    for sx in (-1, 1):
        with part.at(wx + sx * (ww / 2 + rim / 2), wy, z1):
            part.extrude(diamond(0.035), 0.006, "coral")
    # The spin button, and the lever on the right-hand side.
    part.cylinder((0.2, 0.86, 0.33), 0.06, 0.03, "coral", 12)
    hx = L.SLOT_SIZE[0] / 2
    part.box((hx, 1.0, -0.05), (hx + 0.05, 1.12, 0.07), "teal")
    part.cylinder((hx + 0.07, 1.06, 0.01), 0.018, 0.5, "teal", 8)
    part.sphere((hx + 0.07, 1.6, 0.01), 0.055, "coral", 10, 6)
    return [part]


def _felt_text(part: Part, x: float, z: float, body: str, size: float, y: float):
    """Lettering lying on the table, read from the +Z side."""
    with part.at(x, y, z, pitch=-90.0):
        text(part, body, size, 0.002, "cream", flat=True)


def _hanging_board(part: Part, center: Vec, size: Vec) -> None:
    """A board hung from the casino's ceiling over a table, with a strip of
    neon along the top and bottom of each face. The game writes on it."""
    sx, sy, sz = center
    bw, bh, bt = size
    part.box(
        (sx - bw / 2, sy - bh / 2, sz - bt / 2),
        (sx + bw / 2, sy + bh / 2, sz + bt / 2),
        "charcoal",
    )
    for z in (sz - bt / 2 - 0.01, sz + bt / 2):
        part.box(
            (sx - bw / 2, sy + bh / 2 - 0.04, z),
            (sx + bw / 2, sy + bh / 2, z + 0.01),
            "neon_teal",
        )
        part.box(
            (sx - bw / 2, sy - bh / 2, z),
            (sx + bw / 2, sy - bh / 2 + 0.04, z + 0.01),
            "neon_coral",
        )
    for x in (sx - bw / 2 + 0.2, sx + bw / 2 - 0.2):
        part.cylinder(
            (x, sy + bh / 2, sz),
            0.015,
            L.CASINO_CEILING - sy - bh / 2,
            "charcoal",
            6,
            caps="",
        )


def build_roulette_table() -> list[Part]:
    """The roulette table: legs, the cloth with the betting layout painted on
    it, the bowl the wheel turns in, and the board hanging over it. The wheel
    itself (roulette_wheel) and the rail (roulette_rail) are models of their
    own. See layout.py for which way round it is."""
    hx, hz = L.ROULETTE_HALF
    top, rail = L.ROULETTE_TOP, L.ROULETTE_RAIL
    part = Part("RouletteTable")
    # Two pedestals and the apron.
    for x in (-1.5, 1.5):
        part.box((x - 0.45, 0.0, -0.5), (x + 0.45, 0.08, 0.5), "charcoal")
        part.box((x - 0.25, 0.08, -0.3), (x + 0.25, 0.6, 0.3), "lacquer")
        part.box((x - 0.27, 0.3, -0.32), (x + 0.27, 0.36, 0.32), "coral")
    part.box((-hx + 0.1, 0.6, -hz + 0.1), (hx - 0.1, top - 0.08, hz - 0.1), "blue_dark")
    part.box((-hx + 0.08, 0.68, -hz + 0.08), (hx - 0.08, 0.72, hz - 0.08), "teal")
    part.box((-hx, top - 0.08, -hz), (hx, top, hz), "lacquer", "+y")
    part.poly(
        [(-hx, top, hz), (hx, top, hz), (hx, top, -hz), (-hx, top, -hz)], "felt"
    )
    col_box("roulette_table", (-hx, 0.0, -hz), (hx, top + 0.07, hz))

    # The betting layout.
    paint, ink = top + 0.002, top + 0.004
    gap = 0.012
    for index, (name, cx, cz, sx, sz) in enumerate(L.roulette_spots()):
        lo = (cx - sx / 2 + gap / 2, top, cz - sz / 2 + gap / 2)
        hi = (cx + sx / 2 - gap / 2, paint, cz + sz / 2 - gap / 2)
        if index == 0:
            mat = "teal"
        elif index <= 36:
            mat = "coral" if index in L.ROULETTE_REDS else "charcoal"
        else:
            mat = "blue"
        part.box(lo, hi, mat, "-y")
        if index <= 36:
            _felt_text(part, cx, cz, name, 0.12, ink)
        elif name in ("red", "black"):
            with part.at(cx, ink, cz, pitch=-90.0):
                part.extrude(
                    diamond(0.075), 0.002, "coral" if name == "red" else "charcoal"
                )
        else:
            label = {
                "odd": "ODD",
                "even": "EVEN",
                "low": "1-18",
                "high": "19-36",
                "dozen1": "1ST 12",
                "dozen2": "2ND 12",
                "dozen3": "3RD 12",
            }.get(name, "2:1")
            _felt_text(part, cx, cz, label, 0.085, ink)

    # The bowl the wheel turns in. The ball runs round the flat track inside
    # its wall before dropping onto the wheel.
    wx, wz = L.ROULETTE_WHEEL
    part.ring((wx, top, wz), 0.72, 0.78, 0.13, "lacquer", 48, top_mat="rail")
    part.ring(
        (wx, top, wz), L.ROULETTE_WHEEL_RADIUS, 0.72, 0.03, "lacquer", 48
    )

    # The board that says how the round stands. A mesh of its own: it hangs
    # under the room's shadow light, and the game stops it casting a shadow
    # across the cloth (roulette_table.gd).
    board = Part("RouletteBoard")
    _hanging_board(board, L.ROULETTE_SIGN, L.ROULETTE_SIGN_SIZE)
    return [part, board]


def _padded_rail(
    part: Part, outer: list[UV], inner: list[UV], y0: float, height: float, closed: bool
) -> None:
    """A padded rail between two (x, z) outlines that run anticlockwise seen
    from above, rounded over from one to the other."""
    steps = 6
    profile = [
        (0.5 - 0.5 * math.cos(math.pi * k / steps), y0 + height * math.sin(math.pi * k / steps) ** 0.6)
        for k in range(1, steps)
    ]
    profile = [(0.0, y0), *profile, (1.0, y0)]
    rows = [
        [part._vert((ox + (ix - ox) * t, y, oz + (iz - oz) * t)) for t, y in profile]
        for (ox, oz), (ix, iz) in zip(outer, inner, strict=True)
    ]
    count = len(rows)
    for i in range(count if closed else count - 1):
        a, b = rows[i], rows[(i + 1) % count]
        for k in range(steps):
            part._face([a[k], b[k], b[k + 1], a[k + 1]], "rail", True)
    if not closed:
        part._face(list(rows[0]), "rail")
        part._face(list(reversed(rows[-1])), "rail")


def build_roulette_rail() -> list[Part]:
    """The padded rail around the table top: the part that lights up when a
    player looks at the table. One material, one draw call."""
    hx, hz = L.ROULETTE_HALF
    top, rail = L.ROULETTE_TOP, L.ROULETTE_RAIL
    part = Part("RouletteRail")
    ix, iz = hx - rail, hz - rail
    _padded_rail(
        part,
        [(-hx, hz), (hx, hz), (hx, -hz), (-hx, -hz)],
        [(-ix, iz), (ix, iz), (ix, -iz), (-ix, -iz)],
        top,
        0.075,
        closed=True,
    )
    return [part]


def build_roulette_wheel() -> list[Part]:
    """The part of the wheel that turns. Origin on its axis at the height of
    the cloth. Pocket i of layout.ROULETTE_POCKETS is centered TAU * i / 37
    round from +X towards +Z, which is clockwise seen from above.

    Each pocket is red, black or green (the layout's coral, charcoal and
    teal) from the cone out to the rim. The ball lies in the inner part,
    between the fins; the outer part carries the pocket's number, its top
    towards the rim as on a real wheel."""
    radius = L.ROULETTE_WHEEL_RADIUS
    part = Part("RouletteWheel")
    part.cylinder((0, 0.0, 0), radius, 0.035, "charcoal", 37, caps="t")
    count = len(L.ROULETTE_POCKETS)
    inner, outer, y = 0.36, radius - 0.03, 0.037
    # Where the pockets end and the ring of numbers begins: clear of the ball.
    band = L.ROULETTE_BALL_RADIUS + 0.035
    line, ink = y + 0.002, y + 0.003
    step = math.tau / count

    def arc(r: float, a: float, height: float) -> Vec:
        return (r * math.cos(a), height, r * math.sin(a))

    for index, number in enumerate(L.ROULETTE_POCKETS):
        a0, a1 = (index - 0.5) * step, (index + 0.5) * step
        if number == 0:
            mat = "teal"
        else:
            mat = "coral" if number in L.ROULETTE_REDS else "charcoal"
        # Anticlockwise from above, so the face looks up.
        part.poly(
            [
                arc(inner, a0, y),
                arc(inner, a1, y),
                arc(outer, a1, y),
                arc(outer, a0, y),
            ],
            mat,
        )
        with part.at(yaw=-math.degrees(a1)):
            # A fin between this pocket and the next, and a painted line
            # between their numbers: a fin there would hide them from the side.
            part.box((inner, y, -0.004), (band, y + 0.022, 0.004), "cream", "-y")
            part.box((band, y, -0.003), (outer, line, 0.003), "cream", "-y")
        # The line between the pocket and its number.
        part.poly(
            [
                arc(band - 0.004, a0, line),
                arc(band - 0.004, a1, line),
                arc(band + 0.004, a1, line),
                arc(band + 0.004, a0, line),
            ],
            "cream",
        )
        middle = index * step
        at = arc((band + outer) / 2 + 0.002, middle, ink)
        with part.at(*at, yaw=-math.degrees(middle) - 90.0, pitch=-90.0):
            text(part, str(number), 0.058, 0.002, "cream", flat=True)
    # A low lip round the rim: a high one hides the numbers nearest a player.
    part.ring((0, 0.035, 0), outer, radius, 0.012, "cream", 37)
    part.cylinder((0, 0.035, 0), inner, 0.07, "rail", 32, top_radius=0.12, caps="")
    part.cylinder((0, 0.105, 0), 0.12, 0.05, "cream", 12)
    part.cylinder((0, 0.155, 0), 0.035, 0.09, "teal", 8)
    part.sphere((0, 0.27, 0), 0.045, "coral", 10, 6)
    for i in range(4):
        with part.at(0, 0.2, 0, yaw=90.0 * i):
            part.box((0.02, -0.012, -0.012), (0.2, 0.012, 0.012), "cream")
            part.sphere((0.21, 0.0, 0.0), 0.028, "teal", 8, 6)
    return [part]


def card_table_outline(inset: float = 0.0, segments: int = 32) -> list[UV]:
    """The edge of a card table's top as (x, z), `inset` in from it all
    round: anticlockwise seen from above, from the corner on the dealer's
    right round the players' curve, then along the dealer's straight edge."""
    radius = L.CARD_TABLE_RADIUS - inset
    back = L.CARD_TABLE_BACK - inset
    curve = [
        (
            -radius * math.cos(math.pi * i / segments),
            radius * math.sin(math.pi * i / segments),
        )
        for i in range(segments + 1)
    ]
    return curve + [(radius, -back), (-radius, -back)]


def _slab(
    part: Part, outline: list[UV], y0: float, y1: float, mat: str, top: str | None
) -> None:
    """A flat piece with `outline` as its edge, from y0 up to y1: its sides
    and underside in `mat`, and its top in `top` if it has one to show."""
    count = len(outline)
    for i in range(count):
        (ax, az), (bx, bz) = outline[i], outline[(i + 1) % count]
        part.poly([(ax, y0, az), (bx, y0, bz), (bx, y1, bz), (ax, y1, az)], mat)
    part.poly([(x, y0, z) for x, z in reversed(outline)], mat)
    if top:
        part.poly([(x, y1, z) for x, z in outline], top)


def _card_table(name: str, model: str, board: bool = True) -> Part:
    """What the card tables share: the pedestal, the half-round top with
    its cloth, the dealer's chip tray and shoe, and the board hanging over
    it if it has one. See layout.py for which way round a table is."""
    radius, back, top = L.CARD_TABLE_RADIUS, L.CARD_TABLE_BACK, L.CARD_TABLE_TOP
    part = Part(name)
    part.cylinder((0, 0.0, 0.3), 0.55, 0.08, "lacquer", 32)
    part.cylinder((0, 0.08, 0.3), 0.28, 0.52, "lacquer", 24, caps="")
    part.cylinder((0, 0.3, 0.3), 0.3, 0.06, "coral", 12)
    _slab(part, card_table_outline(0.12), 0.6, top - 0.08, "blue_dark", None)
    _slab(part, card_table_outline(0.1), 0.68, 0.72, "teal", "teal")
    _slab(part, card_table_outline(), top - 0.08, top, "lacquer", "felt")
    # Boxes that follow the half-round well enough to walk up to.
    for half, z0, z1 in ((radius, -back, 0.5), (1.15, 0.5, 0.85), (0.8, 0.85, 1.2)):
        col_box(model, (-half, 0.0, z0), (half, top + 0.07, z1))

    # The dealer's side: a tray of chips and the shoe the cards come from.
    z0 = -back + 0.02
    part.box((-0.34, top, z0), (0.34, top + 0.025, z0 + 0.13), "cream_shade", "-y")
    for i, mat in enumerate(("coral", "teal", "cream", "blue", "coral", "teal")):
        part.cylinder(
            (-0.275 + i * 0.11, top + 0.025, z0 + 0.065),
            0.04,
            0.02 + 0.012 * (i % 3),
            mat,
            10,
        )
    part.box((0.88, top, z0), (1.08, top + 0.1, z0 + 0.3), "charcoal", "-y")
    part.box(
        (0.9, top + 0.02, z0 + 0.3), (1.06, top + 0.075, z0 + 0.305), "cream", "-z"
    )

    if board:
        _hanging_board(part, L.CARD_SIGN, L.CARD_SIGN_SIZE)
    return part


def build_baccarat_table() -> list[Part]:
    """The baccarat table: the three bets painted on its cloth, where the
    chips stand. The cards lie between them and the dealer."""
    part = _card_table("BaccaratTable", "baccarat_table")
    top = L.CARD_TABLE_TOP
    paint, ink = top + 0.002, top + 0.004
    colors = {"player": "blue", "banker": "coral", "tie": "teal"}
    for name, cx, cz, sx, sz in L.BACCARAT_SPOTS:
        part.box(
            (cx - sx / 2, top, cz - sz / 2),
            (cx + sx / 2, paint, cz + sz / 2),
            colors[name],
            "-y",
        )
        _felt_text(part, cx, cz - L.BACCARAT_CHIPS, name.upper(), 0.095, ink)
    return [part]


def build_blackjack_table() -> list[Part]:
    """The blackjack table: what it pays written across the cloth, and three
    rings round the curve where bets stand. The dealer's cards lie beyond the
    writing and the player's on the near side of it."""
    part = _card_table("BlackjackTable", "blackjack_table")
    top = L.CARD_TABLE_TOP
    ink = top + 0.004
    _felt_text(part, 0.0, 0.31, "BLACKJACK PAYS 3 TO 2", 0.1, ink)
    _felt_text(part, 0.0, 0.44, "DEALER STANDS ON 17", 0.06, ink)
    # (The game lays the buttons for a player's moves either side of these.)
    for degrees in (54, 90, 126):
        angle = math.radians(degrees)
        part.ring(
            (1.02 * math.cos(angle), top, 1.02 * math.sin(angle)),
            0.075,
            0.09,
            0.003,
            "cream",
            14,
        )
    return [part]


def build_poker_table() -> list[Part]:
    """The poker table: a ring for each player's chips round the curve, a
    ring in the middle for the pot, and a placard with the game's name,
    which the scene writes on. The game lays the cards and stands the chips."""
    part = _card_table("PokerTable", "poker_table", board=False)
    top = L.CARD_TABLE_TOP
    (px, pz), (pw, ph, pt) = L.POKER_PLACARD, L.POKER_PLACARD_SIZE
    foot = top + 0.02
    part.box(
        (px - pw / 2, top, pz - 0.06), (px + pw / 2, foot, pz + 0.06), "charcoal", "-y"
    )
    part.box(
        (px - pw / 2, foot, pz - pt / 2),
        (px + pw / 2, foot + ph, pz + pt / 2),
        "charcoal",
        "-y",
    )
    face = pz + pt / 2
    part.box(
        (px - pw / 2, foot + ph - 0.025, face),
        (px + pw / 2, foot + ph, face + 0.008),
        "neon_teal",
        "-z",
    )
    part.box(
        (px - pw / 2, foot, face),
        (px + pw / 2, foot + 0.025, face + 0.008),
        "neon_coral",
        "-z",
    )
    for degrees in L.POKER_SEATS:
        angle = math.radians(degrees)
        part.ring(
            (
                L.POKER_SEAT_RADIUS * math.cos(angle),
                top,
                L.POKER_SEAT_RADIUS * math.sin(angle),
            ),
            0.075,
            0.09,
            0.003,
            "cream",
            14,
        )
    potx, potz = L.POKER_POT
    part.ring((potx, top, potz), 0.15, 0.162, 0.003, "cream", 20)
    return [part]


def build_card_table_rail() -> list[Part]:
    """The padded rail round a card table's curve: the part that lights up
    when a player looks at the table. One material, one draw call."""
    top, rail = L.CARD_TABLE_TOP, L.CARD_TABLE_RAIL
    part = Part("CardTableRail")
    # The curve, and straight on to the dealer's corners. The last two points
    # of an outline are the dealer's edge, which has no rail.
    radius, back = L.CARD_TABLE_RADIUS, L.CARD_TABLE_BACK
    outer, inner = card_table_outline()[:-2], card_table_outline(rail)[:-2]
    outer = [(-radius, -back), *outer, (radius, -back)]
    inner = [(-radius + rail, -back), *inner, (radius - rail, -back)]
    _padded_rail(part, outer, inner, top, 0.075, closed=False)
    return [part]


def build_chip() -> list[Part]:
    """One betting chip lying flat, its underside on y = 0: what the game
    piles up on the tables, a chip for each token (chip_stacks.gd). The cream
    body is given the color of whoever's bet it is; the dark stripes round
    its edge and the ring on its face stay as they are, and with the bevel
    they are what lets the chips in a pile be told apart and counted."""
    radius, height = L.CHIP_RADIUS, L.CHIP_HEIGHT
    bevel = 0.0022
    inlay, face = 0.74 * radius, 0.64 * radius
    segments = 18
    part = Part("Chip")

    def at(r: float, turn: int, y: float) -> Vec:
        angle = math.tau * turn / segments
        return (r * math.cos(angle), y, -r * math.sin(angle))

    def band(
        r0: float, y0: float, r1: float, y1: float, i: int, mat: str, smooth=False
    ):
        part.poly(
            [at(r0, i, y0), at(r0, i + 1, y0), at(r1, i + 1, y1), at(r1, i, y1)],
            mat,
            smooth,
        )

    for i in range(segments):
        # Six stripes round the edge, each a third as wide as the gap after it.
        mat = "charcoal" if i % 3 == 0 else "cream"
        band(radius - bevel, 0.0, radius, bevel, i, mat)
        band(radius, bevel, radius, height - bevel, i, mat, True)
        band(radius, height - bevel, radius - bevel, height, i, mat)
        band(radius - bevel, height, inlay, height, i, mat)
        band(inlay, height, face, height, i, "charcoal")
    part.poly([at(face, i, height) for i in range(segments)], "cream")
    return [part]


MODELS = {
    "display_table": build_table,
    "display_board": build_board,
    "stall_sign": build_stall_sign,
    "stall": build_stall,
    "fountain": build_fountain,
    "palm_planter": build_palm,
    "bench": build_bench,
    "arcade_cabinet": build_arcade,
    "neon_sign": build_neon_sign,
    "mall_shell": build_shell,
    "casino_shell": build_casino_shell,
    "casino_lights": build_casino_lights,
    "slot_machine": build_slot_machine,
    "slot_lights": build_slot_lights,
    "slot_panel": build_slot_panel,
    "roulette_table": build_roulette_table,
    "roulette_rail": build_roulette_rail,
    "roulette_wheel": build_roulette_wheel,
    "baccarat_table": build_baccarat_table,
    "blackjack_table": build_blackjack_table,
    "poker_table": build_poker_table,
    "card_table_rail": build_card_table_rail,
    "chip": build_chip,
}


def main() -> None:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    OUT.mkdir(parents=True, exist_ok=True)
    scene = bpy.context.scene
    kit_x = 0.0
    report = []
    for name, build in MODELS.items():
        collection = bpy.data.collections.new(name)
        scene.collection.children.link(collection)
        objects = []
        triangles = 0
        for part in build():
            obj = part.to_object()
            collection.objects.link(obj)
            objects.append(obj)
            triangles += sum(len(p.vertices) - 2 for p in obj.data.polygons)
        bpy.ops.object.select_all(action="DESELECT")
        for obj in objects:
            obj.select_set(True)
        bpy.context.view_layer.objects.active = objects[0]
        bpy.ops.export_scene.gltf(
            filepath=str(OUT / f"{name}.glb"),
            export_format="GLB",
            use_selection=True,
            export_apply=True,
            export_yup=True,
            export_texcoords=True,
            export_normals=True,
            export_materials="EXPORT",
            export_cameras=False,
            export_lights=False,
            export_animations=False,
        )
        report.append((name, len(objects), triangles))
        # Lay the kit out in a row in the .blend (the mall and casino shells stay
        # where they stand in the map).
        if name not in ("mall_shell", "casino_shell", "casino_lights"):
            kit_x += 9.0
            for obj in objects:
                obj.location.x = kit_x
                obj.location.y = 30.0
    (HERE / "colliders.json").write_text(json.dumps(COLLIDERS, indent=2) + "\n")
    # No mall_kit.blend1 backup next to the file; git keeps the history.
    bpy.context.preferences.filepaths.save_version = 0
    bpy.ops.wm.save_as_mainfile(filepath=str(HERE / "mall_kit.blend"), compress=True)
    for name, count, triangles in report:
        print(f"MODEL {name}: {count} object(s), {triangles} triangles")


main()
