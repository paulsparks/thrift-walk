"""CPU-only Blender UV unwrap; invoked by texture.py.

Runs under whatever Blender the host has (3.0 in the RunPod image, 5.x in
devenv), so it keeps to operators both provide and falls back where it cannot.
"""

import sys
from pathlib import Path

import bpy
import numpy as np
from bpy_extras import mesh_utils

sys.path.insert(0, str(Path(__file__).resolve().parent))
from uv_islands import split_overlaps  # noqa: E402

# Gap between islands as a fraction of the texture: about 4 pixels at 1024,
# enough that neighbouring islands do not bleed into each other when the
# texture is minified. texture.py fills the gaps with the nearest colour.
MARGIN = 0.004
# Islands no photo shows are drawn at this fraction of full size.
PLAIN_SCALE = 0.3

source, destination = sys.argv[sys.argv.index("--") + 1 :]
data = np.load(source)
bpy.ops.object.select_all(action="SELECT")
bpy.ops.object.delete(use_global=False)
mesh = bpy.data.meshes.new("scan")
mesh.from_pydata(data["vertices"].tolist(), [], data["triangles"].tolist())
mesh.update()
obj = bpy.data.objects.new("scan", mesh)
bpy.context.collection.objects.link(obj)
bpy.context.view_layer.objects.active = obj
obj.select_set(True)
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.uv.smart_project(angle_limit=1.151917, island_margin=MARGIN)
bpy.ops.object.mode_set(mode="OBJECT")

layer = mesh.uv_layers.active.data
uv = np.array([loop.uv[:] for loop in layer])
indices = np.array([loop.vertex_index for loop in mesh.loops])
overlapping = uv.copy()

# Pieces of an island that lie on top of each other move apart; packing below
# then gives each its own room.
pieces = split_overlaps(
    uv.reshape(-1, 3, 2),
    indices.reshape(-1, 3),
    mesh_utils.mesh_linked_uv_islands(mesh),
)
if pieces.any():
    uv[:, 0] += 2.0 * np.repeat(pieces, 3)
    layer.foreach_set("uv", uv.ravel())
    print(f"UV pieces split off because they overlapped: {pieces.max()}")

if "detail" in data.files and len(data["detail"]) == len(mesh.polygons):
    # Shrink islands by how little of them any photo shows, about each
    # island's own centre; packing below then hands the room to the rest.
    detail = data["detail"].astype(float)
    starts = np.array([polygon.loop_start for polygon in mesh.polygons])
    areas = np.array([polygon.area for polygon in mesh.polygons])
    for island in mesh_utils.mesh_linked_uv_islands(mesh):
        faces = np.array(island)
        share = float(
            (detail[faces] * areas[faces]).sum() / max(areas[faces].sum(), 1e-12)
        )
        loops = (starts[faces][:, None] + np.arange(3)).ravel()
        centre = uv[loops].mean(axis=0)
        uv[loops] = centre + (uv[loops] - centre) * (
            PLAIN_SCALE + (1 - PLAIN_SCALE) * share
        )
    layer.foreach_set("uv", uv.ravel())

bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
try:
    bpy.ops.uv.select_all(action="SELECT")
    try:
        # Blender 3.6+ packs by island outline unless told otherwise. That
        # fits about 4% more texels along each edge here, for six times the
        # run time.
        bpy.ops.uv.pack_islands(
            rotate=True, margin=MARGIN, shape_method="AABB", margin_method="FRACTION"
        )
    except TypeError:
        bpy.ops.uv.pack_islands(rotate=True, margin=MARGIN)
except RuntimeError as error:
    # The layout from smart_project is usable as it was: less tightly packed,
    # and with any overlaps left in.
    print(f"UV repack skipped: {error}", file=sys.stderr)
    mesh.uv_layers.active.data.foreach_set("uv", overlapping.ravel())
bpy.ops.object.mode_set(mode="OBJECT")

uv = np.array([loop.uv[:] for loop in mesh.uv_layers.active.data])
np.savez(destination, uv=uv, indices=indices)
