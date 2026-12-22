"""Writes the Godot scenes and materials for the retro mall from layout.py,
colliders.json and the exported models.

Run from the repository root, after build_models.py and build_textures.py:

    python3 tools/mall/build_scenes.py

This OVERWRITES the scenes listed in `main()` and everything in
game/resources/materials/mall. It exists so the first version of the map could
be laid out from measurements; once you start arranging things in the Godot
editor, stop running it (or your edits will be lost).
"""

from __future__ import annotations

import json
import math
import re
import struct
from pathlib import Path

import layout as L

HERE = Path(__file__).resolve().parent
GAME = HERE.parent.parent / "game"
COLLIDERS = json.loads((HERE / "colliders.json").read_text())

MODELS = "res://resources/models/mall/"
MATERIALS = "res://resources/materials/mall/"
TEXTURES = "res://resources/textures/mall/"
STORE = "res://scenes/objects/store/"
PROPS = "res://scenes/objects/mall/"
CASINO = "res://scenes/objects/casino/"
FONT = "res://resources/fonts/SimplyMono-Bold.ttf"


def num(value: float) -> str:
    text = f"{value:.5f}".rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


def vec3(x: float, y: float, z: float) -> str:
    return f"Vector3({num(x)}, {num(y)}, {num(z)})"


def color(value: str | L.Color, alpha: float = 1.0) -> str:
    r, g, b = L.rgb(value) if isinstance(value, str) else value
    return f"Color({num(r)}, {num(g)}, {num(b)}, {num(alpha)})"


def transform(x=0.0, y=0.0, z=0.0, yaw=0.0, pitch=0.0) -> str:
    """Position plus rotation in degrees: yaw about +Y, then pitch about +X."""
    cy, sy = math.cos(math.radians(yaw)), math.sin(math.radians(yaw))
    cp, sp = math.cos(math.radians(pitch)), math.sin(math.radians(pitch))
    # Rows of Ry(yaw) * Rx(pitch), which is the order Godot writes a basis in.
    rows = [
        (cy, sy * sp, sy * cp),
        (0.0, cp, -sp),
        (-sy, cy * sp, cy * cp),
    ]
    values = [num(v) for row in rows for v in row] + [num(x), num(y), num(z)]
    return f"Transform3D({', '.join(values)})"


