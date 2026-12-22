"""Bake original photos onto a texture atlas, with dense surface-color fallback.

Nearest-surface sampling avoids ray misses on thin/concave surfaces. It can still
transfer the wrong side's color where simplification moves surfaces together.
"""

import io
import json
import logging
import os
import struct
import time
from pathlib import Path

import numpy as np

from blender import run_blender
from diagnostics import stage, timed

log = logging.getLogger("pipeline")
# Width and height of the texture in pixels. The game keeps every placed
# model's texture in video memory uncompressed (about 4 MB at 1024, 16 MB at
# 2048), so raise this only if the items will be looked at very closely.
TEXTURE_SIZE = int(os.environ.get("SCAN_TEXTURE_SIZE", "1024"))
if TEXTURE_SIZE not in (512, 1024, 2048, 4096):
    raise ValueError("SCAN_TEXTURE_SIZE must be 512, 1024, 2048 or 4096")
# JPEG is a third of the download of PNG for photo textures. 92 with full
# colour resolution is visually lossless on them; "png" keeps exact pixels.
TEXTURE_FORMAT = os.environ.get("SCAN_TEXTURE_FORMAT", "jpeg").lower()
if TEXTURE_FORMAT not in ("jpeg", "png"):
    raise ValueError("SCAN_TEXTURE_FORMAT must be jpeg or png")
JPEG_QUALITY = 92


@timed("texture_bake")
def bake_atlas(
    vertices,
    faces,
    uv,
    dense,
    size=TEXTURE_SIZE,
    report=lambda _p: None,
    *,
    photo_views=None,
    projection_vertices=None,
    device="cpu",
):
    import open3d as o3d
    from scipy.ndimage import distance_transform_edt

    scene = o3d.t.geometry.RaycastingScene()
    scene.add_triangles(
        o3d.core.Tensor(dense["vertices"].astype(np.float32)),
        o3d.core.Tensor(dense["triangles"].astype(np.uint32)),
    )
    atlas = np.zeros((size, size, 3), dtype=np.float32)
    positions = np.empty_like(atlas)
    covered = np.zeros((size, size), dtype=bool)
    photo_positions = np.empty_like(atlas) if photo_views else None
    photo_normals = np.empty_like(atlas) if photo_views else None
    if photo_views and projection_vertices is None:
        raise ValueError("Photo baking requires vertices in reconstruction space")
    if photo_views:
        import trimesh

        # UV islands duplicate vertices. Weld positions solely for calculating
        # continuous projection normals, then map them back to the atlas mesh.
        welded, inverse = np.unique(projection_vertices, axis=0, return_inverse=True)
        normal_mesh = trimesh.Trimesh(
            vertices=welded, faces=inverse[faces], process=False
        )
        projection_normals = normal_mesh.vertex_normals[inverse]
    dense_faces = dense["triangles"]
    colors = dense["colours"]
    # Blender UVs start at the bottom, while PNG rows start at the top.
    pixels = uv * [size, -size] + [0, size]
    last_progress = 88
    for face_index, face in enumerate(faces):
        progress = 88 + int(3 * face_index / len(faces))
        if progress > last_progress:
            report(progress)
            last_progress = progress
        xy = pixels[face]
        low = np.maximum(np.floor(xy.min(axis=0)).astype(int), 0)
        high = np.minimum(np.ceil(xy.max(axis=0)).astype(int), size - 1)
        if np.any(high < low):
            continue
        xx, yy = np.meshgrid(
            np.arange(low[0], high[0] + 1), np.arange(low[1], high[1] + 1)
        )
        query = np.column_stack((xx.ravel() + 0.5, yy.ravel() + 0.5))
        matrix = np.column_stack((xy[1] - xy[0], xy[2] - xy[0]))
        if abs(np.linalg.det(matrix)) < 1e-10:
            continue
        weights = (query - xy[0]) @ np.linalg.inv(matrix).T
        inside = (weights >= -1e-7).all(axis=1) & (weights.sum(axis=1) <= 1 + 1e-7)
        weights = weights[inside]
        if not len(weights):
            continue
        bary = np.column_stack((1 - weights.sum(axis=1), weights))
        x, y = xx.ravel()[inside], yy.ravel()[inside]
        positions[y, x] = bary @ vertices[face]
        if photo_views:
            world_face = projection_vertices[face]
            photo_positions[y, x] = bary @ world_face
            # A face-constant normal caused camera selection to change at
            # triangle edges, leaving differently exposed triangular patches.
            photo_normals[y, x] = bary @ projection_normals[face]
        covered[y, x] = True
    y, x = np.nonzero(covered)
    report(91)
    last_progress = 91
    if not len(y):
        raise ValueError("UV unwrap produced no covered texture pixels")
    for start in range(0, len(y), 65536):
        rows, cols = y[start : start + 65536], x[start : start + 65536]
        hit = scene.compute_closest_points(o3d.core.Tensor(positions[rows, cols]))
        ids = hit["primitive_ids"].numpy()
        st = hit["primitive_uvs"].numpy()
        weights = np.column_stack((1 - st.sum(axis=1), st))
        atlas[rows, cols] = (colors[dense_faces[ids]] * weights[:, :, None]).sum(axis=1)
        progress = 91 + int(2 * min(start + 65536, len(y)) / len(y))
        if progress > last_progress:
            report(progress)
            last_progress = progress
    if photo_views:
        from photo_texture import project_photos

        corners = projection_vertices[faces]
        area = 0.5 * np.linalg.norm(
            np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0]),
            axis=1,
        )
        atlas[y, x], _ = project_photos(
            photo_positions[y, x],
            photo_normals[y, x],
            atlas[y, x],
            photo_views,
            device=device,
            report=report,
            mesh=(projection_vertices, faces),
            texel_size=float(np.sqrt(area.sum() / len(y))),
            floor=dense.get("floor"),
        )
    # Fill unused pixels with nearby island color to prevent dark mip seams.
    nearest = distance_transform_edt(
        ~covered, return_distances=False, return_indices=True
    )
    atlas[~covered] = atlas[nearest[0][~covered], nearest[1][~covered]]
    if not np.isfinite(atlas).all():
        raise ValueError("Non-finite baked texture colors")
    return np.rint(np.clip(atlas, 0, 1) * 255).astype(np.uint8), float(covered.mean())


