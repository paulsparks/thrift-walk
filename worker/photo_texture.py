"""Project original upright photos using recovered cameras and mesh visibility.

Torch performs projection/scoring and bilinear sampling on the worker GPU.
Batched CPU mesh rays establish visibility; standalone calls without a mesh
use depth/confidence tests. One photo is resident at a time.
The highest-scoring valid camera wins to avoid blurring labels across imperfect
camera alignments. Unseen/uncertain texels keep the dense-color fallback.
"""

import logging
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from diagnostics import timed

log = logging.getLogger("pipeline")


@timed("surface_visibility", cuda=True)
def free_space_mask(positions, views, device="cpu"):
    """Reject inferred surfaces contradicted by at least two depth views.

    A surface in front of the observed depth occupies photographed empty space.
    Occluded and unobserved surfaces are retained. Any agreeing view vetoes a
    removal; a 3x3 minimum-depth neighborhood protects thin silhouette details
    against small alignment errors. This uses existing depth maps, not another
    inference model, and runs on the same device as reconstruction.
    """
    import torch
    import torch.nn.functional as F

    def tensor(value):
        return torch.as_tensor(value, dtype=torch.float32, device=device)

    points = tensor(positions)
    empty = torch.zeros(len(points), dtype=torch.int32, device=device)
    supported = torch.zeros(len(points), dtype=torch.bool, device=device)
    for view in views:
        depth = tensor(view["depth"])[None, None]
        confidence = tensor(view["confidence"])[None, None]
        # Invalid pixels must never become evidence for deleting geometry.
        valid_depth = torch.isfinite(depth) & (depth > 0)
        confidence = torch.where(valid_depth, confidence, 0)
        depth = torch.where(valid_depth, depth, 0)
        nearest = -F.max_pool2d(-depth, 3, stride=1, padding=1)
        confidence = -F.max_pool2d(-confidence, 3, stride=1, padding=1)
        K = tensor(view["K"])
        pose = tensor(view["world_to_camera"])
        height, width = depth.shape[-2:]
        for start in range(0, len(points), 65536):
            stop = start + 65536
            camera = points[start:stop] @ pose[:3, :3].T + pose[:3, 3]
            z = camera[:, 2]
            uv = (camera @ K.T)[:, :2] / z.clamp_min(1e-8)[:, None]
            grid = (uv + 0.5) * tensor([2 / width, 2 / height]) - 1

            def sample(value, grid=grid):
                return F.grid_sample(
                    value, grid[None, None], mode="nearest", align_corners=False
                )[0, 0, 0]

            observed, closest = sample(depth), sample(nearest)
            valid = (
                (z > 0)
                & (uv[:, 0] >= 1)
                & (uv[:, 0] < width - 1)
                & (uv[:, 1] >= 1)
                & (uv[:, 1] < height - 1)
                & (sample(confidence) > 1.5)
                & (closest > 0)
            )
            empty[start:stop] += (valid & (z < closest * 0.97)).to(torch.int32)
            supported[start:stop] |= valid & ((z - observed).abs() <= observed * 0.03)
    rejected = ((empty >= 2) & ~supported).cpu().numpy()
    log.info(
        "Depth visibility rejected %d/%d surface samples", rejected.sum(), len(points)
    )
    return rejected


