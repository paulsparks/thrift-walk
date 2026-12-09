"""Builds game/resources/models/characters/player_character.glb.

Source: Quaternius' "Animated Woman" (casual outfit), CC0, downloaded from
https://poly.pizza/m/qJ2gsTUBHL (see the CREDITS.txt next to the output).

What it does: welds the flat-shaded meshes into one mesh on an 8x1 palette
texture (one draw call; the game's shader restores the faceted look), folds the
finger bones into the wrists, and writes five animations: Idle, Walk, Run, and
CrouchIdle / CrouchWalk, which are made here by lowering the body, leaning the
spine and solving the legs with IK against the original foot motion. Walk and
Run also get a longer stride (also through IK) so they slide less at the
game's fast movement speeds.

    blender -b --factory-startup --python tools/character/build_player_character.py -- \
        <source.glb> <output.glb> [debug.blend]
"""

import math
import statistics
import sys

import bmesh
import bpy
from mathutils import Matrix

argv = sys.argv[sys.argv.index("--") + 1 :]
SRC, OUT = argv[0], argv[1]
PREVIEW = argv[2] if len(argv) > 2 else None
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=SRC)
sc = bpy.context.scene
arm = next(o for o in sc.objects if o.type == "ARMATURE")
mw = arm.matrix_world
meshes = [o for o in sc.objects if o.type == "MESH" and o.parent == arm]

# Leftovers: a stray icosphere and the importer's bone-end empties.
for o in list(sc.objects):
    if o.type == "EMPTY" and o.name.endswith("_end") or o.name.startswith("Icosphere"):
        bpy.data.objects.remove(o, do_unlink=True)

for t in list(arm.animation_data.nla_tracks):
    arm.animation_data.nla_tracks.remove(t)


def use_action(act):
    arm.animation_data.action = act
    if act.slots:
        arm.animation_data.action_slot = act.slots[0]


# --- Palette: every material becomes one texel of a small texture. ---------
PALETTE = [  # (material names, colour)
    (["Skin"], None),
    (["White"], "#F4F1DE"),  # shirt: mall cream (recoloured per player in game)
    (["Orange"], "#457B9D"),  # trousers: mall blue
    (["Grey"], "#1E222A"),  # shoes: mall dark
    (["Hair_Blond"], None),
    (["Hair_Brown"], None),
    (["Brown"], None),
]
W, H = 8, 1
img = bpy.data.images.new("character_palette", W, H, alpha=False)
px = [0.0] * (W * H * 4)
name_to_index = {}


def lin_to_srgb(c):
    return c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


# A byte image's pixels are stored sRGB-encoded.
for i, (names, hexcol) in enumerate(PALETTE):
    for n in names:
        name_to_index[n] = i
    if hexcol:
        rgb = [int(hexcol[k : k + 2], 16) / 255 for k in (1, 3, 5)]
    else:
        m = bpy.data.materials[names[0]]
        rgb = [
            lin_to_srgb(c)
            for c in m.node_tree.nodes["Principled BSDF"]
            .inputs["Base Color"]
            .default_value[:3]
        ]
    px[i * 4 : i * 4 + 4] = rgb + [1.0]
for i in range(len(PALETTE), W):
    px[i * 4 : i * 4 + 4] = [1, 0, 1, 1]
img.pixels = px
img.file_format = "PNG"
img.pack()
mat = bpy.data.materials.new("Character")
mat.use_nodes = True
nt = mat.node_tree
bsdf = nt.nodes["Principled BSDF"]
bsdf.inputs["Roughness"].default_value = 0.9
bsdf.inputs["Metallic"].default_value = 0.0
tex = nt.nodes.new("ShaderNodeTexImage")
tex.image = img
tex.interpolation = "Closest"
nt.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])

for o in meshes:
    me = o.data
    while me.uv_layers:
        me.uv_layers.remove(me.uv_layers[0])
    uv = me.uv_layers.new(name="UVMap")
    for poly in me.polygons:
        mname = me.materials[poly.material_index].name
        idx = name_to_index[mname.split(".")[0]]
        u = (idx + 0.5) / W
        for li in poly.loop_indices:
            uv.data[li].uv = (u, 0.5)
    me.materials.clear()
    me.materials.append(mat)
bpy.ops.object.select_all(action="DESELECT")
for o in meshes:
    o.select_set(True)
bpy.context.view_layer.objects.active = meshes[0]
bpy.ops.object.join()
body = bpy.context.view_layer.objects.active
body.name = "Character"
body.data.name = "Character"
# The source is flat shaded with every face on its own vertices. Weld them and
# shade smooth so the file only splits vertices at colour borders; the game's
# shader brings the faceted look back from screen-space derivatives.
bm = bmesh.new()
bm.from_mesh(body.data)
bmesh.ops.remove_doubles(bm, verts=bm.verts, dist=1e-5)
bm.to_mesh(body.data)
bm.free()
for poly in body.data.polygons:
    poly.use_smooth = True