def encode_texture(atlas: np.ndarray) -> tuple[bytes, str]:
    """Encode the baked atlas for embedding. Returns (bytes, MIME type)."""
    from PIL import Image

    data = io.BytesIO()
    if TEXTURE_FORMAT == "jpeg":
        Image.fromarray(atlas).save(
            data, "JPEG", quality=JPEG_QUALITY, subsampling=0, optimize=True
        )
        return data.getvalue(), "image/jpeg"
    Image.fromarray(atlas).save(data, "PNG", optimize=True)
    return data.getvalue(), "image/png"


def write_glb(
    path: Path,
    positions: np.ndarray,
    normals: np.ndarray,
    uv: np.ndarray,
    faces: np.ndarray,
    image: bytes,
    mime: str,
) -> None:
    """Write one textured mesh as a binary glTF 2.0 file.

    Written by hand rather than through trimesh, which re-encodes embedded
    JPEGs at its own quality. `uv` has its origin at the bottom left (Blender);
    glTF's is at the top left.
    """
    positions = np.ascontiguousarray(positions, dtype="<f4")
    normals = np.ascontiguousarray(normals, dtype="<f4")
    texcoords = np.ascontiguousarray(
        np.column_stack((uv[:, 0], 1.0 - uv[:, 1])), dtype="<f4"
    )
    small = len(positions) <= 0xFFFF
    indices = np.ascontiguousarray(faces.reshape(-1), dtype="<u2" if small else "<u4")

    chunks: list[bytes] = []
    views: list[dict] = []
    offset = 0
    for blob, target in (
        (indices.tobytes(), 34963),
        (positions.tobytes(), 34962),
        (normals.tobytes(), 34962),
        (texcoords.tobytes(), 34962),
        (image, None),
    ):
        view = {"buffer": 0, "byteOffset": offset, "byteLength": len(blob)}
        if target is not None:
            view["target"] = target
        views.append(view)
        blob += b"\0" * (-len(blob) % 4)  # every view starts on a 4-byte boundary
        chunks.append(blob)
        offset += len(blob)
    binary = b"".join(chunks)

    document = {
        "asset": {"version": "2.0", "generator": "thrift-walk scan worker"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"name": "scan", "mesh": 0}],
        "meshes": [
            {
                "name": "scan",
                "primitives": [
                    {
                        "attributes": {"POSITION": 1, "NORMAL": 2, "TEXCOORD_0": 3},
                        "indices": 0,
                        "material": 0,
                        "mode": 4,
                    }
                ],
            }
        ],
        "materials": [
            {
                "pbrMetallicRoughness": {
                    "baseColorTexture": {"index": 0},
                    "metallicFactor": 0.0,
                    "roughnessFactor": 0.8,
                },
                "doubleSided": False,
            }
        ],
        "textures": [{"source": 0}],
        "images": [{"bufferView": 4, "mimeType": mime}],
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5123 if small else 5125,
                "count": int(indices.size),
                "type": "SCALAR",
            },
            {
                "bufferView": 1,
                "componentType": 5126,
                "count": len(positions),
                "type": "VEC3",
                "min": positions.min(axis=0).tolist(),
                "max": positions.max(axis=0).tolist(),
            },
            {
                "bufferView": 2,
                "componentType": 5126,
                "count": len(normals),
                "type": "VEC3",
            },
            {
                "bufferView": 3,
                "componentType": 5126,
                "count": len(texcoords),
                "type": "VEC2",
            },
        ],
        "bufferViews": views,
        "buffers": [{"byteLength": len(binary)}],
    }
    text = json.dumps(document, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    total = 12 + 8 + len(text) + 8 + len(binary)
    with open(path, "wb") as file:
        file.write(struct.pack("<4sII", b"glTF", 2, total))
        file.write(struct.pack("<I4s", len(text), b"JSON"))
        file.write(text)
        file.write(struct.pack("<I4s", len(binary), b"BIN\0"))
        file.write(binary)


@timed("texture_export")
def export_textured_glb(
    vertices,
    triangles,
    dense,
    output: Path,
    work: Path,
    report=lambda _p: None,
    *,
    photo_views=None,
    device="cpu",
):
    import trimesh

    started = time.monotonic()
    work.mkdir(parents=True, exist_ok=True)
    source, unwrapped = work / "unwrap-input.npz", work / "unwrap-output.npz"
    arrays = {"vertices": vertices, "triangles": triangles}
    if photo_views:
        from photo_texture import photographed_faces

        # Faces no photo shows only carry the flat fallback colour, so they
        # can give most of their share of the texture to the ones that do.
        arrays["detail"] = photographed_faces(
            dense["projection_vertices"], triangles, photo_views
        )
    np.savez(source, **arrays)
    report(86)
    with stage("uv_unwrap"):
        run_blender("unwrap_texture.py", source, unwrapped, timeout=120)
    with np.load(unwrapped) as data:
        uv, indices = data["uv"], data["indices"]
    if len(indices) != triangles.size or not np.array_equal(indices, triangles.ravel()):
        raise ValueError("UV unwrap changed mesh topology")
    # Split only vertices whose UVs differ on opposite sides of a seam.
    _, first, inverse = np.unique(
        np.column_stack((indices, uv)), axis=0, return_index=True, return_inverse=True
    )
    indices, uv = indices[first], uv[first]
    corners = vertices[indices]
    faces = inverse.reshape(-1, 3)
    report(88)
    atlas, coverage = bake_atlas(
        corners,
        faces,
        uv,
        dense,
        report=report,
        photo_views=photo_views,
        projection_vertices=dense["projection_vertices"][indices]
        if photo_views
        else None,
        device=device,
    )
    report(94)
    image, mime = encode_texture(atlas)
    original = trimesh.Trimesh(vertices=vertices, faces=triangles, process=False)
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(output.name + ".tmp")
    write_glb(
        temporary, corners, original.vertex_normals[indices], uv, faces, image, mime
    )
    os.replace(temporary, output)
    log.info(
        "Texture bake: %dx%d %s, %.1f%% atlas coverage, %.2fs, %d bytes",
        atlas.shape[1],
        atlas.shape[0],
        mime,
        coverage * 100,
        time.monotonic() - started,
        output.stat().st_size,
    )