def make_photo_views(
    prepared, originals, images, intrinsics, poses, depths, confs, size
):
    views = []
    for path, original, image, K, pose, depth, confidence in zip(
        prepared, originals, images, intrinsics, poses, depths, confs, strict=True
    ):
        with Image.open(path) as source:
            width, height = source.size
        # Match the pinned dust3r load_images(size=512, square_ok=False).
        resized = tuple(
            round(side * size / max(width, height)) for side in (width, height)
        )
        rw, rh = resized
        halfw, halfh = (rw // 16) * 8, (rh // 16) * 8
        if rw == rh:
            halfh = 3 * halfw // 4
        actual = image.shape[:2]
        if actual != (halfh * 2, halfw * 2):
            raise ValueError("Photo projection crop disagrees with MASt3R input")
        views.append(
            {
                "path": str(Path(original)),
                "K": np.asarray(K, dtype=np.float32),
                "world_to_camera": np.linalg.inv(pose).astype(np.float32),
                "resized_size": resized,
                "crop_offset": (rw // 2 - halfw, rh // 2 - halfh),
                "depth": np.asarray(depth, dtype=np.float32).reshape(actual),
                "confidence": np.asarray(confidence, dtype=np.float32).reshape(actual),
            }
        )
    return views


@timed("photo_projection", cuda=True)
def project_photos(
    positions,
    normals,
    fallback,
    views,
    device="cpu",
    report=lambda _p: None,
    *,
    mesh=None,
):
    import torch
    import torch.nn.functional as F

    def tensor(value):
        return torch.as_tensor(value, dtype=torch.float32, device=device)

    def sample(image, uv, mode="bilinear"):
        height, width = image.shape[-2:]
        grid = (uv + 0.5) * tensor([2 / width, 2 / height]) - 1
        return F.grid_sample(
            image,
            grid[None, None],
            mode=mode,
            padding_mode="zeros",
            align_corners=False,
        )[0, :, 0].T

    points = tensor(positions)
    normal = F.normalize(tensor(normals), dim=1)
    output = tensor(fallback).clone()
    best_score = torch.zeros(len(points), device=device)
    best_opacity = torch.zeros(len(points), device=device)
    visibility_scene = None
    if mesh is not None:
        import open3d as o3d

        visibility_scene = o3d.t.geometry.RaycastingScene()
        visibility_scene.add_triangles(
            o3d.core.Tensor(np.asarray(mesh[0], dtype=np.float32)),
            o3d.core.Tensor(np.asarray(mesh[1], dtype=np.uint32)),
        )
        visibility_tolerance = max(
            float(np.linalg.norm(np.ptp(mesh[0], axis=0))) * 1e-4, 1e-7
        )
    for view_index, view in enumerate(views):
        # prepare_images already registers pillow-heif when needed. Apply the
        # same EXIF orientation, but retain the uploaded photo's full resolution.
        with Image.open(view["path"]) as source:
            rgb = np.asarray(ImageOps.exif_transpose(source).convert("RGB")).copy()
        height, width = rgb.shape[:2]
        photo = tensor(rgb).permute(2, 0, 1)[None] / 255
        depth = tensor(view["depth"])[None, None]
        confidence = tensor(view["confidence"])[None, None]
        K, world_to_camera = tensor(view["K"]), tensor(view["world_to_camera"])
        rotation, translation = world_to_camera[:3, :3], world_to_camera[:3, 3]
        camera_center = -rotation.T @ translation
        visible = None
        if visibility_scene is not None:
            # A single batched CPU ray query per camera replaces coarse learned
            # depth/confidence masks. Color sampling/scoring remains on CUDA.
            pose = np.asarray(view["world_to_camera"])
            center = -pose[:3, :3].T @ pose[:3, 3]
            visible = torch.as_tensor(
                mesh_visibility(
                    visibility_scene, positions, center, visibility_tolerance
                ),
                device=device,
            )
        dh, dw = depth.shape[-2:]
        # Original->prepared->inference resizes compose to this scale. The
        # prepared image and original have identical upright image content.
        scale = tensor([width, height]) / tensor(view["resized_size"])
        offset = tensor(view["crop_offset"])
        for start in range(0, len(points), 65536):
            stop = min(start + 65536, len(points))
            xyz = points[start:stop]
            camera = xyz @ rotation.T + translation
            z = camera[:, 2]
            projected = camera @ K.T
            uv = projected[:, :2] / z.clamp_min(1e-8)[:, None]
            # Interpolate the low-resolution maps instead of stamping their
            # pixel grid into the full-resolution photo texture. Keep the
            # nearest-depth check too: interpolation must not reveal an
            # occluded surface at a foreground/background discontinuity.
            observed_depth = sample(depth, uv)[:, 0]
            nearest_depth = sample(depth, uv, "nearest")[:, 0]
            observed_conf = sample(confidence, uv)[:, 0]
            direction = camera_center - xyz
            distance2 = direction.square().sum(dim=1).clamp_min(1e-8)
            cosine = (normal[start:stop] * F.normalize(direction, dim=1)).sum(dim=1)
            # Reject background, hidden surfaces, grazing angles and uncertain
            # geometry. Relative depth tolerance allows small meshing offsets;
            # it is not an exact triangle-level visibility test at thin edges.
            valid = (
                (z > 0)
                & (uv[:, 0] >= 0)
                & (uv[:, 0] <= dw - 1)
                & (uv[:, 1] >= 0)
                & (uv[:, 1] <= dh - 1)
                & (cosine > 0.2)
            )
            if visible is None:
                valid &= (
                    (observed_depth > 0)
                    & (observed_conf > 1.5)
                    & ((z - observed_depth).abs() <= observed_depth * 0.02)
                    & ((z - nearest_depth).abs() <= nearest_depth * 0.02)
                )
            else:
                valid &= visible[start:stop]
            original_uv = (uv + offset + 0.5) * scale - 0.5
            valid &= (
                (original_uv[:, 0] >= 0)
                & (original_uv[:, 0] <= width - 1)
                & (original_uv[:, 1] >= 0)
                & (original_uv[:, 1] <= height - 1)
            )
            # Prefer front-facing, well-resolved views. Compare projected pixel
            # density across cameras, rather than confidence's arbitrary scale.
            score = (
                cosine.clamp_min(0).square()
                * (K[0, 0] * scale[0])
                * (K[1, 1] * scale[1])
                / distance2
            )
            # Fade marginal projections into the dense-color fallback rather
            # than switching abruptly at the confidence/depth thresholds.
            depth_error = (z - observed_depth).abs() / observed_depth.clamp_min(1e-8)
            opacity = torch.minimum(
                ((0.02 - depth_error) / 0.01).clamp(0, 1),
                ((observed_conf - 1.5) / 1.0).clamp(0, 1),
            )
            if visible is not None:
                opacity = torch.ones_like(z)
            opacity = torch.where(valid & torch.isfinite(opacity), opacity, 0)
            opacity = opacity.square() * (3 - 2 * opacity)
            score *= opacity
            score = torch.where(valid & torch.isfinite(score), score, 0)
            better = score > best_score[start:stop]
            color = sample(photo, original_uv)
            output[start:stop] = torch.where(better[:, None], color, output[start:stop])
            best_opacity[start:stop] = torch.where(
                better, opacity, best_opacity[start:stop]
            )
            best_score[start:stop] = torch.maximum(best_score[start:stop], score)
        del photo, depth, confidence
        report(93 + (view_index + 1) // len(views))
    output = output * best_opacity[:, None] + tensor(fallback) * (
        1 - best_opacity[:, None]
    )
    coverage = float((best_score > 0).float().mean().item())
    log.info(
        "Original-photo texture coverage: %.1f%% of surface texels (%s)",
        coverage * 100,
        device,
    )
    return output.cpu().numpy(), coverage


@timed("texture_mesh_visibility")
def mesh_visibility(scene, positions, camera_center, tolerance):
    """Visible iff the first mesh intersection is the target surface itself."""
    import open3d as o3d

    positions = np.asarray(positions, dtype=np.float32)
    center = np.asarray(camera_center, dtype=np.float32)
    visible = np.zeros(len(positions), dtype=bool)
    for start in range(0, len(positions), 65536):
        delta = positions[start : start + 65536] - center
        distance = np.linalg.norm(delta, axis=1)
        direction = delta / np.maximum(distance[:, None], 1e-12)
        rays = np.concatenate((np.broadcast_to(center, delta.shape), direction), axis=1)
        hit = scene.cast_rays(o3d.core.Tensor(rays))["t_hit"].numpy()
        visible[start : start + len(delta)] = (
            np.isfinite(hit)
            & (distance > tolerance)
            & (np.abs(hit - distance) <= tolerance)
        )
    return visible