# --- Fold the finger bones into the wrists. --------------------------------
FINGERS = ("Index", "Middle", "Ring", "Pinky", "Thumb")
finger_bones = [b.name for b in arm.data.bones if b.name.startswith(FINGERS)]
vg = body.vertex_groups
for side in ("L", "R"):
    wrist = vg.get("Wrist." + side)
    for bname in [b for b in finger_bones if b.endswith("." + side)]:
        g = vg.get(bname)
        if g is None:
            continue
        for v in body.data.vertices:
            for ge in v.groups:
                if ge.group == g.index and ge.weight > 0:
                    wrist.add([v.index], ge.weight, "ADD")
        vg.remove(g)

bpy.ops.object.select_all(action="DESELECT")
arm.select_set(True)
bpy.context.view_layer.objects.active = arm
bpy.ops.object.mode_set(mode="EDIT")
eb = arm.data.edit_bones
for n in finger_bones:
    eb.remove(eb[n])
# Real lengths for the leg bones (their direction already follows the limb) so
# an IK chain ends at the ankle.
for side in ("L", "R"):
    eb["UpperLeg." + side].length = (
        eb["LowerLeg." + side].head - eb["UpperLeg." + side].head
    ).length
    eb["LowerLeg." + side].length = (
        eb["Foot." + side].head - eb["LowerLeg." + side].head
    ).length
bpy.ops.object.mode_set(mode="POSE")

pbs = arm.pose.bones
LEGS = ["UpperLeg.L", "LowerLeg.L", "UpperLeg.R", "LowerLeg.R"]
iks = []
for side in ("L", "R"):
    c = pbs["LowerLeg." + side].constraints.new("IK")
    c.target = arm
    c.subtarget = "Foot." + side
    c.pole_target = arm
    c.pole_subtarget = "PT." + side
    c.chain_count = 2
    c.mute = True
    iks.append(c)


def upd():
    bpy.context.view_layer.update()


# Pick the pole angle that reproduces the original knees.
src_walk = bpy.data.actions["CharacterArmature|Walk"]
use_action(src_walk)
sc.frame_set(10)
fk_knees = [(mw @ pbs["LowerLeg." + s].head).copy() for s in ("L", "R")]
best = None
for deg in range(-180, 180, 15):
    for c in iks:
        c.mute = False
        c.pole_angle = math.radians(deg)
    upd()
    err = sum(
        ((mw @ pbs["LowerLeg." + s].head) - k).length
        for s, k in zip(("L", "R"), fk_knees, strict=True)
    )
    if best is None or err < best[1]:
        best = (deg, err)
for c in iks:
    c.pole_angle = math.radians(best[0])
    c.mute = True
print("POLE", best)
upd()

BONES = [pb.name for pb in pbs]

SCALE = mw.to_scale()[0]
MWI = mw.inverted()


def getw(n):
    return mw @ pbs[n].matrix


def setw(n, m):
    pbs[n].matrix = MWI @ m


def record(act):
    use_action(act)
    s, e = map(int, act.frame_range)
    frames = []
    for f in range(s, e + 1):
        sc.frame_set(f)
        frames.append({n: pbs[n].matrix_basis.copy() for n in BONES})
    return frames


def build(name, src, drop=0.0, lean=0.0, stride=1.0, head_comp=0.0):
    for c in iks:
        c.mute = True
    frames = record(src)
    # Work with no action assigned: a depsgraph update would otherwise put the
    # action's pose back over the one being built.
    arm.animation_data.action = None
    out_frames = []
    foot_track = []
    for fb in frames:
        for n in BONES:
            pbs[n].matrix_basis = fb[n]
        upd()
        foot_track.append({s: getw("Foot." + s) for s in ("L", "R")})
    # Stride scaling stretches each foot's path about its average position.
    mean_y = {
        s: sum(ft[s].translation.y for ft in foot_track) / len(foot_track)
        for s in ("L", "R")
    }
    worst = 0.0
    for i, fb in enumerate(frames):
        for c in iks:
            c.mute = True
        for n in BONES:
            pbs[n].matrix_basis = fb[n]
        upd()
        if drop:
            m = getw("Body")
            m.translation.z -= drop
            setw("Body", m)
            upd()
        if lean:
            for bname, ang in (
                ("Abdomen", lean * 0.6),
                ("Chest", lean * 0.4),
                ("Neck", -lean * head_comp),
            ):
                m = getw(bname)
                pivot = m.translation.copy()
                r = Matrix.Rotation(math.radians(ang), 4, "X")
                setw(
                    bname,
                    Matrix.Translation(pivot) @ r @ Matrix.Translation(-pivot) @ m,
                )
                upd()
        if stride != 1.0:
            for s in ("L", "R"):
                m = foot_track[i][s].copy()
                m.translation.y = mean_y[s] + (m.translation.y - mean_y[s]) * stride
                setw("Foot." + s, m)
            upd()
        for c in iks:
            c.mute = False
        upd()
        vis = {n: pbs[n].matrix.copy() for n in LEGS}
        for s in ("L", "R"):
            hip = getw("UpperLeg." + s).translation
            ank = getw("Foot." + s).translation
            reach = (
                pbs["UpperLeg." + s].bone.length + pbs["LowerLeg." + s].bone.length
            ) * SCALE
            worst = max(worst, (ank - hip).length / reach)
        for c in iks:
            c.mute = True
        upd()
        for n in LEGS:
            pbs[n].matrix = vis[n]
            upd()
        out_frames.append({n: pbs[n].matrix_basis.copy() for n in BONES})
    act = bpy.data.actions.new(name)
    use_action(act)
    for i, fb in enumerate(out_frames):
        for n in BONES:
            pb = pbs[n]
            pb.matrix_basis = fb[n]
            pb.keyframe_insert("location", frame=i)
            pb.keyframe_insert("rotation_quaternion", frame=i)
            pb.keyframe_insert("scale", frame=i)
    act.use_fake_user = True
    arm.animation_data.action = None
    print("BUILT", name, "frames", len(frames), "worst reach", round(worst, 3))
    return act