def quote(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


# Everything below a node in this group that never moves is merged into one
# mesh when the map loads (game/scripts/world/static_batcher.gd): every stall
# together, say, rather than each on its own. Not for a part of the map with
# anything that moves in it (the casino's roulette wheel turns).
BATCH_REGION = "batch_region"

class Scene:
    def __init__(self) -> None:
        self._ext: dict[tuple[str, str], str] = {}
        self._sub: list[tuple[str, str, dict[str, str]]] = []
        self._nodes: list[str] = []

    def ext(self, kind: str, path: str) -> str:
        key = (kind, path)
        if key not in self._ext:
            self._ext[key] = f"{len(self._ext) + 1}"
        return f'ExtResource("{self._ext[key]}")'

    def sub(self, kind: str, props: dict[str, str]) -> str:
        for existing_kind, name, existing in self._sub:
            if existing_kind == kind and existing == props:
                return f'SubResource("{name}")'
        name = f"{kind}_{len(self._sub) + 1}"
        self._sub.append((kind, name, props))
        return f'SubResource("{name}")'

    def node(
        self,
        name: str,
        kind: str | None = None,
        parent: str | None = None,
        instance: str | None = None,
        groups: list[str] | None = None,
        **props: str,
    ) -> str:
        """Adds a node and returns its path, for use as a later `parent`."""
        header = f'[node name="{name}"'
        if kind:
            header += f' type="{kind}"'
        if parent is not None:
            header += f' parent="{parent}"'
        if instance:
            header += f" instance={self.ext('PackedScene', instance)}"
        if groups:
            header += " groups=[" + ", ".join(quote(g) for g in groups) + "]"
        lines = [header + "]"]
        for key, value in props.items():
            lines.append(f"{key.replace('__', '/')} = {value}")
        self._nodes.append("\n".join(lines))
        if parent is None:
            return "."
        return name if parent == "." else f"{parent}/{name}"

    def colliders(self, model: str, parent: str) -> None:
        """One CollisionShape3D under `parent` per collider recorded for `model`."""
        for index, shape in enumerate(COLLIDERS[model], start=1):
            if shape["type"] == "box":
                resource = self.sub("BoxShape3D", {"size": vec3(*shape["size"])})
            else:
                resource = self.sub(
                    "CylinderShape3D",
                    {"height": num(shape["height"]), "radius": num(shape["radius"])},
                )
            self.node(
                f"Shape{index}",
                "CollisionShape3D",
                parent,
                transform=transform(*shape["center"]),
                shape=resource,
            )

    def write(self, path: Path) -> None:
        parts = ["[gd_scene format=3]"]
        ext = [
            f'[ext_resource type="{kind}" path="{res}" id="{ident}"]'
            for (kind, res), ident in self._ext.items()
        ]
        if ext:
            parts.append("\n".join(ext))
        for kind, name, props in self._sub:
            body = "\n".join(f"{key} = {value}" for key, value in props.items())
            parts.append(f'[sub_resource type="{kind}" id="{name}"]\n{body}')
        parts.extend(self._nodes)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("\n\n".join(parts) + "\n")
        print(f"wrote {path.relative_to(GAME.parent)}")


def label(
    scene: Scene, name: str, parent: str, text: str, size: int, pixel: float, **props
):
    return scene.node(
        name,
        "Label3D",
        parent,
        pixel_size=num(pixel),
        text=quote(text),
        font=scene.ext("FontFile", FONT),
        font_size=str(size),
        outline_size="0",
        alpha_cut="1",
        **props,
    )


# --- Materials -----------------------------------------------------------------------
# The models carry plain-color materials. Every material that has a detail in
# layout.py (and the water) is replaced on import by a shared material written
# here, so all ten models use one copy of each texture.


def resource(kind: str, ext: list[tuple[str, str]], props: dict[str, str]) -> str:
    """The text of a .tres file. `ext` lists (type, path); refer to entry N
    (counting from 1) as ExtResource("N")."""
    parts = [f'[gd_resource type="{kind}" format=3]']
    if ext:
        parts.append(
            "\n".join(
                f'[ext_resource type="{ext_kind}" path="{path}" id="{index}"]'
                for index, (ext_kind, path) in enumerate(ext, start=1)
            )
        )
    body = "\n".join(f"{key} = {value}" for key, value in props.items())
    parts.append("[resource]\n" + body)
    return "\n\n".join(parts) + "\n"


def detailed_material(name: str, surface: L.Surface) -> str:
    detail = L.DETAILS[surface.detail]
    textures = ["albedo", "normal"] + (["roughness"] if detail.roughness_map else [])
    ext = [("Texture2D", f"{TEXTURES}{surface.detail}_{kind}.png") for kind in textures]
    repeat = num(1 / detail.extent)
    props = {
        "resource_name": quote(name),
        "albedo_color": color(surface.color),
        "albedo_texture": 'ExtResource("1")',
        "roughness": num(surface.roughness),
        "normal_enabled": "true",
        "normal_texture": 'ExtResource("2")',
        "uv1_scale": f"Vector3({repeat}, {repeat}, {repeat})",
    }
    if detail.roughness_map:
        props["roughness_texture"] = 'ExtResource("3")'
    if detail.sharp:
        props["texture_filter"] = "5"  # linear, mipmaps, anisotropic
    return resource("StandardMaterial3D", ext, props)


def water_material() -> str:
    surface = L.MATERIALS["water"]
    return resource(
        "ShaderMaterial",
        [
            ("Shader", "res://resources/shaders/water.gdshader"),
            ("Texture2D", TEXTURES + "water_normal.png"),
        ],
        {
            "resource_name": quote("water"),
            "shader": 'ExtResource("1")',
            "shader_parameter/tint": color(surface.color),
            "shader_parameter/ripples": 'ExtResource("2")',
            "shader_parameter/ripple_size": num(L.WATER_EXTENT),
            "shader_parameter/glow": num(surface.emission),
            "shader_parameter/landings": "Vector2({}, {})".format(
                *(num(fall[1]) for fall in L.FOUNTAIN_FALLS)
            ),
        },
    )


def carpet_material() -> str:
    """The casino's carpet as the editor shows it; MallFinish adds the pile."""
    repeat = num(1 / L.CASINO_CARPET_EXTENT)
    return resource(
        "StandardMaterial3D",
        [("Texture2D", TEXTURES + "casino_carpet.png")],
        {
            "resource_name": quote("carpet_casino"),
            "albedo_texture": 'ExtResource("1")',
            "uv1_scale": f"Vector3({repeat}, {repeat}, {repeat})",
            "texture_filter": "5",
        },
    )


def bulb_material() -> str:
    return resource(
        "ShaderMaterial",
        [("Shader", "res://resources/shaders/bulbs.gdshader")],
        {
            "resource_name": quote("bulbs"),
            "shader": 'ExtResource("1")',
            "shader_parameter/width": num(L.BULB_STRIP),
        },
    )


def write_materials() -> set[str]:
    """Writes the shared materials and returns their names."""
    folder = GAME / "resources/materials/mall"
    folder.mkdir(parents=True, exist_ok=True)
    texts = {
        name: detailed_material(name, surface)
        for name, surface in L.MATERIALS.items()
        if surface.detail
    }
    texts["water"] = water_material()
    texts["carpet_casino"] = carpet_material()
    texts["bulbs"] = bulb_material()
    for stale in folder.glob("*.tres"):
        if stale.stem not in texts:
            stale.unlink()
    for name, text in texts.items():
        (folder / f"{name}.tres").write_text(text)
    print(f"wrote {len(texts)} materials to {folder.relative_to(GAME.parent)}")
    return set(texts)


def model_materials(path: Path) -> list[str]:
    """The material names inside a .glb file."""
    data = path.read_bytes()
    (length,) = struct.unpack_from("<I", data, 12)
    document = json.loads(data[20 : 20 + length])
    return [entry["name"] for entry in document.get("materials", [])]


def use_shared_materials(shared: set[str]) -> None:
    """Points each model's import settings at the shared materials. Godot
    writes the .import file the first time it sees a model, so a brand new
    model needs one `godot --headless --path game --import` before this."""
    for model in sorted((GAME / "resources/models/mall").glob("*.glb")):
        settings = model.with_name(model.name + ".import")
        if not settings.exists():
            print(f"skipped {model.name}: import it in Godot once, then run this again")
            continue
        overrides = {
            name: {
                "use_external/enabled": True,
                "use_external/path": f"{MATERIALS}{name}.tres",
            }
            for name in model_materials(model)
            if name in shared
        }
        value = json.dumps({"materials": overrides} if overrides else {}, indent=0)
        text, count = re.subn(
            r"^_subresources=\{.*?^\}$|^_subresources=\{\}$",
            lambda _match, value=value: "_subresources=" + value,
            settings.read_text(),
            flags=re.MULTILINE | re.DOTALL,
        )
        if count != 1:
            raise RuntimeError(f"{settings.name}: no _subresources line to replace")
        settings.write_text(text)


# --- Small scenes ------------------------------------------------------------------


def display_surface(
    model: str, root_name: str, kind: str, size: tuple, center_y: float
) -> Scene:
    scene = Scene()
    scene.node(
        root_name,
        "StaticBody3D",
        groups=["display_surface"],
        metadata__surface_kind=quote(kind),
    )
    scene.node(
        "CollisionShape3D",
        "CollisionShape3D",
        ".",
        transform=transform(0, center_y, 0),
        shape=scene.sub("BoxShape3D", {"size": vec3(*size)}),
    )
    scene.node("Model", parent=".", instance=MODELS + model + ".glb")
    return scene


def prop(model: str, root_name: str) -> Scene:
    """A model plus a static body carrying its collision shapes."""
    scene = Scene()
    scene.node(root_name, "Node3D")
    scene.node("Model", parent=".", instance=MODELS + model + ".glb")
    body = scene.node("Body", "StaticBody3D", ".")
    scene.colliders(model, body)
    return scene


def shader_material(scene: Scene, shader: str, **params: str) -> str:
    return scene.sub(
        "ShaderMaterial",
        {
            "shader": scene.ext("Shader", f"res://resources/shaders/{shader}.gdshader"),
            **{f"shader_parameter/{key}": value for key, value in params.items()},
        },
    )


def open_cylinder(scene: Scene, top: float, bottom: float, height: float, rings: int):
    """A round sheet with nothing at either end. Its v runs from the top (0) to
    the bottom (0.5): Godot keeps the other half of the texture for the ends."""
    return scene.sub(
        "CylinderMesh",
        {
            "top_radius": num(top),
            "bottom_radius": num(bottom),
            "height": num(height),
            "radial_segments": str(L.FOUNTAIN_SEGMENTS),
            "rings": str(rings),
            "cap_top": "false",
            "cap_bottom": "false",
        },
    )


def fountain() -> Scene:
    """The fountain, with the water falling from basin to basin."""
    scene = prop("fountain", "Fountain")
    for index, (lip, landing, top, bottom) in enumerate(L.FOUNTAIN_FALLS, start=1):
        scene.node(
            f"Fall{index}",
            "MeshInstance3D",
            ".",
            transform=transform(0, (top + bottom) / 2, 0),
            cast_shadow="0",
            mesh=open_cylinder(scene, lip, landing, top - bottom, 8),
            surface_material_override__0=shader_material(
                scene,
                "falling_water",
                lip=num(lip),
                landing=num(landing),
                streaks=num(round(64 * lip)),
            ),
        )
    return scene


def arcade_cabinet() -> Scene:
    """An arcade cabinet with a game running on its screen."""
    scene = prop("arcade_cabinet", "ArcadeCabinet")
    width, height = L.ARCADE_SCREEN_SIZE
    scene.node(
        "Screen",
        "MeshInstance3D",
        ".",
        transform=transform(*L.ARCADE_SCREEN),
        cast_shadow="0",
        mesh=scene.sub("QuadMesh", {"size": f"Vector2({num(width)}, {num(height)})"}),
        surface_material_override__0=shader_material(scene, "arcade_screen"),
    )
    return scene


def stall_sign() -> Scene:
    scene = Scene()
    scene.node("StallSign", "StaticBody3D")
    scene.colliders("stall_sign", ".")
    scene.node("Model", parent=".", instance=MODELS + "stall_sign.glb")
    scene.node(
        "InteractComponent",
        "Node",
        ".",
        script=scene.ext("Script", "res://scripts/interactive/interact_component.gd"),
    )
    cx, cy, cz = L.SIGN_PLAQUE_CENTER
    tilt = math.radians(L.SIGN_PLAQUE_TILT)
    face = L.SIGN_PLAQUE_SIZE[2] / 2 + 0.004

    def on_plaque(up: float) -> str:
        # A point `up` meters above the plaque's center, just proud of its face.
        y = cy + up * math.cos(tilt) + face * math.sin(tilt)
        z = cz - up * math.sin(tilt) + face * math.cos(tilt)
        return transform(cx, y, z, pitch=-L.SIGN_PLAQUE_TILT)

    label(
        scene,
        "Title",
        ".",
        "STALL 00",
        44,
        0.0022,
        transform=on_plaque(0.13),
        modulate=color(L.PALETTE["accent"]),
    )
    label(
        scene,
        "Status",
        ".",
        "Available",
        30,
        0.0022,
        transform=on_plaque(-0.07),
        modulate=color(L.PALETTE["secondary"]),
        width="280.0",
        autowrap_mode="3",
    )
    return scene


def stall() -> Scene:
    scene = Scene()
    scene.node(
        "Stall",
        "Node3D",
        # "batch_unit": the game draws everything in a stall as one mesh (see
        # game/scripts/world/static_batcher.gd).
        groups=["stall", "batch_unit"],
        script=scene.ext("Script", "res://scripts/store/stall.gd"),
    )
    scene.node("Model", parent=".", instance=MODELS + "stall.glb")
    body = scene.node("Body", "StaticBody3D", ".")
    scene.colliders("stall", body)
    tables = scene.node("Tables", "Node3D", ".")
    boards = scene.node("Boards", "Node3D", ".")
    for side in L.SIDES:
        t, b = L.STALL_TABLES[side], L.STALL_BOARDS[side]
        scene.node(
            side.capitalize(),
            parent=tables,
            instance=STORE + "display_table.tscn",
            transform=transform(t.x, t.y, t.z, t.yaw),
        )
        scene.node(
            side.capitalize(),
            parent=boards,
            instance=STORE + "display_board.tscn",
            transform=transform(b.x, b.y, b.z, b.yaw),
        )
    s = L.STALL_SIGN
    scene.node(
        "Sign",
        parent=".",
        instance=STORE + "stall_sign.tscn",
        transform=transform(s.x, s.y, s.z, s.yaw),
    )
    front = L.STALL_FRONT[1]
    label(
        scene,
        "StoreName",
        ".",
        "AVAILABLE",
        72,
        0.0075,
        transform=transform(0.4, L.FASCIA_CENTER_Y, front + 0.06),
        modulate=color(L.PALETTE["secondary"]),
    )
    plate_x = -L.STALL_HALF_WIDTH - L.STALL_WALL + 0.46
    label(
        scene,
        "Number",
        ".",
        "00",
        48,
        0.0075,
        transform=transform(plate_x, L.FASCIA_CENTER_Y, front + 0.036),
        modulate=color(L.PALETTE["neutral"]),
    )
    scene.node(
        "Light",
        "OmniLight3D",
        ".",
        groups=["mall_shadow"],
        transform=transform(*L.STALL_LIGHT),
        light_color=color(L.PALETTE["neutral"]),
        light_energy="0.9",
        omni_range="7.0",
        **SHADOW,
    )
    return scene


# --- The casino ----------------------------------------------------------------------


def interact(scene: Scene, parent: str, tooltip: str) -> None:
    scene.node(
        "InteractComponent",
        "Node",
        parent,
        script=scene.ext("Script", "res://scripts/interactive/interact_component.gd"),
        tooltip=quote(tooltip),
    )


def slot_machine() -> Scene:
    """A slot machine. Its cabinet is plain scenery (the map merges all of
    them into one mesh); the panel under Body is what lights up when a player
    looks at the machine. slot_machine.gd draws the reels at Window."""
    scene = Scene()
    scene.node(
        "SlotMachine",
        "Node3D",
        groups=["slot_machine"],
        script=scene.ext("Script", "res://scripts/casino/slot_machine.gd"),
        window_size=f"Vector2({num(L.SLOT_WINDOW_SIZE[0])}, {num(L.SLOT_WINDOW_SIZE[1])})",
    )
    scene.node("Model", parent=".", instance=MODELS + "slot_machine.glb")
    scene.node("Lights", parent=".", instance=MODELS + "slot_lights.glb")
    body = scene.node("Body", "StaticBody3D", ".")
    scene.colliders("slot_machine", body)
    scene.node("Panel", parent=body, instance=MODELS + "slot_panel.glb")
    interact(scene, body, "Play the slots")
    scene.node("Window", "Marker3D", ".", transform=transform(*L.SLOT_WINDOW))
    return scene


def roulette_table() -> Scene:
    """The roulette table. Model is scenery, merged into one mesh; the rail
    under Body lights up when a player looks at the table; Wheel turns.
    roulette_table.gd puts chips on the Spots and writes on the two signs."""
    scene = Scene()
    scene.node(
        "RouletteTable",
        "Node3D",
        groups=["roulette_table"],
        script=scene.ext("Script", "res://scripts/casino/roulette_table.gd"),
        ball_track=num(L.ROULETTE_BALL_TRACK),
        ball_pocket=num(L.ROULETTE_BALL_RADIUS),
    )
    scene.node(
        "Model",
        parent=".",
        instance=MODELS + "roulette_table.glb",
        groups=["batch_unit"],
    )
    body = scene.node("Body", "StaticBody3D", ".")
    scene.colliders("roulette_table", body)
    scene.node("Rail", parent=body, instance=MODELS + "roulette_rail.glb")
    interact(scene, body, "Play roulette")
    wx, wz = L.ROULETTE_WHEEL
    scene.node(
        "Wheel",
        parent=".",
        instance=MODELS + "roulette_wheel.glb",
        transform=transform(wx, L.ROULETTE_TOP, wz),
    )
    spots = scene.node("Spots", "Node3D", ".")
    for index, (_name, cx, cz, _sx, _sz) in enumerate(L.roulette_spots()):
        scene.node(
            f"Spot{index}",
            "Marker3D",
            spots,
            transform=transform(cx, L.ROULETTE_TOP + 0.004, cz),
        )
    sx, sy, sz = L.ROULETTE_SIGN
    face = L.ROULETTE_SIGN_SIZE[2] / 2 + 0.012
    for name, side, yaw in (("Front", 1.0, 0.0), ("Back", -1.0, 180.0)):
        label(
            scene,
            f"Sign{name}",
            ".",
            "PLACE YOUR BETS",
            56,
            0.004,
            transform=transform(sx, sy + 0.09, sz + side * face, yaw),
            modulate=color(L.PALETTE["neutral"]),
        )
        label(
            scene,
            f"Note{name}",
            ".",
            "Walk up and press E",
            30,
            0.004,
            transform=transform(sx, sy - 0.17, sz + side * face, yaw),
            modulate=color(L.PALETTE["secondary"]),
        )
    return scene


def card_table(game: str) -> Scene:
    """A card table: "baccarat", "blackjack" or "poker". Model is scenery,
    merged into one mesh; the rail under Body lights up when a player looks
    at the table. The table's script lays cards on the cloth round the Cards
    marker. The baccarat table's stands chips on the Spots and writes how the
    round stands under its name on the board; the poker table's stands each
    player's chips at a Seats marker and the pot at Pot."""
    title = game.capitalize()
    cx, cz, across, deep, card = {
        "baccarat": L.BACCARAT_CARDS,
        "blackjack": L.BLACKJACK_CARDS,
        "poker": L.POKER_CARDS,
    }[game]
    top = L.CARD_TABLE_TOP
    scene = Scene()
    measures = {"felt": f"Vector2({num(across)}, {num(deep)})", "card": num(card)}
    if game == "baccarat":
        # Every bet is painted the same size; the game makes each a button.
        _name, _x, _z, wide, long = L.BACCARAT_SPOTS[0]
        measures["spot"] = f"Vector2({num(wide)}, {num(long)})"
        measures["chips"] = num(L.BACCARAT_CHIPS)
    scene.node(
        f"{title}Table",
        "Node3D",
        groups=[f"{game}_table"],
        script=scene.ext("Script", f"res://scripts/casino/{game}_table.gd"),
        **measures,
    )
    scene.node(
        "Model",
        parent=".",
        instance=MODELS + f"{game}_table.glb",
        groups=["batch_unit"],
    )
    body = scene.node("Body", "StaticBody3D", ".")
    scene.colliders(f"{game}_table", body)
    scene.node("Rail", parent=body, instance=MODELS + "card_table_rail.glb")
    interact(scene, body, f"Play {game}")
    scene.node("Cards", "Marker3D", ".", transform=transform(cx, top + 0.006, cz))
    if game == "baccarat":
        spots = scene.node("Spots", "Node3D", ".")
        for index, (_name, sx, sz, _w, _d) in enumerate(L.BACCARAT_SPOTS):
            # Towards the players, clear of the bet's name.
            scene.node(
                f"Spot{index}",
                "Marker3D",
                spots,
                transform=transform(sx, top + 0.004, sz + L.BACCARAT_CHIPS),
            )
        words = ("BACCARAT", "Place your bets")
    elif game == "poker":
        # Where each player's chips stand, and the pot.
        seats = scene.node("Seats", "Node3D", ".")
        for index, degrees in enumerate(L.POKER_SEATS):
            angle = math.radians(degrees)
            scene.node(
                f"Seat{index}",
                "Marker3D",
                seats,
                transform=transform(
                    L.POKER_SEAT_RADIUS * math.cos(angle),
                    top + 0.004,
                    L.POKER_SEAT_RADIUS * math.sin(angle),
                ),
            )
        potx, potz = L.POKER_POT
        scene.node("Pot", "Marker3D", ".", transform=transform(potx, top + 0.004, potz))
        # No board hangs over it: its name is on a placard on the cloth.
        (px, pz), (_pw, ph, pt) = L.POKER_PLACARD, L.POKER_PLACARD_SIZE
        for name, text, size, pixel, up, tint in (
            ("Sign", "POKER", 52, 0.0022, 0.62, "neutral"),
            ("Note", "Texas hold'em, limit 2 and 4", 30, 0.0011, 0.24, "secondary"),
        ):
            label(
                scene,
                name,
                ".",
                text,
                size,
                pixel,
                transform=transform(px, top + 0.02 + ph * up, pz + pt / 2 + 0.012),
                modulate=color(L.PALETTE[tint]),
            )
        return scene
    else:
        words = ("BLACKJACK", "Pays 3 to 2")
    sx, sy, sz = L.CARD_SIGN
    face = L.CARD_SIGN_SIZE[2] / 2 + 0.012
    for name, side, yaw in (("Front", 1.0, 0.0), ("Back", -1.0, 180.0)):
        label(
            scene,
            f"Sign{name}",
            ".",
            words[0],
            52,
            0.004,
            transform=transform(sx, sy + 0.09, sz + side * face, yaw),
            modulate=color(L.PALETTE["neutral"]),
        )
        label(
            scene,
            f"Note{name}",
            ".",
            words[1],
            30,
            0.004,
            transform=transform(sx, sy - 0.17, sz + side * face, yaw),
            modulate=color(L.PALETTE["secondary"]),
        )
    return scene


def _table_lamp(scene, lights, name, x, z, energy="2.3", reach="2.6", up=1.5) -> None:
    """A lamp low over a table: a pool of light on the cloth and the carpet
    round it. No shadows: the room's one shadow light is over the roulette
    table. An omni light, like every other in the mall: with a spotlight about,
    the browser has to prepare every material a second time (see Loading time
    in the README)."""
    scene.node(
        name,
        "OmniLight3D",
        lights,
        transform=transform(x, L.CARD_TABLE_TOP + up, z),
        light_color=color(L.PALETTE["neutral"]),
        light_energy=energy,
        omni_range=reach,
    )


def casino(scene: Scene, lights: str) -> None:
    """Adds the casino beyond the lobby's front wall to the map."""
    scene.node(
        "CasinoShell",
        parent=".",
        instance=MODELS + "casino_shell.glb",
        groups=[BATCH_REGION],
    )
    scene.node("CasinoLights", parent=".", instance=MODELS + "casino_lights.glb")
    body = scene.node("CasinoBody", "StaticBody3D", ".")
    scene.colliders("casino_shell", body)

    warm = color(L.PALETTE["neutral"])
    z0, z1 = L.CASINO_START_Z, L.CASINO_END_Z
    # The one light here that casts shadows. Its range stops short of the
    # lobby, so the lobby's models are not drawn again for it.
    scene.node(
        "Casino",
        "OmniLight3D",
        lights,
        groups=["mall_shadow"],
        transform=transform(*L.CASINO_LIGHT),
        light_color=warm,
        light_energy="1.0",
        omni_range=num(L.CASINO_LIGHT[2] - z0 - 0.1),
        **SHADOW,
    )
    scene.node(
        "CasinoDoor",
        "OmniLight3D",
        lights,
        transform=transform(0, 3.6, z0 + 2.0),
        light_color=warm,
        light_energy="0.3",
        omni_range="6.0",
    )
    scene.node(
        "CasinoNeon",
        "OmniLight3D",
        lights,
        groups=["mall_flicker"],
        transform=transform(0, 3.0, z1 - 1.4),
        light_color=color(L.PALETTE["accent"]),
        light_energy="0.7",
        omni_range="7.0",
    )
    for name, side in (("Left", 1.0), ("Right", -1.0)):
        scene.node(
            f"CasinoSlots{name}",
            "OmniLight3D",
            lights,
            groups=["mall_pulse"],
            transform=transform(side * 6.4, 2.4, 16.0),
            light_color=color(L.PALETTE["secondary"]),
            light_energy="0.8",
            omni_range="5.5",
        )

    room = scene.node("Casino", "Node3D", ".")
    # "batch_unit": every machine's cabinet is drawn as part of one mesh.
    machines = scene.node("SlotMachines", "Node3D", room, groups=["batch_unit"])
    for number, (x, z, yaw) in enumerate(L.SLOT_MACHINES, start=1):
        scene.node(
            f"Slot{number}",
            parent=machines,
            instance=CASINO + "slot_machine.tscn",
            transform=transform(x, 0, z, yaw),
            number=str(number),
        )
    tx, ty, tz, tyaw = L.ROULETTE_TABLE
    scene.node(
        "Roulette",
        parent=room,
        instance=CASINO + "roulette_table.tscn",
        transform=transform(tx, ty, tz, tyaw),
    )
    # A lamp over the wheel and the betting layout, like the card tables' below.
    _table_lamp(scene, lights, "CasinoRoulette", tx, tz, energy="1.4", reach="3.2")
    for name, place in (
        ("Baccarat", L.BACCARAT_TABLE),
        ("Blackjack", L.BLACKJACK_TABLE),
        ("Poker", L.POKER_TABLE),
    ):
        x, y, z, yaw = place
        scene.node(
            name,
            parent=room,
            instance=CASINO + f"{name.lower()}_table.tscn",
            transform=transform(x, y, z, yaw),
        )
        # (The tables are turned half way round.)
        if name == "Poker":
            _table_lamp(scene, lights, "CasinoPoker", x, z - 0.4)
        else:
            # Right below the board that hangs there: from in front of it, the
            # lamp would wash out what is written on it.
            under = z - L.CARD_SIGN[2]
            _table_lamp(scene, lights, f"Casino{name}", x, under, reach="2.4", up=1.3)
    for index, (x, z) in enumerate(L.CASINO_PALMS, start=1):
        scene.node(
            f"Palm{index}",
            parent=room,
            instance=PROPS + "palm_planter.tscn",
            transform=transform(x, 0, z, yaw=index * 71),
        )


# --- The map -------------------------------------------------------------------------

# Shadow settings shared by every light that casts one. MallLighting turns the
# shadows off on LOW graphics quality.
SHADOW = {
    "shadow_enabled": "true",
    "shadow_bias": "0.06",
    "shadow_normal_bias": "1.5",
    "shadow_blur": "1.5",
}


def mall() -> Scene:
    scene = Scene()
    scene.node(
        "RetroMall",
        "Node3D",
        script=scene.ext("Script", "res://scripts/world/mall_lighting.gd"),
    )
    environment = scene.sub(
        "Environment",
        {
            # Never seen from inside. Black, because the Compatibility renderer
            # brightens a coloured background fourfold while glow is on.
            "background_mode": "1",
            "background_color": "Color(0, 0, 0, 1)",
            "ambient_light_source": "2",
            "ambient_light_color": color(L.PALETTE["neutral"]),
            "ambient_light_energy": "0.55",
            "glow_enabled": "true",
            "glow_intensity": "0.5",
            "glow_bloom": "0.05",
        },
    )
    scene.node("Environment", "WorldEnvironment", ".", environment=environment)
    scene.node(
        "Sun",
        "DirectionalLight3D",
        ".",
        transform=transform(0, 8, 0, yaw=25, pitch=-62),
        light_color=color(L.PALETTE["neutral"]),
        light_energy="0.3",
    )
    scene.node(
        "Shell", parent=".", instance=MODELS + "mall_shell.glb", groups=[BATCH_REGION]
    )
    body = scene.node("ShellBody", "StaticBody3D", ".")
    scene.colliders("mall_shell", body)

    lights = scene.node("Lights", "Node3D", ".")
    warm = color(L.PALETTE["neutral"])
    for index, (x, z) in enumerate(L.LOBBY_LIGHTS, start=1):
        scene.node(
            f"Lobby{index}",
            "OmniLight3D",
            lights,
            groups=["mall_shadow"],
            transform=transform(x, 5.4, z),
            light_color=warm,
            light_energy="1.0",
            omni_range="13.0",
            **SHADOW,
        )
    fx, _, fz = L.FOUNTAIN
    scene.node(
        "FountainGlow",
        "OmniLight3D",
        lights,
        groups=["mall_pulse"],
        transform=transform(fx, 3.4, fz),
        light_color=color(L.PALETTE["secondary"]),
        light_energy="0.8",
        omni_range="7.0",
    )
    # The neon and the arcade screens light what is around them.
    scene.node(
        "NeonGlow",
        "OmniLight3D",
        lights,
        groups=["mall_flicker"],
        transform=transform(0, 5.2, L.LOBBY_BACK_Z + 1.4),
        light_color=color(L.PALETTE["accent"]),
        light_energy="0.7",
        omni_range="8.0",
    )
    arcade_x, arcade_z = L.LOBBY_ARCADES[1][0], L.LOBBY_ARCADES[1][1]
    scene.node(
        "ArcadeGlow",
        "OmniLight3D",
        lights,
        groups=["mall_flicker"],
        transform=transform(arcade_x + 1.0, 1.4, arcade_z),
        light_color=color(L.PALETTE["muted"]),
        light_energy="0.6",
        omni_range="4.5",
    )
    scene.node(
        "SunsetGlow",
        "OmniLight3D",
        lights,
        transform=transform(0, 3.2, L.CONCOURSE_END_Z + 1.6),
        light_color=color(L.PALETTE["accent"]),
        light_energy="0.7",
        omni_range="7.0",
    )
    for row in range(L.STALL_ROWS):
        far, near = L.bay_z(row)
        scene.node(
            f"Concourse{row + 1}",
            "OmniLight3D",
            lights,
            groups=["mall_shadow"],
            transform=transform(0, 5.5, (far + near) / 2),
            light_color=warm,
            light_energy="0.9",
            omni_range="10.0",
            **SHADOW,
        )

    lobby = scene.node("Lobby", "Node3D", ".", groups=[BATCH_REGION])
    scene.node(
        "Fountain",
        parent=lobby,
        instance=PROPS + "fountain.tscn",
        transform=transform(fx, 0, fz),
    )
    scene.node(
        "NeonSign",
        parent=lobby,
        instance=MODELS + "neon_sign.glb",
        transform=transform(0, 5.72, L.LOBBY_BACK_Z),
    )
    for index, (x, z) in enumerate(L.LOBBY_PALMS, start=1):
        scene.node(
            f"Palm{index}",
            parent=lobby,
            instance=PROPS + "palm_planter.tscn",
            transform=transform(x, 0, z, yaw=index * 37),
        )
    for index, (x, z, yaw) in enumerate(L.LOBBY_BENCHES, start=1):
        scene.node(
            f"Bench{index}",
            parent=lobby,
            instance=PROPS + "bench.tscn",
            transform=transform(x, 0, z, yaw),
        )
    # Runs the games on the cabinets' screens.
    arcades = scene.node(
        "Arcades",
        "Node3D",
        lobby,
        script=scene.ext("Script", "res://scripts/world/arcade_row.gd"),
    )
    for index, (x, z, yaw) in enumerate(L.LOBBY_ARCADES, start=1):
        scene.node(
            f"Arcade{index}",
            parent=arcades,
            instance=PROPS + "arcade_cabinet.tscn",
            transform=transform(x, 0, z, yaw),
        )

    concourse = scene.node("Concourse", "Node3D", ".", groups=[BATCH_REGION])
    for row in range(1, L.STALL_ROWS):
        z = L.bay_z(row)[1]
        scene.node(
            f"Palm{row}",
            parent=concourse,
            instance=PROPS + "palm_planter.tscn",
            transform=transform(0, 0, z, yaw=row * 53),
        )
        bench_z = z + (1.9 if row % 2 else -1.9)
        scene.node(
            f"Bench{row}A",
            parent=concourse,
            instance=PROPS + "bench.tscn",
            transform=transform(-0.34, 0, bench_z, -90),
        )
        scene.node(
            f"Bench{row}B",
            parent=concourse,
            instance=PROPS + "bench.tscn",
            transform=transform(0.34, 0, bench_z, 90),
        )

    stalls = scene.node("Stalls", "Node3D", ".", groups=[BATCH_REGION])
    for number in range(1, L.STALL_COUNT + 1):
        place = L.stall_world(number)
        scene.node(
            f"Stall{number}",
            parent=stalls,
            instance=STORE + "stall.tscn",
            transform=transform(place.x, place.y, place.z, place.yaw),
            number=str(number),
        )

    casino(scene, lights)

    spawns = scene.node("SpawnPoints", "Node3D", ".")
    for index, (x, y, z) in enumerate(L.SPAWN_POINTS, start=1):
        scene.node(
            f"Spawn{index}",
            "Marker3D",
            spawns,
            groups=["spawn_point"],
            transform=transform(x, y, z),
        )
    return scene


def main() -> None:
    use_shared_materials(write_materials())
    width, top, depth = L.TABLE_SIZE
    display_surface(
        "display_table", "DisplayTable", "table", (width, top, depth), top / 2
    ).write(GAME / "scenes/objects/store/display_table.tscn")
    display_surface("display_board", "DisplayBoard", "wall", L.BOARD_SIZE, 0.0).write(
        GAME / "scenes/objects/store/display_board.tscn"
    )
    stall_sign().write(GAME / "scenes/objects/store/stall_sign.tscn")
    stall().write(GAME / "scenes/objects/store/stall.tscn")
    fountain().write(GAME / "scenes/objects/mall/fountain.tscn")
    arcade_cabinet().write(GAME / "scenes/objects/mall/arcade_cabinet.tscn")
    for model, root in (("palm_planter", "PalmPlanter"), ("bench", "Bench")):
        prop(model, root).write(GAME / f"scenes/objects/mall/{model}.tscn")
    slot_machine().write(GAME / "scenes/objects/casino/slot_machine.tscn")
    roulette_table().write(GAME / "scenes/objects/casino/roulette_table.tscn")
    for game in ("baccarat", "blackjack", "poker"):
        card_table(game).write(GAME / f"scenes/objects/casino/{game}_table.tscn")
    mall().write(GAME / "scenes/maps/retro_mall.tscn")


if __name__ == "__main__":
    main()