SRC_IDLE = bpy.data.actions["CharacterArmature|Idle_Neutral"]
SRC_WALK = bpy.data.actions["CharacterArmature|Walk"]
SRC_RUN = bpy.data.actions["CharacterArmature|Run"]
CROUCH_DROP = 0.42
CROUCH_LEAN = 28.0
built = [
    build("Idle", SRC_IDLE),
    build("Walk", SRC_WALK, stride=1.25, drop=0.03),
    build("Run", SRC_RUN, stride=1.3, drop=0.03),
    build("CrouchIdle", SRC_IDLE, drop=CROUCH_DROP, lean=CROUCH_LEAN, head_comp=0.7),
    build(
        "CrouchWalk",
        SRC_WALK,
        drop=CROUCH_DROP,
        lean=CROUCH_LEAN,
        stride=1.1,
        head_comp=0.7,
    ),
]

for side in ("L", "R"):
    pb = pbs["LowerLeg." + side]
    for c in list(pb.constraints):
        pb.constraints.remove(c)
for a in list(bpy.data.actions):
    if a not in built:
        bpy.data.actions.remove(a)

# Measure foot speed during contact for each built animation (metres per second
# in model units, before the game scales the model).


def stance_speed(act):
    use_action(act)
    s, e = map(int, act.frame_range)
    rows = []
    for f in range(s, e + 1):
        sc.frame_set(f)
        rows.append([(mw @ pbs["Foot." + x].head).copy() for x in ("L", "R")])
    v = []
    for k in (0, 1):
        zmin = min(r[k].z for r in rows)
        for a, b in zip(rows, rows[1:], strict=False):
            if a[k].z < zmin + 0.01 and b[k].z < zmin + 0.01:
                v.append((b[k].y - a[k].y) * sc.render.fps)
    return statistics.mean(v) if v else 0.0


for a in built:
    print(
        "SPEED",
        a.name,
        round(stance_speed(a), 3),
        "length_s",
        round((a.frame_range[1] - a.frame_range[0]) / sc.render.fps, 3),
    )

use_action(built[0])
sc.frame_set(0)
bpy.ops.object.mode_set(mode="OBJECT")
me = body.data
me.calc_loop_triangles()
print(
    "TRIS",
    len(me.loop_triangles),
    "VERTS",
    len(me.vertices),
    "BONES",
    len(arm.data.bones),
    "GROUPS",
    len(body.vertex_groups),
)
dg = bpy.context.evaluated_depsgraph_get()
ev = body.evaluated_get(dg)
zs = [(body.matrix_world @ v.co).z for v in ev.data.vertices]
print("HEIGHT", min(zs), max(zs))

if PREVIEW:
    bpy.ops.wm.save_as_mainfile(filepath=PREVIEW)

bpy.ops.object.select_all(action="DESELECT")
arm.select_set(True)
body.select_set(True)
bpy.ops.export_scene.gltf(
    filepath=OUT,
    export_format="GLB",
    use_selection=True,
    export_animations=True,
    export_animation_mode="ACTIONS",
    export_force_sampling=True,
    export_optimize_animation_size=True,
    export_anim_single_armature=True,
    export_reset_pose_bones=True,
    export_yup=True,
    export_apply=False,
    export_skins=True,
    export_morph=False,
    export_cameras=False,
    export_lights=False,
    export_extras=False,
    export_image_format="AUTO",
)
print("EXPORTED", OUT)
